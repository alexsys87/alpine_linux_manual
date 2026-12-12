#!/usr/bin/env python3
"""Boot an S9 SD-card image through real U-Boot in QEMU and log in on ttyPS0.

test-image-qemu.py hands the kernel to QEMU directly; this test instead starts
the S9 U-Boot (u-boot-qemu-test.elf, see build-uboot-antminer-s9.sh) and lets it
boot the image, so boot.scr, the load addresses and the bootm hand-off of
fit.itb (zImage + DTB) are exercised. QEMU runs U-Boot proper (no SPL, no DDR init) and cannot report
an SD boot mode; the test build (uboot/antminer-s9/qemu-test/u-boot-qemu.patch)
keeps its environment in uboot.env on the card's FAT partition, as on an SD
boot of the board, and has its PHY at QEMU's MDIO address 7. Every scenario
starts from a fresh copy of the image, so with the default environment.

Scenarios:
  autoboot nothing is typed: the default bootcmd (run distro_bootcmd, set by
           build-uboot-antminer-s9.sh) must find boot.scr and start the kernel by
           itself; the test ends at "Starting kernel" (see the cpufreq note below)
  distro   autoboot interrupted, cpufreq switched off, then "boot" (= bootcmd):
           distro boot finds boot.scr, the test logs in
  nand     the parts of the NAND boot that QEMU can run (it has no S9 NAND):
           the default environment has the NAND boot script location of the
           U-Boot patches (script_offset_f/script_size_f, used by bootcmd_nand)
           and "fpga loadb", "fpga loadmk", "unzip"; boot-nand.scr from the
           SD card is a valid script image and runs to its end (without NAND
           reading the fpga partition and the FIT fails, so it must save the
           environment with the MAC address once, report the failed reads);
           its bitstream line, with "nand read" replaced by a load from the
           card and "fpga loadb/loadmk" by echo, must tell a .bit, a gzip of
           it, a legacy image and an erased partition apart; fit.itb is
           booted the way boot-nand.scr boots it ("bootm" of
           the FIT at 0x6000000: zImage + dtb), with uInitrd added so the SD
           image's root is found (boot.scr does the same from the SD card).
           The test ends once OpenRC starts
  mac      the MAC address is kept: on the first start U-Boot makes up a random
           MAC address and boot.scr saves the environment once (saveenv into
           uboot.env); QEMU is then started again on the same card: U-Boot
           must take ethaddr from uboot.env (no new random address),
           boot.scr must not save again, and Linux must have the same address
           on eth0 (bootm passes it in the DTB)

QEMU's GEM answers MDIO only at PHY address 7 (see test-image-qemu.py): boot an
image whose fit.itb carries a DTB with the PHY moved there (make-fit-antminer-s9.sh,
as the CI workflow does), or eth0 never comes up and the Alpine boot stalls in
udhcpc.

  bitstream  a synthetic system.bit (a .bit header for the 7z010 and a small
           body) is copied onto the card's FAT partition: autoboot must run
           boot.scr's bitstream branch (find and read system.bit, fpga loadb,
           report the result) and then start the kernel whatever the PL load
           gives. QEMU's Zynq has no PL (U-Boot registers no FPGA device there,
           "Invalid device number 0"), so the load itself is not checked; on
           the board "boot.scr: system.bit loaded into the PL" says it worked.
           autoboot (no system.bit) checks that the branch is skipped
  bitstream-gz  the same with only system.bit.gz (gzip of that file) on the
           card: boot.scr must unpack it with unzip and run fpga loadb
  spl      the board's SPL from the QEMU test build (spl-qemu-test.bin, see
           build-uboot-antminer-s9.sh) instead of U-Boot proper: SPL must start
           (driver model with the NAND driver bound), load u-boot.img from the
           SD card and start it; UBOOT_ELF is spl-qemu-test.bin here. U-Boot
           proper from the card then stops at env_init (no boot mode in QEMU),
           so the test ends once it starts

Usage: test-uboot-qemu.py UBOOT_ELF IMAGE SCENARIO [ROOT_PASSWORD]
Without ROOT_PASSWORD the image must allow a root login without a password.
The console log is saved as IMAGE.uboot-<scenario>.log.
"""
import gzip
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


