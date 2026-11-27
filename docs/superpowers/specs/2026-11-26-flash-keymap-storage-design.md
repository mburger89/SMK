# Flash-backed keymap storage and BLE bond persistence (nRF52840, STM32WB, STM32F4, SAMD21)

Status: design, 2026-11-26. Branch `swift-6.4-adoption` at 684cd35. Implementation runs as three
sequential builder tasks (A, B, C, section 6). Line numbers below refer to the tree at 684cd35 and
to the pinned SDK checkouts in CLAUDE.md ("Pinned SDK versions").

## 1. Intent

Five boards accept a keymap upload over USB today and then throw it away.
`StubKeymapStorage` in `ports/{nrf52840,samd21,stm32f4,stm32wb}/KeymapStoreStub.swift` returns -1
from every write and `nil` from `load`. Two BLE boards (nrf52840dk and NUCLEO-WB55RG) link
BTstack's `btstack_tlv_none.c` and `le_device_db_memory.c`
(`ports/nrf52840/CMakeLists.txt:387-399`, `ports/stm32wb/CMakeLists.txt:372-384`), so every
pairing is lost at reset.

This change gives those boards:

1. A real flash-backed `KeymapStorage`. It keeps the protocol (`Sources/SMKCore/KeymapStorage.swift:7-16`)
   and the 11-byte frame (`Sources/SMKCore/KeymapFrame.swift`, `smkKeymapFrameLen` = 4096), and it
   behaves like the RP2040 store (`ports/rp2040/KeymapStoreFlash.swift:107-153`): staged in RAM,
   CRC-checked on COMMIT, then erased and programmed, then read back through the memory map with
   `smkKeymapFrameValidate`.
2. Persistent LE bonds on nrf52840dk and stm32wb. This uses BTstack's own
   `btstack_tlv_flash_bank.c` over a two-bank `hal_flash_bank_t`, with `le_device_db_tlv.c`, the
   way BTstack's embedded ports do it.

The frame/staging/CRC logic is written once, in SMKCore, over a small per-port flash backend.
ESP32-C6 and the RP2040 family do not change, byte for byte.

## 2. Goals and non-goals

Goals
- One shared, host-tested store (`FlashKeymapStore<Backend>`) and one shared, host-tested bank pair
  (`FlashBankPair<Backend>`). Each port supplies only a `FlashBackend` that knows its region, erase
  unit, program unit, erase, program and memory-mapped read.
- A failed or interrupted write leaves either the old keymap or a clean "nothing stored". It never
  leaves a half frame that validates (section 4.3).
- Radio-safe flash writes: MPSL timeslots on nRF52840 while MPSL runs, and ST's CPU1/CPU2
  semaphore and erase-activity protocol on STM32WB.
- Every storage region is reserved in the linker script, with a link-time ASSERT, so code can never
  grow into it.
- The new busy-wait loops are pinned by `tools/build_all.sh --check-polls`.
- Swift first: MMIO goes through swift-mmio, and C appears only for BTstack's config-dependent TLV
  context struct (section 4.6) and one `ISB` intrinsic on STM32WB.

Non-goals
- Wear levelling or A/B slots. The store is single-slot like RP2040 and ESP32-C6; see rejected
  alternatives in 4.9.
- Any change to the upload protocol, the frame format, the configurator or the KeymapStorage
  protocol.
- Making feather_nrf52840 or SAMD21 enumerate USB. Both are broken for independent reasons
  (CLAUDE.md), so their stores are build-verified only.
- Moving RP2040 onto the shared store. That would be a follow-up, and RP2040 must not change here.
- Compensating the SysTick clock for flash stalls. The loss is documented instead (4.8).

## 3. Verified facts

### 3.1 Shared code paths

| Fact | Source |
|---|---|
| `smkKeymapMaxLen` = 4085 and `smkKeymapFrameLen` = 4096; frame = magic `SMKM`, version 2, len16, crc32, payload | `Sources/SMKCore/KeymapFrame.swift:21-22, 24-28, 49-78` |
| The upload packet is staged by the USB callback (one pending buffer) and dispatched from the main loop in `smk_keymap_usb_service`, so flash writes never run in USB interrupt context | `ports/common/usb_descriptors.c:162-190` |
| BEGIN, CHUNK, COMMIT and ERASE map 1:1 onto `beginWrite`, `writeChunk`, `commit` and `erase`. ERASE always reports success | `Sources/SMKCore/KeymapProtocol.swift:40-82` |
| Boot order: `makeBleTransport()` (BLE init) at `Main.swift:197`, wired at `:218`, the factory-reset hold and `erase()` at `:236-248`, then `load(into:)` at `:250-291` (call at `:267`) | `Sources/smk/Main.swift` |
| On nrf52840dk, `mpsl_glue_init()` runs in `main()` before `app_main_swift()`. Feather skips it | `ports/nrf52840/platform/platform_glue.c:124-137` |
| The configurator waits **1000 ms** for each response packet | `~/esp/smk_configurator/Sources/SMKConfigurator/Device/USBRawHIDTransport.swift:93` |
| SysTick ms clock: one pending tick is recovered; a stall longer than 1 ms loses the rest | CLAUDE.md "The SysTick ms clock loses time..." |

### 3.2 nRF52840 (both boards)

| Fact | Source |
|---|---|
| NVMC base `0x4001E000` | `~/nRF5_SDK/modules/nrfx/mdk/nrf52840.h:2822` |
| `READY` @0x400, `READYNEXT` @0x408, `CONFIG` @0x504, `ERASEPAGE` @0x508, `ERASEPAGEPARTIAL` @0x518, `ERASEPAGEPARTIALCFG` @0x51C | `nrf52840.h:2381-2399` |
| `CONFIG.WEN`: Ren=0, Wen=1, Een=2 (no separate partial-erase enable on 52840) | `nrf52840_bitfields.h:4990-4994`; `nrfx_nvmc.c:280-284` uses Een for partial erase when `NVMC_CONFIG_WEN_PEen` is absent |
| `ERASEPAGEPARTIALCFG.DURATION` is 7 bits, in ms | `nrf52840_bitfields.h:5042-5047` |
| Partial erases must add up to **85 ms** per page on 52840 | `nrfx_nvmc.c:81-82, 274-299` |
| Word write: wait READY, then a volatile 32-bit store and a DMB | `nrfx_nvmc.c:194-206` |
| Page size from FICR `CODEPAGESIZE` (4096); flash 1 MB | `nrf52840.h:899-900`; `nrf52840_xxaa.ld` (FLASH 0x0, LENGTH 0x100000) |
| Word write ≤ 41 µs, at most 2 writes per word between erases (n_WRITE), CPU halts on flash fetch during NVMC ops | nRF52840 Product Specification (not on disk; hardware check H3) |
| Timeslot API: `mpsl_timeslot_session_count_set` (call only while no session is open; 96 B per session, 4-aligned), `_session_open`, `_request`, `_session_close` | `~/sdk-nrfxlib/mpsl/include/mpsl_timeslot.h:61, 263-313, 315-348`; symbols present in `libmpsl.a` (nm) |
| `START`, `TIMER0` and `RADIO` signals run at RTC0/TIMER0/RADIO IRQ context (prio 0). `BLOCKED`, `CANCELLED` and `SESSION_IDLE` run in `mpsl_low_priority_process` context. Low-prio signals must return `ACTION_NONE` | `mpsl_timeslot.h:72-98, 116-117`; `mpsl/doc/timeslot.rst:134` |
| "It is not permitted to request an earliest timeslot from within a timeslot"; a NORMAL request's distance is measured from the start of the previous slot | `mpsl_timeslot.h:175-180, 200` |
| The returned `mpsl_timeslot_signal_return_param_t *` must stay valid after the callback (not on the stack) | `mpsl_timeslot.h:247-248` |
| High-priority signal processing must not exceed the granted slot | `mpsl/doc/timeslot.rst:139-140` |
| Struct layouts (checked against the real header with arm-none-eabi-gcc, `offsetof`): `mpsl_timeslot_request_t` is 16 B, `params` @4, `hfclk` @4, `priority` @5, earliest.`length_us` @8 / `timeout_us` @12, normal.`distance_us` @8 / `length_us` @12. `mpsl_timeslot_signal_return_param_t` is 8 B, `params` @4. The action enum is 1 byte (short enums) | scratch probe `layout.c` against `mpsl_timeslot.h:184-239` |
| `mpsl_is_initialized()`; `mpsl_low_priority_process()` | `~/sdk-nrfxlib/mpsl/include/mpsl.h:102, 186` |
| SDC is enabled with a `nil` callback and HCI is drained by polling (`sdc_transport_poll`), so calling `mpsl_low_priority_process()` from a wait loop cannot re-enter BTstack | `ports/nrf52840/BleHidSdc.swift:174-196, 243` |
| NCS reference (`sdk-nrf drivers/mpsl/flash_sync/flash_sync_mpsl.c`, fetched 2026-11-26, not pinned): first request is EARLIEST, NO_GUARANTEE HFCLK, NORMAL priority; slot slack is 1000 µs with partial erase; BLOCKED or CANCELLED re-requests EARLIEST at **HIGH** priority with the maximum timeout. Zephyr `soc_flash_nrf.c` uses 7.5 ms slots and default 3 ms partial erases | web, recorded here because it is not on disk |
| Adafruit nRF52 bootloader (master, fetched 2026-11-26): for nrf52840 `DFU_APP_DATA_RESERVED = 10*4096` (40 KB; older forks used 7*4096), `USER_FLASH_END = BOOTLOADER_REGION_START(0xF4000) - DFU_APP_DATA_RESERVED`, settings page 0xFF000, MBR params page 0xFE000 | `Adafruit_nRF52_Bootloader/CMakeLists.txt:263-271`, `src/usb/uf2/uf2cfg.h:25-26`, `lib/sdk11/.../dfu_types.h` |

