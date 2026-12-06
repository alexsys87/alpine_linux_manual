#!/usr/bin/env python3
"""Boot an S9 SD-card image through real U-Boot in QEMU and log in on ttyPS0.

test-image-qemu.py hands the kernel to QEMU directly; this test instead starts
the S9 U-Boot (u-boot-qemu-test.elf, see build-uboot-antminer-s9.sh) and lets it
boot the image, so boot.scr, uEnv.txt, the load addresses and the bootz hand-off
are exercised. QEMU runs U-Boot proper (no SPL, no DDR init) and cannot report
an SD boot mode, so the test build keeps its environment "nowhere" (defaults).

Scenarios:
  autoboot nothing is typed: the default bootcmd (run distro_bootcmd, set by
           build-uboot-antminer-s9.sh) must find boot.scr and start the kernel by
           itself; the test ends at "Starting kernel" (see the cpufreq note below)
  distro   autoboot interrupted, cpufreq switched off, then "boot" (= bootcmd):
           distro boot finds boot.scr, the test logs in
  openwrt  bootcmd of the OpenWrt S9 U-Boot environment (antminer-s9-env.txt in
           the OpenWrt S9 target), typed in verbatim: import uEnv.txt from the SD
           card and run uenvcmd; the NAND fallback is replaced by a marker

QEMU's GEM answers MDIO only at PHY address 7 (see test-image-qemu.py): boot an
image whose devicetree.dtb has the PHY moved there, or eth0 never comes up and
the Alpine boot stalls in udhcpc.

Usage: test-uboot-qemu.py UBOOT_ELF IMAGE SCENARIO [ROOT_PASSWORD]
Without ROOT_PASSWORD the image must allow a root login without a password.
The console log is saved as IMAGE.uboot-<scenario>.log.
"""
import os
import re
import subprocess
import sys
import time

# Shell prompt at the end of the output. Alpine's busybox ash asks the terminal
# for the cursor position (ESC[6n) right after printing the prompt.
PROMPT = r"[#$] (?:\x1b\[[0-9;?]*[A-Za-z])*$"

uboot, image, scenario = sys.argv[1:4]
password = sys.argv[4] if len(sys.argv) > 4 else None
TIMEOUT = int(os.environ.get("BOOT_TIMEOUT", "300"))
log_path = f"{image}.uboot-{scenario}.log"

# QEMU's SD card model needs a power-of-two size: test on a padded temporary copy.
size = os.path.getsize(image)
padded = 1
while padded < size:
    padded *= 2
card = image + ".uboot-test"
subprocess.run(["cp", "--sparse=always", image, card], check=True)
os.truncate(card, padded)

proc = subprocess.Popen(
    ["qemu-system-arm", "-M", "xilinx-zynq-a9", "-m", "512", "-kernel", uboot,
     "-drive", f"if=sd,format=raw,file={card}",
     "-nic", "user,model=cadence_gem",
     "-display", "none", "-monitor", "none",
     "-serial", "null", "-serial", "stdio"],   # ttyPS0 / U-Boot console is UART1
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
os.set_blocking(proc.stdout.fileno(), False)
buf = bytearray()


def text():
    return buf.decode("utf-8", "replace")


def pump(wait=0.2):
    time.sleep(wait)
    try:
        data = proc.stdout.read()
    except BlockingIOError:
        data = None
    if data:
        buf.extend(data)


def wait_for(pattern, timeout, since=0):
    end = time.time() + timeout
    rx = re.compile(pattern)
    while time.time() < end:
        pump()
        m = rx.search(text(), since)
        if m:
            return m
        if proc.poll() is not None:
            break
    return None


def send(s):
    # The emulated UART has a small RX FIFO and U-Boot polls it: type slowly.
    for ch in s:
        proc.stdin.write(ch.encode())
        proc.stdin.flush()
        time.sleep(0.005)


def finish(ok, msg):
    proc.kill()
    proc.wait()
    pump(0)
    with open(log_path, "w") as f:
        f.write(text())
    os.unlink(card)
    if not ok:
        print(text()[-3000:])
    print(("PASS " if ok else "FAIL ") + f"U-Boot {scenario}: {msg} (log: {log_path})")
    sys.exit(0 if ok else 1)


m = wait_for(r"Hit any key to stop autoboot", 60)
if not m:
    finish(False, "no autoboot countdown (default environment without bootcmd?)")

if scenario == "autoboot":
    m = wait_for(r"(?m)^(Starting kernel|nand fallback reached|boot\.scr: loading or booting)",
                 120, m.end())
    if not m or m.group(1) != "Starting kernel":
        finish(False, "autoboot did not start the kernel")
    ok = "Booting Alpine" in text()
    finish(ok, "autoboot ran boot.scr and started the kernel" if ok
           else "kernel started, but not by boot.scr")

send(" ")   # stop the countdown
m = wait_for(r"antminer> $", 30, m.end())
if not m:
    finish(False, "no U-Boot prompt after stopping autoboot")

# Under QEMU, after U-Boot (not with a direct -kernel boot) cpufreq-dt fails to set
# the CPU clock (-EBUSY) and hits BUG() in cpufreq_online; the emulated SLCR
# clocks are not the S9's. cpufreq is irrelevant to this test: switch it off
# through bootargs_extra, which boot.scr appends to the kernel command line.
send("setenv bootargs_extra cpufreq.off=1\n")
if scenario == "distro":
    send("boot\n")
elif scenario == "openwrt":
    # bootcmd and loaduenv verbatim from antminer-s9-env.txt (OpenWrt S9 target);
    # nandboot replaced: QEMU has no S9 NAND.
    send("setenv loaduenv 'fatload mmc ${devnum}:1 ${scriptaddr} uEnv.txt'\n")
    send("setenv nandboot 'echo nand fallback reached'\n")
    send("setenv bootcmd 'if run loaduenv; then echo Importing uEnv.txt from SD card ...; "
         "env import -t ${scriptaddr} ${filesize}; fi; if test -n \"${uenvcmd}\"; then "
         "echo Running uenvcmd from uEnv.txt ...; run uenvcmd; fi; "
         "echo Booting from NAND ...; run nandboot'\n")
    send("run bootcmd\n")
else:
    finish(False, f"unknown scenario {scenario}")

m = wait_for(r"(?m)^(Starting kernel|nand fallback reached|boot\.scr: loading or booting)",
             120, m.end())
if not m or m.group(1) != "Starting kernel":
    finish(False, "U-Boot did not start the kernel")
m = wait_for(r"login: $", TIMEOUT, m.end())
if not m:
    finish(False, "no login prompt")
send("root\n")
r = wait_for(r"[Pp]assword: ?$|" + PROMPT, 30, m.end())
if not r:
    finish(False, "neither a password prompt nor a shell after 'root'")
if r.group(0).lower().startswith("password"):
    if not password:
        finish(False, "password asked, but the image should have an empty root password")
    send(password + "\n")
    r = wait_for(PROMPT, 30, r.end())
    if not r:
        finish(False, "no shell after the password")
time.sleep(2)
send("echo ME\"M=\"$(awk '/MemTotal/ {print $2}' /proc/meminfo)END\n")
mm = wait_for(r"MEM=(\d+)END", 30, r.end())
if not mm:
    finish(False, "no MemTotal")
mem = int(mm.group(1))
finish(mem <= 524288, f"kernel started by boot.scr, root shell, MemTotal {mem} kB")
