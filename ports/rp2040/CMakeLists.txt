cmake_minimum_required(VERSION 3.29)

# ---------------------------------------------------------------------------
# Early RP2350 detection — must happen before pico_sdk_import.cmake, since
# PICO_NO_CMSE is consumed by pico-sdk's toolchain *preload* phase (which
# runs before project()/pico_sdk_init(), i.e. before the canonical
# SMK_TARGET_BOARD CACHE variable further down this file is set). Mirrors
# that later block's PICO_BOARD fallback so a bare
# `cmake -DPICO_BOARD=pico2 ...` (no explicit -DSMK_TARGET_BOARD) still
# works.
# ---------------------------------------------------------------------------
if(NOT DEFINED SMK_TARGET_BOARD)
    set(SMK_TARGET_BOARD "${PICO_BOARD}")
endif()
if(SMK_TARGET_BOARD STREQUAL "pico2" OR SMK_TARGET_BOARD STREQUAL "pico2_w")
    # No TrustZone secure/non-secure partitioning in this project — disable
    # CMSE codegen (-mcmse) rather than carry its untested interaction with
    # Swift-emitted code for no benefit.
    set(PICO_NO_CMSE 1)
endif()

# ---------------------------------------------------------------------------
# pico-sdk bootstrap — must happen before project()
# ---------------------------------------------------------------------------
if(NOT DEFINED ENV{PICO_SDK_PATH} AND NOT PICO_SDK_PATH)
    set(ENV{PICO_SDK_PATH} "$ENV{HOME}/pico-sdk")
endif()

# Size: pico-sdk defaults an unset build type to Release (-O3). MinSizeRel is -Os -DNDEBUG.
if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE MinSizeRel CACHE STRING "" FORCE)
endif()

include(${CMAKE_CURRENT_LIST_DIR}/pico_sdk_import.cmake)

# ---------------------------------------------------------------------------
# Swift toolchain discovery — shared finder, see cmake/FindEmbeddedSwiftc.cmake
# (requires Swift >= 6.4 with a real Embedded stdlib for the target triple).
# ---------------------------------------------------------------------------
if(SMK_TARGET_BOARD STREQUAL "pico2" OR SMK_TARGET_BOARD STREQUAL "pico2_w")
    set(_probe_target "armv8m.main-none-none-eabi")
else()
    set(_probe_target "armv6m-none-none-eabi")
endif()
include(${CMAKE_CURRENT_LIST_DIR}/../../cmake/FindEmbeddedSwiftc.cmake)
smk_find_embedded_swiftc(${_probe_target})

# Tell CMake where the Swift compiler is before project() / enable_language().
set(CMAKE_Swift_COMPILER "${SWIFTC_PATH}")
set(CMAKE_Swift_COMPILATION_MODE wholemodule)
# Skip the built-in Swift compiler detection (it tries to build a test program
# with the host compiler flags, which fails for bare-metal cross-compilation).
set(CMAKE_Swift_COMPILER_WORKS YES)

# ---------------------------------------------------------------------------
# Project
# ---------------------------------------------------------------------------
project(smk_rp2040 LANGUAGES C CXX ASM)

pico_sdk_init()
enable_language(Swift)

# ---------------------------------------------------------------------------
# Target board selection — independent of PICO_BOARD.
#
# PICO_BOARD tells pico-sdk which *electrical* hardware descriptor to use
# (flash size/timing, crystal, default pin muxing). SMK_TARGET_BOARD picks
# which *application* pin map / feature set SMK itself uses (matrix GPIOs,
# RGB chain, BLE transport). These are usually the same ("pico" / "pico_w"),
# but the custom smk_kbd_rp2040 chip-down PCB (see ~/esp/SMK_Keyboard)
# reuses PICO_BOARD=pico as its electrical descriptor — its external flash
# (Winbond W25Q16JV) and 12MHz crystal are electrically identical to the
# stock Pico's own (generate_kbd_rp2040.py deliberately chose the same part
# Raspberry Pi's Pico uses) — while selecting its own real matrix/RGB/BLE
# code paths via this separate variable. Set by build_rp2040.sh; defaults to
# mirroring PICO_BOARD for plain `cmake ... -DPICO_BOARD=pico_w` invocations.
set(SMK_TARGET_BOARD "${PICO_BOARD}" CACHE STRING
    "SMK application board profile: pico | pico_w | pico2 | pico2_w | smk_kbd_rp2040")
