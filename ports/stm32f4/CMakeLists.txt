cmake_minimum_required(VERSION 3.29)

# ---------------------------------------------------------------------------
# Vendor dependency paths (env vars, same pattern as PICO_SDK_PATH/NRF5_SDK_PATH)
# ---------------------------------------------------------------------------
if(NOT DEFINED ENV{CMSIS_F4_PATH})
    message(FATAL_ERROR "CMSIS_F4_PATH not set. See CLAUDE.md's STM32F4 Prerequisites section.")
endif()
if(NOT DEFINED ENV{CMSIS_CORE_PATH})
    message(FATAL_ERROR "CMSIS_CORE_PATH not set. See CLAUDE.md's STM32F4 Prerequisites section.")
endif()
if(NOT DEFINED ENV{TINYUSB_PATH})
    message(FATAL_ERROR "TINYUSB_PATH not set. See CLAUDE.md's STM32F4 Prerequisites section.")
endif()
set(CMSIS_F4_PATH "$ENV{CMSIS_F4_PATH}")
set(CMSIS_CORE_PATH "$ENV{CMSIS_CORE_PATH}")
set(TINYUSB_PATH "$ENV{TINYUSB_PATH}")
set(CMSIS_F4_INCLUDE "${CMSIS_F4_PATH}/Include")
set(CMSIS_F4_GCC "${CMSIS_F4_PATH}/Source/Templates/gcc")
set(CMSIS_F4_TEMPLATES "${CMSIS_F4_PATH}/Source/Templates")
set(CMSIS_CORE_INCLUDE "${CMSIS_CORE_PATH}/CMSIS/Core/Include")
set(LINKER_SCRIPT "${CMAKE_CURRENT_SOURCE_DIR}/linker/STM32F411CEUx_FLASH.ld")

# Bare-metal cross-compile boilerplate: without CMAKE_SYSTEM_NAME set to a
# non-Darwin value, CMake's Platform/Darwin module assumes we're building a
# macOS host binary and silently injects -arch/-isysroot into every compile
# command, which arm-none-eabi-gcc rejects. Same fix ports/nrf52840/CMakeLists.txt
# already needed (see that file's own comment) — must come before project().
set(CMAKE_SYSTEM_NAME Generic)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)

project(smk_stm32f4 C ASM)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_COMPILER arm-none-eabi-gcc)
set(CMAKE_ASM_COMPILER arm-none-eabi-gcc)
set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} -T${LINKER_SCRIPT}")

set(C_ASM_FLAGS
    -mcpu=cortex-m4
    -mthumb
    -mfloat-abi=soft
    -DSTM32F411xE
    -DHSE_VALUE=25000000U
)
add_compile_options(${C_ASM_FLAGS})
# Size: vendored C (TinyUSB, BTstack, SDK glue) used to build at CMake's default -O0 with one
# section per object file, so --gc-sections could only drop whole files. C/ASM only: Swift is
# compiled by its own custom command with its own flags.
add_compile_options("$<$<COMPILE_LANGUAGE:C,ASM>:-Os;-ffunction-sections;-fdata-sections>")
# newlib-nano: smaller printf/malloc/reent. Compile and link both, so C sees nano's newlib.h.
# (No %f/%lld in newlib printf; nothing on these ports uses either.)
add_compile_options("$<$<COMPILE_LANGUAGE:C,ASM>:--specs=nano.specs>")
# --specs=nosys.specs: newlib's always-fails syscall stubs (_exit/_sbrk/
# _write/_read/_close/_lseek/_kill/_getpid/_fstat/_isatty). Needed once any
# libc object pulls in __libc_init_array's transitive dependents — found via
# a real link error during Task 1 (posix_memalign/_init still need their own
# stubs, see platform_glue.c, since neither is part of nosys's syscall set).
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

