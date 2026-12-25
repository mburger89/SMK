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
# RGB chain). These are usually the same ("pico" / "pico_w"), but the custom
# smk_kbd_rp2040 PCB (Rev B, see ~/esp/SMK_Keyboard) carries an RM2 radio
# module on the Pico W's exact pins (WL_ON 23, DATA 24, CS 25, CLK 29) with
# the Pico W's 12MHz crystal and W25Q16JV flash, so it is built with
# PICO_BOARD=pico_w, and BLE is the Pico W path unchanged, while its own
# matrix/RGB are selected via this separate variable. ortho60_rp2040 (5x12,
# see ~/esp/SMK_Ortho60) carries the same RM2 wiring. Set by build_rp2040.sh;
# defaults to mirroring PICO_BOARD for plain `cmake ... -DPICO_BOARD=pico_w`
# invocations.
set(SMK_TARGET_BOARD "${PICO_BOARD}" CACHE STRING
    "SMK application board profile: pico | pico_w | pico2 | pico2_w | smk_kbd_rp2040 | ortho60_rp2040")
# Custom boards carrying the RM2 radio module (smk_kbd_rp2040, ortho60_rp2040).
# A new one joins this list and the SMK_RM2_BOARD_DEFINE block below.
set(SMK_IS_RM2_BOARD FALSE)
if(SMK_TARGET_BOARD STREQUAL "smk_kbd_rp2040" OR SMK_TARGET_BOARD STREQUAL "ortho60_rp2040")
    set(SMK_IS_RM2_BOARD TRUE)
endif()
if(SMK_IS_RM2_BOARD AND NOT PICO_BOARD STREQUAL "pico_w")
    message(FATAL_ERROR "SMK_TARGET_BOARD=${SMK_TARGET_BOARD} carries an RM2 module on the Pico W pins and needs PICO_BOARD=pico_w, not ${PICO_BOARD}.")
endif()
# The board define (C and Swift) selecting the compiled-in keymap and matrix.
if(SMK_TARGET_BOARD STREQUAL "smk_kbd_rp2040")
    set(SMK_RM2_BOARD_DEFINE SMK_BOARD_KBD_RP2040)
elseif(SMK_TARGET_BOARD STREQUAL "ortho60_rp2040")
    set(SMK_RM2_BOARD_DEFINE SMK_BOARD_ORTHO60_RP2040)
endif()
# Every build with a CYW43 radio (Pico W, Pico 2 W and the RM2 boards).
set(SMK_HAS_CYW43 FALSE)
if(PICO_BOARD STREQUAL "pico_w" OR PICO_BOARD STREQUAL "pico2_w")
    set(SMK_HAS_CYW43 TRUE)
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

# BLE HID bring-up: BleHidPicoW.swift on every board, with its own internal
# #if SMK_ENABLE_BLE / #else split (the #else is the no-radio boards' nil
# BLE transport; see SMK_ENABLE_BLE swiftc -D below).
list(APPEND SHARED_SWIFT_SRCS "${CMAKE_CURRENT_SOURCE_DIR}/BleHidPicoW.swift")
# The shared HID-over-GATT logic references BTstack symbols unconditionally
# (its @c entry points are link roots), so it is only in the source list for
# the boards that actually link BTstack.
if(SMK_HAS_CYW43)
    list(APPEND SHARED_SWIFT_SRCS "${CMAKE_CURRENT_SOURCE_DIR}/../common/BleHidGatt.swift")
endif()

if(SMK_IS_RM2_BOARD)
    # Both RM2 boards have a real SK6812MINI-E chain, one LED per key
    # (smk_kbd_rp2040: 59, ortho60_rp2040: 60). RGBLighting is opt-in/off
    # elsewhere, but always-on here since the hardware exists.
    list(APPEND SHARED_SWIFT_SRCS
        "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/smk/RGBLighting.swift"
        "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/LEDChainMapping.swift"
        # Automatic USB/Bluetooth selection: RM2 boards only (SMK_AUTO_CONNECTION).
        "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/AutoConnection.swift"
        "${CMAKE_CURRENT_SOURCE_DIR}/LedStripDriverPIO.swift"
    )
    list(APPEND PLATFORM_C_SRCS
        platform/ws2812_pio_shim.c
    )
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
# BLE: the CYW43 radio (Pico W, Pico 2 W and the RM2 boards, all over the same
# SPI/PIO wiring) + BTstack BLE HID, through pico-sdk's own cyw43 driver and
# HCI transport. Plain Pico / Pico 2 have no radio: BleHidPicoW.swift's #else
# branch is compiled instead (see SHARED_SWIFT_SRCS above).
# ---------------------------------------------------------------------------
# For an RM2 layout that turns out marginal at the default gSPI clock.
option(SMK_CYW43_SLOW_CLOCK "Slow the CYW43 gSPI clock (CYW43_PIO_CLOCK_DIV_INT=4)" OFF)

