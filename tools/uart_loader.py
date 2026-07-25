#!/usr/bin/env python3
"""uart_loader.py - host-side loader/terminal for the KRV32 SoC bootloader.

Implements the boot protocol from SPEC.md section 3 (115200 8N1):
  'L' + uint32 LE length + payload -> program stored at 0x1000_0000,
                                     bootloader replies 'K' and jumps to it
  'E' + 1 byte                    -> bootloader echoes the byte (link test)
  'R'                             -> jump to 0x1000_0000 (run RAM contents)

Usage:
    python uart_loader.py --port PORT [--baud 115200] [--no-term] COMMAND

    COMMAND:
        load <file.bin>   send program, wait for 'K' ack, then open terminal
        run               send 'R' (run RAM), then open terminal
        echo              send 'E' + 0x55, verify echo (link self-test)
        term              open an interactive terminal only

    --no-term           do not enter terminal mode after load/run

Windows examples (use your COM port from Device Manager):
    python uart_loader.py --port COM5 load sw\\examples\\01_hello\\main.bin
    python uart_loader.py --port COM5 echo
    python uart_loader.py --port COM5 term

Linux examples:
    python3 uart_loader.py --port /dev/ttyUSB0 load sw/examples/01_hello/main.bin

Terminal mode: relays stdin <-> UART. Exit with Ctrl-] (or Ctrl-C).
Requires pyserial:  pip install pyserial
"""

import argparse
import os
import struct
import sys
import threading
import time

try:
    import serial
    from serial import SerialException
except ImportError:
    # Defer the hard failure until after argument parsing so that
    # `--help` still works on a machine without pyserial.
    serial = None

    class SerialException(Exception):
        pass

RAM_SIZE = 64 * 1024          # max program size accepted by the bootloader
CHUNK_SIZE = 256              # payload chunk size for 'L' transfers
ACK_TIMEOUT = 5.0             # seconds to wait for the 'K' ack
CMD_TIMEOUT = 2.0             # seconds for echo round-trip


def die(msg, code=1):
    sys.stderr.write("error: %s\n" % msg)
    sys.exit(code)


def open_port(args):
    try:
        ser = serial.Serial(
            port=args.port,
            baudrate=args.baud,
            bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_NONE,
            stopbits=serial.STOPBITS_ONE,
            timeout=1.0,          # read timeout for command phases
            write_timeout=5.0,
        )
    except SerialException as e:
        die("cannot open %s: %s" % (args.port, e))
    return ser


def flush_input(ser):
    """Drop anything the target sent before our command (e.g. the banner)."""
    ser.reset_input_buffer()
    ser.reset_output_buffer()


def read_until(ser, wanted, timeout):
    """Read bytes until `wanted` arrives or timeout. Returns (ok, stray_bytes)."""
    deadline = time.monotonic() + timeout
    stray = bytearray()
    while time.monotonic() < deadline:
        b = ser.read(1)
        if not b:
            continue
        if b[0:1] == wanted:
            return True, bytes(stray)
        stray += b
    return False, bytes(stray)


def cmd_load(ser, path):
    try:
        with open(path, "rb") as f:
            payload = f.read()
    except OSError as e:
        die("cannot read %s: %s" % (path, e))

    n = len(payload)
    if n == 0:
        die("%s is empty" % path)
    if n > RAM_SIZE:
        die("%s is %d bytes; bootloader accepts at most %d" % (path, n, RAM_SIZE))

    flush_input(ser)

    # 'L' + uint32 little-endian length, then the payload in chunks.
    ser.write(b"L")
    ser.write(struct.pack("<I", n))
    sent = 0
    while sent < n:
        chunk = payload[sent:sent + CHUNK_SIZE]
        ser.write(chunk)
        sent += len(chunk)
        sys.stdout.write("\rloading %s: %d/%d bytes" % (path, sent, n))
        sys.stdout.flush()
    ser.flush()
    sys.stdout.write("\n")

    ok, stray = read_until(ser, b"K", ACK_TIMEOUT)
    if not ok:
        if stray:
            die("no 'K' ack from bootloader (got %r); is the board reset "
                "and the bootloader running?" % stray)
        die("timed out waiting for 'K' ack from bootloader")
    if stray:
        sys.stderr.write("note: %d unexpected byte(s) before ack: %r\n"
                         % (len(stray), stray))
    print("load OK: %d bytes at 0x10000000, application started" % n)


