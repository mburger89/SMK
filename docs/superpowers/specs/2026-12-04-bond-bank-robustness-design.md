# Bond-bank robustness (stm32wb, nrf52840dk)

Status: approved 2026-12-04. Closes two "known gaps" in `docs/superpowers/notes/follow-ups.md`.
Build-only; hardware checks follow the storage design's H3/H4.

## Why

BTstack's `btstack_tlv_flash_bank_erase_bank` (`~/btstack/platform/embedded/btstack_tlv_flash_bank.c:259`)
skips the erase whenever the target bank already reads blank. Both gaps come from that check.

- **A (stm32wb).** After a migration, the old bank is the dirty spare. The next migration has
  to erase it at runtime, usually during pairing (a connection is up), and with a connection up
  CPU2 may refuse the erase. `hal_flash_bank` erase returns void, so BTstack cannot tell and the
  bonds revert. Today only the boot-time spare erase keeps the spare blank, so a second migration
  in one boot hits this.
- **B (nrf52840dk).** A power loss during an nRF partial-erase sequence can leave a page that
  reads 0xFF but is under-erased. BTstack trusts the blank read and programs into it.

## Approaches

- A: idle-time spare erase (chosen); leave documented (rejected).
- B: an erase journal page (chosen); a BTstack TLV tag as the journal (rejected: cannot cover
  erases BTstack makes from inside its own migration, and re-enters the TLV); leave documented
  (rejected).

## A: idle-time spare erase (stm32wb and nrf52840dk, shared code)

- `ports/common/smk_btstack_tlv.c` exposes `int smk_btstack_tlv_current_bank(void)`
  (`smk_tlv_context.current_bank`, -1 when the none-TLV is installed or no bank is valid).
- `ports/common/BleHidGatt.swift` exposes `@c func smk_ble_connected() -> Int32` (its `conHandle`
  is valid). Note: `conHandle` is set on input-report enable; if a connection-complete event is a
  better signal, use the HCI LE connection-complete event instead and say so.
- `ports/common/BtstackFlashBank.swift` adds `@c func smk_bond_maintain()`, called once per
  `smk_platform_poll()` on stm32wb (only when `SMK_HAS_REAL_BLE_HID_WB`) and nrf52840dk (not
  feather). It does nothing unless `current_bank` (0/1) differs from the bank whose spare was last
  cleaned. Then, only while `smk_ble_connected() == 0`, it runs `eraseIfNotBlank(1 - current)`.
  On success it records `current` as cleaned. On failure it backs off 10 s (`smk_now_ms()`,
  wrap-safe) before retrying. The boot path (`smk_bond_erase_spare_bank`) records its bank as
  cleaned when it succeeds.
- It runs from the main loop, outside any BTstack callback, so BTstack is never re-entered.
  Cost: a one-off main-loop stall per migration (about 25 ms on stm32wb, about 0.25 s of
  timeslots on the dk), only while no BLE connection is up. Document this.

## B: erase journal (nrf52840dk only, generic code)

- One extra 4 KB page at `0xFC000` (`__smk_bond_journal_start/end` in
  `ports/nrf52840/linker/storage_nrf52840dk.ld`; the image ASSERT moves down to it). The gate's
  documented-address check gets `__smk_bond_journal_start = 0xFC000` on nrf52840dk.
- `FlashBankPair` takes an optional journal backend (same `FlashBackend` protocol, one erase
  unit). A port opts in by returning one from `PlatformFlashBackend.bondJournalRegion()`:
  nrf52840dk returns it, stm32wb returns nil (its double words are write-once under ECC, and the
  ECC scrub already handles its torn writes; out of scope).
- Record layout: slot k = two program units at `k * 2 * programUnit`. Unit 0 = "started"
  (a magic plus the bank number), unit 1 = "done" (a magic). The next slot is the first whose
  unit 0 is blank. On nRF (4-byte units) a page holds 512 slots.
- Every bank erase through `FlashBankPair` (BTstack's vtable `erase`, `eraseIfNotBlank`, the
  boot and idle spare erases) becomes: write "started", erase the bank, and on success write
  "done", before returning to the caller. BTstack therefore writes nothing to that bank before
  "done" is on flash.
- Recovery runs AFTER BTstack's TLV init, from `smk_bond_erase_spare_bank` (right after init, with
  `currentBank = 1 - spare`), not before it. Reason: if the erase succeeded but the "done" write failed
  (an MPSL timeslot deadline), BTstack migrated into that bank, so it holds the live bonds; recovering
  before init would erase them. If the pending bank is BTstack's current bank, do not erase: close the
  record with a fresh started+done slot. If it is the other bank (or current is not 0/1), re-erase it
  (journaled); that bank received no BTstack data. Accepted residual: on a first boot with no valid bank,
  a torn erase of bank 0 can become current (needs a power loss during BTstack's own bank-0 init erase of
  a non-blank page).
- When the journal is full, erase the journal page (unjournaled) and start at slot 0. Records
  that fail their magic are ignored. Accepted residual: a power loss during that journal-page
  erase, about once per 512 bank erases.
- A torn or garbage journal costs at most one extra bank erase, never a missed one, unless that
  journal erase itself is interrupted.

## Verification

- Host tests (`Tests/SMKCoreTests`, `NorFlashFake`):
  - Journal slot math and recovery.
  - Wrap of a full journal.
  - A power-loss sweep over a journaled erase. The fake must be able to model "interrupted erase
    reads blank"; extend it if it can't.
  - A test that an interrupted erase is redone at the next init.
  - The idle-erase decision as a pure function (current bank, last cleaned, connected,
    now/backoff), so it is host-testable.
- Gate: `--only nrf52840dk,feather_nrf52840,stm32wb --check-polls`, then a full gate run for the
  size row.

## Left to the builder

Names, file placement inside the listed files, and the exact magic values.
