cmake_minimum_required(VERSION 3.29)

# ---------------------------------------------------------------------------
# Vendor dependency paths (env vars, same pattern as PICO_SDK_PATH/NRF5_SDK_PATH
# and ports/stm32f4/CMakeLists.txt's CMSIS_F4_PATH/etc.)
# ---------------------------------------------------------------------------
if(NOT DEFINED ENV{CMSIS_WB_PATH})
    message(FATAL_ERROR "CMSIS_WB_PATH not set. See CLAUDE.md's STM32WB Prerequisites section.")
endif()
if(NOT DEFINED ENV{CMSIS_CORE_PATH})
    message(FATAL_ERROR "CMSIS_CORE_PATH not set. See CLAUDE.md's STM32WB Prerequisites section.")
endif()
if(NOT DEFINED ENV{TINYUSB_PATH})
    message(FATAL_ERROR "TINYUSB_PATH not set. See CLAUDE.md's STM32WB Prerequisites section.")
endif()
if(NOT DEFINED ENV{BTSTACK_PATH})
    message(FATAL_ERROR "BTSTACK_PATH not set. See CLAUDE.md's STM32WB Prerequisites section.")
endif()
set(CMSIS_WB_PATH "$ENV{CMSIS_WB_PATH}")
set(CMSIS_CORE_PATH "$ENV{CMSIS_CORE_PATH}")
set(TINYUSB_PATH "$ENV{TINYUSB_PATH}")
set(BTSTACK_PATH "$ENV{BTSTACK_PATH}")
set(CMSIS_WB_INCLUDE "${CMSIS_WB_PATH}/Include")
set(CMSIS_WB_GCC "${CMSIS_WB_PATH}/Source/Templates/gcc")
set(CMSIS_WB_TEMPLATES "${CMSIS_WB_PATH}/Source/Templates")
set(CMSIS_CORE_INCLUDE "${CMSIS_CORE_PATH}/CMSIS/Core/Include")
set(LINKER_SCRIPT "${CMAKE_CURRENT_SOURCE_DIR}/linker/STM32WB55RGVx_FLASH.ld")

# Bare-metal cross-compile boilerplate: without CMAKE_SYSTEM_NAME set to a
# non-Darwin value, CMake's Platform/Darwin module assumes we're building a
# macOS host binary and silently injects -arch/-isysroot into every compile
# command, which arm-none-eabi-gcc rejects. Same fix ports/stm32f4/CMakeLists.txt
# (and ports/nrf52840/CMakeLists.txt before it) already needed — must come
# before project().
set(CMAKE_SYSTEM_NAME Generic)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)

project(smk_stm32wb C ASM)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_COMPILER arm-none-eabi-gcc)
set(CMAKE_ASM_COMPILER arm-none-eabi-gcc)
set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} -T${LINKER_SCRIPT}")

set(C_ASM_FLAGS
    -mcpu=cortex-m4
    -mthumb
    -mfloat-abi=soft
    -DSTM32WB55xx
    -DHSE_VALUE=32000000U
)
add_compile_options(${C_ASM_FLAGS})
# Size: vendored C (TinyUSB, BTstack, SDK glue) used to build at CMake's default -O0 with one
# section per object file, so --gc-sections could only drop whole files. C/ASM only: Swift is
# compiled by its own custom command with its own flags.
add_compile_options("$<$<COMPILE_LANGUAGE:C,ASM>:-Os;-ffunction-sections;-fdata-sections>")
# newlib-nano: smaller printf/malloc/reent. Compile and link both, so C sees nano's newlib.h.
# (No %f/%lld in newlib printf; nothing on these ports uses either.)
add_compile_options("$<$<COMPILE_LANGUAGE:C,ASM>:--specs=nano.specs>")
# --specs=nosys.specs: same real finding from the STM32F4 port's Task 1 —
# apply it from the start here.
add_link_options(${C_ASM_FLAGS} --specs=nano.specs --specs=nosys.specs -nostartfiles -Wl,--gc-sections)