def fake_bit():
    """A Xilinx .bit file: the header U-Boot's fpga loadb parses (9-byte magic,
    fields a-d, then e with the data length) and a short body with the sync
    word; not a real configuration."""
    def field(tag, text):
        b = text.encode() + b"\0"
        return tag + len(b).to_bytes(2, "big") + b
    body = (b"\xff" * 32 + bytes.fromhex("000000bb11220044ffffffffaa995566")
            + b"\x20\x00\x00\x00" * 64)
    return (bytes.fromhex("0009" "0ff00ff00ff00ff000" "0001")
            + field(b"a", "qemu_test;UserID=0XFFFFFFFF")
            + field(b"b", "7z010clg400")
            + field(b"c", "2026/12/06")
            + field(b"d", "23:40:00")
            + b"e" + len(body).to_bytes(4, "big") + body)


if scenario == "bitstream":
    bit = card + ".system.bit"
    with open(bit, "wb") as f:
        f.write(fake_bit())
    # FAT partition at 4 MiB (build-image-antminer-s9.sh)
    subprocess.run(["mcopy", "-o", "-i", f"{card}@@4M", bit, "::system.bit"], check=True)
    os.unlink(bit)

if scenario == "bitstream-gz":
    gz = card + ".system.bit.gz"
    with open(gz, "wb") as f:
        f.write(gzip.compress(fake_bit()))
    subprocess.run(["mcopy", "-o", "-i", f"{card}@@4M", gz, "::system.bit.gz"], check=True)
    os.unlink(gz)


def fat_put(name, data):
    path = f"{card}.{name}"
    with open(path, "wb") as f:
        f.write(data)
    subprocess.run(["mcopy", "-o", "-i", f"{card}@@4M", path, f"::{name}"], check=True)
    os.unlink(path)


BITDET_CASES = []
if scenario == "nand":
    # Format detection of boot-nand.scr: take its bitstream line, read the
    # "partition" from a file on the card instead of NAND and echo the fpga
    # command it would run (QEMU has no PL), for each kind of content.
    scr = subprocess.run(["mtype", "-i", f"{card}@@4M", "::boot-nand.scr"],
                         check=True, capture_output=True).stdout
    line = next(l for l in scr.decode("latin-1").splitlines() if "itest.l" in l)
    nread = "nand read 0x4000000 0x400000 0x280000"
    if nread not in line:
        print(f"FAIL U-Boot nand: boot-nand.scr bitstream line has no '{nread}'")
        sys.exit(1)
    line = line.replace(nread, "load mmc 0:1 0x4000000 ${f}")
    line = re.sub(r"fpga (loadb|loadmk) 0 ", r"echo DET-\1 ", line)
    bit = fake_bit()
    legacy = card + ".bitdet.bin"
    with open(legacy, "wb") as f:
        f.write(bit[-300:])
    subprocess.run(["mkimage", "-A", "arm", "-T", "firmware", "-C", "none", "-n", "bitstream",
                    "-d", legacy, legacy + ".img"], check=True, capture_output=True)
    with open(legacy + ".img", "rb") as f:
        legacy_img = f.read()
    os.unlink(legacy)
    os.unlink(legacy + ".img")
    BITDET_CASES = [
        ("bitdet.bit", bit, "DET-loadb 0x4000000 0x280000"),
        ("bitdet.gz", gzip.compress(bit), f"DET-loadb 0x2000000 {len(bit):x}"),
        ("bitdet.img", legacy_img, "DET-loadmk 0x4000000"),
        ("bitdet.ff", b"\xff" * 4096, "boot-nand.scr: no bitstream in fpga"),
    ]
    cmd = ["echo BITDET-START"]
    for name, data, _ in BITDET_CASES:
        fat_put(name, data)
        cmd += [f"setenv f {name}", f"echo CASE {name}", line, f"echo END-CASE {name}"]
    cmd.append("echo BITDET-DONE")
    path = card + ".bitdet.cmd"
    with open(path, "w") as f:
        f.write("\n".join(cmd) + "\n")
    subprocess.run(["mkimage", "-A", "arm", "-O", "linux", "-T", "script", "-C", "none",
                    "-n", "bitdet", "-d", path, path + ".scr"], check=True, capture_output=True)
    with open(path + ".scr", "rb") as f:
        fat_put("bitdet.scr", f.read())
    os.unlink(path)
    os.unlink(path + ".scr")