set(SMK_IS_KBD_RP2040 FALSE)
if(SMK_TARGET_BOARD STREQUAL "smk_kbd_rp2040")
    set(SMK_IS_KBD_RP2040 TRUE)
endif()
set(SMK_IS_RP2350 FALSE)
if(SMK_TARGET_BOARD STREQUAL "pico2" OR SMK_TARGET_BOARD STREQUAL "pico2_w")
    set(SMK_IS_RP2350 TRUE)
endif()

# SMK_IS_RP2350 (Swift arch) and PICO_PLATFORM (C/ASM arch, resolved by
# pico-sdk from PICO_BOARD above) must agree — build_rp2040.sh always keeps
# PICO_BOARD/SMK_TARGET_BOARD in sync, but a direct `cmake -DPICO_BOARD=...
# -DSMK_TARGET_BOARD=...` invocation with mismatched values would otherwise
# silently compile C for one ISA and Swift for another with no diagnostic.
if(PICO_PLATFORM MATCHES "^rp2350" AND NOT SMK_IS_RP2350)
    message(FATAL_ERROR "PICO_PLATFORM=${PICO_PLATFORM} (from PICO_BOARD=${PICO_BOARD}) but SMK_TARGET_BOARD=${SMK_TARGET_BOARD} selects the Armv6-M Swift path — these must both target the same board.")
endif()
if(NOT PICO_PLATFORM MATCHES "^rp2350" AND SMK_IS_RP2350)
    message(FATAL_ERROR "PICO_PLATFORM=${PICO_PLATFORM} (from PICO_BOARD=${PICO_BOARD}) but SMK_TARGET_BOARD=${SMK_TARGET_BOARD} selects the Armv8-M Swift path — these must both target the same board.")
endif()

# ---------------------------------------------------------------------------
# Source files
# ---------------------------------------------------------------------------
set(SHARED_SWIFT_SRCS
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/smk/Main.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/Modifier.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/LayerEngine.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeymapBinary.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/MacroPlayer.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeyCodesGenerated.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/DefaultKeymapGenerated.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/AsciiKeycodes.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/HIDReportMap.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/smk/KeyMatrix.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/Debounce.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeyBitset.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/ConnectionMode.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/HIDReport.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/Config.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeyEventProcessing.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeymapFrame.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeymapStorage.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/HIDTransport.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/ScanTiming.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/ReportQueue.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/LatencyTrace.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/LEDChain.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeymapProtocol.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/LedPixelBuffer.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/GPIORegisters.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../common/ScanIdle.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../common/StackGuard.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/StackGuardSeed.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/GPIOInit.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/UsbHid.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/PlatformConfig.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/FlashBackend.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/FlashKeymapStore.swift"
)

set(PLATFORM_C_SRCS
    platform/gpio_init_wrappers.c
    platform/flash_irq_wrappers.c
    # Shared across all TinyUSB/Embedded-Swift ports — see ports/common/
    ../common/usb_descriptors.c
    ../common/embedded_swift_glue.c
    platform/platform_glue.c
)

if(SMK_IS_KBD_RP2040)
    # smk_kbd_rp2040 has a real 59-key SK6812MINI-E chain (RGBLighting
    # is opt-in/off elsewhere, but always-on here since the hardware exists)
    # and its own CYW43439-over-UART BLE transport instead of Pico W's
    # SPI-wired one — now Swift (BleHidKbdUart.swift), with only the
    # narrow struct-literal/inline-function/macro remainder left in C
    # (platform/uart_driver_vtable.c — see that file's own header comment).
    list(APPEND SHARED_SWIFT_SRCS
        "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/smk/RGBLighting.swift"
        "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/LEDChainMapping.swift"
        "${CMAKE_CURRENT_SOURCE_DIR}/LedStripDriverPIO.swift"
        "${CMAKE_CURRENT_SOURCE_DIR}/BleHidKbdUart.swift"
        # Shared HID-over-GATT logic (GATT/SM/adv setup, packet handler,
        # send_keyboard_report) — BleHidKbdUart.swift keeps only this
        # board's UART/CYW43439 transport bring-up.
        "${CMAKE_CURRENT_SOURCE_DIR}/../common/BleHidGatt.swift"
    )
    list(APPEND PLATFORM_C_SRCS
        platform/ws2812_pio_shim.c
        platform/uart_driver_vtable.c
        platform/cyw43439_patchram.c
        # profile_data[] (from smk_hid.h, generated below) needs a real
        # translation unit to be instantiated in — shared with the
        # pico_w/pico2_w, nrf52840 and stm32wb builds (see that file's own
        # header comment).
        ../common/smk_hid_gatt_data.c
    )
