#!/bin/sh
# Assemble a full SD-card image for the Antminer S9 from ready-made artifacts:
#   partition 1: FAT32  BOOT.BIN, u-boot.img, fit.itb (zImage + DTB), uInitrd,
#                boot.scr, and for the NAND install boot-nand.scr
#   partition 2: SquashFS (read-only Alpine rootfs + kernel modules)
#   partition 3: ext4 overlay upper layer (only MODE=persistent)
# The initramfs mounts the SquashFS and puts an OverlayFS on top of it.
# See wiki/SquashFS-OverlayFS.md.
#
# Inputs (artifacts of the other build scripts/workflows):
#   ROOTFS_TAR  alpine-zynq-rootfs.tar.gz     (build-alpine-zynq-rootfs.sh)
#   KERNEL_DIR  dir with fit.itb (build-kernel-antminer-s9.sh or
#               make-fit-antminer-s9.sh), modules.tar.gz (or modules/)
#   UBOOT_DIR   dir with BOOT.BIN and u-boot.img (build-uboot-antminer-s9.sh)
# Boot: boot.scr does the whole boot; U-Boot runs it through distro boot.
# The kernel and its DTB come from one file, fit.itb, from the SD card and
# from NAND alike. boot-nand.scr is the boot script for the NAND "script"
# partition (wiki/NAND-Install.md); BOOT.BIN, u-boot.img and fit.itb on the
# FAT partition are the files written to NAND.
# Options (environment):
#   MODE=tmpfs|persistent   upper layer in RAM (default) or on partition 3
#   BOOT_SIZE_MIB=64  DATA_SIZE_MIB=128  OUT=./image-out
#   ROOT_PASSWORD_HASH=...  crypt(3) hash for root (e.g. openssl passwd -6)
#   ROOT_PASSWORD_EMPTY=1   (default) without a hash: empty root password, login
#                           without one on the serial console; 0: keep the rootfs
#                           /etc/shadow as is. In MODE=tmpfs a password set on the
#                           board with passwd is lost on reboot (upper is in RAM).
#   CONSOLE=ttyPS0,115200
# Run as root (ownership of the rootfs files must be preserved):
#   sudo apt-get install squashfs-tools cpio gzip u-boot-tools mtools dosfstools e2fsprogs fdisk
#   sudo ROOTFS_TAR=... KERNEL_DIR=... UBOOT_DIR=... sh build-image-antminer-s9.sh
set -eu
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)

MODE=${MODE:-tmpfs}
BOOT_SIZE_MIB=${BOOT_SIZE_MIB:-64}
DATA_SIZE_MIB=${DATA_SIZE_MIB:-128}
CONSOLE=${CONSOLE:-ttyPS0,115200}
ROOT_PASSWORD_EMPTY=${ROOT_PASSWORD_EMPTY:-1}
OUT=${OUT:-"$(pwd)/image-out"}
: "${ROOTFS_TAR:?set ROOTFS_TAR}" "${KERNEL_DIR:?set KERNEL_DIR}" "${UBOOT_DIR:?set UBOOT_DIR}"

[ "$(id -u)" -eq 0 ] || { echo "Run as root" >&2; exit 1; }
case "$MODE" in tmpfs|persistent) ;; *) echo "MODE must be tmpfs or persistent" >&2; exit 1 ;; esac
case "$ROOT_PASSWORD_EMPTY" in 0|1) ;; *) echo "ROOT_PASSWORD_EMPTY must be 0 or 1" >&2; exit 1 ;; esac
for cmd in tar mksquashfs cpio gzip mkimage mkfs.vfat mcopy mke2fs sfdisk dd truncate; do
    command -v "$cmd" >/dev/null || { echo "Missing: $cmd" >&2; exit 1; }
done
for f in "$ROOTFS_TAR" "$KERNEL_DIR/fit.itb" \
         "$UBOOT_DIR/BOOT.BIN" "$UBOOT_DIR/u-boot.img"; do
    [ -f "$f" ] || { echo "Missing input: $f" >&2; exit 1; }
