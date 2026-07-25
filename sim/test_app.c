/*
 * test_app.c — end-to-end self-checking application for the KRV32 SoC.
 *
 * Loaded by the bootloader at 0x1000_0000 via the 'L' command (driven by
 * sim/tb_soc.sv). Runs a battery of checks and prints:
 *     "KRV32-PASS"   on success
 *     "KRV32-FAIL <n>" with a unique failure code <n> on the first failure
 *
 * Checks:
 *   20s  mul/div/rem corner cases (incl. MULH/MULHU/MULHSU via 64-bit mul,
 *        div-by-zero, 0x80000000/-1 overflow)
 *   40s  memory: .data init, .bss zeroing, byte/half/word store+load,
 *        byte-lane writes, sign extension
 *   60s  function-call chain (10 args -> stack passing) + recursion fib(10)
 *   70s  GPIO: DIR=0x0F, OUT=0x5 (TB watches the pins), IN == 0xA5
 *   80s  mcycle CSR monotonicity
 *
 * All test inputs are volatile so nothing is constant-folded: the mul/div/
 * load/store instructions really execute on the core.
 */

#include "hal.h"
#include <stdint.h>

static int fail(int code)
{
    printf("KRV32-FAIL %d\n", code);
    return code;
}

/* ---------------- printf check ---------------- */
static void check_printf(void)
{
    /* This exact line is matched by the testbench ("abcd:str:Z"). */
    printf("VAL:%d:%u:%x:%s:%c\n", -1234, 4000000000u, 0xABCDu, "str", 'Z');
}

/* ---------------- mul/div checks ---------------- */
static int check_muldiv(void)
{
    volatile int32_t  a = 7, b = 6;
    volatile int32_t  c = -13, d = 5;
    volatile int32_t  n100 = 100, nn100 = -100, seven = 7, nseven = -7;
    volatile int32_t  one = 1, zero = 0;
    volatile int32_t  minint = (int32_t)0x80000000u, neg1 = -1;
    volatile int32_t  x1 = 0x12345678, y1 = (int32_t)0xFEDCBA98u;
    volatile uint32_t u2 = 0xDEADBEEFu, v2 = 0x12345678u;
    volatile int32_t  s3 = (int32_t)0x80000001u;
    volatile uint32_t u3 = 0x7FFFFFFFu;
    int32_t  q, r;
    int64_t  p1, p3;
    uint64_t p2;

    if (a * b != 42)                return fail(20);
    if (c * d != -65)               return fail(21);

    /* 64-bit multiplies exercise MULH / MULHU / MULHSU */
    p1 = (int64_t)x1 * (int64_t)y1;
    if ((uint64_t)p1 != 0xFFEB499235068740ull) return fail(22);
    p2 = (uint64_t)u2 * (uint64_t)v2;
    if (p2 != 0x0FD5BDEE5621CA08ull)           return fail(23);
    p3 = (int64_t)s3 * (int64_t)u3;            /* -2147483647 * 2147483647 */
    if ((uint64_t)p3 != 0xC0000000FFFFFFFFull) return fail(24);

    q = n100 / seven;  r = n100 % seven;
    if (q != 14 || r != 2)          return fail(25);
    q = nn100 / seven; r = nn100 % seven;
    if (q != -14 || r != -2)        return fail(26);
    q = n100 / nseven; r = n100 % nseven;
    if (q != -14 || r != 2)         return fail(27);
    q = nn100 / nseven; r = nn100 % nseven;
    if (q != 14 || r != -2)         return fail(28);

    /* divide by zero: quotient = -1 (all ones), remainder = dividend */
    q = one / zero;    r = one % zero;
    if (q != -1 || r != 1)          return fail(29);
    q = nn100 / zero;  r = nn100 % zero;
    if (q != -1 || r != -100)       return fail(30);

    /* signed overflow: 0x80000000 / -1 = 0x80000000, rem 0 */
    q = minint / neg1; r = minint % neg1;
    if (q != minint || r != 0)      return fail(31);

    /* unsigned div/rem */
    {
        volatile uint32_t big = 0xFFFFFFF0u, small = 3u;
        uint32_t uq = big / small, ur = big % small;
        if (uq != 0x55555550u || ur != 0u) return fail(32);
    }
    return 0;
}

/* ---------------- memory checks ---------------- */
static uint32_t data_arr[4] = { 0x11223344u, 0xAABBCCDDu, 0x00000001u, 0x80000000u };
static uint8_t  bss_b[8];
static uint16_t bss_h[8];
static uint32_t bss_w[8];