The feather's current linker comment (`ports/nrf52840/linker/feather_nrf52840.ld`) calls
0xED000–0xF4000 "user data", but its FLASH region runs to 0xF4000, so code is currently allowed
into the bootloader-preserved data area. UF2 (`USER_FLASH_END`) would refuse those blocks.

### 3.3 STM32WB55RG (NUCLEO-WB55RG, 1 MB)

| Fact | Source |
|---|---|
| FLASH regs base `0x58004000`: ACR 0x00, KEYR 0x08, SR 0x10, CR 0x14, ECCR 0x18, SFR 0x80 | `~/cmsis-device-wb/Include/stm32wb55xx.h:1058, 301-326` |
| SR: EOP 0, OPERR 1, PROGERR 3, WRPERR 4, PGAERR 5, SIZERR 6, PGSERR 7, MISERR 8, FASTERR 9, RDERR 14, OPTVERR 15, BSY 16, CFGBSY 18, **PESD 19** | `stm32wb55xx.h:4062-4104` |
| CR: PG 0, PER 1, PNB 3..10, STRT 16, LOCK 31 | `stm32wb55xx.h:4109-4145` |
| ACR: ICEN 9, DCEN 10, ICRST 11, DCRST 12 (caches are enabled by `smk_clock_init`) | `stm32wb55xx.h:4037-4046`; `ports/stm32wb/ClockInit.swift:341-346` |
| ECCR: ADDR_ECC 0..16, ECCD 31. NMI is the weak `Default_Handler` (infinite loop) | `stm32wb55xx.h:4150-4168`; `startup_stm32wb55xx_cm4.s:232-233` |
| SFR: SFSA 0..7 (secure-flash start page), FSD 8 | `stm32wb55xx.h:4273-4279` |
| CPU1 may use flash up to `0x08000000 + (SFSA << 12) - 1`; only CPU2 sets SFSA | `~/STM32CubeWB/Projects/STM32WB_Copro_Wireless_Binaries/STM32WB5x/Release_Notes.html:590-595` |
| `stm32wb5x_BLE_HCILayer_extended_fw.bin` installs at **0x080DC000** on 1 MB parts | `Release_Notes.html:718-719` |
| KEY1 0x45670123, KEY2 0xCDEF89AB; page 4 KB; double-word program (two ordered 32-bit stores, ISB between), wait BSY, check SR errors, wait CFGBSY, clear PG; erase = CR.PNB|PER|STRT, then clear PER/PNB, then flush I/D caches | BTstack's vendored ST HAL (BSD-3): `~/btstack/port/stm32-wb55xx-nucleo-freertos/Drivers/STM32WBxx_HAL_Driver/Inc/stm32wbxx_hal_flash.h:139-140, 817`; `Src/stm32wbxx_hal_flash.c:178-223, 607-657, 665-679`; `Src/stm32wbxx_hal_flash_ex.c:532-577` (the STM32CubeWB pin has no HAL checkout: its HAL submodule is unpopulated) |
| HSEM base `0x58001400`: `R[32]` @0x00, `RLR[32]` @0x80. A 1-step lock succeeds iff reading `RLR[n]` returns `LOCK | COREID_CPU1` (COREID 4 << 8). Release by writing `R[n] = COREID` | `stm32wb55xx.h:1055, 884-899, 5922, 13421`; `stm32wbxx_ll_hsem.h:233-250` (BTstack copy) |
| HSEM clock: `RCC_AHB3ENR.HSEMEN` bit 19. **Nothing in the port enables it today** | `stm32wb55xx.h:7894`; grep of `ports/stm32wb` |
| CPU2 flash-sharing protocol, facts only: semaphore 2 = flash ownership, 6 = CPU1 blocks flash requests, 7 = CPU2 blocks flash requests. Erases are bracketed by `SHCI_C2_FLASH_EraseActivity(ON/OFF)`. Erase only runs when the RF is idle for ≥ 25 ms. Wait for PESD=0 before each op. Under SEM7 (held inside a PRIMASK critical section) do only one page erase or one double word. Leave ≥ 5 µs between erases so CPU2 can take SEM7. Wait CFGBSY at the end | `~/STM32CubeWB/Projects/P-NUCLEO-WB55.Nucleo/Applications/BLE/BLE_RfWithFlash/Core/Inc/hw_conf.h:66-98`, `Core/Src/flash_driver.c:59, 66-69, 87, 145, 196-198, 222-228, 282` (SLA0044: read for facts, **not copied**) |
| `SHCI_C2_FLASH_EraseActivity(SHCI_EraseActivity_t)` and `SHCI_C2_SetFlashActivityControl(FLASH_ACTIVITY_CONTROL_PES / _SEM7)` exist in the already-vendored, already-compiled `shci.c`. Both enums and `SHCI_CmdStatus_t` are 1 byte | `ports/stm32wb/platform/shci.h:772-778, 851-857, 1249, 1372, 166-174`; `shci.c:409-425, 608-621`; `ports/common/BleHidGatt.swift:33-36` (short enums) |
| SHCI commands block in ST's default `shci_cmd_resp_wait` polling, which terminates from the IPCC IRQ path, so they are safe from main context | `ports/stm32wb/platform/ble_hid_wb.c:616-629` |
| CPU2 is released during `hci_power_control(ON)` and is usable once `cpu2_state == CPU2_STATE_READY` (a file-static, no accessor) | `ble_hid_wb.c:254-260, 446, 646-666` |
| PRIMASK wrappers `smk_irq_disable_save` / `smk_irq_restore` already exist | `ports/stm32wb/platform/cortex_m_intrinsics.c:28-36` |
| Page erase ≈ 22 ms, double-word program ≈ 82 µs; CPU1 stalls on flash fetch during an op | DS11929 (not on disk; H6) |

### 3.4 STM32F411CE (WeAct Black Pill, 512 KB)

| Fact | Source |
|---|---|
| FLASH regs `0x40023C00`: ACR 0x00, KEYR 0x04, SR 0x0C, CR 0x10 | `~/cmsis-device-f4/Include/stm32f411xe.h:701, 653, 638, 250-259` |
| SR: EOP 0, OPERR 1, WRPERR 4, PGAERR 5, PGPERR 6, PGSERR 7, RDERR 8, BSY 16 | `stm32f411xe.h:2324-2345` |
| CR: PG 0, SER 1, SNB 3..7, PSIZE 8..9, STRT 16, LOCK 31 | `stm32f411xe.h:2350-2381` |
| ACR: ICEN 9, DCEN 10, ICRST 11, DCRST 12 (I and D caches enabled by `smk_clock_init`) | `stm32f411xe.h:2310-2319`; `ports/stm32f4/ClockInit.swift:133-136` |
| KEY1/KEY2 as on WB; `FLASH_PSIZE_WORD` = 0x200 (x32, 2.7–3.6 V) | `~/btstack/port/stm32-f4discovery-usb/Drivers/STM32F4xx_HAL_Driver/Inc/stm32f4xx_hal_flash.h:145, 156-157` |
| Sector erase = PSIZE, SER, SNB, then STRT; clear SER/SNB after; flush caches after erase (DCEN off, DCRST pulse, DCEN on) | `Src/stm32f4xx_hal_flash_ex.c:586-622, 205-217, 1311-1334` (same copy) |
| Word program = PSIZE word, PG, volatile 32-bit store, wait BSY, clear PG | `Src/stm32f4xx_hal_flash.c:646-657` |
| F411 has sectors 0–7 | `stm32f4xx_hal_flash_ex.h:453-463` |
| Sector map 0–3 = 16 KB at 0x08000000/4000/8000/C000, 4 = 64 KB at 0x08010000, 5–7 = 128 KB. 16 KB erase is several hundred ms typical (x32); 128 KB erase is about 1–2 s | RM0383 Table 5 / DS10314 (not on disk; H7) |
| The image is currently 30.7 KB (`6.4.2-perf`), so it already spans sectors 0–1 | `docs/superpowers/notes/swift64-sizes.md:40` |
| `.bin` is produced by `objcopy -O binary`; a gap between sections is zero-filled | `ports/stm32f4/CMakeLists.txt:231` |

