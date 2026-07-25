/*
 * hal.h — hardware abstraction layer for the KRV32 SoC (SPEC.md section 2).
 *
 * Freestanding: no libc. All MMIO is 32-bit word-aligned per the spec.
 *
 *   UART  @ 0x4000_0000: +0x00 TXDATA(W), +0x04 RXDATA(R, clears rx_valid),
 *                        +0x08 STATUS(R: bit0 rx_valid, bit1 tx_busy),
 *                        +0x0C BAUDDIV(RW, 868 = 115200 @ 100 MHz)
 *   GPIO  @ 0x4000_1000: +0x00 OUT(RW), +0x04 IN(R), +0x08 DIR(RW, 1=output)
 *
 * Note: uart_putc()/uart_puts()/printf() translate '\n' to "\r\n" so output
 * reads correctly on a serial terminal. uart_write() is binary-clean (no
 * translation).
 */
#ifndef KRV32_HAL_H
#define KRV32_HAL_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---------------- UART ---------------- */
void    uart_putc(char c);                 /* blocking; '\n' -> "\r\n" */
void    uart_putc_raw(char c);             /* blocking, no translation */
char    uart_getc(void);                   /* blocking read */
int     uart_rx_ready(void);               /* nonzero if a byte is waiting */
void    uart_puts(const char *s);          /* blocking; '\n' -> "\r\n" */
void    uart_write(const void *buf, size_t len); /* raw bytes, no translation */
uint32_t uart_get_bauddiv(void);
void    uart_set_bauddiv(uint32_t div);    /* clk_per_bit, 868 = 115200 @ 100MHz */

/* ---------------- GPIO (8-bit) ---------------- */
void    gpio_write(uint8_t value);         /* OUT = value */
void    gpio_set(uint8_t mask);            /* OUT |= mask */
void    gpio_clear(uint8_t mask);          /* OUT &= ~mask */
void    gpio_toggle(uint8_t mask);         /* OUT ^= mask */
uint8_t gpio_read_out(void);               /* read back OUT register */
uint8_t gpio_read(void);                   /* read IN register (pins) */
void    gpio_dir(uint8_t dir);             /* DIR: 1 = output */
uint8_t gpio_get_dir(void);

/* ---------------- Timing / CSRs ---------------- */
uint32_t cycle_count(void);                /* mcycle, low 32 bits */
uint64_t cycle_count64(void);              /* mcycle, full 64 bits */
uint32_t instret_count(void);              /* minstret, low 32 bits */
void     delay_cycles(uint32_t cycles);    /* busy-wait (mcycle-based) */

/* ---------------- Minimal printf ----------------
 * Supported conversions: %d %i %u %x %s %c %% — nothing else.
 * No width/precision/length modifiers. No libc, bounded buffers only.
 * Returns number of characters emitted (after '\n' -> "\r\n" expansion).
 */
int     printf(const char *fmt, ...);

#ifdef __cplusplus
}
#endif

#endif /* KRV32_HAL_H */