done
[ -f "$KERNEL_DIR/modules.tar.gz" ] || [ -d "$KERNEL_DIR/modules" ] || \
    { echo "Missing $KERNEL_DIR/modules.tar.gz or modules/" >&2; exit 1; }
# fit.itb is loaded to 0x6000000 and must fit the 16 MiB NAND kernel partition.
[ "$(stat -c %s "$KERNEL_DIR/fit.itb")" -le 16777216 ] || \
    { echo "fit.itb is larger than 16 MiB (NAND kernel partition)" >&2; exit 1; }

mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd -P)
WORK=$(mktemp -d "$OUT/work.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
ROOTFS="$WORK/rootfs"
mkdir -p "$ROOTFS"

echo ">>> 1/6 Unpack rootfs, add kernel modules and nand_install"
tar --numeric-owner -xzf "$ROOTFS_TAR" -C "$ROOTFS"
# The modules are built and packed by an ordinary user: unpack them aside and
# copy only lib/modules, owned by root. Unpacking the archive straight into the
# rootfs would give its "." and "lib" entries, and with them / and /lib of the
# image, to that user's uid (sshd StrictModes then refuses root's keys).
mkdir -p "$WORK/modules"
if [ -f "$KERNEL_DIR/modules.tar.gz" ]; then
    tar -xzf "$KERNEL_DIR/modules.tar.gz" -C "$WORK/modules"
else
    cp -R "$KERNEL_DIR/modules/." "$WORK/modules/"
fi
[ -d "$WORK/modules/lib/modules" ] || { echo "No lib/modules in the kernel modules" >&2; exit 1; }
mkdir -p "$ROOTFS/lib/modules"
cp -R "$WORK/modules/lib/modules/." "$ROOTFS/lib/modules/"
chown -R 0:0 "$ROOTFS/lib/modules"
rm -rf "$WORK/modules"
# modules_install leaves symlinks into the kernel build tree
find "$ROOTFS/lib/modules" -maxdepth 2 \( -name build -o -name source \) -type l -delete 2>/dev/null || true

# Nothing build-specific may end up in the image.
rm -f "$ROOTFS/usr/bin/qemu-arm-static"
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "$ROOTFS/etc/resolv.conf"
cat > "$ROOTFS/etc/fstab" <<'FSTAB'
# / is an overlay assembled by the initramfs; no root entry here.
/dev/mmcblk0p1 /boot vfat ro,noauto 0 0
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devpts /dev/pts devpts defaults 0 0
tmpfs /tmp tmpfs defaults,nosuid,size=64m 0 0
FSTAB
# '|' is not part of a crypt(3) hash, so it is a safe sed delimiter.
if [ -n "${ROOT_PASSWORD_HASH:-}" ]; then
    sed -i "s|^root:[^:]*:|root:${ROOT_PASSWORD_HASH}:|" "$ROOTFS/etc/shadow"
elif [ "$ROOT_PASSWORD_EMPTY" = 1 ]; then
    sed -i 's|^root:[^:]*:|root::|' "$ROOTFS/etc/shadow"
fi
# SSH: Alpine's sshd lets root in only with a key (PermitRootLogin
# prohibit-password). Allow a root password login; empty passwords stay refused
# (sshd's PermitEmptyPasswords no), so with the default empty root password set
# one with passwd on the serial console first. sshd uses the first value it
# reads, so the line goes on top, before any Include.
SSHD_CONFIG="$ROOTFS/etc/ssh/sshd_config"
if [ -f "$SSHD_CONFIG" ]; then
    sed -i '/^[[:space:]]*PermitRootLogin[[:space:]]/d' "$SSHD_CONFIG"
    sed -i '1i # Root may log in with a password (build-image-antminer-s9.sh)\nPermitRootLogin yes' "$SSHD_CONFIG"
fi
# nand_install: one-command install into the S9 NAND (wiki/NAND-Install.md).
install -D -m 0755 "$SCRIPT_DIR/nand_install" "$ROOTFS/usr/sbin/nand_install"
[ -x "$ROOTFS/sbin/init" ] || [ -L "$ROOTFS/sbin/init" ] || { echo "rootfs has no /sbin/init" >&2; exit 1; }
BUSYBOX="$ROOTFS/bin/busybox.static"
[ -x "$BUSYBOX" ] || { echo "rootfs has no bin/busybox.static (apk add busybox-static)" >&2; exit 1; }

# Clock: the S9 has no RTC, so Linux starts at 1970. OpenRC then finds the
# rootfs files "in the future" and warns about clock skew, and swclock (boot
# runlevel) sets the clock to the mtime of its shutdown-time file, or of
# openrc-run (older than the image) when the file is missing: first boot,
# tmpfs. The initramfs /init therefore sets the clock to no earlier than the
# build time of this image (no file in it is newer) before anything is
# mounted, then to the newest of the shutdown-time file and /var/log/messages
# (persistent: a power cut leaves no shutdown time), and touches the
# shutdown-time file so swclock keeps that time. chronyd sets the real time
# once the network is up.
SWCLOCK_FILE=$(sed -n 's/^swclock_file="\${swclock_file:-\(\/[^}]*\)}"$/\1/p' "$ROOTFS/etc/init.d/swclock" 2>/dev/null)
[ -n "$SWCLOCK_FILE" ] || { echo "no swclock_file default in etc/init.d/swclock" >&2; exit 1; }
BUILD_TIME=$(date +%s)

echo ">>> 2/6 SquashFS"
mksquashfs "$ROOTFS" "$WORK/rootfs.squashfs" -comp zstd -b 256K -noappend -quiet
SQ_BYTES=$(stat -c %s "$WORK/rootfs.squashfs")
# 20% headroom (not resizable later), rounded up to whole MiB.
ROOT_SIZE_MIB=$(( (SQ_BYTES * 12 / 10 + 1048575) / 1048576 ))

echo ">>> 3/6 initramfs (MODE=$MODE)"
INITRD="$WORK/initramfs"
mkdir -p "$INITRD/bin" "$INITRD/proc" "$INITRD/sys" "$INITRD/dev" "$INITRD/mnt" "$INITRD/newroot"
cp "$BUSYBOX" "$INITRD/bin/busybox"
chmod +x "$INITRD/bin/busybox"
if [ "$MODE" = persistent ]; then
    UPPER='wait_device /dev/mmcblk0p3
mount -t ext4 /dev/mmcblk0p3 /mnt/upper'
else
    UPPER='mount -t tmpfs tmpfs /mnt/upper'
fi
cat > "$INITRD/init" <<INIT
#!/bin/busybox sh
set -eu
export PATH=/bin:/sbin
/bin/busybox --install -s /bin
rescue() {
    echo 'initramfs: boot failed; emergency shell (exit does not continue boot)' >&2
    exec /bin/busybox sh
}
trap rescue EXIT

wait_device() {
    n=0
    while [ ! -b "\$1" ]; do
        n=\$((n + 1))
        [ "\$n" -lt 30 ] || return 1
        sleep 1
    done
}

mount -t proc none /proc
mount -t sysfs none /sys
mount -t devtmpfs none /dev

# No RTC: start no earlier than the image build time (see build-image-antminer-s9.sh)
[ "\$(date +%s)" -ge $BUILD_TIME ] || date -s @$BUILD_TIME >/dev/null || true

wait_device /dev/mmcblk0p2
mount -t tmpfs -o size=1M tmpfs /mnt
mkdir -p /mnt/lower /mnt/upper
mount -t squashfs -o ro /dev/mmcblk0p2 /mnt/lower

$UPPER

mkdir -p /mnt/upper/data /mnt/upper/work
mount -t overlay overlay \\
    -o lowerdir=/mnt/lower,upperdir=/mnt/upper/data,workdir=/mnt/upper/work \\
    /newroot

test -x /newroot/sbin/init

# Clock, step 2: the last time this system ran (persistent upper), then the
# swclock file is touched so swclock (boot runlevel) keeps the clock.
t=\$(date +%s)
for f in /newroot$SWCLOCK_FILE /newroot/var/log/messages; do
    m=\$(stat -c %Y "\$f" 2>/dev/null) || continue
    [ "\$m" -le "\$t" ] || t=\$m
done
[ "\$t" -le "\$(date +%s)" ] || date -s "@\$t" >/dev/null || true
mkdir -p "\$(dirname /newroot$SWCLOCK_FILE)" && touch /newroot$SWCLOCK_FILE || true
mkdir -p /newroot/mnt /newroot/dev /newroot/proc /newroot/sys
mount --move /mnt /newroot/mnt
mount --move /dev /newroot/dev
mount --move /proc /newroot/proc
mount --move /sys /newroot/sys
exec switch_root /newroot /sbin/init
INIT
chmod +x "$INITRD/init"
( cd "$INITRD" && find . -print0 | cpio --null -o -H newc --owner=0:0 --quiet | gzip -9 ) > "$WORK/initramfs.cpio.gz"
mkimage -A arm -O linux -T ramdisk -C gzip -d "$WORK/initramfs.cpio.gz" "$WORK/uInitrd" >/dev/null

echo ">>> 4/6 boot.scr, boot-nand.scr"
# Map (the same as boot-nand.scr where it overlaps):
#   0x2000000 system.bit (optional)      0x3000000 scriptaddr (this script)
#   0x4000000 system.bit.gz / fpga part. 0x5000000 uInitrd
#   0x6000000 fit.itb (up to 16 MiB)
# 0x5000000 and up is free once U-Boot has relocated to the top of RAM.
# bootm runs the zImage from the FIT in place ("kernel_noload") with the FIT's
# DTB; fdt_high/initrd_high from the S9 environment move the DTB and initrd
# below 0xefff000.
# devtype/devnum/distro_bootpart are set only by the distro boot scan; when the
# script is sourced by hand, default to the SD card, partition 1.
# U-Boot starts the watchdog with a 200 s timeout and does not feed it: wdstop
# (defined in the S9 environment) stops it until Linux takes it over.
# bootargs_extra (unset by default) appends kernel parameters without rebuilding
# the image: setenv bootargs_extra ...; saveenv at the U-Boot prompt.
# MAC address: the S9 has no stored MAC, so U-Boot makes up a random one at
# every start (CONFIG_NET_RANDOM_ETHADDR, "using random MAC address") and puts
# it in ethaddr; bootm passes it to Linux in the DTB. On the first boot the
# script saves the environment once (saveenv: uboot.env on the FAT partition,
# or the NAND "env" partition for boot-nand.scr), with ethaddr_saved=1 as the
# marker; later boots read ethaddr from the saved environment and keep the
# address. saveenv stores the whole environment: a newer U-Boot's default
# environment only applies after "env default -a" (wiki/Antminer-S9-U-Boot.md).
# Bitstream: if the FAT partition holds system.bit (a Vivado .bit file), it is
# loaded into the PL with "fpga loadb" before the kernel; else system.bit.gz
# (the same file packed with gzip) is unpacked with unzip and loaded the same
# way. Neither: the PL stays unconfigured; a failed load is reported and the
# boot goes on.
cat > "$WORK/boot.cmd" <<CMD
echo Booting Alpine (SquashFS + OverlayFS, $MODE)
if test -z "\${devtype}"; then setenv devtype mmc; setenv devnum 0; setenv distro_bootpart 1; fi
if env exists wdstop; then run wdstop; fi
if test -n "\${ethaddr}" && test -z "\${ethaddr_saved}"; then setenv ethaddr_saved 1; echo boot.scr: first boot, saving MAC address \${ethaddr} in the environment; if saveenv; then echo boot.scr: MAC address saved; else setenv ethaddr_saved; echo boot.scr: saveenv failed, the MAC address changes at every boot; fi; fi
if test -e \${devtype} \${devnum}:\${distro_bootpart} system.bit; then echo boot.scr: loading the bitstream system.bit; if load \${devtype} \${devnum}:\${distro_bootpart} 0x2000000 system.bit && fpga loadb 0 0x2000000 \${filesize}; then echo boot.scr: system.bit loaded into the PL; else echo boot.scr: loading system.bit failed, booting without it; fi; elif test -e \${devtype} \${devnum}:\${distro_bootpart} system.bit.gz; then echo boot.scr: loading the bitstream system.bit.gz; if load \${devtype} \${devnum}:\${distro_bootpart} 0x4000000 system.bit.gz && unzip 0x4000000 0x2000000 && fpga loadb 0 0x2000000 \${filesize}; then echo boot.scr: system.bit.gz loaded into the PL; else echo boot.scr: loading system.bit.gz failed, booting without it; fi; fi
setenv bootargs console=$CONSOLE earlycon \${bootargs_extra}
if load \${devtype} \${devnum}:\${distro_bootpart} 0x6000000 fit.itb && load \${devtype} \${devnum}:\${distro_bootpart} 0x5000000 uInitrd; then bootm 0x6000000 0x5000000; fi
echo boot.scr: loading or booting the kernel failed
CMD
mkimage -A arm -O linux -T script -C none -n "boot" -d "$WORK/boot.cmd" "$WORK/boot.scr" >/dev/null
# boot-nand.scr: the boot script for the NAND "script" partition, sourced by
# distro boot (bootcmd_nand) when no SD card boots. Offsets are those of the
# NAND layout (U-Boot patch 0002, the kernel DTS, wiki/NAND-Install.md):
#   fpga   0x400000  optional bitstream as nand_install wrote it from the SD
#                    card: system.bit, system.bit.gz, or a legacy U-Boot image
#                    (erased partition: the PL stays unconfigured)
#   kernel 0x680000  fit.itb (zImage + DTB), loaded to 0x6000000
#   rootfs           UBI, volume "rootfs" (UBIFS) is the root filesystem
# The whole fpga partition is read to 0x4000000 (nand read skips bad blocks)
# and its first bytes tell the format; itest reads little-endian words:
#   00 09 0f f0  .bit header   -> fpga loadb (it parses the header and takes
#                                 the data length from it)
#   1f 8b        gzip          -> unzip to 0x2000000, then fpga loadb
#   27 05 19 56  legacy image  -> fpga loadmk
#   anything else (ff ff ff ff when erased): no bitstream
# nboot reads only the FIT (its size from the image header) and skips bad
# blocks. 0x6000000 keeps a FIT of up to 16 MiB clear of this script at
# scriptaddr (0x3000000).
cat > "$WORK/boot-nand.cmd" <<CMD
echo Booting Alpine from NAND (UBIFS root)
if env exists wdstop; then run wdstop; fi
if test -n "\${ethaddr}" && test -z "\${ethaddr_saved}"; then setenv ethaddr_saved 1; echo boot-nand.scr: first boot, saving MAC address \${ethaddr} in the environment; if saveenv; then echo boot-nand.scr: MAC address saved; else setenv ethaddr_saved; echo boot-nand.scr: saveenv failed, the MAC address changes at every boot; fi; fi
if nand read 0x4000000 0x400000 0x280000; then if itest.l *0x4000000 == 0xf00f0900; then fpga loadb 0 0x4000000 0x280000 || echo boot-nand.scr: loading the bitstream failed; elif itest.w *0x4000000 == 0x8b1f; then unzip 0x4000000 0x2000000 && fpga loadb 0 0x2000000 \${filesize} || echo boot-nand.scr: loading the bitstream failed; elif itest.l *0x4000000 == 0x56190527; then fpga loadmk 0 0x4000000 || echo boot-nand.scr: loading the bitstream failed; else echo boot-nand.scr: no bitstream in fpga, the PL stays unconfigured; fi; else echo boot-nand.scr: reading the fpga partition failed; fi
setenv bootargs console=$CONSOLE earlycon ubi.mtd=rootfs root=ubi0:rootfs rootfstype=ubifs rw rootwait \${bootargs_extra}
if nboot 0x6000000 0 0x680000; then bootm 0x6000000; fi
echo boot-nand.scr: loading or booting the kernel failed
CMD
mkimage -A arm -O linux -T script -C none -n "boot-nand" -d "$WORK/boot-nand.cmd" "$WORK/boot-nand.scr" >/dev/null

echo ">>> 5/6 Partitions"
truncate -s "${BOOT_SIZE_MIB}M" "$WORK/boot.fat"
mkfs.vfat -F 32 -n BOOT "$WORK/boot.fat" >/dev/null
# fit.itb is also what gets written to the NAND "kernel" partition: on the
# board it is /boot/fit.itb once /boot is mounted (wiki/NAND-Install.md).
for f in "$UBOOT_DIR/BOOT.BIN" "$UBOOT_DIR/u-boot.img" "$KERNEL_DIR/fit.itb" \
         "$WORK/uInitrd" "$WORK/boot.scr" "$WORK/boot-nand.scr"; do
    mcopy -i "$WORK/boot.fat" "$f" ::
done

IMG="$OUT/alpine-zynq-s9-$MODE.img"
rm -f "$IMG"
# Layout in MiB: 4 | boot | root (squashfs) | [data]
if [ "$MODE" = persistent ]; then
    TOTAL_MIB=$((4 + BOOT_SIZE_MIB + ROOT_SIZE_MIB + DATA_SIZE_MIB + 1))
else
    TOTAL_MIB=$((4 + BOOT_SIZE_MIB + ROOT_SIZE_MIB + 1))
fi
truncate -s "${TOTAL_MIB}M" "$IMG"
{
    echo "label: dos"
    echo "unit: sectors"
    echo "start=$((4*2048)), size=$((BOOT_SIZE_MIB*2048)), type=c, bootable"
    echo "start=$(((4+BOOT_SIZE_MIB)*2048)), size=$((ROOT_SIZE_MIB*2048)), type=83"
    if [ "$MODE" = persistent ]; then
        echo "start=$(((4+BOOT_SIZE_MIB+ROOT_SIZE_MIB)*2048)), size=$((DATA_SIZE_MIB*2048)), type=83"
    fi
} | sfdisk --quiet "$IMG"
dd if="$WORK/boot.fat" of="$IMG" bs=1M seek=4 conv=notrunc status=none
dd if="$WORK/rootfs.squashfs" of="$IMG" bs=1M seek=$((4 + BOOT_SIZE_MIB)) conv=notrunc status=none
if [ "$MODE" = persistent ]; then
    truncate -s "${DATA_SIZE_MIB}M" "$WORK/data.ext4"
    mke2fs -q -t ext4 -L overlay "$WORK/data.ext4"
    dd if="$WORK/data.ext4" of="$IMG" bs=1M seek=$((4 + BOOT_SIZE_MIB + ROOT_SIZE_MIB)) conv=notrunc status=none
fi

echo ">>> 6/6 Outputs"
cp "$WORK/initramfs.cpio.gz" "$OUT/initramfs.cpio.gz"   # raw cpio, used by the QEMU test
echo ">>> Done: $IMG ($(du -h "$IMG" | cut -f1) on disk, ${TOTAL_MIB} MiB)"
sfdisk -l "$IMG" | sed -n '/Device/,$p'