### 3.5 SAMD21G18A (Seeed XIAO M0, 256 KB)

| Fact | Source |
|---|---|
| 256 KB flash, 64 B pages, 4 pages per row (256 B row = erase unit), 4096 pages | `~/tinyusb/hw/mcu/microchip/samd21/include/instance/nvmctrl.h:63-71`; `samd21g18a.h:542-544` |
| NVMCTRL base `0x41004000`: CTRLA 0x00 (16 bit), CTRLB 0x04, PARAM 0x08, INTFLAG 0x14 (8 bit), STATUS 0x18 (16 bit), ADDR 0x1C, LOCK 0x20 (16 bit) | `samd21g18a.h:456`; `include/component/nvmctrl.h:320-336` |
| CMD: ER 0x02, WP 0x04, UR 0x41, PBC 0x44, INVALL 0x46; CMDEX key 0xA5 at bits 8..15 | `component/nvmctrl.h:57-90` |
| INTFLAG READY bit 0, ERROR bit 1; STATUS PROGE 2, LOCKE 3, NVME 4; CTRLB.MANW bit 7, CTRLB reset value 0 (automatic page write) | `component/nvmctrl.h:243-246, 273-278, 123, 112` |
| `ADDR` takes the byte address / 2; the page buffer is written in 16-bit units, then PBC, fill, WP | `hpl/nvmctrl/hpl_nvmctrl.c:374-385, 396-430` |
| LOCK bit = 1 means the region is unlocked (16 regions of 16 KB) | `hpl_nvmctrl.c:352` |
| `ClockInit.swift` already declares a private `SAMD21NVMCTRL` block (CTRLB only) and sets RWS | `ports/samd21/ClockInit.swift:33-34, 83, 123` |
| XIAO UF2 bootloader occupies 0x0000–0x2000; `bin2uf2.py --base 0x2000` writes only image blocks | `ports/samd21/linker/samd21g18a_xiao_flash.ld` MEMORY; `scripts/bin2uf2.py:5, 44` |

### 3.6 BTstack TLV (pinned 9edb5d82)

| Fact | Source |
|---|---|
| `hal_flash_bank_t` = 5 function pointers in order `get_size, get_alignment, erase, read, write` (all void except the getters). Lives in `platform/embedded/`, not `src/` | `~/btstack/platform/embedded/hal_flash_bank.h:48-89` |
| TLV pads unaligned tails with 0xFF and writes only aligned chunks. By default it deletes by zeroing the tag word (alignment ≤ 4) or the whole entry (alignment > 4). `ENABLE_TLV_FLASH_EXPLICIT_DELETE_FIELD` uses a separate delete field written once from erased | `platform/embedded/btstack_tlv_flash_bank.c:136-155, 355-388, 525-541` |
| On init, if no bank has a valid "BTstack" header, it erases bank 0 and writes the header | `btstack_tlv_flash_bank.c:545-600` |
| BTstack's own WB55 port: TLV over `hal_flash_bank_stm32wb` (pages 201/202, alignment 8), `ENABLE_TLV_FLASH_EXPLICIT_DELETE_FIELD`, `NVM_NUM_DEVICE_DB_ENTRIES 16`, set up in `setup_dbs()` on `HCI_EVENT_TRANSPORT_READY` | `port/stm32-wb55xx-nucleo-freertos/port/btstack_port.c:228-243, 593-628`; `port/btstack_config.h:26, 42`; `port/hal_flash_bank_stm32wb.c` |
| `le_device_db_tlv_configure(impl, ctx)` scans entries. Fetch, store and delete `btstack_assert(impl != NULL)` and then dereference it (assert is a no-op without `HAVE_ASSERT`) | `src/ble/le_device_db_tlv.c:112-145, 479-483` |
| SM reads and writes its ER/IR keys through the global TLV at `HCI_STATE_WORKING` | `src/ble/sm.c:3899-3910` |
| `btstack_tlv_none` returns 0 for every get and store | `src/btstack_tlv_none.c:45-86` |

### 3.7 Side findings (not fixed by this change unless stated)

- **`.got` is not copied to RAM on stm32f4 and stm32wb (fixed here, Tasks A and B).** Swift's
  stack protector reaches `__stack_chk_guard` through a GOT entry (`R_ARM_GOT_PREL`). In the
  current gate ELFs, `.got` is an orphan placed at `_edata`, just past the range that
  `Reset_Handler` copies: stm32f4 `.got` @0x200000ac and `_edata` = 0x200000ac
  (`startup_stm32f411xe.s:67-69`); stm32wb `.got` @0x200000d0 and `_edata` = 0x200000d0
  (`startup_stm32wb55xx_cm4.s:102`). The guard pointer is therefore whatever SRAM held at power-on.
  This is a likely first-boot fault on both boards. samd21 is fine because its `.got` lands in rom
  at 0xdb9c. nRF52840 is fine because Nordic's startup copies up to `__bss_start__`
  (`gcc_startup_nrf52840.S:222-232`). Since Tasks A and B reshape these linker scripts anyway, they
  put `*(.got*)` in flash next to `.data.rel.ro`. This is safe because GOT entries in a static link
  are final, the same argument as for `.data.rel.ro`. samd21 gets the same explicit placement so it
  no longer relies on orphan placement.
- **The RP2040 BLE boards link `le_device_db_tlv.c` but never set a TLV instance**
  (`ports/rp2040/platform/btstack_config.h:43` defines `NVM_NUM_DEVICE_DB_ENTRIES`; the pico_w,
  pico2_w and smk_kbd_rp2040 ELFs contain `le_device_db_tlv_store` but no `btstack_tlv_set_instance`
  or `le_device_db_tlv_configure`). By 3.6, the first bond store would dereference NULL. This is
  unverified on hardware. **Fixed by follow-up F2** (confirmed: `le_device_db_tlv_store` calls
  through the NULL impl pointer, since `btstack_assert` is a no-op without `HAVE_ASSERT`; also,
  pico_w/pico2_w never linked `pico_btstack_cyw43`, so `hci_init` never ran). Relatedly,
  pico-sdk's default bank location on RP2040 (`PICO_FLASH_BANK_STORAGE_OFFSET` = flash size − 8 KB,
  `pico/btstack_flash_bank.h:23-28`) overlaps the RP2040 keymap sector (flash size − 4 KB), so
  turning on pico-sdk's TLV there needed a move: the banks are now at size − 12 KB / − 8 KB.
- **The configurator's 1000 ms response timeout** (3.1) is tight for an nRF COMMIT under BLE load
  and for an STM32F4 16 KB erase at datasheet maximum. See risk R1 and follow-up F1.

## 4. Design

### 4.1 Flash layout

