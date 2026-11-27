/* Linker script for STM32F411CEU6 (WeAct Black Pill): 512KB flash starting
 * at 0x08000000, 128KB SRAM starting at 0x20000000. Hand-written — ST's
 * cmsis-device-f4 repo ships startup assembly and CMSIS device headers, but
 * no GCC linker script (only ARM/IAR toolchain templates), confirmed via
 * that repo's GitHub tree during this plan's research.
 *
 * Symbol names below (_estack, _sidata, _sdata, _edata, _sbss, _ebss) must
 * match exactly what startup_stm32f411xe.s's Reset_Handler references —
 * confirmed by reading that file directly during this plan's research.
 */

/* Flash layout (STM32F411: sectors 0-3 are 16 KB, 4 is 64 KB, 5-7 are 128 KB).
 *  sector 0   0x08000000  16K  FLASH_VECTORS  the vector table, which must stay
 *                              at the start of flash (the core boots from it)
 *  sector 1   0x08004000  16K  KEYMAP_STORE   runtime keymap, one 16 KB erase
 *                              unit (the frame itself uses the first 4 KB);
 *                              nothing is linked here, see FlashBackend.swift
 *  sectors 2+ 0x08008000 480K  FLASH          code and the .data load image
 * A 16 KB sector is the smallest erase unit on this chip; a store in the
 * 128 KB tail sector would stall USB for 1-2 s per erase. Sector 1 is
 * reserved by an ASSERT below so code can never grow into it.
 */
MEMORY
{
  FLASH_VECTORS (rx) : ORIGIN = 0x08000000, LENGTH = 16K
  KEYMAP_STORE (r)   : ORIGIN = 0x08004000, LENGTH = 16K
  FLASH (rx)         : ORIGIN = 0x08008000, LENGTH = 480K
  RAM (xrw)          : ORIGIN = 0x20000000, LENGTH = 128K
}

__smk_keymap_store_start = ORIGIN(KEYMAP_STORE);
__smk_keymap_store_end = ORIGIN(KEYMAP_STORE) + LENGTH(KEYMAP_STORE);

_estack = ORIGIN(RAM) + LENGTH(RAM);
_Min_Heap_Size = 0x400;
_Min_Stack_Size = 0x400;

ENTRY(Reset_Handler)

SECTIONS
{
  .isr_vector :
  {
    . = ALIGN(4);
    KEEP(*(.isr_vector))
    . = ALIGN(4);
  } >FLASH_VECTORS

  .text :
  {
    . = ALIGN(4);
    *(.text)
    *(.text*)
    *(.rodata)
    *(.rodata*)
    /* Swift type metadata / value-witness tables land in .data.rel.ro. This is a
       static link with no dynamic loader, so it is final at link time: keep it in
       flash instead of letting .data's *(.data*) copy it into RAM. Must precede .data. */
    *(.data.rel.ro .data.rel.ro.*)
    /* Likewise the GOT (Swift's stack protector reaches __stack_chk_guard
       through it). As an orphan it landed at _edata, just past the range
       Reset_Handler copies to RAM, so the guard pointer was whatever SRAM
       held at power-on. Final at link time, so it lives in flash. */
    *(.got .got.plt)
    *(.glue_7)
    *(.glue_7t)
    *(.eh_frame)
    /* Orphans that would otherwise be placed right after .isr_vector, i.e.
       in sector 0, which is meant to hold the vector table and nothing else. */
    KEEP(*(.swift_modhash))
    *(.ARM.exidx*)
    KEEP (*(.init))
    KEEP (*(.fini))
    . = ALIGN(4);
    _etext = .;
  } >FLASH

  _sidata = LOADADDR(.data);

  .data :
  {
    . = ALIGN(4);
    _sdata = .;
    *(.data)
    *(.data*)
    . = ALIGN(4);
    _edata = .;
  } >RAM AT> FLASH

  .bss :
  {
    . = ALIGN(4);
    _sbss = .;
    *(.bss)
    *(.bss*)
    *(COMMON)
    . = ALIGN(4);
    _ebss = .;
  } >RAM

  ._user_heap_stack :
  {
    . = ALIGN(8);
    PROVIDE ( end = . );
    PROVIDE ( _end = . );
    . = . + _Min_Heap_Size;
    . = . + _Min_Stack_Size;
    . = ALIGN(8);
  } >RAM

  /DISCARD/ :
  {
    libc.a ( * )
    libm.a ( * )
    libgcc.a ( * )
  }

  ASSERT(ORIGIN(FLASH_VECTORS) + SIZEOF(.isr_vector) <= ORIGIN(KEYMAP_STORE),
         "the vector table does not fit sector 0")
  ASSERT(ADDR(.text) >= __smk_keymap_store_end,
         "code overlaps the keymap store")
}
