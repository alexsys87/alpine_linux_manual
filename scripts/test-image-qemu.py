#!/usr/bin/env python3
"""Boot the S9 image in QEMU (xilinx-zynq-a9) and check the SquashFS + OverlayFS root.

QEMU emulates a generic Zynq board, not the S9 itself and not U-Boot: the kernel,
DTB and initramfs are passed directly, the image is attached as the SD card.
This checks the initramfs, SquashFS and OverlayFS logic, the userspace boot and
persistence across a reboot (kept in persistent mode, lost in tmpfs mode).
The image file itself is never modified (a padded temporary copy is used).

QEMU's Zynq GEM answers MDIO only at PHY address 7, while the S9 DTB puts the PHY
at address 1. Without a fix eth0 cannot be opened, busybox udhcpc then loops on
"Network is down" forever and the boot never reaches a login prompt. So the test
boots a copy of the DTB with the PHY moved to address 7 (needs dtc).
The full console output of every boot is saved next to the image (*.qemu-boot*.log).

QEMU gets 512 MiB like the S9. Besides the overlay layout the test checks the
board setup of the rootfs: no OpenRC service fails during boot, swclock instead
of hwclock, the hw-watchdog service, /boot not mounted automatically, no
clock skew warnings (the board has no RTC: the initramfs sets the clock, also
after a hard stop in persistent mode).

SSH: sshd allows a root password login and refuses an empty password; with a
ROOT_PASSWORD the test logs in over SSH from the host (QEMU forwards host port
2222 to the guest's 22; needs sshpass), without one it checks that the empty
password is refused.

nand_install (MODE tmpfs, or NAND_INSTALL_TEST=1): QEMU has no S9 NAND, so the
test loads nandsim with the board's chip ID (Micron 2c da, 256 MiB, 2 KiB pages)
and the partition sizes of the NAND layout, runs nand_install -y on it and then
checks the result itself: the UBIFS volume mounts and holds the system with the
NAND fstab (the raw partitions are read back by nand_install). The boot files
are a copy of /boot with a system.bit.gz added (--boot-dir), so the bitstream
taken from the SD card's files is written into "fpga" too.

Usage: test-image-qemu.py IMAGE KERNEL DTB INITRAMFS MODE [ROOT_PASSWORD]
Without ROOT_PASSWORD the image must allow a root login without a password.
"""
import os
import re
import subprocess
import sys
import time

# Shell prompt at the end of the output. Alpine's busybox ash asks the terminal
# for the cursor position (ESC[6n) right after printing the prompt.
PROMPT = r"[#$] (?:\x1b\[[0-9;?]*[A-Za-z])*$"

image, kernel, dtb, initramfs, mode = sys.argv[1:6]
password = sys.argv[6] if len(sys.argv) > 6 else None
TIMEOUT = int(os.environ.get("BOOT_TIMEOUT", "300"))

# QEMU's SD card model needs a power-of-two size: test on a padded temporary copy.
size = os.path.getsize(image)
padded = 1
while padded < size:
    padded *= 2
tmp_image = image + ".qemu-test"
subprocess.run(["cp", "--sparse=always", image, tmp_image], check=True)
os.truncate(tmp_image, padded)

QEMU_GEM_PHY_ADDR = 7   # hard-wired in QEMU hw/arm/xilinx_zynq.c
SSH_PORT = int(os.environ.get("SSH_PORT", "2222"))


def make_qemu_dtb(src, dst):
    """Copy the DTB with every ethernet PHY moved to QEMU's GEM PHY address."""
    dts = subprocess.run(["dtc", "-q", "-I", "dtb", "-O", "dts", src], check=True,
                         capture_output=True, text=True).stdout
    rx = re.compile(r"(ethernet-phy@)[0-9a-f]+(\s*\{[^{}]*?\breg\s*=\s*<)[^>]*(>;)")
    dts, n = rx.subn(rf"\g<1>{QEMU_GEM_PHY_ADDR:x}\g<2>{QEMU_GEM_PHY_ADDR:#04x}\g<3>", dts)
    if n == 0:
        print("WARN: no ethernet-phy node in the DTB, using it unchanged")
    subprocess.run(["dtc", "-q", "-I", "dts", "-O", "dtb", "-o", dst, "-"],
                   input=dts, check=True, text=True)


qemu_dtb = image + ".qemu-test.dtb"
make_qemu_dtb(dtb, qemu_dtb)
boot_no = 0


