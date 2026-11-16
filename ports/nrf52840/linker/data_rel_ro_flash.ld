/*
 * Extra linker script (passed with -T BEFORE the board main script) that
 * keeps .data.rel.ro in flash. Swift emits type metadata / value-witness tables
 * there. This is a static link with no dynamic loader, so the content is final
 * at link time; the vendored nRF5 SDK nrf_common.ld would otherwise swallow it
 * into .data via *(.data*) and copy it into RAM at boot. We cannot edit the SDK
 * script, so INSERT a flash-resident section ahead of .data's load address
 * (__etext), i.e. after .text.
 */
SECTIONS
{
    .data_rel_ro_flash (READONLY) : ALIGN(4)
    {
        *(.data.rel.ro .data.rel.ro.*)
        . = ALIGN(4);
    } > FLASH
}
INSERT AFTER .text;