| Board | Code region (linker) | Bond bank 0 / 1 | Keymap store | Why there |
|---|---|---|---|---|
| nrf52840dk | 0x00000–0xFCFFF (ASSERT; the SDK's MEMORY is untouched) | 0xFD000 / 0xFE000 (4 KB each) | 0xFF000 (4 KB) | Top of flash. No bootloader or MBR on the DK, and UICR is separate (0x10001000) |
| feather_nrf52840 (nice!nano) | 0x27000–0xE9FFF (LENGTH 0xC3000, was 0xCD000) | – (no BLE linked) | **0xF3000** (4 KB) | The top page of the bootloader's DFU-preserved app-data area. It lies inside both the 40 KB (0xEA000–0xF3FFF, current Adafruit) and the 28 KB (0xED000–0xF3FFF, older forks) definitions, so app DFU and UF2 never write it |
| stm32wb | 0x08000000–0x0806CFFF (436 KB, was 448 KB) | 0x0806D000 / 0x0806E000 (pages 109/110) | 0x0806F000 (page 111) | Stays inside the existing conservative 448 KB CPU1 window, so nothing new is claimed toward CPU2. The HCILayer_extended secure area starts at page 0xDC. A runtime SFSA check covers other CPU2 images (4.4.3) |
| stm32f4 | sector 0 (vectors only, 16 KB) + 0x08008000–0x0807FFFF (480 KB) | – | **sector 1**, 0x08004000–0x08007FFF (16 KB erase unit, frame uses the first 4 KB) | A 16 KB erase instead of 128 KB. The only 16 KB sectors are 0–3, the vector table must stay in sector 0, and a store in sector 2 or 3 would cap contiguous code at 16–32 KB, below today's 30.7 KB |
| samd21 | 0x2000–0x3EFFF (rom LENGTH 0x40000 − 8 K − 4 K) | – | 0x3F000–0x3FFFF (16 rows) | End of flash. The UF2 bootloader sits at the start and stores nothing at the end |

Linker symbols are the single source of truth for the addresses: `__smk_keymap_store_start`,
`__smk_keymap_store_end`, and on BLE boards `__smk_bond_store_start` and `__smk_bond_store_end`
(two equal banks). Swift reads them as `@_extern(c, "...") var x: UInt8` and takes
`withUnsafePointer(to: &x)`. A probe (Swift 6.4.2, armv7em and armv6m, `-static`) compiles and
emits `R_ARM_GOT_PREL`, which is one more reason the `.got` fix in 3.7 is required. Each backend's
init checks that its region is erase-unit aligned and inside the chip's flash. If it is not, the
backend disables itself: the store returns -1 and `nil`, and bonds fall back to `btstack_tlv_none`.
It never erases an unexpected address.

### 4.2 Shared Swift API (SMKCore, pure, host-tested)

New file `Sources/SMKCore/FlashKeymapStore.swift`:

```swift
/// One contiguous flash region owned by a store. Conformers are tiny per-port value types;
/// test fakes are classes.
protocol FlashBackend {
    var size: Int { get }          // bytes, a multiple of eraseUnit
    var eraseUnit: Int { get }     // nRF/WB page 4096, F4 sector 16384, SAMD21 row 256
    var programUnit: Int { get }   // nRF/F4 4, WB 8, SAMD21 64 (one page-buffer write)
    /// Memory-mapped view of the region's current contents (plain data reads, not MMIO).
    func withContents<R>(_ body: (Span<UInt8>) -> R) -> R
    /// Erases [offset, offset+length), both eraseUnit-aligned. On false the contents are unspecified.
    func erase(offset: Int, length: Int) -> Bool
    /// Programs data at offset. offset and data.count are programUnit multiples. Each unit must
    /// be erased, or (bond banks only) be rewritten with all-zero bytes. false = not (fully) written.
    func program(offset: Int, _ data: Span<UInt8>) -> Bool
}

final class FlashKeymapStore<Backend: FlashBackend>: KeymapStorage { ... }

/// Two equal banks in one backend region, with bounds and alignment checks, for hal_flash_bank_t.
struct FlashBankPair<Backend: FlashBackend> {
    init?(backend: Backend)                 // nil unless size is 2 * k * eraseUnit
    var bankSize: UInt32 { get }
    var alignment: UInt32 { get }           // backend.programUnit
    func erase(bank: Int)                   // out-of-range bank → no-op
    func read(bank: Int, offset: Int, into: UnsafeMutableRawBufferPointer)  // OOB → no-op
    func write(bank: Int, offset: Int, _ data: Span<UInt8>)                 // OOB or misaligned → no-op
}
```

- `FlashKeymapStore` is a generic `final class` holding the stage (the protocol's methods are
  non-mutating). A probe confirms that Embedded Swift 6.4.2 specializes it and stores it in a
  `let platformKeymapStorage: any KeymapStorage` (armv7em and armv6m compile clean).
- Stage: `[UInt8]?` with `smkKeymapFrameLen` bytes, filled with 0xFF. It is allocated on BEGIN and
  **released after COMMIT** (success or failure). RP2040 keeps its stage forever; freeing it
  matters on the 32 KB SAMD21.
- `load(into:)`: same bound as RP2040 (`payloadLen + 1 <= buf.count`), via `withContents` and
  `smkKeymapFrameValidate`.
- `FlashBankPair` holds the bounds logic BTstack's own `hal_flash_bank_*` ports spell out (offset
  and size within the bank). Its out-of-range behaviour is pinned by tests.
- **Six-lists rule, deliberate exception.** `FlashKeymapStore.swift` is listed only in the four
  ports that use it (`ports/{nrf52840,samd21,stm32f4,stm32wb}/CMakeLists.txt`). This follows the
  `IdlePolicy.swift` precedent: listing it in `main/CMakeLists.txt` or `ports/rp2040/CMakeLists.txt`
  would only add dead code to the two targets that must not change. CLAUDE.md's SMKCore paragraph
  is updated to name both exceptions. `Package.swift` globs it, so host tests see it.

Per port, `ports/<port>/FlashBackend.swift` defines the backend,
`typealias PlatformFlashBackend = <PortBackend>`, and
`let platformKeymapStorage: any KeymapStorage = FlashKeymapStore(backend: ...)`. It replaces
`KeymapStoreStub.swift`, which is deleted from all four ports and from their CMake lists.

### 4.3 Write algorithm and failure behaviour

COMMIT(crc):
1. No stage → -1. CRC of `stage[11 ..< 11+len]` ≠ crc → -1, **flash untouched** (the old keymap
   survives).
2. Write the header into the stage. L = roundUp(11+len, programUnit).
3. Erase the non-blank erase units that intersect [0, L), coalesced into runs. All-0xFF units are
   skipped, which saves 85 ms of timeslots on nRF and wear everywhere. On failure, go to step 7.
4. Program [programUnit, L) (the payload and the rest of the header).
5. Program [0, programUnit), the unit holding the magic, **last**.
6. Read back [0, L) and compare with the stage. If it matches, release the stage and return 0.
7. On any failure after step 3 began: best-effort erase of the non-blank units in [0, L), release
   the stage, return -1.

ERASE: erase the non-blank units in [0, roundUp(4096, eraseUnit)). The stage is left alone, which
matches the dispatcher's unconditional OK.

| Interruption (reset, power loss, backend false) | Flash state | Next boot |
|---|---|---|
| Before or in step 1 | old frame | old keymap |
| During step 3 | old frame partially erased | magic or CRC fails → compiled default |
| During step 4 | magic unit still 0xFF | invalid magic → default |
| During step 5 (torn magic word) | payload complete; magic partially programmed | magic mismatch → default (or, if the magic happens to read correctly, a complete CRC-valid frame) |
| Verify mismatch | best-effort erased | default |
| STM32WB ECC double error while reading a torn double word | NMI → handler records it (4.4.3) | store treats the frame as invalid and erases it → default |

Stale bytes of an older, longer frame beyond L are harmless, because validation covers exactly
`len`. A later longer commit erases them as part of step 3.

### 4.4 Per-port backends

All register access goes through swift-mmio blocks. Flash *data* stores (NVMC word writes,
STM32 PG writes, the SAMD21 page buffer) are volatile `Register<GPIOWord>(unsafeAddress:)`
writes, never `.pointee`, because they must not be reordered relative to the CONFIG/CR writes.
Flash *reads* are plain memory reads through `withContents`, as on RP2040. Every busy-wait poll is
an `@inline(never) @c` function with a stable name for `--check-polls`. Every wait that depends on
another agent (CPU2, MPSL) has a timeout on `smk_now_ms()`.

#### 4.4.1 SAMD21 (Task A): `ports/samd21/FlashBackend.swift`
- Extend the existing `SAMD21NVMCTRL` block in `ClockInit.swift` (make it internal; add CTRLA,
  INTFLAG, STATUS, ADDR, LOCK) rather than declaring the base twice.
- One-time setup: CTRLB.MANW = 1, keeping RWS. If the region-15 LOCK bit is 0 (locked), issue UR
  for the store address.
- Erase unit = row (256): wait READY, clear STATUS, ADDR = addr/2, CTRLA = ER | key, wait READY,
  check PROGE/LOCKE/NVME.
- Program unit = page (64): PBC, wait READY, write 16 × 32-bit words into the page buffer, ADDR,
  WP, wait READY, check STATUS.
- INVALL after each erase/program run, because the NVM read cache may hold stale lines.
- Poll function: `smk_samd21_nvm_wait_ready`.

#### 4.4.2 STM32F4 (Task A): `ports/stm32f4/FlashBackend.swift`
- Extend `ClockInit.swift`'s `FlashBlock` (ACR only today) with KEYR, SR, CR.
- Erase(sector 1): wait BSY, clear the SR error bits (write 1s), unlock (KEY1, KEY2), CR = PSIZE x32
  | SER | SNB=1, then STRT, wait BSY, read errors, clear SER/SNB, flush the D-cache (DCEN off,
  DCRST 1→0, DCEN on; the I-cache needs no flush because no code lives in the sector), lock.
- Program: unlock, PSIZE x32 | PG, then per word a volatile store and a BSY wait, check errors,
  clear PG, lock.