# ---------------------------------------------------------------------------
# Swift toolchain discovery — shared finder, see cmake/FindEmbeddedSwiftc.cmake
# (requires Swift >= 6.4 with a real Embedded stdlib for the target triple).
# ---------------------------------------------------------------------------
set(SMK_SWIFT_TARGET "armv7em-none-none-eabi")
include(${CMAKE_CURRENT_LIST_DIR}/../../cmake/FindEmbeddedSwiftc.cmake)
smk_find_embedded_swiftc(${SMK_SWIFT_TARGET})

# Firmware self-timing (Sources/SMKCore/LatencyTrace.swift): scan-period and
# press-to-send statistics. Off by default; compiled out entirely when off.
# Enable with `cmake -DSMK_LATENCY_TRACE=ON`. Output goes through kb_log, which is
# a real sink on the RP2040 family (USB CDC) and SAMD21 (UART debug), but a no-op
# stub on nRF52840 / STM32F4 / STM32WB: there, read the `smkLatencyStats` global
# with a debugger/SWD memory read (`nm` for its address).
option(SMK_LATENCY_TRACE "Compile in the scan latency trace" OFF)
set(SMK_LATENCY_TRACE_DEF "")
if(SMK_LATENCY_TRACE)
    set(SMK_LATENCY_TRACE_DEF "-DSMK_LATENCY_TRACE")
endif()

# Eager-press debounce (2-sample press, 5-sample release, 5-sample lockout; tuned for the 1 ms
# scan every ARM port runs) is the default. `-DSMK_EAGER_DEBOUNCE=OFF` falls back to the
# symmetric 5-sample policy at the same 1 ms scan (5 ms to register a press), for a first real
# matrix that ghosts or double-presses. See CLAUDE.md "Debounce fallback".
option(SMK_EAGER_DEBOUNCE "Eager-press debounce (OFF = symmetric 5-sample)" ON)
set(SMK_OPTION_DEFS "")
if(NOT SMK_EAGER_DEBOUNCE)
    list(APPEND SMK_OPTION_DEFS "-DSMK_SYMMETRIC_DEBOUNCE")
endif()
# Request 7.5-15 ms / latency 4 BLE connection parameters after connect (mirrors the ESP32-C6
# CONFIG_SMK_BLE_FAST_CONN_PARAMS). Default OFF: the host keeps its own parameters; the granted
# ones are logged either way.
option(SMK_BLE_FAST_CONN_PARAMS "Request fast BLE connection parameters after connect" OFF)
if(SMK_BLE_FAST_CONN_PARAMS)
    list(APPEND SMK_OPTION_DEFS "-DSMK_BLE_FAST_CONN_PARAMS")
endif()

# swiftc's bundled ClangImporter has no idea where arm-none-eabi-gcc's own
# newlib headers live. Same fix ports/stm32f4/CMakeLists.txt (and
# ports/nrf52840/CMakeLists.txt before it) already needed — ask the real
# compiler directly via `-E -Wp,-v` on an empty source, which dumps its
# exact system include search path to stderr.
execute_process(
    COMMAND ${CMAKE_C_COMPILER} ${C_ASM_FLAGS} -E -Wp,-v -xc /dev/null
    ERROR_VARIABLE _stm32wb_gcc_include_dump
    OUTPUT_QUIET
)
string(REGEX MATCH "search starts here:\n(.*)\nEnd of search list" _stm32wb_gcc_include_match "${_stm32wb_gcc_include_dump}")
string(REGEX REPLACE "\n" ";" _stm32wb_gcc_include_lines "${CMAKE_MATCH_1}")
set(STM32WB_GCC_XCC_INCLUDES "")
foreach(_line ${_stm32wb_gcc_include_lines})
    string(STRIP "${_line}" _dir)
    if(_dir)
        list(APPEND STM32WB_GCC_XCC_INCLUDES "-Xcc" "-I${_dir}")
    endif()
endforeach()
if(NOT STM32WB_GCC_XCC_INCLUDES)
    message(FATAL_ERROR "Failed to determine arm-none-eabi-gcc's system include search path. Command output:\n${_stm32wb_gcc_include_dump}")
endif()