else()
    # Plain Pico / Pico W / Pico 2 / Pico 2 W: BLE HID glue is now Swift
    # (BleHidPicoW.swift) — always compiled in for these boards, exactly
    # like the deleted ble_hid.c was, with its own internal
    # #if SMK_ENABLE_BLE / #else split providing the plain-Pico no-op
    # stubs (see SMK_ENABLE_BLE swiftc -D below).
    list(APPEND SHARED_SWIFT_SRCS "${CMAKE_CURRENT_SOURCE_DIR}/BleHidPicoW.swift")
    # The shared HID-over-GATT logic references BTstack symbols
    # unconditionally (its @c entry points are link roots), so it is
    # only in the source list for the boards that actually link BTstack —
    # BleHidPicoW.swift's #else branch supplies the plain-Pico stubs.
    if(PICO_BOARD STREQUAL "pico_w" OR PICO_BOARD STREQUAL "pico2_w")
        list(APPEND SHARED_SWIFT_SRCS "${CMAKE_CURRENT_SOURCE_DIR}/../common/BleHidGatt.swift")
    endif()
endif()

# swift-mmio: its MMIO sources compile flat into the smk_rp2040 module and
# its @Register macros run from a shared, cached host plugin — see
# cmake/SwiftMMIO.cmake. The helper returns plain list items for the
# add_custom_command ports; here they are joined into the single SHELL:
# string in target_compile_options below, so CMake can't de-duplicate the
# repeated -I / -Xcc tokens.
include(${CMAKE_CURRENT_LIST_DIR}/../../cmake/SwiftMMIO.cmake)
set(smk_mmio_flags "")
smk_add_swift_mmio(SHARED_SWIFT_SRCS smk_mmio_flags)
list(JOIN smk_mmio_flags " " _smk_mmio_flags)

# ---------------------------------------------------------------------------
# Executable target
# ---------------------------------------------------------------------------
add_executable(smk_rp2040 ${SHARED_SWIFT_SRCS} ${PLATFORM_C_SRCS})

# pico-sdk provides C/C++ main by default; our main() is in platform_glue.c.
# Linker language must be CXX (pico-sdk requirement for Swift targets).
set_target_properties(smk_rp2040 PROPERTIES LINKER_LANGUAGE CXX)

# Size: newlib-nano on compile (C sees nano's newlib.h) and link. The Swift ClangImporter include
# lines below are separate and never see struct _reent. kb_log only prints %s; pico-sdk's panic()
# still reaches vprintf, so printf stays but loses its float/exponent paths.
target_compile_options(smk_rp2040 PRIVATE "$<$<COMPILE_LANGUAGE:C,CXX,ASM>:--specs=nano.specs>")
target_link_options(smk_rp2040 PRIVATE --specs=nano.specs)
target_compile_definitions(smk_rp2040 PRIVATE PICO_PRINTF_SUPPORT_FLOAT=0 PICO_PRINTF_SUPPORT_EXPONENTIAL=0)

# ---------------------------------------------------------------------------
# pico-sdk standard settings
# ---------------------------------------------------------------------------
# Enable USB stdio for kb_log() output (optional: disable for smaller binary).
pico_enable_stdio_usb(smk_rp2040 1)
pico_enable_stdio_uart(smk_rp2040 0)

# Emit .uf2 / .hex / .bin / .dis outputs alongside the ELF.
pico_add_extra_outputs(smk_rp2040)

# ---------------------------------------------------------------------------
# Link libraries — base set (both boards)
# ---------------------------------------------------------------------------
target_link_libraries(smk_rp2040
    pico_stdlib
    hardware_gpio
    hardware_flash
    hardware_sync
    tinyusb_device
    tinyusb_board
)