- No PRIMASK. The CPU stalls on its own flash fetches for the whole erase (several hundred ms,
  see 4.8).
- Poll function: `smk_stm32f4_flash_wait_idle`.

#### 4.4.3 STM32WB (Task B): `ports/stm32wb/FlashBackend.swift`
This is re-derived from the register facts in 3.3. No ST source is copied or newly vendored.
- Extend `ClockInit.swift`'s `WBFlash` block (ACR only) with KEYR, SR, CR, ECCR, SFR. Add an HSEM
  block (R, RLR). Enable `RCC_AHB3ENR.HSEMEN` once.
- **SFSA guard.** At init, read SFR. If FSD = 0 and `SFSA << 12` ≤ the end of the storage region,
  disable the backend (store off, bonds on `btstack_tlv_none`) and log once. This prevents a CPU1
  erase inside CPU2's secure area.
- CPU2 state comes from a new one-line accessor `int smk_wb_cpu2_ready(void)` in `ble_hid_wb.c`.
  Before READY, CPU2 runs no radio (or is still in reset during `init_ble_hid`), so the SHCI and
  SEM7 steps are skipped and only SEM2 is taken.
- **Activity-control mode.** On the first flash op after CPU2 is READY, call
  `SHCI_C2_SetFlashActivityControl(FLASH_ACTIVITY_CONTROL_SEM7)` once. On `SHCI_Success`, use SEM7
  mode; otherwise stay in the default PES mode. SEM7 is preferred because CPU1 never *starts* an op
  CPU2 has not cleared. Under PES, a request suspended after it was issued stalls every CPU1 flash
  fetch until CPU2 clears it, possibly for as long as the RF stays busy (3.3), and that wait cannot
  be bounded.
