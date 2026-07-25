# sw/Makefile — KRV32 software build.
#
# Works both from this directory and from the repo root via `make -C sw all`
# (tool paths are ../tools relative to sw/).
#
# Targets:
#   make boot      -> boot/boot_rom.hex  (UART bootloader for $readmemh)
#   make examples  -> examples/<n>/main.{elf,bin,hex} for each example
#   make all       -> boot + examples
#   make clean
#
# Flow: .c/.S --gcc--> .elf --objcopy -O binary--> .bin --bin2hex.py--> .hex
# (.hex = one 32-bit little-endian-packed word per line, for $readmemh)

PREFIX   ?= riscv-none-elf-
CC       := $(PREFIX)gcc
OBJCOPY  := $(PREFIX)objcopy
OBJDUMP  := $(PREFIX)objdump
PYTHON   ?= python3
BIN2HEX  := ../tools/bin2hex.py

ARCH     := -march=rv32im_zicsr -mabi=ilp32
# -msmall-data-limit=0: keep all data out of gp-relative .sdata/.sbss so no
# startup surprises; crt0 still initializes gp per convention.
CFLAGS   := $(ARCH) -O2 -ffreestanding -nostdlib -nostartfiles \
            -msmall-data-limit=0 -Wall -Wextra -I.
LDFLAGS  := -T link.ld -Wl,--gc-sections

# Bootloader: everything must fit the 4KB ROM at 0x0; -Os, no builtins
# (no memcpy/memset libcalls under -nostdlib).
BOOT_CFLAGS := $(ARCH) -Os -ffreestanding -nostdlib -nostartfiles \
               -fno-builtin -msmall-data-limit=0 -Wall -Wextra

EXAMPLES := examples/01_hello examples/02_blink examples/03_benchmark
EXAMPLE_ELFS := $(foreach d,$(EXAMPLES),$(d)/main.elf)
EXAMPLE_BINS := $(foreach d,$(EXAMPLES),$(d)/main.bin)
EXAMPLE_HEXS := $(foreach d,$(EXAMPLES),$(d)/main.hex)

.PHONY: all boot examples testapp clean
all: boot examples

# ---------------- Boot ROM ----------------
boot: boot/boot_rom.hex

boot/boot.elf: boot/boot.c boot/boot.ld
	$(CC) $(BOOT_CFLAGS) -T boot/boot.ld -o $@ $<

boot/boot.bin: boot/boot.elf
	$(OBJCOPY) -O binary $< $@

boot/boot_rom.hex: boot/boot.bin $(BIN2HEX)
	$(PYTHON) $(BIN2HEX) $< $@

# ---------------- Runtime objects ----------------
crt0.o: crt0.S
	$(CC) $(CFLAGS) -c -o $@ $<

hal.o: hal.c hal.h
	$(CC) $(CFLAGS) -c -o $@ $<

# ---------------- Examples ----------------
examples: $(EXAMPLE_HEXS)

# crt0.o first so _start lands at the image base (link.ld also forces
# .text.start first; belt and suspenders).
$(EXAMPLE_ELFS): %/main.elf: %/main.c crt0.o hal.o link.ld
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ crt0.o hal.o $<

$(EXAMPLE_BINS): %.bin: %.elf
	$(OBJCOPY) -O binary $< $@

$(EXAMPLE_HEXS): %.hex: %.bin $(BIN2HEX)
	$(PYTHON) $(BIN2HEX) $< $@

# ---------------- End-to-end test application ----------------
# Built with the same runtime as the examples, but linked into ../sim/ and
# additionally converted to a one-byte-per-line hex file (+ .len file) that
# sim/tb_soc.sv $readmemh's and streams to the bootloader over UART.
testapp: ../sim/test_app.hex ../sim/test_app.bytes.hex

../sim/test_app.elf: ../sim/test_app.c crt0.o hal.o link.ld
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ crt0.o hal.o $<

../sim/test_app.bin: ../sim/test_app.elf
	$(OBJCOPY) -O binary $< $@

../sim/test_app.hex: ../sim/test_app.bin $(BIN2HEX)
	$(PYTHON) $(BIN2HEX) $< $@

# One "%02x" byte per line, for the TB payload buffer.
../sim/test_app.bytes.hex: ../sim/test_app.bin
	$(PYTHON) -c "import sys; d=open(sys.argv[1],'rb').read(); \
	open(sys.argv[2],'w').write(''.join('%02x\n'%b for b in d)); \
	open(sys.argv[3],'w').write('%d\n'%len(d))" \
	    $< $@ ../sim/test_app.len

clean:
	rm -f crt0.o hal.o \
	      boot/boot.elf boot/boot.bin boot/boot_rom.hex \
	      $(EXAMPLE_ELFS) $(EXAMPLE_BINS) $(EXAMPLE_HEXS) \
	      ../sim/test_app.elf ../sim/test_app.bin ../sim/test_app.hex \
	      ../sim/test_app.bytes.hex ../sim/test_app.len
