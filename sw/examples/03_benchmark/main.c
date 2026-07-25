/*
 * 03_benchmark — RV32IM multiply/divide mix benchmark.
 *
 * Runs ITERS iterations of an LCG + mul/div/mod mix and reports elapsed
 * mcycle cycles, retired instructions (minstret), and an average CPI
 * estimate (printed as an integer fraction: "CPI ~ a.bb").
 */
#include "hal.h"

#define ITERS 100u

int main(void)
{
    volatile uint32_t acc = 0;      /* volatile: results must not be elided */
    uint32_t a = 123456789u;
    uint32_t b = 98765u;

    uint32_t c0 = cycle_count();
    uint32_t r0 = instret_count();

    for (uint32_t i = 0; i < ITERS; i++) {
        a = a * 1103515245u + 12345u;   /* MUL + ADD          */
        acc += a / b;                   /* DIV (32-cycle)     */
        acc ^= a % b;                   /* REM                */
        b = (b ^ (b << 3)) | 1u;        /* keep b odd/nonzero */
        if (b == 0u) {
            b = 7u;
        }
    }

    uint32_t r1 = instret_count();
    uint32_t c1 = cycle_count();

    uint32_t cycles = c1 - c0;
    uint32_t insts  = r1 - r0;
    uint32_t cpi_x100 = insts ? (cycles * 100u) / insts : 0u;

    printf("03_benchmark: RV32IM mul/div mix\n");
    printf("iterations   = %u\n", ITERS);
    printf("acc          = %u\n", acc);
    printf("cycles       = %u\n", cycles);
    printf("instructions = %u\n", insts);
    printf("cycles/iter  = %u\n", cycles / ITERS);
    printf("CPI ~ %u.", cpi_x100 / 100u);
    {
        uint32_t frac = cpi_x100 % 100u;
        if (frac < 10u) {
            uart_putc('0');
        }
        printf("%u\n", frac);
    }
    printf("03_benchmark: done\n");
    return 0;
}