# ---------------------------------------------------------------------------
# BLE: three distinct paths depending on SMK_TARGET_BOARD.
#   - pico_w: Pico W's onboard CYW43 (SPI-wired) + BTstack BLE HID (scaffolded,
#             unchanged from before this board existed).
#   - smk_kbd_rp2040: chip-down CYW43439 wired over a dedicated 4-wire
#             UART instead of SPI (see generate_kbd_rp2040.py's GPIO map) —
#             needs BTstack's generic H4/UART transport, not pico_cyw43_arch
#             (which assumes the SPI/PIO wiring pico-sdk's cyw43-driver talks
#             to), plus BTstack's own btstack_chipset_bcm PatchRAM driver
#             (chipset/bcm/ in the vendored BTstack source, added as a raw
#             source file below since pico_btstack's CMakeLists.txt doesn't
#             expose it as its own library target) and the async_context-
#             based run loop (pico_btstack_run_loop_async_context) so
#             BTstack's HCI/L2CAP/SM state machines actually get pumped from
#             this project's cooperative tick loop. See BleHidKbdUart.swift
#             (and platform/uart_driver_vtable.c for the narrow C remainder)
#             for what's implemented vs. the one remaining gap (the actual
#             PatchRAM firmware bytes — see platform/cyw43439_patchram.c).
#   - plain pico: no radio at all; BleHidPicoW.swift's #else stub branch
#             is compiled instead (see SHARED_SWIFT_SRCS above).
# ---------------------------------------------------------------------------
if((PICO_BOARD STREQUAL "pico_w" OR PICO_BOARD STREQUAL "pico2_w") AND NOT SMK_IS_KBD_RP2040)
    message(STATUS "Building for ${PICO_BOARD} — enabling CYW43 + BTstack BLE HID")

    # Generate smk_hid.h from smk_hid.gatt in the build directory.
    pico_btstack_make_gatt_header(smk_rp2040 PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/platform/smk_hid.gatt"
    )

    # smk_hid.h only *declares* the profile_data[] GATT literal as C
    # source text; something must #include it into a real translation
    # unit for the array to exist as a linkable symbol
    # (BleHidGatt.swift's `@_extern(c, "profile_data")` only binds to an
    # existing one). The deleted ble_hid.c used to do this implicitly.
    target_sources(smk_rp2040 PRIVATE ../common/smk_hid_gatt_data.c)

    target_link_libraries(smk_rp2040
        pico_cyw43_arch_none      # CYW43 driver (no lwIP/network)
        pico_btstack_base
        pico_btstack_ble
        # BTstack's CYW43 HCI transport + pico-sdk's btstack_cyw43_init(),
        # which cyw43_arch_init() calls (CYW43_ENABLE_BLUETOOTH=1 comes with
        # this library). That init also installs the bond TLV over
        # pico_btstack_flash_bank (see the bank-placement block below).
        # Without it cyw43_arch_init() never called hci_init(), so BTstack
        # had no transport at all on these two boards.
        pico_btstack_cyw43
    )

    # Expose the generated smk_hid.h to BleHidPicoW.swift's
    # profile_data extern (via smk_hid_gatt_data.c) and btstack_config.h.
    target_include_directories(smk_rp2040 PRIVATE
        "${CMAKE_CURRENT_BINARY_DIR}"    # smk_hid.h lands here
        "${CMAKE_CURRENT_SOURCE_DIR}/platform"
    )

    target_compile_definitions(smk_rp2040 PRIVATE SMK_ENABLE_BLE)