# ---------------------------------------------------------------------------
# Full shared application layer: Sources/smk (Main.swift's scan loop/config
# parsing, KeyMatrix.swift) + Sources/SMKCore (LayerEngine's binary
# keymap decoding, HIDReport, Debounce, Modifier, ConnectionMode,
# KeyEventProcessing, KeymapFrame, KeymapProtocol) + this board's own
# GPIO/clock/keymap-store glue. No RGB (LEDChainMapping.swift/
# RGBLighting.swift/LedPixelBuffer.swift) — this board has no RGB chain.
# ---------------------------------------------------------------------------
set(swift_srcs
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/smk/Main.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/smk/KeyMatrix.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ClockInit.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/GPIORegisters.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../common/ScanIdle.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../common/SysTickClock.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../common/StackGuard.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/StackGuardSeed.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/GPIOInit.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/FlashBackend.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/UsbHid.swift"
    # CPU1/CPU2 mailbox, system commands and the BLE transport.
    "${CMAKE_CURRENT_SOURCE_DIR}/WbMailbox.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/WbShci.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/BleHidWb.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/WbMailboxCodec.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/WbMailboxLogic.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/Modifier.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/Debounce.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeyBitset.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/ConnectionMode.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/HIDReport.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/Config.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/LayerEngine.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeymapBinary.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/MacroPlayer.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeyCodesGenerated.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/DefaultKeymapGenerated.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/AsciiKeycodes.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/HIDReportMap.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeyEventProcessing.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeymapFrame.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeymapStorage.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/FlashKeymapStore.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/HIDTransport.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/ScanTiming.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/ReportQueue.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/LatencyTrace.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/LEDChain.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/SMKCore/KeymapProtocol.swift"
    # Shared BTstack HID-over-GATT logic (GATT/SM/adv setup, packet handler,
    # send_keyboard_report) — BleHidWb.swift keeps only the
    # IPCC/CPU2 transport bring-up and calls smk_ble_hid_gatt_setup().
    "${CMAKE_CURRENT_SOURCE_DIR}/../common/BleHidGatt.swift"
    # LE bond persistence: hal_flash_bank_t over the two bond banks, for
    # btstack_tlv_flash_bank.c (see smk_btstack_tlv.c below).
    "${CMAKE_CURRENT_SOURCE_DIR}/../common/BtstackFlashBank.swift"
)

# swift-mmio: its MMIO sources compile flat into this one swiftc invocation
# and its @Register macros run from a shared, cached host plugin — see
# cmake/SwiftMMIO.cmake.
include(${CMAKE_CURRENT_LIST_DIR}/../../cmake/SwiftMMIO.cmake)
set(smk_mmio_flags "")
smk_add_swift_mmio(swift_srcs smk_mmio_flags)

set(swift_obj "${CMAKE_CURRENT_BINARY_DIR}/smk_swift.o")
add_custom_command(
    OUTPUT "${swift_obj}"
    COMMAND ${SWIFTC_PATH}
            -target ${SMK_SWIFT_TARGET}
            -Osize
            -static
            -enable-experimental-feature Embedded
            -enable-experimental-feature Extern
            -parse-as-library
            -DSMK_TARGET_STM32WB
            # No bond erase journal here (ECC double words, see FlashBankPair): keeps its code out of the image.
            -DSMK_NO_BOND_JOURNAL
            ${SMK_LATENCY_TRACE_DEF}
            ${SMK_OPTION_DEFS}
            -DSMK_BOARD_STM32WB_NUCLEO
            -import-objc-header "${CMAKE_CURRENT_SOURCE_DIR}/BridgingHeader.h"
            -wmo
            # One section per function, so the -Wl,--gc-sections link can
            # strip unused Swift (SMKCore compiles in whole, flat).
            -Xfrontend -function-sections
            -Xcc -mfloat-abi=soft
            -Xcc -mcpu=cortex-m4
            -Xcc -mthumb
            ${STM32WB_GCC_XCC_INCLUDES}
            ${smk_mmio_flags}
            -emit-object
            -o "${swift_obj}"
            ${swift_srcs}
    DEPENDS ${swift_srcs} "${CMAKE_CURRENT_SOURCE_DIR}/BridgingHeader.h"
    COMMENT "Compiling SMK Swift sources (STM32WB)..."
    VERBATIM
)

