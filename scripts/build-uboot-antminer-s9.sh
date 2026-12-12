#!/bin/sh
# Build U-Boot (SPL + u-boot.img) for the Bitmain Antminer S9 control board
# using the board support that is part of mainline U-Boot
# (configs/bitmain_antminer_s9_defconfig, available since v2026.07) plus the
# board patches in uboot/antminer-s9/patches (boot from NAND).
# The same BOOT.BIN and u-boot.img boot from the SD card and from NAND.
# Run on a Debian/Ubuntu host; root is needed only to install packages:
#   sudo apt-get install build-essential bison flex libssl-dev libgnutls28-dev \
#       python3 python3-dev python3-setuptools swig device-tree-compiler \
#       gcc-arm-linux-gnueabihf bc
# Options: UBOOT_TAG, UBOOT_URL, WORKDIR, OUT, EXTRA_PATCH_DIRS, EXTRA_CONFIG,
# QEMU_TEST_ELF=1 (see the end of the script)
#
# Patches: every *.patch in uboot/antminer-s9/patches is applied in name
# order (board patches; a new one there is picked up automatically), then
# the *.patch files of EXTRA_PATCH_DIRS: a space-separated list of
# directories outside this repository (no spaces in the paths), in the given
# order, the files of each in name order. Patches are git diff / git
# format-patch output against UBOOT_TAG with the board patches applied. Each
# run starts from the clean tag (WORKDIR/u-boot is reset), so a removed or
# changed patch does not stay in the tree; build outputs are kept.
# EXTRA_CONFIG: space-separated config fragments ("CONFIG_FOO=y" lines)
# merged after bitmain_antminer_s9_defconfig; the build fails if an option
# does not make it into .config. The options the board needs (checked below)
# cannot be changed this way.
set -eu

UBOOT_TAG=${UBOOT_TAG:-v2026.10}
UBOOT_URL=${UBOOT_URL:-https://github.com/u-boot/u-boot.git}
WORKDIR=${WORKDIR:-"$(pwd)/uboot-build"}
OUT=${OUT:-"$WORKDIR/out"}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
BOARD_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)/uboot/antminer-s9"
EXTRA_PATCH_DIRS=${EXTRA_PATCH_DIRS:-}
EXTRA_CONFIG=${EXTRA_CONFIG:-}
. "$SCRIPT_DIR/lib-patches.sh"

for cmd in git make arm-linux-gnueabihf-gcc dtc bison flex swig; do
    command -v "$cmd" >/dev/null || { echo "Missing: $cmd" >&2; exit 1; }
done

# Absolute paths, resolved before the cd below.
PATCH_DIRS=$(resolve_dirs EXTRA_PATCH_DIRS "$EXTRA_PATCH_DIRS")
CONFIGS=$(resolve_files EXTRA_CONFIG "$EXTRA_CONFIG")

mkdir -p "$WORKDIR" "$OUT"
if [ ! -d "$WORKDIR/u-boot/.git" ]; then
    git clone --depth 1 --branch "$UBOOT_TAG" "$UBOOT_URL" "$WORKDIR/u-boot"
fi
cd "$WORKDIR/u-boot"
reset_tree

[ -f configs/bitmain_antminer_s9_defconfig ] || {
    echo "$UBOOT_TAG has no bitmain_antminer_s9_defconfig (need >= v2026.07)" >&2
    exit 1
}

# Board patches, then the external ones (EXTRA_PATCH_DIRS).
#   0001  zynq NAND driver in SPL: SPL loads u-boot.img from NAND
#   0002  S9 defconfig/env: SPL NAND, NAND layout, boot script in NAND
# shellcheck disable=SC2086
apply_patch_dirs "$BOARD_DIR/patches" $PATCH_DIRS

export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
# Version string "2026.10" as in the tag: the patches leave the git tree
# modified, and with LOCALVERSION_AUTO (on in the defconfig) setlocalversion
# appends "-dirty" (SPL and U-Boot banners, u-boot.img name). With it off and
# LOCALVERSION set but empty, it appends nothing, not even "+".
export LOCALVERSION=
make bitmain_antminer_s9_defconfig
scripts/config --disable LOCALVERSION_AUTO
# The mainline defconfig leaves CONFIG_USE_BOOTCOMMAND off, so the default
# environment has no bootcmd: without a saved environment U-Boot counts down
# and stops at the prompt. Boot through distro boot: it finds boot.scr on the
# SD card, and without a bootable SD card sources the boot script in NAND
# (bootcmd_nand at CONFIG_BOOT_SCRIPT_OFFSET; see wiki/NAND-Install.md).
scripts/config --enable USE_BOOTCOMMAND --set-str BOOTCOMMAND "run distro_bootcmd"
# unzip: boot.scr and boot-nand.scr load a gzip-compressed bitstream
# (system.bit.gz, the Vivado .bit file packed with gzip). CONFIG_GZIP is
# already on for gzip-compressed FIT/legacy images.
scripts/config --enable CMD_UNZIP
if [ -n "$CONFIGS" ]; then
    # shellcheck disable=SC2086
    scripts/kconfig/merge_config.sh -m .config $CONFIGS