# swiftc's bundled ClangImporter has no idea where arm-none-eabi-gcc's own
# newlib headers live. Same fix ports/nrf52840/CMakeLists.txt already needed
# (see that file's own comment for the full story) — ask the real compiler
# directly via `-E -Wp,-v` on an empty source, which dumps its exact system
# include search path to stderr.
execute_process(
    COMMAND ${CMAKE_C_COMPILER} ${C_ASM_FLAGS} -E -Wp,-v -xc /dev/null
    ERROR_VARIABLE _stm32f4_gcc_include_dump
    OUTPUT_QUIET
)
string(REGEX MATCH "search starts here:\n(.*)\nEnd of search list" _stm32f4_gcc_include_match "${_stm32f4_gcc_include_dump}")
string(REGEX REPLACE "\n" ";" _stm32f4_gcc_include_lines "${CMAKE_MATCH_1}")
set(STM32F4_GCC_XCC_INCLUDES "")
foreach(_line ${_stm32f4_gcc_include_lines})
    string(STRIP "${_line}" _dir)
    if(_dir)
        list(APPEND STM32F4_GCC_XCC_INCLUDES "-Xcc" "-I${_dir}")
    endif()
endforeach()
if(NOT STM32F4_GCC_XCC_INCLUDES)
    message(FATAL_ERROR "Failed to determine arm-none-eabi-gcc's system include search path. Command output:\n${_stm32f4_gcc_include_dump}")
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
            -DSMK_TARGET_STM32F4
            ${SMK_LATENCY_TRACE_DEF}
            ${SMK_OPTION_DEFS}
            -DSMK_BOARD_STM32F4_BLACKPILL
            -import-objc-header "${CMAKE_CURRENT_SOURCE_DIR}/BridgingHeader.h"
            -wmo
            # One section per function, so the -Wl,--gc-sections link can
            # strip unused Swift (SMKCore compiles in whole, flat).
            -Xfrontend -function-sections
            -Xcc -mfloat-abi=soft
            -Xcc -mcpu=cortex-m4
            -Xcc -mthumb
            ${STM32F4_GCC_XCC_INCLUDES}
            ${smk_mmio_flags}
            -emit-object
            -o "${swift_obj}"
            ${swift_srcs}
    DEPENDS ${swift_srcs} "${CMAKE_CURRENT_SOURCE_DIR}/BridgingHeader.h"
    COMMENT "Compiling SMK Swift sources (STM32F4)..."
    VERBATIM
)

set(c_srcs
    platform/platform_glue.c
    # Shared across all TinyUSB/Embedded-Swift ports — see ports/common/
    ../common/usb_descriptors.c
    ../common/embedded_swift_glue.c
)

add_executable(smk_stm32f4
    "${CMSIS_F4_GCC}/startup_stm32f411xe.s"
    "${CMSIS_F4_TEMPLATES}/system_stm32f4xx.c"
    ${c_srcs}
    "${swift_obj}"
)
target_include_directories(smk_stm32f4 PRIVATE "${CMSIS_F4_INCLUDE}" "${CMSIS_CORE_INCLUDE}")

# ---------------------------------------------------------------------------
# TinyUSB (device stack, HID class, dwc2 OTG_FS driver) — the "wired" USB
# HID transport, glued from Swift (UsbHid.swift above) per this project's
# Swift-first preference; usb_descriptors.c stays C (macro-computed
# descriptor byte tables — see that file's header comment).
# ---------------------------------------------------------------------------
target_include_directories(smk_stm32f4 PRIVATE
    "${TINYUSB_PATH}/src"
    platform
)
target_sources(smk_stm32f4 PRIVATE
    "${TINYUSB_PATH}/src/tusb.c"
    "${TINYUSB_PATH}/src/common/tusb_fifo.c"
    "${TINYUSB_PATH}/src/device/usbd.c"
    "${TINYUSB_PATH}/src/class/hid/hid_device.c"
    "${TINYUSB_PATH}/src/portable/synopsys/dwc2/dcd_dwc2.c"
    "${TINYUSB_PATH}/src/portable/synopsys/dwc2/dwc2_common.c"
)

add_custom_command(TARGET smk_stm32f4 POST_BUILD
    COMMAND arm-none-eabi-objcopy -O binary --gap-fill 0xFF $<TARGET_FILE:smk_stm32f4> smk_stm32f4.bin
    COMMENT "Generating smk_stm32f4.bin"
)