set(c_srcs
    platform/platform_glue.c
    # Shared across all TinyUSB/Embedded-Swift ports — see ports/common/
    ../common/usb_descriptors.c
    ../common/embedded_swift_glue.c
    # Instantiates profile_data[] from the generated smk_hid.h for the
    # shared BleHidGatt.swift's @_extern binding — see that file's comment.
    ../common/smk_hid_gatt_data.c
    # BTstack TLV instance (flash-bank bonds, or the none fallback).
    ../common/smk_btstack_tlv.c
    # PRIMASK, SEV/WFE and barrier wrappers for the Swift sources.
    platform/cortex_m_intrinsics.c
)

add_executable(smk_stm32wb
    "${CMSIS_WB_GCC}/startup_stm32wb55xx_cm4.s"
    "${CMSIS_WB_TEMPLATES}/system_stm32wbxx.c"
    ${c_srcs}
    "${swift_obj}"
)
target_include_directories(smk_stm32wb PRIVATE "${CMSIS_WB_INCLUDE}" "${CMSIS_CORE_INCLUDE}")

# ---------------------------------------------------------------------------
# TinyUSB (device stack, HID class, fsdev driver) — the "wired" USB HID
# transport, glued from Swift (UsbHid.swift above) per this project's
# Swift-first preference; usb_descriptors.c stays C (macro-computed
# descriptor byte tables — see that file's header comment). fsdev is WB55's
# classic device-only "USB_FS" peripheral, a different (simpler, FS-only)
# driver than STM32F4's dwc2 OTG_FS core — confirmed present at this path in
# the vendored TinyUSB checkout during this task's implementation.
# ---------------------------------------------------------------------------
target_include_directories(smk_stm32wb PRIVATE
    "${TINYUSB_PATH}/src"
    platform
)
target_sources(smk_stm32wb PRIVATE
    "${TINYUSB_PATH}/src/tusb.c"
    "${TINYUSB_PATH}/src/common/tusb_fifo.c"
    "${TINYUSB_PATH}/src/device/usbd.c"
    "${TINYUSB_PATH}/src/class/hid/hid_device.c"
    "${TINYUSB_PATH}/src/portable/st/stm32_fsdev/dcd_stm32_fsdev.c"
    # fsdev_common.c: shared PMA/BTABLE helpers (fsdev_core_reset/fsdev_deinit/
    # btable_set_rx_bufsize/pma_align_buffer_size) that dcd_stm32_fsdev.c calls
    # into but doesn't itself define — found via a real "undefined reference"
    # link error during this task's implementation; the brief's snippet only
    # listed dcd_stm32_fsdev.c, which is the driver's dcd_* API surface but not
    # its whole translation unit set.
    "${TINYUSB_PATH}/src/portable/st/stm32_fsdev/fsdev_common.c"
)

# ---------------------------------------------------------------------------
# BTstack HID-over-GATT. The CPU2 transport under it is BleHidWb.swift.
# ---------------------------------------------------------------------------

# Generate smk_hid.h from smk_hid.gatt (byte-identical to the RP2040 and
# nRF52840 copies — HID-over-GATT doesn't depend on the transport under it).
# No pico-sdk here, so drive btstack's own tool/compile_gatt.py directly,
# same as ports/nrf52840/CMakeLists.txt.
find_package(Python3 REQUIRED COMPONENTS Interpreter)
set(STM32WB_GATT_HEADER "${CMAKE_CURRENT_BINARY_DIR}/smk_hid.h")
add_custom_command(
    OUTPUT "${STM32WB_GATT_HEADER}"
    COMMAND ${CMAKE_COMMAND} -E make_directory "${CMAKE_CURRENT_BINARY_DIR}"
    COMMAND ${Python3_EXECUTABLE} "${BTSTACK_PATH}/tool/compile_gatt.py"
            "${CMAKE_CURRENT_SOURCE_DIR}/platform/smk_hid.gatt"
            "${STM32WB_GATT_HEADER}"
    DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/platform/smk_hid.gatt"
    COMMENT "Generating smk_hid.h (STM32WB)..."
    VERBATIM
)
add_custom_target(smk_stm32wb_gatt_header DEPENDS "${STM32WB_GATT_HEADER}")
add_dependencies(smk_stm32wb smk_stm32wb_gatt_header)

