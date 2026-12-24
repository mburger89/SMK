/* Linker script for STM32WB55RGVx (NUCLEO-WB55RG): hand-written, same gap
 * as STM32F4's cmsis-device-f4 — cmsis-device-wb ships startup assembly and
 * CMSIS device headers but no GCC linker script tailored to this project's
 * dual-core memory split.
 *
 * Memory map from cmsis-device-wb's Include/stm32wb55xx.h (verified during
 * this plan's research): flash base 0x08000000 (up to 1MB total, but CPU1's
 * usable region is smaller than the full 1MB since CPU2's wireless-
 * coprocessor firmware occupies the top portion of flash, at an offset
 * controlled by the SFSA/SBRSA option bytes which this build-only pass
 * does not program; 448K is a conservative placeholder for CPU1's flash
 * region — confirm against the real SFSA value once hardware is
 * available), SRAM1 base 0x20000000 (192K for CPU1's
 * stack/heap/.data/.bss), and a separate MAILBOX_RAM region at SRAM2A
 * (0x20030000, 32K) reserved for the IPCC mailbox tables — CPU2 can only
 * see SRAM2A/SRAM2B, so these buffers cannot live in ordinary .bss.
 *
 * Symbol names below (_estack, _sidata, _sdata, _edata, _sbss, _ebss) must
 * match exactly what startup_stm32wb55xx_cm4.s's Reset_Handler references.
 */

/* Flash layout. The code window is the existing conservative 448 KB CPU1
 * region (see above), with its top 12 KB reserved for storage so nothing new
 * is claimed toward CPU2 (the HCILayer_extended firmware installs at
 * 0x080DC000 on 1 MB parts; FlashBackend.swift also checks FLASH->SFR at
 * runtime for other CPU2 images):
 *   0x08000000  436K  FLASH    code and the .data load image
 *   0x0806D000   4K   page 109 BLE bond bank 0  (__smk_bond_store_start)
 *   0x0806E000   4K   page 110 BLE bond bank 1
 *   0x0806F000   4K   page 111 runtime keymap   (__smk_keymap_store_start)
 * Nothing is linked into STORAGE; an ASSERT below keeps code out of it. */
MEMORY
{
  FLASH (rx)      : ORIGIN = 0x08000000, LENGTH = 436K
  STORAGE (r)     : ORIGIN = 0x0806D000, LENGTH = 12K
  RAM (xrw)       : ORIGIN = 0x20000000, LENGTH = 192K
  MAILBOX_RAM (xrw) : ORIGIN = 0x20030000, LENGTH = 32K
}

__smk_bond_store_start = ORIGIN(STORAGE);
__smk_bond_store_end = ORIGIN(STORAGE) + 8K;
__smk_keymap_store_start = ORIGIN(STORAGE) + 8K;
__smk_keymap_store_end = ORIGIN(STORAGE) + LENGTH(STORAGE);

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
  } >FLASH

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

  /* ------------------------------------------------------------------
     IPCC mailbox regions (SRAM2A): the @section names in
     ports/stm32wb/WbMailbox.swift.
     ------------------------------------------------------------------
     ORDER MATTERS: MAPPING_TABLE (the reference table) must come first, at
     the very start of SRAM2A (0x20030000). CPU2 is never told where it is:
     it reads the address configured by the IPCCDBA option byte, whose
     default is the SRAM2A base. tools/build_all.sh checks the address.

     NOLOAD: WbMailbox.initTables() writes every word before CPU2 boots. They
     sit outside the RAM region, so Reset_Handler's zero fill never touches
     them.

     _siMB_MEM2: cmsis-device-wb's Reset_Handler unconditionally copies
     _siMB_MEM2 to _sMB_MEM2.._eMB_MEM2, so the symbol must exist. Pointing it
     at _sMB_MEM2 makes that copy a self-copy no-op. */
  MAPPING_TABLE (NOLOAD) :
  {
    . = ALIGN(4);
    *(MAPPING_TABLE)
    . = ALIGN(4);
  } >MAILBOX_RAM

  MB_MEM1 (NOLOAD) :
  {
    . = ALIGN(4);
    *(MB_MEM1)
    . = ALIGN(4);
  } >MAILBOX_RAM

  MB_MEM2 (NOLOAD) :
  {
    . = ALIGN(4);
    _sMB_MEM2 = .;
    *(MB_MEM2)
    *(.MB_MEM2)
    . = ALIGN(4);
    _eMB_MEM2 = .;
  } >MAILBOX_RAM
  _siMB_MEM2 = _sMB_MEM2;

  ASSERT(LOADADDR(.data) + SIZEOF(.data) <= __smk_bond_store_start,
         "the image overlaps the bond/keymap storage pages")

  /DISCARD/ :
  {
    libc.a ( * )
    libm.a ( * )
    libgcc.a ( * )
  }
}
