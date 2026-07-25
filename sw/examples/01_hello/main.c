/*
 * 01_hello — UART smoke test: banner + typed-character echo.
 *
 * Expected output after load:
 *   Hello from KRV32 on KV260!
 *   Type characters to echo them back (Ctrl-] exits uart_loader term)...
 * then every character typed in the terminal is echoed back.
 */
#include "hal.h"

int main(void)
{
    printf("Hello from KRV32 on KV260!\n");
    printf("Type characters to echo them back...\n");

    for (;;) {
        char c = uart_getc();   /* blocking */
        uart_putc(c);           /* echo */
    }

    return 0;   /* unreachable */
}
