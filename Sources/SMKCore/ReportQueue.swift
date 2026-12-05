/// Small FIFO of keyboard reports for transports that deliver at most one
/// report per connection event (BTstack HID-over-GATT). Two reports inside
/// one interval used to collapse into the later one, so a short tap could
/// vanish. Fixed capacity, no heap. When full, the OLDEST entry is dropped,
/// so the newest report -- the keyboard's final state, typically the
/// release-to-empty -- is always kept.
struct ReportQueue {
    static let capacity = 8
    private var slots: InlineArray<8, HIDReport> = .init(repeating: HIDReport())
    private var head = 0
    private(set) var count = 0

    init() {}

    var isEmpty: Bool { count == 0 }

    mutating func push(_ report: HIDReport) {
        if count == Self.capacity {
            head = (head + 1) % Self.capacity
            count -= 1
        }
        slots[(head + count) % Self.capacity] = report
        count += 1
    }

    mutating func pop() -> HIDReport? {
        guard count > 0 else { return nil }
        let r = slots[head]
        head = (head + 1) % Self.capacity
        count -= 1
        return r
    }

    mutating func removeAll() {
        head = 0
        count = 0
    }
}