elseif(SMK_IS_KBD_RP2040)
    message(STATUS "Building for smk_kbd_rp2040 — enabling CYW43439-over-UART BLE HID + RGB")

    # Generate smk_hid.h from smk_hid.gatt in the build directory (same GATT
    # profile as Pico W — the HID-over-GATT service doesn't depend on transport).
    pico_btstack_make_gatt_header(smk_rp2040 PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/platform/smk_hid.gatt"
    )

    target_link_libraries(smk_rp2040
        pico_btstack_base         # BTstack core (run loop glue) — transport-agnostic
        pico_btstack_ble
        pico_btstack_run_loop_async_context # async_context-driven run loop (see BleHidKbdUart.swift)
        pico_async_context_poll   # plain polling async_context — nothing here is IRQ-driven
        hardware_uart              # CYW43439 HCI link (GPIO20/21, +CTS/RTS on 22/23)
        hardware_pio                # SK6812MINI-E chain driver
        pico_btstack_flash_bank     # hal_flash_bank_t for the bond TLV (BleHidKbdUart.swift)
    )

    # This board's own transport never goes through btstack_cyw43_init(), so
    # it sets up the TLV itself: platform/smk_bond_tlv.c ->
    # ports/common/smk_btstack_tlv.c. No Swift bank-erase helper exists here
    # (pico-sdk's bank erases through flash_safe_execute at runtime).
    target_sources(smk_rp2040 PRIVATE
        platform/smk_bond_tlv.c
        ../common/smk_btstack_tlv.c
    )
    target_compile_definitions(smk_rp2040 PRIVATE SMK_BOND_NO_SPARE_ERASE)

    # btstack_chipset_bcm.c isn't exposed as its own pico_btstack library
    # target, so it's added directly here as a source file. Same story for
    # hci_transport_h4.c: pico_btstack_base's own CMakeLists.txt doesn't
    # compile it in (Pico W's onboard CYW43 talks over cyw43-driver's SPI/PIO
    # link, not literal UART H4, so pico-sdk has no need for it) -- but this
    # board's dedicated 4-wire BT UART does need it, for hci_transport_h4_instance()
    # (used in init_ble_hid() below). PICO_BTSTACK_PATH is set by
    # pico_btstack's own CMakeLists.txt (promoted via
    # pico_promote_common_scope_vars() once pico_btstack_base is linked
    # above); fall back to pico-sdk's own default location if for some
    # reason it isn't visible yet in this scope.
    if(NOT PICO_BTSTACK_PATH)
        set(PICO_BTSTACK_PATH "${PICO_SDK_PATH}/lib/btstack")
    endif()
    target_sources(smk_rp2040 PRIVATE
        "${PICO_BTSTACK_PATH}/chipset/bcm/btstack_chipset_bcm.c"
        "${PICO_BTSTACK_PATH}/src/hci_transport_h4.c"
    )
    target_include_directories(smk_rp2040 PRIVATE
        "${PICO_BTSTACK_PATH}/chipset/bcm"
    )

    target_include_directories(smk_rp2040 PRIVATE
        "${CMAKE_CURRENT_BINARY_DIR}"    # smk_hid.h lands here
        "${CMAKE_CURRENT_SOURCE_DIR}/platform"
    )

    # Generate ws2812.pio.h from the PIO program used by ws2812_pio_shim.c.
    pico_generate_pio_header(smk_rp2040
        "${CMAKE_CURRENT_SOURCE_DIR}/platform/ws2812.pio"
    )

    target_compile_definitions(smk_rp2040 PRIVATE
        SMK_ENABLE_BLE            # reused by smk_hid.gatt / profile plumbing
        SMK_BOARD_KBD_RP2040
        SMK_RGB_AVAILABLE
    )
else()
    message(STATUS "Building for plain Pico — USB HID only, BLE stubs active")
endif()

# BLE bond persistence flash layout (all three BLE boards, which use
# pico-sdk's pico_btstack_flash_bank). Two 4 KB banks, directly below the
# keymap sector (FlashBackend.swift, platform/smk_flash_layout.h):
#   RP2040 family: bank 0 = flash size - 12 KB, bank 1 = - 8 KB, keymap = - 4 KB.
#   pico2_w (RP2350, A2 supported): bank 0 = flash size - 16 KB, bank 1 = - 12 KB,
#   keymap = - 8 KB, the last sector left alone for erratum RP2350-E10 (an A2
#   bootrom erases it when a UF2 with the --abs-block workaround is dragged on).
# pico-sdk's default (size - 8 KB, or size - 12 KB only on RP2350 A2) would
# overlap the keymap sector. platform/smk_bond_tlv.c _Static_asserts that the
# banks end exactly where the keymap sector begins.
if(PICO_BOARD STREQUAL "pico2_w")
    set(SMK_BOND_OFFSET_FROM_END 16384)
else()
    set(SMK_BOND_OFFSET_FROM_END 12288)
endif()
if(SMK_IS_KBD_RP2040 OR PICO_BOARD STREQUAL "pico_w" OR PICO_BOARD STREQUAL "pico2_w")
    target_compile_definitions(smk_rp2040 PRIVATE
        PICO_FLASH_BANK_TOTAL_SIZE=8192
        "PICO_FLASH_BANK_STORAGE_OFFSET=(PICO_FLASH_SIZE_BYTES-${SMK_BOND_OFFSET_FROM_END})"
    )
    if(NOT SMK_IS_KBD_RP2040)
        target_sources(smk_rp2040 PRIVATE platform/smk_bond_tlv.c)
    endif()
