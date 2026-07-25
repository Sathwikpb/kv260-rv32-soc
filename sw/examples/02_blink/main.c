/*
 * 02_blink — GPIO pattern demo on OUT[3:0] (e.g. LEDs on PMOD pins 3-6).
 *
 * Walks a single '1' up and down OUT[3:0] (knight-rider), printing the
 * pattern on the UART each step. ~100 ms per step at 100 MHz.
 */
#include "hal.h"

#define STEPS        40u
#define STEP_CYCLES  10000000u   /* 100 ms @ 100 MHz */

int main(void)
{
    uint8_t pattern = 0x1;
    int     dir_up  = 1;

    printf("02_blink: GPIO OUT[3:0] pattern demo\n");
    gpio_dir(0x0F);             /* OUT[3:0] = outputs */
    gpio_write(0x00);

    for (uint32_t i = 0; i < STEPS; i++) {
        gpio_write(pattern);
        printf("step %u: OUT[3:0] = 0x%x\n", i, pattern);

        if (dir_up) {
            if (pattern == 0x8) {
                dir_up = 0;
                pattern = 0x4;
            } else {
                pattern = (uint8_t)(pattern << 1);
            }
        } else {
            if (pattern == 0x1) {
                dir_up = 1;
                pattern = 0x2;
            } else {
                pattern = (uint8_t)(pattern >> 1);
            }
        }

        delay_cycles(STEP_CYCLES);
    }

    gpio_write(0x00);
    printf("02_blink: done\n");
    return 0;
}