- Op group (erase run or program run): SEM2 1-step lock (spin with a 1 s timeout), clear SR errors,
  unlock. For an erase, `SHCI_C2_FLASH_EraseActivity(ON)` if CPU2 is READY. Then per unit:
  1. Wait ≥ 5 µs (reuse the port's calibrated spin, the same one behind `smkSettleDelay`).
  2. Wait PESD = 0 (2 s timeout).
  3. PRIMASK save/disable.
  4. In SEM7 mode, 1-step lock SEM7. If that fails, restore PRIMASK and retry from step 2 until a
     2 s timeout.
  5. Wait BSY/CFGBSY clear, then run the op: one page (PNB | PER | STRT, wait BSY, clear PER/PNB),
     or one double word (PG, word 0, `smk_isb()`, word 1, wait BSY, clear PG).
  6. Release SEM7, restore PRIMASK, check SR errors.

  After the units: wait CFGBSY. After an erase, flush the I/D caches and call
  `EraseActivity(OFF)`. Lock the flash and release SEM2.
- A timeout before an op starts returns false with that unit untouched. Step 3 of COMMIT therefore
  fails cleanly and the old keymap survives (R3).
- **NMI handler** (strong `@c NMI_Handler`, replacing the startup's weak infinite loop). If ECCR.ECCD
  is set: record the address (`0x08000000 + ADDR_ECC * 8`; 17 bits × 8 B = 1 MB, verify in H6),
  clear ECCD (write 1), and return. Anything else keeps the old behaviour (spin). The store and the
  bank pair check this flag after each `withContents` read of their region. A hit makes the store
  treat its frame as invalid and erase it, and makes a bank read return 0xFF (BTstack then sees an
  empty or invalid bank and re-initializes it). Without this, one torn double word in a bond bank
  would hang every boot inside `init_ble_hid`, before the factory-reset escape could run.
- New C: `smk_isb()` in `platform/cortex_m_intrinsics.c` (an asm intrinsic, the allowed case) and
  `smk_wb_cpu2_ready()` in `ble_hid_wb.c`.
- Poll functions: `smk_stm32wb_flash_wait_idle`, `smk_stm32wb_flash_wait_not_suspended`,
  `smk_stm32wb_hsem_lock`.

#### 4.4.4 nRF52840 (Task C): `ports/nrf52840/FlashBackend.swift` (+ `FlashSync.swift` on dk)
- NVMC swift-mmio block: READY, CONFIG, ERASEPAGEPARTIAL, ERASEPAGEPARTIALCFG.
- **Work units, each ≤ ~1 ms of CPU stall:**
  - erase unit step: CONFIG = Een, ERASEPAGEPARTIALCFG = 1 (ms), ERASEPAGEPARTIAL = page, wait
    READY, CONFIG = Ren, `accumulated += 1`. A page is done at 85 ms (nrfx's rule).
  - program step: CONFIG = Wen, then up to **16 words** each with a READY wait and a volatile store,
    wait READY, CONFIG = Ren. The worst case is 16 × 41 µs = 656 µs at the PS maximum.
- **Direct path:** feather always, compiled under `#if SMK_BOARD_FEATHER_NRF52840` with no MPSL
  symbol referenced, so feather links nothing new from libmpsl. Also the dk when
  `mpsl_is_initialized()` is false. Run the units back to back from main context with interrupts
  enabled. SysTick and USB are serviced between units.
- **Timeslot path (dk, MPSL initialized):** `FlashSync.swift`.
  - `mpsl_glue_init()` calls `mpsl_timeslot_session_count_set(ctx96, 1)` once, right after
    `mpsl_init` (no session is open then). `ctx96` is a 96 B, 4-aligned allocation made once.
  - Per backend op: `mpsl_timeslot_session_open(cb, &id)`. The first request is EARLIEST,
    hfclk NO_GUARANTEE, priority NORMAL, length 2000 µs (1000 µs budget + 1000 µs slack, the NCS
    slack), timeout 30 000 µs.
  - `cb(START)`, at RTC0 prio 0: run one work unit. If work remains, return ACTION_REQUEST with a
    **NORMAL** request, distance 2000 µs (back to back, legal from inside a slot per
    `mpsl_timeslot.h:175-180`, unlike NCS's in-slot EARLIEST). When done, return ACTION_END.
  - `cb(BLOCKED/CANCELLED)`, at low-prio context: set `needsRerequest`, return ACTION_NONE.
  - `cb(SESSION_IDLE)`: set `idle`.
  - The main-context wait loop `smk_nrf_flash_sync_wait` repeatedly calls
    `mpsl_low_priority_process()` (the BLOCKED, CANCELLED and IDLE signals arrive only through it).
    On `needsRerequest` it calls `mpsl_timeslot_request` with EARLIEST, priority **HIGH** and
    timeout `MPSL_TIMESLOT_EARLIEST_TIMEOUT_MAX_US` (the NCS escalation). After the next successful
    slot, continuation requests drop back to NORMAL. On `idle` it calls
    `mpsl_timeslot_session_close` and returns the result.
  - A 10 s overall deadline sets `abort`: the next START returns END, and the session is closed and
    false returned.
  - The request and return-param structs are Swift mirrors with the probe-verified layout (3.2),
    allocated once on the heap so their addresses stay stable (`mpsl_timeslot.h:247-248`). A busy
    flag rejects nested use.
  - The wait loop deliberately does **not** call `smk_platform_poll()`. The flash op may itself be
    running inside BTstack's run loop (a TLV store) or inside `smk_keymap_usb_service`. SDC needs
    only MPSL low-priority service, and SDC events queue until the loop returns.
- Poll functions: `smk_nrf_nvmc_wait_ready` (both boards), and on the dk `smk_nrf_flash_sync_wait`,
  which must keep its loop and its call to `mpsl_low_priority_process`.

### 4.5 Bond storage (Task B builds it, Task C reuses it)

- `ports/common/BtstackFlashBank.swift` (new, listed only for nrf52840 and stm32wb) defines:
  - a `HalFlashBankVtable` mirror (5 function pointers, `hal_flash_bank.h` order),
  - a global `FlashBankPair<PlatformFlashBackend>?`,
  - `@convention(c)` thunks onto the pair,
  - `@c func smk_bond_storage_init()`. It builds the pair over
    `[__smk_bond_store_start, __smk_bond_store_end)` and calls `smk_btstack_tlv_setup(&vtable, nil)`.
    If the backend is disabled or the region is invalid, it calls `smk_btstack_tlv_setup_none()`.
- `ports/common/smk_btstack_tlv.c` (new, about 20 lines) holds the static
  `btstack_tlv_flash_bank_t`, then calls `btstack_tlv_flash_bank_init_instance`,
  `btstack_tlv_set_instance` and `le_device_db_tlv_configure`. The fallback does the same with
  `btstack_tlv_none_init_instance()`, so `le_device_db_tlv` never holds a NULL TLV (3.6). This file
  is C on purpose: the `btstack_tlv_flash_bank_t` layout depends on
  `ENABLE_TLV_FLASH_EXPLICIT_DELETE_FIELD` (`btstack_tlv_flash_bank.c:525-541`), which makes it the
  "vendor struct" exception rather than something to mirror in Swift.
- Call sites:
  - nRF: `initBleHidSdc()` after `btstack_run_loop_init`, before `hci_init`
    (`BleHidSdc.swift:207-254`).
  - WB: `init_ble_hid()` before `hci_init` (`ble_hid_wb.c:646-659`). CPU2 is still in reset there,
    so a first-boot bank-0 erase takes the SEM2-only path. That is the reason BTstack's port waits
    for `TRANSPORT_READY` (it would otherwise touch HSEM-coordinated flash), and our CPU2-state
    gating makes the earlier call safe.
  - Both run before `sm_init` (inside `smk_ble_hid_gatt_setup`), so `le_device_db_init` finds the
    TLV, and SM's ER/IR fetch at `HCI_STATE_WORKING` uses it.
- `btstack_config.h` (both ports): replace the commented-out block with
  `#define NVM_NUM_DEVICE_DB_ENTRIES 16`. On WB only, add `#define ENABLE_TLV_FLASH_EXPLICIT_DELETE_FIELD`,
  as BTstack's WB55 port does. With 8-byte ECC double words it keeps every write a first write onto
  erased flash. nRF keeps the default: alignment 4, delete = rewrite the tag word with 0, which is
  the second of the two writes n_WRITE allows.
- CMake (both): replace `le_device_db_memory.c` with `src/ble/le_device_db_tlv.c`, add
  `platform/embedded/btstack_tlv_flash_bank.c`, keep `btstack_tlv_none.c` for the fallback, and add
  the two new files. feather never calls `init_ble_hid()`, so everything is gc'd there, as today.
- Capacity: one `le_device_db_entry_t` (about 60 B) plus an 8 B header (+8 B delete field on WB),
  times 16, plus two 16 B SM keys, is about 1.5 KB per 4 KB bank. Migration to the other bank
  happens only when a bank fills (`btstack_tlv_flash_bank.c:268-330`).

### 4.6 Linker changes

| Script | Change |
|---|---|
| `ports/samd21/linker/samd21g18a_xiao_flash.ld` | `rom` LENGTH −4 K; new `keymap_store (r)` region at 0x3F000, 4 K; `__smk_keymap_store_start/end` from it; `*(.got .got.plt)` inside `.text` next to `.data.rel.ro`; `ASSERT(_etext + SIZEOF(.relocate) <= __smk_keymap_store_start, ...)` |
| `ports/stm32f4/linker/STM32F411CEUx_FLASH.ld` | MEMORY `FLASH_VECTORS` 16 K @0x08000000 (`.isr_vector` only), `KEYMAP_STORE` 16 K @0x08004000, `FLASH` 480 K @0x08008000 (`.text`, `.data` AT>); symbols; `.got` into `.text`; ASSERTs that `.isr_vector` ends ≤ 0x08004000 and `.text` starts ≥ 0x08008000. Also `--gap-fill 0xFF` on the `.bin` objcopy (`CMakeLists.txt:231`), so a DFU `.bin` flash leaves sector 1 blank instead of zeroed (the `.bin` spans the sector either way, see R6) |
| `ports/stm32wb/linker/STM32WB55RGVx_FLASH.ld` | `FLASH` LENGTH 436 K; `STORAGE (r)` 12 K @0x0806D000 with the bond start/end and keymap start/end symbols; `.got` into `.text`; ASSERT end of image ≤ `__smk_bond_store_start` |
| `ports/nrf52840/linker/storage_nrf52840dk.ld` (new, extra `-T` for the dk only, symbols and ASSERT only, no SECTIONS) | `__smk_bond_store_start = 0xFD000`, end 0xFF000, keymap 0xFF000–0x100000; `ASSERT(__etext + SIZEOF(.data) <= __smk_bond_store_start, ...)` (`__etext` already covers `.data_rel_ro_flash`). The vendored SDK scripts stay untouched |
| `ports/nrf52840/linker/feather_nrf52840.ld` | FLASH LENGTH 0xC3000 (ends 0xEA000 = 40 KB-reserve `USER_FLASH_END`); keymap symbols 0xF3000–0xF4000; ASSERT; header comment rewritten with the 3.2 bootloader facts |
| `ports/nrf52840/CMakeLists.txt` | Pass the dk storage script as an extra `-T` (verify the order with `data_rel_ro_flash.ld`, see CMakeLists.txt:67) |

Each task proves its ASSERT once by hand: temporarily move the storage start below `_etext`,
confirm the link fails with the ASSERT message, then revert. Each task also checks with `readelf`
that `.got` now sits in a flash LOAD segment on samd21, stm32f4 and stm32wb.

### 4.7 Concurrency summary

| Port | Who calls flash | Radio | USB / ISRs during an op | IRQ masking |
|---|---|---|---|---|
| samd21 | main loop (COMMIT/ERASE, factory reset) | – | the CPU stalls on flash fetch per row erase or page write | none |
| stm32f4 | main loop | – | stalled for the sector erase (hundreds of ms) | none |
| stm32wb | main loop: keymap ops and BTstack run-loop TLV writes | CPU2. The SEM2/SEM7/PESD/EraseActivity protocol keeps CPU1 ops out of radio events | PRIMASK plus stall per unit: ≈ 22 ms per page, ≈ 82 µs per double word | PRIMASK per unit (as ST's protocol requires) |
| nrf52840dk | main loop, same callers as WB | SDC through MPSL. Every NVMC op runs inside a granted timeslot | ≤ ~1.05 ms per slot at RTC0 prio 0; ISRs run between slots | none (prio-0 callback) |
| feather | main loop | – | ≤ ~1 ms per unit, serviced between units | none |

No flash op runs from interrupt context on any port. No op is re-entered: the nRF busy flag, and
the main loop being single-threaded everywhere.

### 4.8 Clock loss and commit time (estimates; measured in H3/H6/H7)

A stall of d ms loses about max(0, d − 1) ms of `smkTickMs`. Nothing depends on that clock beyond
pacing (`ScanPacer` resyncs), BTstack timers and TinyUSB timeouts, all of which tolerate late
ticks.

| Port | Typical full COMMIT (≈2 KB frame) | Clock loss per COMMIT |
|---|---|---|
| nrf52840dk | 85 erase slots + ~32 program slots ≈ 0.25 s idle, ~0.4–0.8 s connected (assumption) | ≲ a few ms |
| feather | 85 ms + ~21 ms | ≈ 0 |
| stm32wb | 22 ms + 256 × ~0.1 ms + CPU2 waits ≈ 0.1 s idle; erase waits for a ≥ 25 ms RF-idle window when connected | ≈ 21 ms + small |
| stm32f4 | 16 KB erase (hundreds of ms) + ~10–30 ms program | ≈ the erase time |
| samd21 | 8 row erases + 32 page writes (datasheet ms-scale each) | ≈ sum of (op − 1 ms) |

CLAUDE.md's SysTick paragraph ("Revisit when a real flash-backed keymap store lands") is
rewritten with this table.

### 4.9 Decisions and rejected alternatives

- **Store in SMKCore, not `ports/common`.** The store is pure logic over `FlashBackend`, so it
  belongs where the host tests can reach it, per the brief's own "pure logic into SMKCore" rule.
  `ports/common` gets only the BTstack bank glue, which needs `@convention(c)` and BTstack symbols.
- **Single slot, magic last (chosen) vs A/B slots.** A/B keeps the old keymap through a failed
  COMMIT. But it needs a sequence number outside the fixed 11-byte frame, twice the region (on F4,
  a second 16 KB sector, which collides with the code-start constraint), and on F4 and SAMD21 the
  erase cost moves around rather than going away. Single-slot matches RP2040 and ESP32-C6 and
  satisfies "old keymap or nothing stored".
- **Erase at COMMIT (chosen) vs erase at BEGIN.** Erasing at BEGIN would keep COMMIT well under
  the configurator timeout, but an aborted upload would then wipe the old keymap. RP2040 behaves
  like the choice here.
- **nRF: one 1 ms partial erase per 2 ms slot (chosen) vs NCS/Zephyr's 7.5 ms slots with 3 ms
  partial erases.** Zephyr's version is faster in wall time, but it blocks SysTick and the USB ISR
  for up to 7.5 ms per slot, against this repo's ≤ 1 ms rule. A NORMAL in-slot continuation
  follows the header rule. NCS's in-slot EARLIEST is avoided.
- **nRF: a fixed 16 words per slot (chosen) vs TIMER0-measured budgets** (NCS
  `nrf_flash_sync_check_time_limit`). The fixed count is simpler, needs no TIMER0 mirror, and
  still fits the slot at PS worst case. Revisit only if H3 shows slots being overstayed.
- **WB: SEM7 mode with a PES fallback (chosen) vs PES only.** See 4.4.3: SEM7 never starts an op
  CPU2 could suspend, so every wait stays bounded.
- **WB: storage inside the existing 448 KB window (chosen) vs above it** (up to SFSA ≈ 0x080DC000).
  Staying inside claims no new flash toward CPU2, and the SFSA check catches larger CPU2 images.
- **F4: sector 1 (chosen) vs the 128 KB tail sector** (a 1–2 s erase that stalls USB) **vs
  sectors 2 or 3** (they cap contiguous code below the current image).
- **Linker symbols via `@_extern(c) var` (chosen) vs Swift literals duplicated from the scripts.**
  The symbols give one source of truth. The price is the GOT dependence, which the 3.7 fix and a
  gate check settle.
- **TLV fallback `btstack_tlv_none` (chosen) vs a RAM bank.** Bonds are already non-persistent in
  the fallback case, and this costs no RAM and no new code.

## 5. Host tests (Task A; Swift Testing, `Tests/SMKCoreTests/`)

`NorFlashFake.swift` (test only) is a `final class` conforming to `FlashBackend` with a byte array
and configurable geometry. It enforces NOR rules: erase sets 0xFF; program asserts alignment and
that each unit is erased or being set to all-zero, and records a violation otherwise. It counts
erases and programs per unit and records program order. Fault injection: `failAfterOps(n)` returns
false without writing, `tearAt(op, bytes)` writes a prefix and then fails, and `flipBitOnProgram`.
A "reboot" is simulated by building a new store over the same fake.

`FlashKeymapStoreTests.swift`, parameterized over the four real geometries (4/4096 nRF,
8/4096 WB, 4/16384 F4, 64/256 SAMD21):
1. A blank region loads `nil`.
2. BEGIN/CHUNK/COMMIT round-trips: `load` returns the exact payload, the frame validates, and bytes
   past L stay 0xFF.
3. A wrong CRC returns -1, the fake records **zero** erases and programs, and the old keymap still
   loads.
4. COMMIT without BEGIN, or a second COMMIT after success (stage released), returns -1.
5. CHUNK out of range and BEGIN > `smkKeymapMaxLen` return -1. The load bound `payloadLen + 1 <= buf.count` is pinned.
6. The magic unit is the last program op. Program ops never overlap and never violate NOR rules.
7. Erase-skip: COMMIT onto a blank region performs 0 erases, and ERASE on a blank region performs
   0 erases.
8. **Exhaustive interruption.** For every op index k of a COMMIT over an old valid frame, inject
   `failAfterOps(k)` and every `tearAt(k, b)`. After a reboot, `load` returns the new payload,
   the old payload (only while no erase has started), or `nil`. It never returns anything else.
9. A verify mismatch (`flipBitOnProgram`) returns -1 and leaves the region erased (`load` = `nil`).
10. Erase failure before any unit is touched returns -1 and the old keymap still loads.
11. A shorter frame after a longer one: the old tail survives and the new frame loads.
12. A region smaller than 4096, or misaligned to its units, makes the store disabled.

`FlashBankPairTests.swift` covers bank size and alignment, reads and writes inside each bank,
out-of-bounds and misaligned writes being no-ops, erase of one bank leaving the other untouched,
and `init?` rejecting odd geometry.

Run with `SMK_HOST_TESTS_ONLY=1 swift test`. The current suite must keep passing unchanged.

## 6. Changes, by builder task

Every task ends with:
- `SMK_HOST_TESTS_ONLY=1 swift test`.
- `tools/build_all.sh --label storage-<a|b|c> --check-polls` in the background. Size FAILs are
  expected **only** on the targets the task touched: report each delta in flash, ram and sram.
  Every other check must PASS, and **esp32c6 and the five RP2040-family targets must match the
  `review-fixes` row byte for byte.**
- Docker cleanup per the global instructions if any is used.
- A CLAUDE.md update for what the task changed.

### Task A: shared store, host tests, SAMD21, STM32F4
Files:
- New `Sources/SMKCore/FlashKeymapStore.swift` (`FlashBackend`, `FlashKeymapStore`,
  `FlashBankPair`). Listed in the four port CMakeLists only (4.2).
- New `Tests/SMKCoreTests/NorFlashFake.swift`, `FlashKeymapStoreTests.swift`,
  `FlashBankPairTests.swift`.
- New `ports/samd21/FlashBackend.swift`; delete `ports/samd21/KeymapStoreStub.swift`; edit
  `ClockInit.swift` (NVMCTRL block), the linker script (4.6), `CMakeLists.txt`.
- New `ports/stm32f4/FlashBackend.swift`; delete `ports/stm32f4/KeymapStoreStub.swift`; edit
  `ClockInit.swift` (FLASH block), the linker script, `CMakeLists.txt` (sources, `--gap-fill 0xFF`).
- `tools/poll_functions.txt`: `samd21:smk_samd21_nvm_wait_ready`, `stm32f4:smk_stm32f4_flash_wait_idle`.
- `tools/build_all.sh`, three new checks in the style of the SysTick check (lines 93-102):
  - (i) `StubKeymapStorage` symbols absent on the targets that no longer use the stub. Expand the
    list in Tasks B and C.
  - (ii) `.got` VMA inside flash on samd21, stm32f4 and stm32wb. stm32wb FAILs this until Task B,
    so Task A adds samd21 and stm32f4 only and Task B adds stm32wb.
  - (iii) `__smk_keymap_store_start` defined (nm) at the 4.1 address.
- CLAUDE.md: the SMKCore table row plus the second six-lists exception; Supported Targets notes for
  samd21 and stm32f4; "Linker scripts must keep `.data.rel.ro` in flash" grows a "`.got` too" and a
  "reserve storage with an ASSERT" rule; the SysTick paragraph (4.8).

Hardware checks (user): H1, H2, H7 on the Black Pill. SAMD21 is build-only.

### Task B: STM32WB keymap store and bonds
Files:
- New `ports/stm32wb/FlashBackend.swift` (backend, HSEM, SFSA guard, NMI handler); delete
  `KeymapStoreStub.swift`; edit `ClockInit.swift` (FLASH block extension, HSEMEN), the linker
  script (4.6, including `.got`), `CMakeLists.txt`.
- `platform/cortex_m_intrinsics.c`: `smk_isb()`. `platform/ble_hid_wb.c`: `smk_wb_cpu2_ready()`
  and the `smk_bond_storage_init()` call before `hci_init`. `platform/btstack_config.h` (4.5).
- New `ports/common/BtstackFlashBank.swift` and `ports/common/smk_btstack_tlv.c`. Add them to the
  stm32wb CMake list only for now.
- CMake BTstack sources: `le_device_db_tlv.c` and `btstack_tlv_flash_bank.c` in,
  `le_device_db_memory.c` out.
- `tools/poll_functions.txt`: the three `stm32wb:` entries (4.4.3).
- `tools/build_all.sh`: stm32wb added to checks (i) to (iii). New: `NMI_Handler` is `T` on
  stm32wb; `btstack_tlv_flash_bank_init_instance` is present on stm32wb.
- CLAUDE.md: the STM32WB sections (store real, bonds persist, SFSA guard, HSEM, NMI) and the
  BTstack TLV note.

Hardware checks: H1, H2, H4, H6.

### Task C: nRF52840 keymap store (both boards) and bonds (dk)
Files:
- New `ports/nrf52840/FlashBackend.swift` (NVMC, work units, direct path) and
  `ports/nrf52840/FlashSync.swift` (timeslot path, compiled out under `SMK_BOARD_FEATHER_NRF52840`);
  delete `KeymapStoreStub.swift`.
- `MpslGlue.swift`: `mpsl_timeslot_session_count_set` after `mpsl_init`.
- `BleHidSdc.swift`: `smk_bond_storage_init()` before `hci_init`.
- `platform/btstack_config.h` (4.5).
- New `linker/storage_nrf52840dk.ld`; edit `linker/feather_nrf52840.ld`; `CMakeLists.txt` (`-T`,
  sources, BTstack TLV sources, the two `ports/common` files).
- `tools/poll_functions.txt`: `nrf52840dk:smk_nrf_nvmc_wait_ready`,
  `feather_nrf52840:smk_nrf_nvmc_wait_ready`, `nrf52840dk:smk_nrf_flash_sync_wait`,
  `nrf52840dk:smk_nrf_flash_sync_wait>mpsl_low_priority_process`.
- `tools/build_all.sh`: both nRF boards added to checks (i) and (iii);
  `btstack_tlv_flash_bank_init_instance` present on nrf52840dk; no `mpsl_timeslot_*` symbol on
  feather.
- Then the **baseline** (section 8).
- CLAUDE.md: the nRF52840 known gaps ("Runtime keymap store is a no-op stub" and "LE bonding does
  not survive a reboot" are resolved on the dk; feather has a store but stays build-only); the
  Feather flash-layout facts (40 KB reserve, app end 0xEA000, store at 0xF3000).

Hardware checks: H1–H5 (H5 needs the feather's USB to work at all first, see R7).

## 7. Gate and poll checks (summary)

| Check | Targets | Added in |
|---|---|---|
| `smk_samd21_nvm_wait_ready` backward branch | samd21 | A |
| `smk_stm32f4_flash_wait_idle` | stm32f4 | A |
| `smk_stm32wb_flash_wait_idle`, `_wait_not_suspended`, `_hsem_lock` | stm32wb | B |
| `smk_nrf_nvmc_wait_ready` | nrf52840dk, feather | C |
| `smk_nrf_flash_sync_wait` (loop and call to `mpsl_low_priority_process`) | nrf52840dk | C |
| `StubKeymapStorage` absent | the five boards, cumulatively | A/B/C |
| `.got` in flash | samd21, stm32f4 (A), stm32wb (B) | A/B |
| `__smk_keymap_store_start` at the 4.1 address | the five boards | A/B/C |
| `NMI_Handler` strong | stm32wb | B |
| `btstack_tlv_flash_bank_init_instance` present | stm32wb, nrf52840dk | B/C |
| no `mpsl_timeslot_` symbols | feather_nrf52840 | C |
| esp32c6 and RP2040 family byte-identical to `review-fixes` | 6 targets | A/B/C (reported) |

## 8. Size expectations and baseline

Estimates (the builders report the real numbers):

| Target (review-fixes flash) | Expected flash growth | RAM |
|---|---|---|
| samd21 (48,232) | +1.5–2.5 KB (+3–5 %) | +≈50 B static; 4 KB heap only during an upload |
| stm32f4 (30,688) | +1.5–2.5 KB (+5–8 %) | same |
| stm32wb (86,992) | +4–6 KB (+5–7 %): store, HSEM/SHCI, NMI, TLV flash bank, `le_device_db_tlv` | **drops** by roughly the 16-entry in-memory device table that `le_device_db_memory.c` held; plus TLV ctx and `entry_map` (~50 B) |
| nrf52840dk (128,080) | +6–10 KB (+5–8 %): adds libmpsl's timeslot module | like stm32wb; plus the 96 B timeslot context (heap) |
| feather_nrf52840 (37,404) | +1.5–2.5 KB (+4–7 %) | +≈50 B |
| esp32c6, pico, pico_w, pico2, pico2_w, smk_kbd_rp2040 | 0 | 0 |

Growth past +2 % is accepted for this feature. After Task C passes the gate except for the
expected size FAILs:
1. `tools/build_all.sh --baseline 6.4.2-storage --check-polls` (records the row, no size check).
2. Set `AGAINST="6.4.2-storage"` in `tools/build_all.sh:16` (today `6.4.2-perf`) and update CLAUDE.md's "Pinned SDK
   versions" and Gate paragraphs to name `6.4.2-storage` as the gated row.
3. Append a dated paragraph to `docs/superpowers/notes/swift64-sizes.md` with per-target flash,
   ram and sram deltas against `review-fixes`, split by task where the intermediate gate rows
   allow.

## 9. Risks

- **R1. Configurator 1000 ms timeout.** nRF COMMIT under BLE load, F4 erase at datasheet maximum,
  and WB erase waiting for a 25 ms RF-idle window can all exceed it. The firmware still completes,
  but the host reports an error and may read the late response as the next packet's. The design
  keeps the typical case under 1 s (erase skip, short slots). F1 (raising the timeout for
  COMMIT/ERASE in the configurator) should land before these boards are used for real uploads.
- **R2. nRF partial-erase duration of 1 ms** has not been verified on silicon (only a 7-bit ms
  field and nrfx's 85 ms accumulation rule). If 1 ms misbehaves, raise
  `ERASEPAGEPARTIALCFG` to 2–3 ms. It is one constant, and each step costs about 1 ms more SysTick
  loss per slot. H3 verifies erase completeness by reading the page back as all 0xFF.
- **R3. WB erase starvation.** With a short connection interval and zero peripheral latency, CPU2
  may never grant the ≥ 25 ms window. The SEM7 or PESD timeout then fails COMMIT cleanly, with the
  old keymap intact, and a bank migration during pairing fails (BTstack logs nothing, since logs
  are off). H6 measures this at the host's default interval.
- **R4. WB SEM7 mode unsupported** by the installed CPU2 firmware leaves PES mode, whose stall
  after issue cannot be bounded. Detected by the `SetFlashActivityControl` status, logged once.
- **R5. Linker-symbol GOT dependence.** A broken `.got` would make a backend erase a garbage
  address. Mitigated by the 3.7 fix, the `.got`-in-flash gate check, and the backend's
  range/alignment self-check, which disables rather than erases.
- **R6. F4 `.bin` reflash clears the keymap** (sector 1 lies inside the `.bin` span). This is
  documented, not fixed. A sector-aware flasher using the `.elf`/`.hex` could preserve it.
- **R7. feather USB never initializes** (empty-matrix early return in `Main.swift`, CLAUDE.md), so
  its store cannot be exercised until that is fixed separately.
- **R8. nRF timeslot scheduling in the field.** Slot grant latency under an active connection is an
  estimate. The HIGH-priority escalation may cost connection events (within the supervision
  timeout).
- **R9. ECC address units on WB** (`ADDR_ECC * 8`) are derived from the field width, not read from
  RM0434 on disk. A wrong scale only misfiles an ECC fault, which the handler then treats as
  foreign (spin), the same as today's behaviour.
- **R10. Datasheet timings** (nRF tWRITE, WB tERASE, F4 sector erase, SAMD21 row erase and page
  write) are not on disk. The estimates in 4.8 must be replaced by H-check measurements.

## 10. Hardware checks (for the user)

- H1 (every store board): upload a keymap with a visible change from the configurator, power-cycle,
  confirm it is in effect. Run ERASE and confirm the default returns. Run the factory-reset hold and
  confirm the default returns.
- H2: unplug USB during a COMMIT (repeat about 10 times). Every boot must show the new keymap or the
  default, never broken behaviour.
- H3 (nrf52840dk): COMMIT while advertising and while connected. Time the response (must stay under
  1 s or note R1), check the link stays up, read the store page back with a debugger, and confirm a
  full erase leaves no non-0xFF word.
- H4 (nrf52840dk, stm32wb): pair with a host, reset the board, confirm it reconnects encrypted
  without re-pairing. Pair and remove about 60 times to force a bank migration, then confirm the
  last bond still reconnects after reset.
- H5 (feather, once R7 is fixed): COMMIT, reset, confirm. Then app-DFU via `adafruit-nrfutil` and
  confirm the keymap survives (0xF3000 preserved).
- H6 (stm32wb): read `FLASH->SFR` (SFSA expected about 0xDC, must be > 0x6F) and the
  `SetFlashActivityControl` status. Time a COMMIT while connected at the host's default interval,
  confirm CPU2 and BLE stay up, and confirm the store page reads back. If erase errors appear,
  check RM0434 for an HSI16 requirement on flash ops.
- H7 (stm32f4): time a COMMIT (16 KB erase). Confirm USB stays enumerated and a DFU `.bin` reflash
  leaves "nothing stored".

## 11. Follow-ups (not in this work)

- F1 (done, smk_configurator branch `commit-erase-timeout`): configurator: give COMMIT and ERASE a ≥ 5 s
  response timeout (`USBRawHIDTransport.swift:93`), and check that the opcode echo in `response[1]` matches
  the request.
- F2 (done): RP2040 BLE boards: configure a TLV (or drop `le_device_db_tlv.c`), and move the bank area
  off the keymap sector on RP2040 (3.7). Done with pico-sdk's `pico_btstack_flash_bank` at flash
  size − 12 KB / − 8 KB; see CLAUDE.md, "BLE bond persistence on the RP2040 family".
- F4 (done): SysTick stall compensation using DWT CYCCNT on the Cortex-M4 ports (`ports/common/SysTickClock.swift`; samd21 unchanged).
- F3 (done): RP2040 moved onto `FlashKeymapStore` (`ports/rp2040/FlashBackend.swift`, a backend over
  `flash_range_*`), unifying four stores into two (NVS on esp32c6, `FlashKeymapStore` everywhere else).
  The frame format is unchanged, so frames written by the old RP2040 store still load.

The running list of open work (these items plus the rest) is `docs/superpowers/notes/follow-ups.md`.