endif()

# ---------------------------------------------------------------------------
# Include paths for C sources (tusb_config.h, platform headers)
# ---------------------------------------------------------------------------
target_include_directories(smk_rp2040 PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/platform"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/components"
)

# ---------------------------------------------------------------------------
# Fix pico_standard_link: strip C-only flags that swiftc rejects.
# (Mirrors the fix in the official swift-embedded-examples pico builds.)
# ---------------------------------------------------------------------------
set_target_properties(pico_standard_link PROPERTIES INTERFACE_COMPILE_OPTIONS "")
target_compile_options(pico_standard_link INTERFACE
    "$<$<COMPILE_LANGUAGE:C,CXX,ASM>:SHELL: -ffunction-sections -fdata-sections>"
)

# ---------------------------------------------------------------------------
# Propagate C compile definitions + implicit includes to swiftc.
# (Adapted from swift-embedded-examples/rpi-pico-blink-sdk/CMakeLists.txt)
# ---------------------------------------------------------------------------
set_property(GLOBAL PROPERTY _smk_visited_targets "")
set_property(GLOBAL PROPERTY _smk_defs "")

function(_smk_gather_defs target)
    get_property(_visited GLOBAL PROPERTY _smk_visited_targets)
    if(${target} MATCHES "\\$<" OR ${target} MATCHES "::@" OR ${target} IN_LIST _visited)
        return()
    endif()
    list(APPEND _visited ${target})
    set_property(GLOBAL PROPERTY _smk_visited_targets "${_visited}")

    get_target_property(_defs ${target} INTERFACE_COMPILE_DEFINITIONS)
    if(_defs)
        get_property(_all GLOBAL PROPERTY _smk_defs)
        list(APPEND _all ${_defs})
        set_property(GLOBAL PROPERTY _smk_defs "${_all}")
    endif()

    get_target_property(_libs ${target} INTERFACE_LINK_LIBRARIES)
    if(_libs)
        foreach(_lib ${_libs})
            _smk_gather_defs(${_lib})
        endforeach()
    endif()
endfunction()

_smk_gather_defs(smk_rp2040)

get_property(_compile_defs GLOBAL PROPERTY _smk_defs)
list(REMOVE_DUPLICATES _compile_defs)
list(PREPEND _compile_defs "")
string(REPLACE
    "$<TARGET_PROPERTY:PICO_TARGET_BINARY_TYPE>"
    "$<TARGET_PROPERTY:smk_rp2040,PICO_TARGET_BINARY_TYPE>"
    _compile_defs "${_compile_defs}"
)
string(REPLACE ";" " -Xcc -D" _compile_defs "${_compile_defs}")

# Implicit C/C++ include dirs (arm-none-eabi headers that swiftc also needs).
set(_implicit_incs "")
foreach(_dir ${CMAKE_C_IMPLICIT_INCLUDE_DIRECTORIES})
    string(CONCAT _implicit_incs ${_implicit_incs} "-Xcc -I${_dir} ")
endforeach()
foreach(_dir ${CMAKE_CXX_IMPLICIT_INCLUDE_DIRECTORIES})
    string(CONCAT _implicit_incs ${_implicit_incs} "-Xcc -I${_dir} ")
endforeach()

# SMK's own Swift compilation-condition flags (`#if FOO` in Main.swift /
# RGBLighting.swift) — passed as bare swiftc `-D` (Swift's own conditional-
# compilation flag), distinct from ${_compile_defs} above which is C-level
# `-Xcc -D...` for the Clang importer. target_compile_definitions() also sets
# these for the remaining C sources (../common/usb_descriptors.c etc. see
# them as normal #ifdef macros);
# this is the belt-and-suspenders explicit form so Main.swift's own `#if`
# definitely sees them too, regardless of how CMake's native Swift-language
# support maps COMPILE_DEFINITIONS for a mixed C/Swift target.
set(_smk_swift_defs "-DSMK_TARGET_RP2040")
if(SMK_IS_RP2350)
    # StackGuardSeed.swift: the ROSC register block sits at a different address.
    set(_smk_swift_defs "${_smk_swift_defs} -DSMK_IS_RP2350")
