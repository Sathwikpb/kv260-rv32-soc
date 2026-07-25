/*
 * hal.c — hardware abstraction layer for the KRV32 SoC.
 * Freestanding (-ffreestanding -nostdlib): no libc calls anywhere.
 * See hal.h for the register contract (SPEC.md section 2).
 */

#include "hal.h"
#include <stdarg.h>

/* ------------------------------------------------------------------ */
/* MMIO registers                                                      */
/* ------------------------------------------------------------------ */
#define UART_BASE       0x40000000u
#define UART_TXDATA     (*(volatile uint32_t *)(UART_BASE + 0x00u))
#define UART_RXDATA     (*(volatile uint32_t *)(UART_BASE + 0x04u))
#define UART_STATUS     (*(volatile uint32_t *)(UART_BASE + 0x08u))
#define UART_BAUDDIV    (*(volatile uint32_t *)(UART_BASE + 0x0Cu))
#define UART_ST_RX_VALID  0x1u
#define UART_ST_TX_BUSY   0x2u

#define GPIO_BASE       0x40001000u
#define GPIO_OUT        (*(volatile uint32_t *)(GPIO_BASE + 0x00u))
#define GPIO_IN         (*(volatile uint32_t *)(GPIO_BASE + 0x04u))
#define GPIO_DIR        (*(volatile uint32_t *)(GPIO_BASE + 0x08u))

/* ------------------------------------------------------------------ */
/* UART                                                                */
/* ------------------------------------------------------------------ */
void uart_putc_raw(char c)
{
    while (UART_STATUS & UART_ST_TX_BUSY) { }
    UART_TXDATA = (uint32_t)(uint8_t)c;
}

void uart_putc(char c)
{
    if (c == '\n') {
        uart_putc_raw('\r');
    }
    uart_putc_raw(c);
}

char uart_getc(void)
{
    while (!(UART_STATUS & UART_ST_RX_VALID)) { }
    return (char)(uint8_t)(UART_RXDATA & 0xFFu);  /* read clears rx_valid */
}

int uart_rx_ready(void)
{
    return (UART_STATUS & UART_ST_RX_VALID) != 0u;
}

void uart_puts(const char *s)
{
    while (*s) {
        uart_putc(*s++);
    }
}

void uart_write(const void *buf, size_t len)
{
    const uint8_t *p = (const uint8_t *)buf;
    while (len--) {
        uart_putc_raw((char)*p++);
    }
}

uint32_t uart_get_bauddiv(void)
{
    return UART_BAUDDIV;
}

void uart_set_bauddiv(uint32_t div)
{
    UART_BAUDDIV = div;
}

/* ------------------------------------------------------------------ */
/* GPIO                                                                */
/* ------------------------------------------------------------------ */
void gpio_write(uint8_t value)
{
    GPIO_OUT = (uint32_t)value;
}

void gpio_set(uint8_t mask)
{
    GPIO_OUT = (GPIO_OUT & 0xFFu) | (uint32_t)mask;
}

void gpio_clear(uint8_t mask)
{
    GPIO_OUT = (GPIO_OUT & 0xFFu) & ~(uint32_t)mask;
}

void gpio_toggle(uint8_t mask)
{
    GPIO_OUT = (GPIO_OUT & 0xFFu) ^ (uint32_t)mask;
}

uint8_t gpio_read_out(void)
{
    return (uint8_t)(GPIO_OUT & 0xFFu);
}

uint8_t gpio_read(void)
{
    return (uint8_t)(GPIO_IN & 0xFFu);
}

void gpio_dir(uint8_t dir)
{
    GPIO_DIR = (uint32_t)dir;
}

uint8_t gpio_get_dir(void)
{
    return (uint8_t)(GPIO_DIR & 0xFFu);
}

/* ------------------------------------------------------------------ */
/* Timing / CSRs                                                       */
/* ------------------------------------------------------------------ */
uint32_t cycle_count(void)
{
    uint32_t v;
    __asm__ volatile ("csrr %0, mcycle" : "=r"(v));
    return v;
}

uint64_t cycle_count64(void)
{
    uint32_t hi0, lo, hi1;
    /* read high-low-high to detect a low-half rollover */
    do {
        __asm__ volatile ("csrr %0, mcycleh" : "=r"(hi0));
        __asm__ volatile ("csrr %0, mcycle"  : "=r"(lo));
        __asm__ volatile ("csrr %0, mcycleh" : "=r"(hi1));
    } while (hi0 != hi1);
    return ((uint64_t)hi0 << 32) | lo;
}

uint32_t instret_count(void)
{
    uint32_t v;
    __asm__ volatile ("csrr %0, minstret" : "=r"(v));
    return v;
}

void delay_cycles(uint32_t cycles)
{
    uint32_t start = cycle_count();
    while ((cycle_count() - start) < cycles) { }  /* wrap-safe unsigned math */
}

/* ------------------------------------------------------------------ */
/* Minimal printf                                                      */
/*                                                                     */
/* %d/%i: signed decimal, %u: unsigned decimal, %x: lowercase hex,     */
/* %s: string ("(null)" for NULL), %c: char, %%: literal percent.      */
/* Numbers are formatted into a small on-stack buffer (max 11 chars    */
/* for a 32-bit decimal incl. sign) — no dynamic memory, bounded.      */
/* ------------------------------------------------------------------ */

/* Emit unsigned value in base 10 or 16. Returns chars emitted. */
static int print_uint(uint32_t v, unsigned int base)
{
    char tmp[11];          /* 4294967295 needs 10 digits + NUL-free build */
    int  i = 0, n = 0;

    if (v == 0u) {
        uart_putc('0');
        return 1;
    }
    while (v != 0u) {      /* fills tmp backwards: most significant last */
        uint32_t d = v % base;
        tmp[i++] = (char)(d < 10u ? ('0' + d) : ('a' + (d - 10u)));
        v /= base;
    }
    while (i > 0) {
        uart_putc(tmp[--i]);
        n++;
    }
    return n;
}

static int print_int(int32_t v)
{
    uint32_t mag;
    int n = 0;

    if (v < 0) {
        uart_putc('-');
        n = 1;
        mag = (uint32_t)(-(v + 1)) + 1u;   /* safe for INT32_MIN */
    } else {
        mag = (uint32_t)v;
    }
    return n + print_uint(mag, 10u);
}

int printf(const char *fmt, ...)
{
    va_list ap;
    int n = 0;

    va_start(ap, fmt);
    while (*fmt) {
        char c = *fmt++;
        if (c != '%') {
            uart_putc(c);
            n++;
            continue;
        }
        switch (*fmt ? *fmt++ : '\0') {
        case 'd':
        case 'i':
            n += print_int((int32_t)va_arg(ap, int));
            break;
        case 'u':
            n += print_uint((uint32_t)va_arg(ap, unsigned int), 10u);
            break;
        case 'x':
            n += print_uint((uint32_t)va_arg(ap, unsigned int), 16u);
            break;
        case 's': {
            const char *s = va_arg(ap, const char *);
            if (s == NULL) {
                s = "(null)";
            }
            while (*s) {
                uart_putc(*s++);
                n++;
            }
            break;
        }
        case 'c':
            uart_putc((char)va_arg(ap, int));
            n++;
            break;
        case '%':
            uart_putc('%');
            n++;
            break;
        case '\0':           /* fmt ended right after '%' */
            uart_putc('%');
            n++;
            break;
        default:             /* unsupported conversion: print it literally */
            uart_putc('%');
            uart_putc(fmt[-1]);
            n += 2;
            break;
        }
    }
    va_end(ap);
    return n;
}