static int check_memory(void)
{
    uint32_t i;
    volatile int8_t  *sb;
    volatile int16_t *sh;

    /* .data must be initialized from the image */
    if (data_arr[0] != 0x11223344u || data_arr[1] != 0xAABBCCDDu ||
        data_arr[2] != 0x00000001u || data_arr[3] != 0x80000000u)
        return fail(40);

    /* .bss must start zeroed */
    for (i = 0; i < 8; i++) {
        if (bss_b[i] != 0 || bss_h[i] != 0 || bss_w[i] != 0)
            return fail(41);
    }

    /* byte/half/word store + load round trip */
    for (i = 0; i < 8; i++) {
        bss_b[i] = (uint8_t)(0x80u + i);
        bss_h[i] = (uint16_t)(0xBEEFu + i);
        bss_w[i] = 0xDEAD0000u + i;
    }
    for (i = 0; i < 8; i++) {
        if (bss_b[i] != (uint8_t)(0x80u + i))    return fail(42);
        if (bss_h[i] != (uint16_t)(0xBEEFu + i)) return fail(43);
        if (bss_w[i] != 0xDEAD0000u + i)         return fail(44);
    }

    /* sign extension on loads */
    sb = (volatile int8_t *)&bss_b[0];       /* 0x80 -> -128 */
    if ((int32_t)*sb != -128) return fail(45);
    sh = (volatile int16_t *)&bss_h[0];      /* 0xBEEF -> -16657 */
    if ((int32_t)*sh != -16657) return fail(46);

    /* byte-lane write must not disturb other lanes */
    bss_w[1] = 0xAABBCCDDu;
    ((volatile uint8_t *)&bss_w[1])[1] = 0x11u;   /* byte 1 of bss_w[1] */
    if (bss_w[1] != 0xAABB11DDu) return fail(47);
    bss_w[2] = 0xDEAD0002u;
    ((volatile uint16_t *)&bss_w[2])[0] = 0x2233u; /* half 0 of bss_w[2] */
    if (bss_w[2] != 0xDEAD2233u) return fail(48);

    /* stack array (sp-relative addressing) */
    {
        uint8_t st[16];
        for (i = 0; i < 16; i++) st[i] = (uint8_t)(i * 3u);
        for (i = 0; i < 16; i++) if (st[i] != (uint8_t)(i * 3u)) return fail(49);
    }
    return 0;
}

/* ---------------- call-chain + recursion checks ---------------- */
/* 10 arguments: a0-a7 in registers, the rest on the stack. */
static int chain10(int a, int b, int c, int d, int e,
                   int f, int g, int h, int i, int j)
{
    return a + 2*b + 3*c + 4*d + 5*e + 6*f + 7*g + 8*h + 9*i + 10*j;
}

static int chain_mid(int x)
{
    return chain10(x, x+1, x+2, x+3, x+4, x+5, x+6, x+7, x+8, x+9);
}

static int fib(int n)
{
    if (n < 2) return n;
    return fib(n - 1) + fib(n - 2);
}

static int check_calls(void)
{
    /* sum_{k=1..10} k*k = 385 */
    if (chain_mid(1) != 385) return fail(60);
    if (fib(10) != 55)       return fail(61);
    return 0;
}

/* ---------------- GPIO checks ---------------- */
static int check_gpio(void)
{
    gpio_dir(0x0F);                 /* low nibble outputs */
    gpio_write(0x05);               /* gpio_out[3:0] = 4'b0101 (TB watches) */
    if (gpio_get_dir() != 0x0Fu)    return fail(70);
    if (gpio_read_out() != 0x05u)   return fail(71);
    delay_cycles(200);              /* let the IN synchronizer settle */
    if (gpio_read() != 0xA5u)       return fail(72);   /* TB drives gpio_in */
    printf("GPIO:OUT=05 IN=A5\n");
    return 0;
}

/* ---------------- mcycle CSR check ---------------- */
static int check_mcycle(void)
{
    uint32_t c0 = cycle_count();
    uint32_t c1;
    delay_cycles(100);
    c1 = cycle_count();
    if (c1 <= c0)              return fail(80);
    if ((c1 - c0) < 100u)      return fail(81);
    printf("MCYCLE:%u\n", (unsigned int)(c1 - c0));
    return 0;
}

int main(void)
{
    int rc;

    printf("APP START\n");

    check_printf();
    if ((rc = check_muldiv())  != 0) return rc;
    if ((rc = check_memory())  != 0) return rc;
    if ((rc = check_calls())   != 0) return rc;
    if ((rc = check_gpio())    != 0) return rc;
    if ((rc = check_mcycle())  != 0) return rc;

    printf("KRV32-PASS\n");
    return 0;
}