endif()
# Firmware self-timing (Sources/SMKCore/LatencyTrace.swift), compiled out unless
# `cmake -DSMK_LATENCY_TRACE=ON`. The trace prints through kb_log (USB CDC here).
option(SMK_LATENCY_TRACE "Compile in the scan latency trace" OFF)
if(SMK_LATENCY_TRACE)
    set(_smk_swift_defs "${_smk_swift_defs} -DSMK_LATENCY_TRACE")
endif()

# Eager-press debounce (2-sample press, 5-sample release, 5-sample lockout; tuned for the 1 ms
# scan every ARM port runs) is the default. `-DSMK_EAGER_DEBOUNCE=OFF` falls back to the
# symmetric 5-sample policy at the same 1 ms scan (5 ms to register a press), for a first real
# matrix that ghosts or double-presses. See CLAUDE.md "Debounce fallback".
option(SMK_EAGER_DEBOUNCE "Eager-press debounce (OFF = symmetric 5-sample)" ON)
if(NOT SMK_EAGER_DEBOUNCE)
    set(_smk_swift_defs "${_smk_swift_defs} -DSMK_SYMMETRIC_DEBOUNCE")
endif()
# Request 7.5-15 ms / latency 4 BLE connection parameters after connect (mirrors the ESP32-C6
# CONFIG_SMK_BLE_FAST_CONN_PARAMS). Default OFF: the host keeps its own parameters; the granted
# ones are logged either way.
option(SMK_BLE_FAST_CONN_PARAMS "Request fast BLE connection parameters after connect" OFF)
if(SMK_BLE_FAST_CONN_PARAMS)
    set(_smk_swift_defs "${_smk_swift_defs} -DSMK_BLE_FAST_CONN_PARAMS")
endif()
if(SMK_IS_KBD_RP2040)
    set(_smk_swift_defs "${_smk_swift_defs} -DSMK_BOARD_KBD_RP2040 -DSMK_RGB_AVAILABLE")
endif()
# Mirrors the C-side target_compile_definitions(smk_rp2040 PRIVATE
# SMK_ENABLE_BLE) set above for pico_w/pico2_w — BleHidPicoW.swift's own
# #if SMK_ENABLE_BLE needs this as a bare swiftc -D (Swift-level
# conditional compilation), not just the -Xcc -D ${_compile_defs} form
# ClangImporter sees, same reasoning as SMK_RGB_AVAILABLE above.
if((PICO_BOARD STREQUAL "pico_w" OR PICO_BOARD STREQUAL "pico2_w") AND NOT SMK_IS_KBD_RP2040)
    set(_smk_swift_defs "${_smk_swift_defs} -DSMK_ENABLE_BLE")
endif()

# RP2350 (Cortex-M33, Armv8-M Mainline) needs a different Swift target
# triple than RP2040 (Cortex-M0+, Armv6-M), plus matching -Xcc arch/float
# flags. RP2350's Cortex-M33 has a real FPU and pico-sdk's own toolchain
# preset (pico_arm_cortex_m33_gcc.cmake) builds its C sources / prebuilt
# objects expecting `-march=armv8-m.main+fp+dsp -mfloat-abi=softfp` — so
# Swift's Clang-importer flags mirror that instead of forcing soft-float
# the way the RP2040/Armv6-M path does (Armv6-M has no FPU at all, so soft
# float there is the only option).
if(SMK_IS_RP2350)
    set(_smk_swift_arch_flags
        "-target armv8m.main-none-none-eabi
        -Xcc -march=armv8-m.main+fp+dsp
        -Xcc -mfloat-abi=softfp
        -Xcc -mfpu=fpv5-sp-d16"
    )
else()
    set(_smk_swift_arch_flags
        "-target armv6m-none-none-eabi
        -Xcc -mfloat-abi=soft"
    )
endif()

# ---------------------------------------------------------------------------
# Swift compiler flags
# ---------------------------------------------------------------------------
target_compile_options(smk_rp2040 PRIVATE
    "$<$<COMPILE_LANGUAGE:Swift>:SHELL:
        ${_smk_swift_arch_flags}
        -enable-experimental-feature Embedded
        -enable-experimental-feature Extern
        -parse-as-library
        -module-name smk_rp2040
        -Xcc -fshort-enums
        -Xfrontend -function-sections
        -import-bridging-header ${CMAKE_CURRENT_SOURCE_DIR}/BridgingHeader.h
        ${_smk_swift_defs}
        ${_compile_defs}
        ${_implicit_incs}
        ${_smk_mmio_flags}
    >"
)