def cmd_run(ser):
    flush_input(ser)
    ser.write(b"R")
    ser.flush()
    print("run: jumped to 0x10000000")


def cmd_echo(ser):
    flush_input(ser)
    ser.write(b"E")
    ser.write(b"\x55")
    ser.flush()
    ok, stray = read_until(ser, b"\x55", CMD_TIMEOUT)
    if ok:
        print("echo OK: bootloader replied 0x55")
    else:
        if stray:
            die("echo failed: expected 0x55, got %r" % stray)
        die("echo failed: timed out waiting for reply")


def cmd_term(ser):
    terminal(ser)


def terminal(ser):
    """Bridge stdin <-> UART. Exit with Ctrl-] or Ctrl-C."""
    print("[terminal] relaying stdin/stdout; Ctrl-] or Ctrl-C to exit")
    old_timeout = ser.timeout
    ser.timeout = 0.1
    stop = threading.Event()

    def rx_loop():
        while not stop.is_set():
            try:
                data = ser.read(256)
            except SerialException:
                break
            if data:
                try:
                    sys.stdout.buffer.write(data)
                    sys.stdout.buffer.flush()
                except OSError:
                    break

    rx = threading.Thread(target=rx_loop, daemon=True)
    rx.start()

    try:
        if os.name == "nt":
            import msvcrt
            while not stop.is_set():
                if msvcrt.kbhit():
                    ch = msvcrt.getch()
                    if ch in (b"\x00", b"\xe0"):      # special key prefix
                        msvcrt.getch()                # swallow scan code
                        continue
                    if ch == b"\x1d":                 # Ctrl-]
                        break
                    ser.write(ch)
                else:
                    time.sleep(0.01)
        else:
            import select
            while not stop.is_set():
                r, _, _ = select.select([sys.stdin], [], [], 0.1)
                if not r:
                    continue
                ch = os.read(sys.stdin.fileno(), 1)
                if not ch:                            # stdin closed
                    break
                if ch == b"\x1d":                     # Ctrl-]
                    break
                ser.write(ch)
    except KeyboardInterrupt:
        pass
    finally:
        stop.set()
        ser.timeout = old_timeout
        rx.join(timeout=1.0)
        print("\n[terminal] closed")


def main(argv=None):
    p = argparse.ArgumentParser(
        description="KRV32 bootloader host tool (see module docstring).",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="example: python uart_loader.py --port COM5 load main.bin")
    p.add_argument("--port", required=True,
                   help="serial port, e.g. COM5 (Windows) or /dev/ttyUSB0 (Linux)")
    p.add_argument("--baud", type=int, default=115200,
                   help="baud rate (default 115200; must match BAUDDIV)")
    p.add_argument("--no-term", action="store_true",
                   help="do not enter terminal mode after load/run")
    sub = p.add_subparsers(dest="command", required=True)

    sp = sub.add_parser("load", help="load a .bin program and run it")
    sp.add_argument("file", help="raw binary program (from objcopy -O binary)")

    sub.add_parser("run", help="run whatever is already in RAM")
    sub.add_parser("echo", help="link self-test (send 'E' + 0x55)")
    sub.add_parser("term", help="interactive terminal only")

    args = p.parse_args(argv)

    if serial is None:
        die("pyserial is not installed. Install it with:  pip install pyserial", 2)

    ser = open_port(args)

    try:
        if args.command == "load":
            cmd_load(ser, args.file)
            if not args.no_term:
                terminal(ser)
        elif args.command == "run":
            cmd_run(ser)
            if not args.no_term:
                terminal(ser)
        elif args.command == "echo":
            cmd_echo(ser)
        elif args.command == "term":
            cmd_term(ser)
    except SerialException as e:
        die("serial error on %s: %s" % (args.port, e))
    except KeyboardInterrupt:
        print("\ninterrupted")
    finally:
        ser.close()

    return 0


if __name__ == "__main__":
    sys.exit(main())
