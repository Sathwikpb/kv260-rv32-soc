/*
 * boot.ld — linker script for the KRV32 boot ROM image.
 *
 * Everything is placed in the 4KB Boot ROM at 0x0000_0000 (read-only in
 * hardware; instruction fetch on port A, rodata reads on port B).
 * The bootloader uses only the stack (top of main RAM) plus registers,
 * so there are intentionally no .data/.bss run-time sections — if any
 * sneak in they are caught by ASSERT below instead of silently landing
 * in read-only memory.
 */

OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY
{
    ROM (rx) : ORIGIN = 0x00000000, LENGTH = 4K
}

SECTIONS
{
    .text : ALIGN(4)
    {
        *(.text.start)      /* _start must be at 0x0 (reset PC) */
        *(.text)
        *(.text.*)
        . = ALIGN(4);
    } > ROM

    .rodata : ALIGN(4)
    {
        *(.rodata)
        *(.rodata.*)
        *(.srodata)         /* empty with -msmall-data-limit=0, kept for safety */
        *(.srodata.*)
        . = ALIGN(4);
    } > ROM

    /* The bootloader must not require writable static storage. */
    .data : ALIGN(4)
    {
        _boot_data_start = .;
        *(.data)
        *(.data.*)
        *(.sdata)
        *(.sdata.*)
        . = ALIGN(4);
        _boot_data_end = .;
    } > ROM

    .bss : ALIGN(4)
    {
        _boot_bss_start = .;
        *(.sbss*)
        *(.bss)
        *(.bss.*)
        *(COMMON)
        . = ALIGN(4);
        _boot_bss_end = .;
    } > ROM

    /DISCARD/ :
    {
        *(.comment)
        *(.note*)
        *(.eh_frame*)
    }

    /* Fail the build if writable static storage ever appears, and keep the
     * whole image inside the 4KB ROM (MEMORY overflow also checks this). */
    ASSERT(_boot_data_start == _boot_data_end, "boot ROM: .data not allowed")
    ASSERT(_boot_bss_start  == _boot_bss_end,  "boot ROM: .bss not allowed")
    ASSERT(. <= 0x1000, "boot ROM: image exceeds 4KB")
}
