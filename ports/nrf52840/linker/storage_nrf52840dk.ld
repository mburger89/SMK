/*
 * Extra linker script for nrf52840dk (passed with -T after the board script):
 * reserves the top 16 KB of the 1 MB flash for persistent storage and checks
 * that code never grows into it. Symbols and ASSERT only, no SECTIONS: the
 * vendored SDK script (nrf52840_xxaa.ld / nrf_common.ld) is not edited, so its
 * MEMORY stays at LENGTH 0x100000 and the ASSERT is what keeps code out.
 *
 *   0xFC000-0xFCFFF  bond erase journal  __smk_bond_journal_start/end
 *                    (crash-safe bank erases, FlashBankPair's BondEraseJournal)
 *   0xFD000-0xFDFFF  bond bank 0   __smk_bond_store_start
 *   0xFE000-0xFEFFF  bond bank 1   __smk_bond_store_end = keymap start - 0
 *   0xFF000-0xFFFFF  keymap store  __smk_keymap_store_start/end
 *
 * The dk has no bootloader/MBR; UICR is a separate region (0x10001000). The
 * Swift backend (ports/nrf52840/FlashBackend.swift) re-checks these against
 * its own window at init and disables itself on a mismatch.
 * Design: docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.1, 4.6.
 */
__smk_bond_journal_start = 0x000FC000;
__smk_bond_journal_end = 0x000FD000;
__smk_bond_store_start = 0x000FD000;
__smk_bond_store_end = 0x000FF000;
__smk_keymap_store_start = 0x000FF000;
__smk_keymap_store_end = 0x00100000;

/* __etext is the end of .text and .data_rel_ro_flash, i.e. where the .data load image starts. */
ASSERT(__etext + SIZEOF(.data) <= __smk_bond_journal_start,
       "flash image (code + .data load image) overlaps the bond journal/bond/keymap storage at 0xFC000")
