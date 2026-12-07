#!/bin/sh
# One command for a ready-to-write SD-card image for the Bitmain Antminer S9:
# builds U-Boot, the kernel and the Alpine rootfs from source and assembles the
# image (SquashFS + OverlayFS), in that order, with the scripts next to this one.
# Run on Ubuntu 22.04/24.04 (also in WSL2) as an ordinary user; sudo is asked for
# the rootfs and image steps (chroot, mounts, file ownership).
#
#   sh scripts/build-all-antminer-s9.sh --install-deps   # first time: apt packages
#   sh scripts/build-all-antminer-s9.sh
#
# Result: $BUILD_DIR/alpine-zynq-s9-persistent.img (and -tmpfs.img with
# MODES="tmpfs persistent"), written to the card with dd or balenaEtcher.
# Options (environment):
#   BUILD_DIR=./s9-build      everything is built here (not under /mnt/* in WSL)
#   MODES=persistent          image variants: persistent (changes kept on
#                             partition 3), tmpfs (changes in RAM), or both
#   ROOT_PASSWORD_HASH=...    root password (openssl passwd -6); default: empty
#                             root password, console login without one
#   KERNEL_TAG, KERNEL_EXTRA_PATCH_DIRS, KERNEL_EXTRA_CONFIG, EXTRA_MODULE_DIRS
#                             passed to build-kernel-antminer-s9.sh (its
#                             EXTRA_PATCH_DIRS, EXTRA_CONFIG, EXTRA_MODULE_DIRS)
#   UBOOT_TAG, UBOOT_EXTRA_PATCH_DIRS, UBOOT_EXTRA_CONFIG
#                             passed to build-uboot-antminer-s9.sh
#   ALPINE_BRANCH, MIRROR     passed to build-alpine-zynq-rootfs.sh
#   ROOTFS_TAR=...            use this rootfs archive (for example
#                             alpine-zynq-rootfs.tar.gz of a release) instead of
#                             building the rootfs
#   UBOOT_DIR=...             use BOOT.BIN and u-boot.img from this directory
#                             instead of building U-Boot
# A second run is incremental for U-Boot and the kernel; the rootfs is always
# built afresh (apk.static is kept).
set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
BUILD_DIR=${BUILD_DIR:-"$(pwd)/s9-build"}
MODES=${MODES:-persistent}
ROOTFS_TAR=${ROOTFS_TAR:-}
UBOOT_DIR=${UBOOT_DIR:-}

APT_PACKAGES="build-essential git wget bc bison flex libssl-dev libelf-dev
    libncurses-dev libgnutls28-dev python3 python3-dev python3-setuptools swig
    gcc-arm-linux-gnueabihf device-tree-compiler kmod u-boot-tools
    qemu-user-static binfmt-support squashfs-tools cpio gzip mtools dosfstools
    e2fsprogs fdisk qemu-system-arm"

die() { echo "build-all: $*" >&2; exit 1; }
step() { echo; echo "===== $* ====="; }

if [ "$(id -u)" -eq 0 ]; then SUDO=; else
    SUDO=sudo
    command -v sudo >/dev/null || die "sudo is needed for the rootfs and image steps"
fi

case "${1:-}" in
    --install-deps)
        # shellcheck disable=SC2086
        $SUDO apt-get update && $SUDO apt-get install -y $APT_PACKAGES
        ;;
    "") ;;
    -h|--help) sed -n '2,/^set -eu/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument $1 (--install-deps, --help)" ;;
esac

for m in $MODES; do
    case "$m" in tmpfs|persistent) ;; *) die "MODES: tmpfs and/or persistent, not $m" ;; esac
done
[ -n "$MODES" ] || die "MODES is empty"

# --- Host checks -----------------------------------------------------------
missing=
for cmd in git make wget bc bison flex swig arm-linux-gnueabihf-gcc dtc depmod \
           mkimage qemu-arm-static mksquashfs cpio gzip mcopy mkfs.vfat mke2fs \
           sfdisk chroot; do
    command -v "$cmd" >/dev/null || missing="$missing $cmd"
done
[ -z "$missing" ] || die "missing:$missing
Install the packages: sh $0 --install-deps"

