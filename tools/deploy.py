#!/usr/bin/env python3
"""Deploy KRV32 bitstream to KV260 board over SSH — working version."""
import paramiko, os, sys, time, getpass
from scp import SCPClient

BOARD_IP = os.environ.get("KV260_IP", "172.18.100.138")
USER = os.environ.get("KV260_USER", "ubuntu")
# Password comes from the environment (KV260_PASS) or is prompted for —
# never hardcode credentials in this file.
PASSWORD = os.environ.get("KV260_PASS") or getpass.getpass(f"password for {USER}@{BOARD_IP}: ")
BITSTREAM = r"d:\Kimi_Agent_KV260 5-stage RISC-V\kv260-rv32-soc\vivado\build\krv32_soc.runs\impl_1\krv32_bd_wrapper.bit"

ssh = paramiko.SSHClient()
ssh.set_missing_host_key_policy(paramiko.AutoAddPolicy())

def run(cmd):
    stdin, stdout, stderr = ssh.exec_command(cmd, timeout=20, get_pty=True)
    out = stdout.read().decode()
    err = stderr.read().decode()
    if out: print(out.strip())
    if err and "[sudo]" not in err and "password" not in err.lower():
        print("ERR:", err.strip())
    return out

def sudo(cmd):
    full = f"echo {PASSWORD} | sudo -S {cmd}"
    stdin, stdout, stderr = ssh.exec_command(full, timeout=20, get_pty=True)
    out = stdout.read().decode()
    err = stderr.read().decode()
    if out: print(out.strip())
    if err and "[sudo]" not in err and "password" not in err.lower():
        print("ERR:", err.strip())
    return out

try:
    print(f"Connecting to {BOARD_IP} as {USER}...")
    ssh.connect(BOARD_IP, username=USER, password=PASSWORD, timeout=15)
    print("Connected!\n")

    # Copy to home, then sudo mv to firmware
    remote_tmp = "/home/ubuntu/krv32_bd_wrapper.bit"
    remote_fw  = "/lib/firmware/xilinx/krv32_bd_wrapper.bit.bin"

    print("Copying bitstream (7.8 MB)...")
    with SCPClient(ssh.get_transport()) as scp:
        scp.put(BITSTREAM, remote_tmp)
    print("Copied to home.")

    sudo(f"mv {remote_tmp} {remote_fw}")
    print(f"Moved to {remote_fw}")

    # Load using fpgautil (no DTBO needed)
    print("\nLoading bitstream into FPGA fabric...")
    result = sudo(f"fpgautil -b {remote_fw} -f Full")
    if "BIN FILE loaded through FPGA manager successfully" in result:
        print("FPGA successfully programmed!")
    else:
        print("FPGA load result:\n", result)

    # Verify state
    print("\nFPGA state:")
    run("cat /sys/class/fpga_manager/fpga0/state")

finally:
    ssh.close()
    print("\nDone.")