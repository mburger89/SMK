cmake_minimum_required(VERSION 3.29)

# ---------------------------------------------------------------------------
# Vendor dependency paths. The SAMD21 device support (CMSIS headers +
# startup) ships inside TinyUSB's dependency tree — fetched with
#   cd $TINYUSB_PATH && python3 tools/get_deps.py samd2x_l2x
# — so only TINYUSB_PATH and CMSIS_CORE_PATH are needed (same ~/CMSIS_6
# checkout the STM32 ports use, for core_cm0plus.h).
# ---------------------------------------------------------------------------
if(NOT DEFINED ENV{TINYUSB_PATH})
    message(FATAL_ERROR "TINYUSB_PATH not set. See CLAUDE.md's SAMD21 Prerequisites section.")
endif()
if(NOT DEFINED ENV{CMSIS_CORE_PATH})
    message(FATAL_ERROR "CMSIS_CORE_PATH not set. See CLAUDE.md's SAMD21 Prerequisites section.")
endif()
set(TINYUSB_PATH "$ENV{TINYUSB_PATH}")
set(CMSIS_CORE_PATH "$ENV{CMSIS_CORE_PATH}")
set(SAMD21_SDK "${TINYUSB_PATH}/hw/mcu/microchip/samd21")
if(NOT EXISTS "${SAMD21_SDK}/include/samd21g18a.h")
    message(FATAL_ERROR
        "SAMD21 device support not found at ${SAMD21_SDK}.\n"
        "Fetch it with: cd ${TINYUSB_PATH} && python3 tools/get_deps.py samd2x_l2x")
endif()
set(SAMD21_INCLUDE "${SAMD21_SDK}/include")
set(CMSIS_CORE_INCLUDE "${CMSIS_CORE_PATH}/CMSIS/Core/Include")
# Vendored from TinyUSB's seeeduino_xiao board (Apache-2.0, Microchip ASF):
# rom ORIGIN at 0x2000 so the stock UF2 bootloader (first 8K) is preserved.
set(LINKER_SCRIPT "${CMAKE_CURRENT_SOURCE_DIR}/linker/samd21g18a_xiao_flash.ld")

# Bare-metal cross-compile boilerplate — same as the other hand-rolled ports.
set(CMAKE_SYSTEM_NAME Generic)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)

project(smk_samd21 C ASM)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_COMPILER arm-none-eabi-gcc)
set(CMAKE_ASM_COMPILER arm-none-eabi-gcc)
set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} -T${LINKER_SCRIPT}")

set(C_ASM_FLAGS
    -mcpu=cortex-m0plus
    -mthumb
    -mfloat-abi=soft
    -D__SAMD21G18A__
)
add_compile_options(${C_ASM_FLAGS})
# Size: vendored C (TinyUSB, BTstack, SDK glue) used to build at CMake's default -O0 with one
# section per object file, so --gc-sections could only drop whole files. C/ASM only: Swift is
# compiled by its own custom command with its own flags.
add_compile_options("$<$<COMPILE_LANGUAGE:C,ASM>:-Os;-ffunction-sections;-fdata-sections>")
# newlib-nano: smaller printf/malloc/reent. Compile and link both, so C sees nano's newlib.h.
# (No %f/%lld in newlib printf; nothing on these ports uses either.)
add_compile_options("$<$<COMPILE_LANGUAGE:C,ASM>:--specs=nano.specs>")
add_link_options(${C_ASM_FLAGS} --specs=nano.specs --specs=nosys.specs -nostartfiles -Wl,--gc-sections)
# platform_glue.c keeps -O0: dbg_delay() and the bring-up LED bit-blink probes are timing loops
# whose duration IS the signal; at -Os they would run ~2-3x faster and change what is read off the LED.
# (Source-level options come after directory-level ones, so this -O0 wins.)
set_source_files_properties(platform/platform_glue.c PROPERTIES COMPILE_OPTIONS "-O0")

# ---------------------------------------------------------------------------
# Swift toolchain discovery — shared finder, see cmake/FindEmbeddedSwiftc.cmake
# (requires Swift >= 6.4 with a real Embedded stdlib for the target triple).
# ---------------------------------------------------------------------------
set(SMK_SWIFT_TARGET "armv6m-none-none-eabi")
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

