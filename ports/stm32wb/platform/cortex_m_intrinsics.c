// Non-inline wrappers for the Cortex-M core intrinsics
// ports/stm32wb/*.swift need but Embedded Swift cannot express.
// (MMIO itself is not here: register access goes through swift-mmio, whose
// read()/write/modify are volatile — see CLAUDE.md.)
//
// Why this file exists: Swift has no inline assembly and no equivalent of
// CMSIS's `__disable_irq()` / `__get_PRIMASK()` / `__set_PRIMASK()` /
// `__SEV()` / `__WFE()`, all of which are `__STATIC_INLINE` functions built
// on `asm volatile` in cmsis_gcc.h — there is no real symbol for
// `@_extern(c, ...)` to bind to. This is the exact same problem (and the
// exact same solution) as ports/rp2040/platform/flash_irq_wrappers.c, which
// wraps pico-sdk's `static inline` interrupt-disable functions for
// ports/rp2040/FlashBackend.swift, and ports/rp2040/platform/gpio_init_wrappers.c.
//
// The mailbox itself (every register access, both IRQ vectors) is Swift
// (ports/stm32wb/WbMailbox.swift); this file is as small as that allows.

#include <stdint.h>
#include "stm32wbxx.h"

// PRIMASK critical section: around the mailbox's read-modify-writes and queue
// moves shared with the IPCC interrupts, around one flash unit
// (FlashBackend.swift), and BTstack's hal_cpu_disable_irqs.
uint32_t smk_irq_disable_save(void) {
    uint32_t primask = __get_PRIMASK();
    __disable_irq();
    return primask;
}

void smk_irq_restore(uint32_t primask) {
    __set_PRIMASK(primask);
}

// Send-event / wait-for-event pair of the CPU2 boot step: __SEV() sets this
// CPU's event flag and signals the other core; the following __WFE() consumes
// the local flag so a later WFE does not fall straight through.
void smk_cpu_sev(void) {
    __SEV();
}

void smk_cpu_wfe(void) {
    __WFE();
}

// Instruction synchronization barrier: orders the two stores of a flash
// double-word program (FlashBackend.swift) and acts as a compiler barrier
// between plain memory-mapped flash reads and the ECC-error flag check.
void smk_isb(void) {
    __ISB();
}

// Data memory barrier for the CPU1/CPU2 mailbox (WbMailbox.swift): orders
// shared-buffer accesses against the IPCC channel flags. The memory clobber
// also stops the compiler reordering across it.
void smk_dmb(void) {
    __asm volatile("dmb" ::: "memory");
}