mkdir -p "$BUILD_DIR"
BUILD_DIR=$(cd "$BUILD_DIR" && pwd -P)
case "$BUILD_DIR" in
    /mnt/[a-z]/*) die "$BUILD_DIR is on a Windows drive. Build in the Linux file system
(for example BUILD_DIR=\$HOME/s9-build): the kernel tree has file names that
differ only in case, and NTFS breaks it" ;;
esac
case "$BUILD_DIR" in *" "*) die "BUILD_DIR must not contain spaces: $BUILD_DIR" ;; esac

# ARM binaries in the chroot run through binfmt_misc + qemu-arm-static. In WSL
# without systemd the registration is gone after every WSL restart.
if [ -z "$ROOTFS_TAR" ] && [ ! -e /proc/sys/fs/binfmt_misc/qemu-arm ]; then
    echo ">>> ARM binfmt is not registered, enabling it"
    [ -e /proc/sys/fs/binfmt_misc/register ] || \
        $SUDO mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc || true
    if command -v update-binfmts >/dev/null; then
        $SUDO update-binfmts --enable qemu-arm || true
    fi
    [ -e /proc/sys/fs/binfmt_misc/qemu-arm ] || die "no ARM binfmt (/proc/sys/fs/binfmt_misc/qemu-arm).
Install qemu-user-static and binfmt-support (--install-deps), then:
  sudo update-binfmts --enable qemu-arm
or: sudo systemctl restart systemd-binfmt"
fi

# A value given as an empty environment variable keeps the default of the
# script it is passed to.
keep() { eval "[ -n \"\${$1:-}\" ] && echo \"$1=\${$1}\"" || true; }

# --- 1. U-Boot -------------------------------------------------------------
if [ -n "$UBOOT_DIR" ]; then
    UBOOT_DIR=$(cd "$UBOOT_DIR" && pwd -P)
    [ -f "$UBOOT_DIR/BOOT.BIN" ] && [ -f "$UBOOT_DIR/u-boot.img" ] || \
        die "UBOOT_DIR=$UBOOT_DIR has no BOOT.BIN and u-boot.img"
    step "1/4 U-Boot: taken from $UBOOT_DIR"
else
    step "1/4 U-Boot"
    env WORKDIR="$BUILD_DIR/uboot" OUT="$BUILD_DIR/uboot/out" \
        EXTRA_PATCH_DIRS="${UBOOT_EXTRA_PATCH_DIRS:-}" EXTRA_CONFIG="${UBOOT_EXTRA_CONFIG:-}" \
        $(keep UBOOT_TAG) \
        sh "$SCRIPT_DIR/build-uboot-antminer-s9.sh"
    UBOOT_DIR="$BUILD_DIR/uboot/out"
fi

# --- 2. Kernel -------------------------------------------------------------
step "2/4 Kernel"
env WORKDIR="$BUILD_DIR/kernel" OUT="$BUILD_DIR/kernel/out" \
    EXTRA_PATCH_DIRS="${KERNEL_EXTRA_PATCH_DIRS:-}" EXTRA_CONFIG="${KERNEL_EXTRA_CONFIG:-}" \
    EXTRA_MODULE_DIRS="${EXTRA_MODULE_DIRS:-}" \
    $(keep KERNEL_TAG) \
    sh "$SCRIPT_DIR/build-kernel-antminer-s9.sh"
KERNEL_DIR="$BUILD_DIR/kernel/out"

# --- 3. Rootfs -------------------------------------------------------------
if [ -n "$ROOTFS_TAR" ]; then
    ROOTFS_TAR=$(cd "$(dirname "$ROOTFS_TAR")" && pwd -P)/$(basename "$ROOTFS_TAR")
    [ -f "$ROOTFS_TAR" ] || die "no $ROOTFS_TAR"
    step "3/4 Rootfs: taken from $ROOTFS_TAR"
else
    step "3/4 Rootfs (Alpine)"
    RWORK="$BUILD_DIR/rootfs"
    # Always a fresh rootfs; never delete it while something is mounted in it.
    if grep -q " $RWORK/rootfs/" /proc/mounts; then
        die "something is still mounted under $RWORK/rootfs (see /proc/mounts)"
    fi
    $SUDO rm -rf "$RWORK/rootfs"
    $SUDO env WORKDIR="$RWORK" ROOT_PASSWORD_EMPTY=1 \
        $(keep ALPINE_BRANCH) $(keep MIRROR) \
        sh "$SCRIPT_DIR/build-alpine-zynq-rootfs.sh"
    ROOTFS_TAR="$BUILD_DIR/alpine-zynq-rootfs.tar.gz"
    $SUDO tar --numeric-owner -C "$RWORK/rootfs" -czf "$ROOTFS_TAR" .
fi

# --- 4. Image --------------------------------------------------------------
images=
for mode in $MODES; do
    step "4/4 Image ($mode)"
    if [ -n "${ROOT_PASSWORD_HASH:-}" ]; then
        PW="ROOT_PASSWORD_HASH=$ROOT_PASSWORD_HASH"
    else
        PW="ROOT_PASSWORD_EMPTY=1"
    fi
    $SUDO env "$PW" MODE="$mode" OUT="$BUILD_DIR/image-$mode" \
        ROOTFS_TAR="$ROOTFS_TAR" KERNEL_DIR="$KERNEL_DIR" UBOOT_DIR="$UBOOT_DIR" \
        sh "$SCRIPT_DIR/build-image-antminer-s9.sh"
    img="$BUILD_DIR/alpine-zynq-s9-$mode.img"
    $SUDO mv "$BUILD_DIR/image-$mode/alpine-zynq-s9-$mode.img" "$img"
    $SUDO rm -rf "$BUILD_DIR/image-$mode"
    [ -z "$SUDO" ] || $SUDO chown "$(id -u):$(id -g)" "$img"
    images="$images $img"
done

echo
echo ">>> Ready:"
for img in $images; do echo "    $img"; done
echo ">>> Write it to the SD card (replace sdX, check with lsblk first):"
echo "    sudo dd if=<image> of=/dev/sdX bs=4M conv=fsync status=progress"
echo ">>> In WSL: copy the image to Windows (cp <image> /mnt/c/Users/<user>/) and"
echo "    write it with balenaEtcher or Rufus. Check it in QEMU without the board:"
echo "    sh scripts/run-image-qemu.sh <image>"