# swiftc's ClangImporter needs arm-none-eabi-gcc's own newlib header paths —
# same probe as the other hand-rolled ports.
execute_process(
    COMMAND ${CMAKE_C_COMPILER} ${C_ASM_FLAGS} -E -Wp,-v -xc /dev/null
    ERROR_VARIABLE _samd21_gcc_include_dump
    OUTPUT_QUIET
)
string(REGEX MATCH "search starts here:\n(.*)\nEnd of search list" _samd21_gcc_include_match "${_samd21_gcc_include_dump}")
string(REGEX REPLACE "\n" ";" _samd21_gcc_include_lines "${CMAKE_MATCH_1}")
set(SAMD21_GCC_XCC_INCLUDES "")
foreach(_line ${_samd21_gcc_include_lines})
    string(STRIP "${_line}" _dir)
    if(_dir)
        list(APPEND SAMD21_GCC_XCC_INCLUDES "-Xcc" "-I${_dir}")
    endif()
endforeach()
if(NOT SAMD21_GCC_XCC_INCLUDES)
    message(FATAL_ERROR "Failed to determine arm-none-eabi-gcc's system include search path. Command output:\n${_samd21_gcc_include_dump}")
endif()

# ---------------------------------------------------------------------------
# Full shared application layer + this board's own glue. No RGB (no chain
# on a bare XIAO M0), no BLE (no radio on this chip, permanently).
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
    "${CMAKE_CURRENT_SOURCE_DIR}/UartDebug.swift"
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
            -DSMK_TARGET_SAMD21
            ${SMK_LATENCY_TRACE_DEF}
            ${SMK_OPTION_DEFS}
            -DSMK_BOARD_XIAO_M0
            -import-objc-header "${CMAKE_CURRENT_SOURCE_DIR}/BridgingHeader.h"
            -wmo
            # One section per function, so the -Wl,--gc-sections link can
            # strip unused Swift (SMKCore compiles in whole, flat).
            -Xfrontend -function-sections
            -Xcc -mfloat-abi=soft
            -Xcc -mcpu=cortex-m0plus
            -Xcc -mthumb
            ${SAMD21_GCC_XCC_INCLUDES}
            ${smk_mmio_flags}
            -emit-object
            -o "${swift_obj}"
            ${swift_srcs}
    DEPENDS ${swift_srcs} "${CMAKE_CURRENT_SOURCE_DIR}/BridgingHeader.h"
    COMMENT "Compiling SMK Swift sources (SAMD21)..."
    VERBATIM
)

set(c_srcs
    platform/platform_glue.c
    # Shared across all TinyUSB/Embedded-Swift ports — see ports/common/
    ../common/usb_descriptors.c
    ../common/embedded_swift_glue.c
    # armv6m has no LDREX/STREX — Swift's refcounting needs these helpers
    # (pico-sdk supplies them on RP2040; here we provide them ourselves).
    platform/armv6m_atomics.c
)

add_executable(smk_samd21
    "${SAMD21_SDK}/gcc/gcc/startup_samd21.c"
    ${c_srcs}
    "${swift_obj}"
)
target_include_directories(smk_samd21 PRIVATE "${SAMD21_INCLUDE}" "${CMSIS_CORE_INCLUDE}")

# ---------------------------------------------------------------------------
# TinyUSB (device stack, HID class, microchip/samd driver) — the "wired"
# USB HID transport, glued from Swift (UsbHid.swift above). dcd_samd.c also
# performs the USB pad calibration from the factory fuses itself.
# ---------------------------------------------------------------------------
target_include_directories(smk_samd21 PRIVATE
    "${TINYUSB_PATH}/src"
    platform
)
target_sources(smk_samd21 PRIVATE
    "${TINYUSB_PATH}/src/tusb.c"
    "${TINYUSB_PATH}/src/common/tusb_fifo.c"
    "${TINYUSB_PATH}/src/device/usbd.c"
    "${TINYUSB_PATH}/src/class/hid/hid_device.c"
    "${TINYUSB_PATH}/src/portable/microchip/samd/dcd_samd.c"
)

add_custom_command(TARGET smk_samd21 POST_BUILD
    COMMAND arm-none-eabi-objcopy -O binary $<TARGET_FILE:smk_samd21> smk_samd21.bin
    COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/../../scripts/bin2uf2.py"
            --base 0x2000 --family 0x68ed2b88
            smk_samd21.bin smk_samd21.uf2
    COMMENT "Generating smk_samd21.bin + smk_samd21.uf2"
)