class Session:
    def __init__(self):
        cmd = [
            "qemu-system-arm", "-M", "xilinx-zynq-a9", "-m", "512",
            "-kernel", kernel, "-dtb", qemu_dtb, "-initrd", initramfs,
            "-drive", f"if=sd,format=raw,file={tmp_image}",
            # slirp DHCP gives eth0 a lease; host port 2222 -> guest sshd
            "-nic", f"user,model=cadence_gem,hostfwd=tcp:127.0.0.1:{SSH_PORT}-:22",
            "-append", "console=ttyPS0,115200 earlycon",
            "-display", "none", "-monitor", "none",
            "-serial", "null", "-serial", "stdio",   # ttyPS0 is the second UART
        ]
        self.proc = subprocess.Popen(cmd, stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        os.set_blocking(self.proc.stdout.fileno(), False)
        self.log = bytearray()
        self.n = 0
        global boot_no
        boot_no += 1
        self.log_path = f"{image}.qemu-boot{boot_no}.log"

    def pump(self, wait=0.2):
        time.sleep(wait)
        try:
            data = self.proc.stdout.read()
        except BlockingIOError:
            data = None
        if data:
            self.log.extend(data)

    def text(self):
        return self.log.decode("utf-8", "replace")

    def send(self, s):
        self.proc.stdin.write(s.encode())
        self.proc.stdin.flush()

    def wait_for(self, pattern, timeout, since=0):
        end = time.time() + timeout
        rx = re.compile(pattern)
        while time.time() < end:
            self.pump()
            m = rx.search(self.text(), since)
            if m:
                return m
            if self.proc.poll() is not None:
                break
        return None

    def save_log(self):
        with open(self.log_path, "wb") as f:
            f.write(self.log)

    def fail(self, msg):
        self.pump(0)
        self.save_log()
        print(self.text()[-3000:])
        print("FAIL:", msg, f"(full console log: {self.log_path})")
        self.proc.kill()
        cleanup()
        sys.exit(1)

    def login(self):
        m = self.wait_for(r"login: $|[#$] $", TIMEOUT)
        if not m:
            self.fail("no login prompt or shell within timeout")
        self.boot_text = self.text()[:m.start()]
        if m.group(0).startswith("login"):
            self.send("root\n")
            r = self.wait_for(r"[Pp]assword: ?$|" + PROMPT, 30, m.end())
            if not r:
                self.fail("neither a password prompt nor a shell after 'root'")
            if r.group(0).lower().startswith("password"):
                if not password:
                    self.fail("password asked, but the image should have an empty root password")
                self.send(password + "\n")
            elif password:
                self.fail("logged in without the password that was set")
        time.sleep(2)
        self.pump(1)

    def run(self, command, timeout=30):
        self.n += 1
        s, e = f"TOKS{self.n}X", f"TOKE{self.n}X"
        pos = len(self.text())
        # Quote-split tokens so the echoed command line never matches the output pattern.
        self.send(f'echo "{s[:3]}""{s[3:]}"; {command}; echo "{e[:3]}""{e[3:]}"\n')
        end = time.time() + timeout
        rx = re.compile(re.escape(s) + r"\r?\n(.*?)\r?\n?" + re.escape(e), re.S)
        while time.time() < end:
            self.pump()
            m = rx.search(self.text(), pos)
            if m:
                return m.group(1).strip()
        self.fail(f"command timed out: {command}")

    def stop(self):
        self.proc.kill()
        self.proc.wait()
        self.pump(0)
        self.save_log()


def cleanup():
    for f in (tmp_image, qemu_dtb):
        if os.path.exists(f):
            os.unlink(f)


results = []


def check(name, passed):
    results.append(passed)
    print(("PASS " if passed else "FAIL ") + name)


# --- boot 1: layout, board setup and writes
s = Session()
s.login()
check("no OpenRC service failed during boot", "[ !! ]" not in s.boot_text)
check("swclock in the boot runlevel, hwclock not", "SWCLOCK_ONLY" in s.run(
    "rc-update show boot | grep -q swclock && ! rc-update show | grep -q hwclock "
    "&& echo SWCLOCK_ONLY"))
check("hw-watchdog in the boot runlevel and started", "WDT_OK" in s.run(
    "rc-update show boot | grep -q hw-watchdog && rc-service hw-watchdog status "
    "| grep -q started && echo WDT_OK"))
wdt = s.run("if [ -c /dev/watchdog ]; then pidof watchdog || echo NOT_RUNNING; "
            "else echo NO_DEVICE; fi")
check("watchdog fed if the device exists (" + wdt + ")", "NOT_RUNNING" not in wdt)
own = s.run("stat -c '%u:%g %n' / /lib /lib/modules /lib/modules/* | tr '\\n' ' '").strip()
check(f"/, /lib and the modules owned by root ({own})",
      bool(re.findall(r"\d+:\d+ ", own)) and all(o == "0:0" for o in re.findall(r"(\d+:\d+) ", own)))
check("/boot is not mounted automatically", "NOBOOT" in s.run(
    "grep -q ' /boot ' /proc/mounts || echo NOBOOT"))
check("no unknown sysctl keys during boot", "unknown key" not in s.boot_text)
# No RTC on the S9 (nor on QEMU's Zynq): the initramfs sets the clock to no
# earlier than the image build, so OpenRC sees no files from the future.
check("no clock skew warning during boot", "clock skew" not in s.boot_text.lower())
check("clock not before the image build (fstab written by it)", "CLOCK_OK" in s.run(
    "[ $(date +%s) -ge $(stat -c %Y /etc/fstab) ] && echo CLOCK_OK"))
rel = s.run("uname -r")
check(f"kernel release without a -dirty/+ suffix ({rel})",
      rel != "" and "dirty" not in rel and not rel.endswith("+"))
# NAND: the DTB must select on-die ECC (the mode and BBT format U-Boot uses
# for this chip) and the partitions of the NAND layout (U-Boot patches,
# wiki/NAND-Install.md). QEMU has no NAND, so only the DT is checked here.
# /proc/device-tree is a symlink, which find does not enter as a start point:
# search the real directory, and never run cat without a file (it would wait
# on the console).
ecc = s.run("f=$(find /sys/firmware/devicetree/base -path '*nand@0/nand-ecc-mode' | head -1); "
            "[ -n \"$f\" ] && tr -d '\\0' < \"$f\"; echo")
check(f"NAND node uses on-die ECC ({ecc})", ecc == "on-die")
NAND_LAYOUT = {  # label: (offset, size)
    "boot": (0x0, 0x100000), "u-boot": (0x100000, 0x200000),
    "env": (0x300000, 0x80000), "script": (0x380000, 0x80000),
    "fpga": (0x400000, 0x280000), "kernel": (0x680000, 0x1000000),
    "rootfs": (0x1680000, 0xe980000),
}
parts_raw = s.run(
    "for d in $(find /sys/firmware/devicetree/base -path '*nand@0/partitions/partition@*' "
    "-type d); do printf '%s=' \"$(tr -d '\\0' < $d/label)\"; "
    "od -An -tx1 -v $d/reg | tr -d ' \\n'; printf ' '; done; echo")
parts = {}
for item in parts_raw.split():
    label, _, reg = item.partition("=")
    if len(reg) == 16:
        parts[label] = (int(reg[:8], 16), int(reg[8:], 16))
check(f"NAND partitions match the layout ({parts_raw.strip()})", parts == NAND_LAYOUT)
mem = s.run("awk '/MemTotal/ {print $2}' /proc/meminfo")
check(f"kernel sees at most 512 MiB (MemTotal {mem} kB)", mem.isdigit() and int(mem) <= 524288)
root = s.run("grep ' / ' /proc/mounts")
lower = s.run("grep ' /mnt/lower ' /proc/mounts")
upper = s.run("grep ' /mnt/upper ' /proc/mounts")
check("root is overlay", root.startswith("overlay / overlay"))
check("lowerdir is /mnt/lower", "lowerdir=/mnt/lower" in root)
check("squashfs is a read-only lower", "squashfs" in lower and " ro," in lower)
check("root is writable", "WRITE_OK" in s.run("touch /rwtest && echo WRITE_OK"))
check("write goes to the upper layer", "UPPER_OK" in s.run(
    "test -f /mnt/upper/data/rwtest && echo UPPER_OK"))
if mode == "persistent":
    check("upper is ext4 on mmcblk0p3", "ext4" in upper and "mmcblk0p3" in upper)
else:
    check("upper is tmpfs", "tmpfs" in upper)

# --- SSH
# Newer OpenSSH (Alpine 3.25) prints the keywords of sshd -T in mixed case
# (PermitRootLogin), older ones in lower case: match either. If neither line is
# there, the last lines of sshd's output show up in the check message.
sshd = s.run("out=$(sshd -T 2>&1); "
             "echo \"$out\" | grep -iE '^(permitrootlogin|permitemptypasswords) ' || "
             "echo \"$out\" | tail -n 3").lower()
check(f"sshd: root password login on, empty passwords off ({' '.join(sshd.split())})",
      "permitrootlogin yes" in sshd and "permitemptypasswords no" in sshd)


def ssh_login(pw):
    """Log in from the host through the forwarded port; True if it worked."""
    try:
        r = subprocess.run(
            ["sshpass", "-p", pw, "ssh", "-o", "StrictHostKeyChecking=no",
             "-o", "UserKnownHostsFile=/dev/null", "-o", "ConnectTimeout=30",
             "-o", "PreferredAuthentications=password,keyboard-interactive",
             "-o", "PubkeyAuthentication=no",
             "-p", str(SSH_PORT), "root@127.0.0.1", "echo SSH_""OK"],
            capture_output=True, text=True, timeout=180)
    except subprocess.TimeoutExpired:
        return False
    return "SSH_OK" in r.stdout


if subprocess.run(["sh", "-c", "command -v sshpass"], capture_output=True).returncode != 0:
    print("SKIP ssh login from the host: sshpass is not installed")
elif password:
    check("ssh login as root with the password", ssh_login(password))
else:
    check("ssh login with the empty root password is refused", not ssh_login(""))

# --- nand_install on nandsim
if mode == "tmpfs" or os.environ.get("NAND_INSTALL_TEST") == "1":
    # Partition sizes in erase blocks: boot 1M, u-boot 2M, env, script 512K,
    # fpga 2.5M, kernel 16M; rootfs gets the rest (1868 blocks).
    mtd = s.run("modprobe nandsim id_bytes=0x2c,0xda,0x90,0x95 parts=8,16,4,4,20,128 "
                "&& cat /proc/mtd", timeout=120)
    check(f"nandsim: 7 partitions ({len(re.findall(r'^mtd[0-9]+:', mtd, re.M))})",
          len(re.findall(r"^mtd[0-9]+:", mtd, re.M)) == 7)
    # Boot files: a copy of /boot (mounted for the copy if it is not) plus a
    # gzip file as system.bit.gz (nand_install checks only its first bytes).
    s.run("m=0; grep -q ' /boot ' /proc/mounts || { mount /boot && m=1; }; mkdir -p /tmp/bd && "
          "cp /boot/BOOT.BIN /boot/u-boot.img /boot/boot-nand.scr /boot/fit.itb /tmp/bd/; "
          "[ $m = 0 ] || umount /boot; echo bitstream | gzip > /tmp/bd/system.bit.gz", timeout=120)
    out = s.run("NAND_INSTALL_TEST_MTD='0 1 2 3 4 5 6' nand_install -y --boot-dir /tmp/bd "
                "> /tmp/ni.log 2>&1; echo RC=$?; tail -n 40 /tmp/ni.log; rm -rf /tmp/bd", timeout=3000)
    print("--- nand_install ---\n" + out)
    check("nand_install -y finished (RC=0)", "RC=0" in out)
    check("nand_install verified boot, u-boot, script and kernel",
          all(f"{p}: verified" in out for p in ("boot", "u-boot", "script", "kernel")))
    check("nand_install wrote system.bit.gz from the boot files into fpga",
          "fpga: writing system.bit.gz" in out and "fpga: verified" in out)
    res = s.run("mkdir -p /tmp/chk && ubiattach -p /dev/mtd6 >/dev/null && "
                "mount -t ubifs -o ro ubi0:rootfs /tmp/chk && "
                "test -e /tmp/chk/sbin/init && test -x /tmp/chk/usr/sbin/nand_install && "
                "head -n 1 /tmp/chk/etc/fstab && echo UBIFS_OK; "
                "umount /tmp/chk; ubidetach -p /dev/mtd6", timeout=300)
    check("NAND rootfs: UBIFS mounts, has the system and the NAND fstab",
          "UBIFS_OK" in res and "ubi0:rootfs / ubifs" in res)
s.run("sync")
s.stop()   # hard stop, like pulling the power after sync

# --- boot 2: persistence
s = Session()
s.login()
present = "PRESENT" in s.run("test -f /rwtest && echo PRESENT")
check("no clock skew warning after a power cut", "clock skew" not in s.boot_text.lower())
if mode == "persistent":
    # no shutdown time was saved (hard stop): the initramfs takes the clock
    # from /var/log/messages, so it is not before the file written last boot
    check("clock not before the last boot's writes (persistent)", "CLOCK_OK" in s.run(
        "[ $(date +%s) -ge $(stat -c %Y /rwtest) ] && echo CLOCK_OK"))
if mode == "persistent":
    check("file survives a reboot (persistent)", present)
else:
    check("file is gone after a reboot (tmpfs)", not present)
s.stop()

cleanup()
print("--- /proc/mounts (root) ---\n" + root)
sys.exit(0 if all(results) else 1)