# Only ${BTSTACK_PATH}/src, /platform/embedded and /3rd-party/*: nothing from
# BTstack's port/ subtree, which carries its own ST HAL tree.
target_include_directories(smk_stm32wb PRIVATE
    "${BTSTACK_PATH}/src"
    "${BTSTACK_PATH}/platform/embedded"
    "${BTSTACK_PATH}/3rd-party/rijndael"   # rijndael.h — btstack_crypto.c's AES128 backend
    "${BTSTACK_PATH}/3rd-party/micro-ecc"  # uECC.h — btstack_crypto.c's ECC backend
    "${CMAKE_CURRENT_BINARY_DIR}"          # smk_hid.h lands here
)

# BTstack source list: started as a verbatim copy of
# ports/nrf52840/CMakeLists.txt's (itself cross-checked against pico-sdk's
# pico_btstack_base/pico_btstack_ble), per the brief's "copy that list as a
# starting point, not gospel". It turned out to be exactly right for this
# port too — the transport underneath BTstack changed, the host-side source
# set did not — so no file had to be added or removed for undefined symbols.
target_sources(smk_stm32wb PRIVATE
    "${BTSTACK_PATH}/src/btstack_util.c"
    "${BTSTACK_PATH}/src/btstack_linked_list.c"
    "${BTSTACK_PATH}/src/btstack_memory.c"
    "${BTSTACK_PATH}/src/btstack_memory_pool.c"
    "${BTSTACK_PATH}/src/btstack_run_loop.c"
    "${BTSTACK_PATH}/src/btstack_run_loop_base.c"
    "${BTSTACK_PATH}/src/btstack_tlv.c"
    "${BTSTACK_PATH}/src/btstack_tlv_none.c"
    "${BTSTACK_PATH}/src/btstack_crypto.c"
    "${BTSTACK_PATH}/src/hci.c"
    "${BTSTACK_PATH}/src/hci_cmd.c"
    "${BTSTACK_PATH}/src/hci_dump.c"
    "${BTSTACK_PATH}/src/hci_event.c"
    "${BTSTACK_PATH}/src/l2cap.c"
    "${BTSTACK_PATH}/src/l2cap_signaling.c"
    "${BTSTACK_PATH}/src/ble/att_db.c"
    "${BTSTACK_PATH}/src/ble/att_dispatch.c"
    "${BTSTACK_PATH}/src/ble/att_server.c"
    # Bonds persist: LE device DB over a TLV (flash banks, see
    # ports/common/BtstackFlashBank.swift); btstack_tlv_none.c stays for the
    # fallback when the flash backend is disabled.
    "${BTSTACK_PATH}/src/ble/le_device_db_tlv.c"
    "${BTSTACK_PATH}/platform/embedded/btstack_tlv_flash_bank.c"
    "${BTSTACK_PATH}/src/ble/sm.c"
    "${BTSTACK_PATH}/src/ble/gatt-service/hids_device.c"
    "${BTSTACK_PATH}/src/ble/gatt-service/battery_service_server.c"
    "${BTSTACK_PATH}/src/ble/gatt-service/device_information_service_server.c"
    "${BTSTACK_PATH}/src/btstack_hid_parser.c"   # hids_device.c's report-size lookup
    "${BTSTACK_PATH}/platform/embedded/hci_dump_embedded_stdout.c"
    # Generic "embedded" run loop: hci.c needs a run loop installed before
    # hci_init(), and this port's transport hangs its polling data source off
    # it. Pumped from platform_glue.c's smk_platform_poll via smk_ble_poll().
    "${BTSTACK_PATH}/platform/embedded/btstack_run_loop_embedded.c"
    "${BTSTACK_PATH}/3rd-party/rijndael/rijndael.c"     # AES (ENABLE_SOFTWARE_AES128)
    "${BTSTACK_PATH}/3rd-party/micro-ecc/uECC.c"        # ECC (ENABLE_MICRO_ECC_FOR_LE_SECURE_CONNECTIONS)
)

# Disables platform_glue.c's init_ble_hid()/send_keyboard_report() stubs (the
# real ones are Swift) and enables its smk_ble_poll() call in smk_platform_poll.
target_compile_definitions(smk_stm32wb PRIVATE SMK_HAS_REAL_BLE_HID_WB)

add_custom_command(TARGET smk_stm32wb POST_BUILD
    COMMAND arm-none-eabi-objcopy -O binary $<TARGET_FILE:smk_stm32wb> smk_stm32wb.bin
    COMMENT "Generating smk_stm32wb.bin"
)
