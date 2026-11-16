// A way to deliver a HID keyboard report to the host.
//
// Existential (`any HIDTransport`) needs Swift 6.4 Embedded. Each target
// defines `makeBleTransport()` and `makeWiredTransport()` exactly once, picked
// at build time by which files it compiles:
//   - BLE, NimBLE (ESP32-C6):     Sources/smk/BleHelper.swift
//   - BLE, BTstack (pico_w, pico2_w, smk_kbd_rp2040, nrf52840, stm32wb):
//                                 ports/common/BleHidGatt.swift
//   - no BLE (pico, pico2, samd21, stm32f4): `nil` — ports/rp2040/BleHidPicoW.swift
//                                 (#else branch) and ports/{samd21,stm32f4}/UsbHid.swift
//   - wired, CH9350 UART (ESP32-C6): Sources/smk/WiredHidUart.swift
//   - wired, TinyUSB (every ARM port): ports/<port>/UsbHid.swift

protocol HIDTransport {
    func send(_ report: borrowing HIDReport)
}

struct TransportRouter {
    var ble: (any HIDTransport)?
    var wired: (any HIDTransport)?

    func send(_ report: borrowing HIDReport, mode: ConnectionMode) {
        switch mode {
        case .bluetooth: ble?.send(report)
        case .wired: wired?.send(report)
        }
    }
}