if(SMK_HAS_CYW43)
    message(STATUS "Building for ${SMK_TARGET_BOARD} — enabling CYW43 + BTstack BLE HID")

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
        # had no transport at all on these boards.
        pico_btstack_cyw43
    )

    # Expose the generated smk_hid.h to BleHidPicoW.swift's
    # profile_data extern (via smk_hid_gatt_data.c) and btstack_config.h.
    target_include_directories(smk_rp2040 PRIVATE
        "${CMAKE_CURRENT_BINARY_DIR}"    # smk_hid.h lands here
        "${CMAKE_CURRENT_SOURCE_DIR}/platform"
    )

    target_compile_definitions(smk_rp2040 PRIVATE SMK_ENABLE_BLE)
    if(SMK_CYW43_SLOW_CLOCK)
        target_compile_definitions(smk_rp2040 PRIVATE CYW43_PIO_CLOCK_DIV_INT=4)
    endif()
else()
    message(STATUS "Building for ${SMK_TARGET_BOARD} — USB HID only, BLE stubs active")
endif()

# What is specific to an RM2 board and not to the radio: its RGB chain.
if(SMK_IS_RM2_BOARD)
    target_link_libraries(smk_rp2040
        hardware_pio                # SK6812MINI-E chain driver
    )

    # Generate ws2812.pio.h from the PIO program used by ws2812_pio_shim.c.
    pico_generate_pio_header(smk_rp2040
        "${CMAKE_CURRENT_SOURCE_DIR}/platform/ws2812.pio"
    )

    target_compile_definitions(smk_rp2040 PRIVATE
        ${SMK_RM2_BOARD_DEFINE}
        SMK_RGB_AVAILABLE
    )
endif()

# ortho60_rp2040's crystal is about 10 mm from the chip with its load caps on the
# back, so give it longer to start (SMK_Ortho60/README.md).
if(SMK_TARGET_BOARD STREQUAL "ortho60_rp2040")
    target_compile_definitions(smk_rp2040 PRIVATE PICO_XOSC_STARTUP_DELAY_MULTIPLIER=64)
endif()

# For a QSPI flash layout that turns out marginal at the default clock: a second
# boot stage built from the board's default boot2 source, with the flash clock
# divider raised from 2 to 4.
option(SMK_FLASH_SLOW_CLOCK "Boot2 flash clock divider 4 instead of 2" OFF)
if(SMK_FLASH_SLOW_CLOCK)
    pico_define_boot_stage2(smk_boot2_slow "${PICO_DEFAULT_BOOT_STAGE2_FILE}")
    target_compile_definitions(smk_boot2_slow PRIVATE PICO_FLASH_SPI_CLKDIV=4)
    pico_set_boot_stage2(smk_rp2040 smk_boot2_slow)
endif()

# BLE bond persistence flash layout (every CYW43 board, which uses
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
if(SMK_HAS_CYW43)
    target_compile_definitions(smk_rp2040 PRIVATE
        PICO_FLASH_BANK_TOTAL_SIZE=8192
        "PICO_FLASH_BANK_STORAGE_OFFSET=(PICO_FLASH_SIZE_BYTES-${SMK_BOND_OFFSET_FROM_END})"
    )
    target_sources(smk_rp2040 PRIVATE platform/smk_bond_tlv.c)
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
if(SMK_IS_RM2_BOARD)
    set(_smk_swift_defs "${_smk_swift_defs} -D${SMK_RM2_BOARD_DEFINE} -DSMK_RGB_AVAILABLE -DSMK_AUTO_CONNECTION")
endif()
# Mirrors the C-side target_compile_definitions(smk_rp2040 PRIVATE
# SMK_ENABLE_BLE) set above for the CYW43 boards — BleHidPicoW.swift's own
# #if SMK_ENABLE_BLE needs this as a bare swiftc -D (Swift-level
# conditional compilation), not just the -Xcc -D ${_compile_defs} form
# ClangImporter sees, same reasoning as SMK_RGB_AVAILABLE above.
if(SMK_HAS_CYW43)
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
