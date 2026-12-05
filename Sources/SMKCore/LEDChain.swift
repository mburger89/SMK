// A chain of addressable RGB LEDs (SK6812MINI-E) that RGBLighting drives.
//
// Existential (`any LEDChain`) needs Swift 6.4 Embedded. Only the two targets
// that have an RGB driver define `makeLEDChain(gpio:count:)`, once each:
//   - RMT (ESP32-C6):          Sources/smk/LedStripDriverRMT.swift (RMTLEDChain)
//   - PIO (smk_kbd_rp2040):    ports/rp2040/LedStripDriverPIO.swift (PIOLEDChain)

protocol LEDChain {
    var count: Int { get }
    mutating func setPixel(_ index: Int, r: UInt8, g: UInt8, b: UInt8)
    mutating func flush()
    mutating func clear()
}