if scenario == "spl":
    # Raw SPL image with its DTB, at 0x0 (OCM) as the BootROM would put it.
    load = ["-device", f"loader,file={uboot},addr=0x0,force-raw=on,cpu-num=0"]
else:
    load = ["-kernel", uboot]
proc = None
buf = bytearray()
earlier = ""    # console output of earlier starts (scenario mac)


def start():
    """Power on: a new QEMU on the same card (what U-Boot saved stays)."""
    global proc, buf, earlier
    if proc:
        proc.kill()
        proc.wait()
        pump(0)
        earlier += text() + "\n===== power cycle =====\n"
    proc = subprocess.Popen(
        ["qemu-system-arm", "-M", "xilinx-zynq-a9", "-m", "512", *load,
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
    except (BlockingIOError, ValueError):
        data = None
    if data:
        buf.extend(data)


start()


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
        f.write(earlier + text())
    os.unlink(card)
    if not ok:
        print(text()[-3000:])
    print(("PASS " if ok else "FAIL ") + f"U-Boot {scenario}: {msg} (log: {log_path})")
    sys.exit(0 if ok else 1)


if scenario == "spl":
    m = wait_for(r"(?m)^(Trying to boot from MMC1|.*ERROR.*|.*[Ff]ail.*|Missing DTB)\r?$", 60)
    if not m or not m.group(1).startswith("Trying to boot from MMC1"):
        finish(False, "SPL did not start or did not try the SD card")
    if "U-Boot SPL" not in text():
        finish(False, "no SPL banner")
    # U-Boot proper announces itself on the debug UART, like SPL did.
    m2 = wait_for(r"<debug_uart>", 60, m.end())
    if not m2:
        finish(False, "SPL did not start U-Boot proper from the SD card")
    finish(True, "SPL started, loaded u-boot.img from the SD card and started it")

mac = None
if scenario == "mac":
    # First start of a fresh card: no uboot.env yet, so U-Boot makes up a
    # MAC address; boot.scr saves the environment with it (saveenv) once.
    m = wait_for(r"using random MAC address - ([0-9a-f:]{17})", 60)
    if not m:
        finish(False, "first start: no random MAC address (CONFIG_NET_RANDOM_ETHADDR?)")
    mac = m.group(1)
    m = wait_for(r"(?m)^boot\.scr: (MAC address saved|saveenv failed.*)\r?$", 120, m.end())
    if not m or not m.group(1).startswith("MAC address saved"):
        finish(False, "first boot: boot.scr did not save the MAC address")
    m = wait_for(r"(?m)^(Starting kernel|boot\.scr: loading or booting)", 120, m.end())
    if not m or m.group(1) != "Starting kernel":
        finish(False, "first boot: no kernel start after saving the MAC address")
    start()   # power cycle

m = wait_for(r"Hit any key to stop autoboot", 60)
if not m:
    finish(False, "no autoboot countdown (default environment without bootcmd?)")
if scenario == "mac":
    t = text()
    if "random MAC address" in t:
        finish(False, "second start: U-Boot made up a new MAC address, "
                      "the saved environment was not used")
    if "Loading Environment from FAT... OK" not in t:
        finish(False, "second start: environment not loaded from uboot.env")

if scenario == "bitstream":
    m = wait_for(r"(?m)^(Starting kernel|boot\.scr: loading or booting)", 180, m.end())
    if not m or m.group(1) != "Starting kernel":
        finish(False, "boot.scr did not start the kernel after the bitstream step")
    t = text()
    size = len(fake_bit())
    for need in ("boot.scr: loading the bitstream system.bit", f"{size} bytes read"):
        if need not in t:
            finish(False, f"U-Boot output lacks: {need}")
    res = ("loaded into the PL" if "system.bit loaded into the PL" in t
           else "load failed, as expected without a PL" if "loading system.bit failed" in t
           else "no result line")
    finish(res != "no result line",
           f"boot.scr found and read system.bit, fpga loadb ran ({res}), kernel started")

if scenario == "bitstream-gz":
    m = wait_for(r"(?m)^(Starting kernel|boot\.scr: loading or booting)", 180, m.end())
    if not m or m.group(1) != "Starting kernel":
        finish(False, "boot.scr did not start the kernel after the bitstream step")
    t = text()
    size = len(fake_bit())
    for need in ("boot.scr: loading the bitstream system.bit.gz",
                 f"Uncompressed size: {size} = 0x{size:X}"):
        if need not in t:
            finish(False, f"U-Boot output lacks: {need}")
    res = ("loaded into the PL" if "system.bit.gz loaded into the PL" in t
           else "load failed, as expected without a PL" if "loading system.bit.gz failed" in t
           else "no result line")
    finish(res != "no result line",
           f"boot.scr found system.bit.gz, unzip and fpga loadb ran ({res}), kernel started")

if scenario == "autoboot":
    m = wait_for(r"(?m)^(Starting kernel|boot\.scr: loading or booting)",
                 120, m.end())
    if not m or m.group(1) != "Starting kernel":
        finish(False, "autoboot did not start the kernel")
    if "loading the bitstream" in text():
        finish(False, "boot.scr tried to load a bitstream without system.bit on the card")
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
if scenario == "nand":
    send("echo E\"NV=\"${script_offset_f}/${script_size_f}END\n")
    # board_late_init_xilinx() sets script_offset_f (from
    # CONFIG_BOOT_SCRIPT_OFFSET) as hex without "0x"; nand read takes both.
    e = wait_for(r"ENV=(?:0x)?([0-9a-fA-F]+)/(?:0x)?([0-9a-fA-F]+)END", 30, m.end())
    if not e or (int(e.group(1), 16), int(e.group(2), 16)) != (0x380000, 0x40000):
        finish(False, "default environment lacks script_offset_f=0x380000 "
                      "script_size_f=0x40000 (U-Boot patch 0002 not applied?)")
    send("printenv bootcmd_nand\n")
    e = wait_for(r"bootcmd_nand=.*\$\{script_offset_f\}.*\r?\n", 30, e.end())
    if not e:
        finish(False, "bootcmd_nand does not read the script at ${script_offset_f}")
    send("fpga\n")
    e = wait_for(r"(?s)fpga loadb .*fpga loadmk", 30, e.end())
    if not e:
        finish(False, "no 'fpga loadb'/'fpga loadmk' (boot-nand.scr loads the bitstream with them)")
    send("help unzip\n")
    e = wait_for(r"unzip - unzip a memory region", 30, e.end())
    if not e:
        finish(False, "no 'unzip' command (CONFIG_CMD_UNZIP, for system.bit.gz)")
    send("load mmc 0:1 ${scriptaddr} boot-nand.scr && imi ${scriptaddr} && echo SCRIPT_OK\n")
    e = wait_for(r"(?m)^SCRIPT_OK\r?$|Bad|Unknown|Failed|error", 30, e.end())
    if not e or not e.group(0).startswith("SCRIPT_OK"):
        finish(False, "boot-nand.scr is not a valid script image on the SD card")
    # Run it: without NAND reading the fpga partition and the FIT fails, so the
    # script must report both and end with its failure message (no syntax
    # errors).
    send("source ${scriptaddr}\n")
    e = wait_for(r"boot-nand\.scr: loading or booting the kernel failed", 60, e.end())
    if not e:
        finish(False, "boot-nand.scr did not run to its end without NAND")
    t = text()
    # The default environment has no ethaddr_saved: the script saves the
    # environment once with the MAC address (here into uboot.env on the card).
    for need in ("Booting Alpine from NAND", "boot-nand.scr: MAC address saved",
                 "boot-nand.scr: reading the fpga partition failed"):
        if need not in t:
            finish(False, f"boot-nand.scr output lacks: {need}")
    if "Unknown command" in t or "syntax error" in t:
        finish(False, "boot-nand.scr: unknown command or syntax error")
    send("load mmc 0:1 0x3100000 bitdet.scr && source 0x3100000\n")
    e = wait_for(r"(?m)^BITDET-DONE\r?$", 60, e.end())
    if not e:
        finish(False, "the bitstream line of boot-nand.scr did not run to its end")
    t = text()
    for name, _, need in BITDET_CASES:
        seg = re.search(rf"(?s)\nCASE {re.escape(name)}\r?\n(.*?)\nEND-CASE {re.escape(name)}", t)
        if not seg or need.lower() not in seg.group(1).lower():
            finish(False, f"boot-nand.scr bitstream detection, {name}: expected '{need}'")
        if seg.group(1).count("DET-") + seg.group(1).count("no bitstream") != 1:
            finish(False, f"boot-nand.scr bitstream detection, {name}: more than one branch ran")
    m = e
    send("setenv bootargs console=ttyPS0,115200 earlycon ${bootargs_extra}\n")
    send("load mmc 0:1 0x6000000 fit.itb && load mmc 0:1 0x5000000 uInitrd "
         "&& bootm 0x6000000 0x5000000\n")
    m = wait_for(r"(?m)^(Starting kernel.*|ERROR.*|Bad .*|.*(?:failed|Unable to).*)\r?$",
                 120, m.end())
    if not m or not m.group(0).startswith("Starting kernel"):
        finish(False, "bootm of fit.itb did not start the kernel")
    t = text()
    for need in ("Using 'config-1' configuration", "Kernel Image (no loading done)",
                 "Booting using the fdt blob"):
        if need not in t:
            finish(False, f"U-Boot output lacks: {need}")
    m2 = wait_for(r"OpenRC [0-9.]+ is starting up", TIMEOUT, m.end())
    if not m2:
        finish(False, "kernel from fit.itb did not reach OpenRC")
    ok = "Machine model: Bitmain Antminer S9 Board" in text()
    finish(ok, "NAND env, boot-nand.scr image, fit.itb booted by bootm at 0x6000000, "
               "OpenRC started" if ok
           else "kernel started, but not with the S9 dtb from the FIT")
elif scenario == "mac":
    send("printenv ethaddr\n")
    e = wait_for(r"ethaddr=([0-9a-f:]{17})", 30, m.end())
    if not e or e.group(1) != mac:
        finish(False, f"second start: ethaddr is not the saved {mac}")
    m = e
    send("boot\n")
elif scenario == "distro":
    send("boot\n")
else:
    finish(False, f"unknown scenario {scenario}")

m = wait_for(r"(?m)^(Starting kernel|boot\.scr: loading or booting)",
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
if scenario == "mac":
    if "boot.scr: first boot" in text():
        finish(False, "second boot: boot.scr saved the environment again")
    send("echo MA\"C=\"$(cat /sys/class/net/eth0/address)END\n")
    e = wait_for(r"MAC=([0-9a-f:]*)END", 30, mm.end())
    if not e or e.group(1) != mac:
        finish(False, f"Linux eth0 has {e.group(1) if e else '?'}, not the saved {mac}")
    finish(True, f"MAC address {mac} saved by boot.scr on the first boot, "
                 "the same in U-Boot and in Linux (eth0) after a power cycle")
finish(mem <= 524288, f"kernel started by boot.scr, root shell, MemTotal {mem} kB")
