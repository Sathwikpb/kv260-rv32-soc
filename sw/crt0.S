/*
 * crt0.S — C runtime startup for KRV32 applications (linked at 0x1000_0000).
 *
 * Entered by the bootloader jumping to 0x1000_0000 (the start of this file,
 * guaranteed by link.ld placing .text.start first and ENTRY(_start)).
 *
 *   1. sp  = 0x1000_F000 (stack top per SPEC)
 *   2. gp  = __global_pointer$ (from link.ld; harmless with -msmall-data-limit=0)
 *   3. copy .data initializers (_sidata -> _sdata.._edata; for a flat RAM
 *      image LMA == VMA, so this is a same-address copy, i.e. a safe no-op)
 *   4. zero .bss (_sbss.._ebss)
 *   5. call main
 *   6. on return: print "\r\n[EXIT]\r\n" on the UART, then jump to 0x0 to
 *      re-enter the bootloader (which reprints the banner and waits for
 *      the next command).
 *
 * Symbol names (_sdata/_edata/_sbss/_ebss/_sidata/__global_pointer$) must
 * match sw/link.ld exactly.
 */

    .section .text.start, "ax", @progbits
    .globl _start
    .type  _start, @function
_start:
    li      sp, 0x1000F000          # stack top (main RAM 64KB @ 0x1000_0000)

    .option push
    .option norelax                 # gp not yet valid; don't relax the la
    la      gp, __global_pointer$
    .option pop

    /* ---- copy .data initializers ---- */
    la      a0, _sidata             # source (load address)
    la      a1, _sdata              # destination start
    la      a2, _edata              # destination end
1:
    bgeu    a1, a2, 2f
    lw      t0, 0(a0)
    sw      t0, 0(a1)
    addi    a0, a0, 4
    addi    a1, a1, 4
    j       1b
2:
    /* ---- zero .bss ---- */
    la      a0, _sbss
    la      a1, _ebss
3:
    bgeu    a0, a1, 4f
    sw      zero, 0(a0)
    addi    a0, a0, 4
    j       3b
4:
    /* ---- run the application ---- */
    call    main

    /* ---- main returned: print exit marker on UART @ 0x4000_0000 ---- */
    la      a0, .Lexit_msg
5:
    lbu     t1, 0(a0)
    beqz    t1, 6f
    li      t2, 0x40000000          # UART base
7:
    lw      t3, 8(t2)               # STATUS
    andi    t3, t3, 2               # bit1 = tx_busy
    bnez    t3, 7b
    sw      t1, 0(t2)               # TXDATA
    addi    a0, a0, 1
    j       5b
6:
    /* ---- back to the bootloader (reset vector) ---- */
    li      t0, 0
    jalr    zero, 0(t0)             # PC = 0 -> boot ROM reprints banner

    .size _start, . - _start

    .section .rodata
.Lexit_msg:
    .asciz "\r\n[EXIT]\r\n"

    .section .note.GNU-stack,"",@progbits
