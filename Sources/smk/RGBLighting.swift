// Per-key RGB backlighting over an SK6812MINI-E chain.
//
// Opt-in on ESP32-C6 (stock smk_kbd PCB has no addressable LED chain — only
// a single fixed charge-status LED — so there's nothing to drive unless
// you've wired one up yourself; guarded by -DSMK_RGB_AVAILABLE in
// main/CMakeLists.txt, instantiated at runtime only if `idf.py menuconfig`
// -> SMK_HAS_RGB_BACKLIGHT is enabled, see Main.swift). Compiled in
// unconditionally (hardware always present) for the two RM2 boards
// (smk_kbd_rp2040, ortho60_rp2040) — see ports/rp2040/CMakeLists.txt. nRF52840 doesn't include this file.
//
// If you wire one up: the chain is assumed wired serpentine/boustrophedon,
// not raster — ledChainIndex below must mirror however you actually wired
// it (or your PCB generator's led_chain_index(), if you have one). Even
// rows run col 0->COLS-1, odd rows run COLS-1->0, so chain-adjacent LEDs
// stay physically adjacent. Getting this wrong doesn't break compilation or
// scanning — it just lights the wrong LED under the wrong key, silently.

// The chain itself comes in as `any LEDChain` (Sources/SMKCore/LEDChain.swift),
// built by the target's makeLEDChain(gpio:count:): RMTLEDChain in
// LedStripDriverRMT.swift on ESP32-C6, PIOLEDChain in
// ports/rp2040/LedStripDriverPIO.swift on smk_kbd_rp2040 and ortho60_rp2040. Both wrap that
// file's same-module led_strip_* functions.

struct RGBLighting {
    let rowCount: Int
    let colCount: Int
    private var chain: any LEDChain
    private var dirty = false

    init(chain: any LEDChain, rowCount: Int, colCount: Int) {
        self.rowCount = rowCount
        self.colCount = colCount
        self.chain = chain
        self.chain.clear()
    }

    mutating func setKey(row: Int, col: Int, r: UInt8, g: UInt8, b: UInt8) {
        guard row >= 0, row < rowCount, col >= 0, col < colCount else { return }
        let idx = ledChainIndex(row: row, col: col, colCount: colCount)
        chain.setPixel(idx, r: r, g: g, b: b)
        dirty = true
    }

    mutating func refreshIfDirty() {
        if dirty {
            chain.flush()
            dirty = false
        }
    }

    mutating func clearAll() {
        chain.clear()
        dirty = false
    }
}
