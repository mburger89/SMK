// SK6812MINI-E chain driver (PIO-based), the RM2 boards (smk_kbd_rp2040 and
// ortho60_rp2040) only —
// Swift port of the former ports/rp2040/platform/led_strip_driver.c.
// State-machine claiming/program-loading stays in ws2812_pio_shim.c (see
// that file's header comment for why); everything else — pixel buffer
// management, the GRB packing, the FIFO push loop, board config — is
// Swift.

@_extern(c, "smk_ws2812_pio_start")
func smk_ws2812_pio_start(_ gpioNum: UInt32, _ outPio: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ outSm: UnsafeMutablePointer<UInt32>) -> Int32

// pio_sm_put_blocking itself is `static inline` in hardware/pio.h with no
// non-static instantiation anywhere in the pico-sdk, so it is not a
// linkable C symbol an `@_extern(c, ...)` declaration could bind to
// directly (verified against ~/pico-sdk/src/rp2_common/hardware_pio/
// include/hardware/pio.h and pio.c — same unlinkable-inline trap flagged
// in Tasks 8/9's reviews). ws2812_pio_shim.c's smk_ws2812_put_blocking is
// a real, exported wrapper around it.
@_extern(c, "smk_ws2812_put_blocking")
func smk_ws2812_put_blocking(_ pio: UnsafeMutableRawPointer?, _ sm: UInt32, _ data: UInt32)

// sleep_us (pico/time.h) is a real non-static, exported symbol (defined in
// pico-sdk's src/common/pico_time/time.c) — confirmed linkable directly.
@_extern(c, "sleep_us")
func sleep_us(_ us: UInt64)

private let ledStripMaxLeds = 60 // ROWS*COLS of both RM2 boards

// Per-channel brightness cap, intended to keep a full-white chain within the
// board's power budget (pending the LED-current hardware check). 25 % (64 of
// 255) is a starting value. The ESP32-C6 RMT driver is deliberately not
// capped.
private let smkLedMaxLevel: UInt8 = 64

private var pio: UnsafeMutableRawPointer? = nil
private var sm: UInt32 = 0
// Stays a heap array, unlike the ESP32-C6 RMT driver's InlineArray: it is
// allocated once, on first use at boot, never per frame, and moving its 180
// bytes into .bss would push smk_kbd_rp2040's static RAM past the +2 % size
// budget (it has ~130 bytes left).
private var pixels = [UInt8](repeating: 0, count: ledStripMaxLeds * 3)
private var numLeds = 0
private var ready = false

// ortho60_rp2040 switches the LED rail (VLED) with GPIO18, to save the chain's
// quiescent current (~60 mA for 60 SK6812s) while every LED is dark.
#if SMK_BOARD_ORTHO60_RP2040
private let smkVledEnableGpio: UInt32 = 18
private let smkVledPowerUpDelayUs: UInt32 = 1000 // rail and LEDs up before the first frame
private var vledOn = false
#endif

func led_strip_driver_init(_ gpioNum: Int32, _ requestedNumLeds: Int32) {
    numLeds = smkLedStripClampCount(requestedNumLeds, maxLeds: ledStripMaxLeds)
    for i in 0..<pixels.count { pixels[i] = 0 }

    _ = smk_ws2812_pio_start(UInt32(gpioNum), &pio, &sm)
    ready = true
}

func led_strip_set_pixel(_ index: Int32, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
    guard ready else { return }
    var span = pixels.mutableSpan
    smkLedStripSetPixel(&span, index: index, numLeds: numLeds,
                        r: smkLedScale(r, max: smkLedMaxLevel),
                        g: smkLedScale(g, max: smkLedMaxLevel),
                        b: smkLedScale(b, max: smkLedMaxLevel))
}

func led_strip_refresh() {
    guard ready else { return }
    #if SMK_BOARD_ORTHO60_RP2040
    var lit = false
    for i in 0..<(numLeds * 3) where pixels[i] != 0 { lit = true }
    if !vledOn {
        // A dark frame with the rail off: nothing to show, and no data is
        // driven into unpowered LEDs.
        if !lit { return }
        smk_gpio_put(smkVledEnableGpio, true)
        busy_wait_us_32(smkVledPowerUpDelayUs)
        vledOn = true
    }
    #endif
    for i in 0..<numLeds {
        // ws2812_program_init configured an autopull, left-justified
        // 24-bit OSR shift (rgbw=false), so the packed GRB triplet must
        // be shifted up into the top 24 bits of the 32-bit FIFO word.
        let grb = (UInt32(pixels[i * 3 + 0]) << 16) | (UInt32(pixels[i * 3 + 1]) << 8) | UInt32(pixels[i * 3 + 2])
        smk_ws2812_put_blocking(pio, sm, grb << 8)
    }
    sleep_us(300) // >=280us low period latches the frame on WS2812/SK6812
    #if SMK_BOARD_ORTHO60_RP2040
    // No hold-off: flush only runs when a pixel changes (RGBLighting.refreshIfDirty).
    if !lit {
        smk_gpio_put(smkVledEnableGpio, false)
        vledOn = false
    }
    #endif
}

func led_strip_clear() {
    guard ready else { return }
    for i in 0..<(numLeds * 3) { pixels[i] = 0 }
    led_strip_refresh()
}

// These boards always have real SK6812MINI-E hardware on a fixed pin
// (unlike ESP32-C6's Kconfig-gated version), so RGB is simply always-on.
// GPIO17 = RGB_GPIO in both boards' GPIO maps.
func smk_has_rgb_backlight() -> Int32 { 1 }
func smk_rgb_gpio() -> Int32 { 17 }

// LEDChain conformer over the free led_strip_* functions and the file-private
// globals above (which stay as they are).
struct PIOLEDChain: LEDChain {
    var count: Int { Int(numLeds) }
    mutating func setPixel(_ index: Int, r: UInt8, g: UInt8, b: UInt8) {
        led_strip_set_pixel(Int32(index), r, g, b)
    }
    mutating func flush() { led_strip_refresh() }
    mutating func clear() { led_strip_clear() }
}

// Neither driver's init reports failure (a failed init leaves `ready` false
// and every later call is a no-op), so this never returns nil.
func makeLEDChain(gpio: Int32, count: Int) -> (any LEDChain)? {
    #if SMK_BOARD_ORTHO60_RP2040
    // The LED rail starts off; led_strip_refresh() switches it.
    gpio_init(smkVledEnableGpio)
    smk_gpio_set_dir(smkVledEnableGpio, true)
    smk_gpio_put(smkVledEnableGpio, false)
    #endif
    led_strip_driver_init(gpio, Int32(count))
    return PIOLEDChain()
}