fi
make olddefconfig
# shellcheck disable=SC2086
[ -z "$CONFIGS" ] || check_config_fragments $CONFIGS
# The options the patches add must survive olddefconfig.
for opt in 'CONFIG_BOOTCOMMAND="run distro_bootcmd"' CONFIG_CMD_UNZIP=y CONFIG_SPL_NAND_SUPPORT=y CONFIG_SPL_MTD=y CONFIG_SPL_OF_TRANSLATE=y \
           CONFIG_SYS_NAND_U_BOOT_OFFS=0x100000 CONFIG_ENV_OFFSET=0x300000 \
           CONFIG_ENV_RANGE=0x80000 CONFIG_BOOT_SCRIPT_OFFSET=0x380000; do
    grep -qx "$opt" .config || { echo "Missing in .config: $opt" >&2; exit 1; }
done
make -j"$(nproc)"
RELEASE=$(cat include/config/uboot.release)
case "$RELEASE" in *dirty*|*+|*-g*) echo "Unexpected U-Boot version: $RELEASE" >&2; exit 1 ;; esac

# The BootROM reads the SPL from the first NAND block (128 KiB); keep it there.
SPL_SIZE=$(stat -c %s spl/boot.bin)
[ "$SPL_SIZE" -le 131072 ] || {
    echo "spl/boot.bin is $SPL_SIZE bytes, more than one NAND block (131072)" >&2
    exit 1
}

# SPL path: spl/boot.bin becomes BOOT.BIN, u-boot.img goes next to it.
cp spl/boot.bin "$OUT/BOOT.BIN"
cp u-boot.img "$OUT/u-boot.img"
echo ">>> Done (U-Boot $RELEASE): $OUT/BOOT.BIN ($SPL_SIZE bytes) and $OUT/u-boot.img" \
     "(on the FAT partition of the SD card, or in NAND: wiki/NAND-Install.md)"

# QEMU_TEST_ELF=1: also build the QEMU test files for scripts/test-uboot-qemu.py
# (none of them for the board):
# - u-boot-qemu-test.elf: QEMU's xilinx-zynq-a9 reports no SD/NAND boot mode,
#   so env_init() finds no environment location and U-Boot stops; this build
#   applies uboot/antminer-s9/qemu-test/u-boot-qemu.patch: the environment is
#   uboot.env on the FAT partition of the card, as on an SD boot of the board
#   (boot.scr saves the MAC address there), and the PHY is at QEMU's MDIO
#   address 7, so U-Boot has eth0. The patch is reverted afterwards.
# - spl-qemu-test.bin: the board's SPL (same config and patches) with
#   uboot/antminer-s9/qemu-test/spl-qemu.patch on top: no ps7_init (QEMU has
#   no DDR controller model) and SD boot whatever the boot mode register says.
#   It checks that SPL starts (driver model with the NAND driver bound) and
#   loads u-boot.img from the SD card. The patch is reverted afterwards.
if [ "${QEMU_TEST_ELF:-0}" = 1 ]; then
    QEMU_PATCH="$BOARD_DIR/qemu-test/spl-qemu.patch"
    git apply "$QEMU_PATCH"
    make -j"$(nproc)" spl/u-boot-spl-dtb.bin
    cp spl/u-boot-spl-dtb.bin "$OUT/spl-qemu-test.bin"
    git apply -R "$QEMU_PATCH"
    echo ">>> QEMU test build: $OUT/spl-qemu-test.bin"

    ENV_PATCH="$BOARD_DIR/qemu-test/u-boot-qemu.patch"
    git apply "$ENV_PATCH"
    make -j"$(nproc)" u-boot.elf
    cp u-boot.elf "$OUT/u-boot-qemu-test.elf"
    git apply -R "$ENV_PATCH"
    echo ">>> QEMU test build: $OUT/u-boot-qemu-test.elf"
fi
