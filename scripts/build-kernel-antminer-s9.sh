#!/bin/sh
# Build a Linux kernel (zImage + dtb + modules) for the Bitmain Antminer S9,
# plus fit.itb (zImage + dtb): the kernel file the SD card and NAND boot from.
# The S9 is not in mainline Linux, so its DTS comes from kernel/antminer-s9/.
# Run on a Debian/Ubuntu host; root is needed only to install packages:
#   sudo apt-get install build-essential bc bison flex libssl-dev libelf-dev \
#       libncurses-dev gcc-arm-linux-gnueabihf device-tree-compiler kmod \
#       u-boot-tools
set -eu

KERNEL_TAG=${KERNEL_TAG:-v6.6.164}
KERNEL_URL=${KERNEL_URL:-https://github.com/gregkh/linux.git}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
BOARD_DIR=$(cd "$SCRIPT_DIR/../kernel/antminer-s9" && pwd -P)
WORKDIR=${WORKDIR:-"$(pwd)/kernel-build"}
OUT=${OUT:-"$WORKDIR/out"}

for cmd in git make arm-linux-gnueabihf-gcc bc bison flex dtc depmod mkimage; do
    command -v "$cmd" >/dev/null || { echo "Missing: $cmd" >&2; exit 1; }
done

mkdir -p "$WORKDIR" "$OUT"
if [ ! -d "$WORKDIR/linux/.git" ]; then
    git clone --depth 1 --branch "$KERNEL_TAG" "$KERNEL_URL" "$WORKDIR/linux"
fi
cd "$WORKDIR/linux"

# DTS directory is arch/arm/boot/dts/xilinx on 6.5+ and arch/arm/boot/dts before.
if [ -d arch/arm/boot/dts/xilinx ]; then DTS_DIR=arch/arm/boot/dts/xilinx; else DTS_DIR=arch/arm/boot/dts; fi
cp "$BOARD_DIR/zynq-antminer-s9.dts" "$DTS_DIR/"
grep -q 'zynq-antminer-s9.dtb' "$DTS_DIR/Makefile" || \
    sed -i '0,/zynq-zc702.dtb/s//zynq-antminer-s9.dtb \\\n\tzynq-zc702.dtb/' "$DTS_DIR/Makefile"
grep -q 'zynq-antminer-s9.dtb' "$DTS_DIR/Makefile" || { echo "Cannot register DTB in $DTS_DIR/Makefile" >&2; exit 1; }

# Board patches (kernel/antminer-s9/patches/*.patch), applied once: a patch
# that already reverse-applies is in the tree from an earlier run.
for patch in "$BOARD_DIR"/patches/*.patch; do
    [ -e "$patch" ] || continue
    if git apply --reverse --check "$patch" 2>/dev/null; then
        echo ">>> Already applied: $(basename "$patch")"
    else
        git apply "$patch"
        echo ">>> Applied: $(basename "$patch")"
    fi
done

export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
# Set but empty: with CONFIG_LOCALVERSION_AUTO off (antminer_s9.config) the
# release then gets no "+"/"-dirty" suffix from the Makefile edited above.
export LOCALVERSION=
make multi_v7_defconfig
scripts/kconfig/merge_config.sh -m .config "$BOARD_DIR/antminer_s9.config"
make olddefconfig
# merge_config.sh -m does not fail on options olddefconfig drops: check them.
grep -v '^#' "$BOARD_DIR/antminer_s9.config" | grep '=' | while read -r opt; do
    grep -qx "$opt" .config || { echo "Kernel option not applied: $opt" >&2; exit 1; }
done
grep -qx '# CONFIG_LOCALVERSION_AUTO is not set' .config || \
    { echo "CONFIG_LOCALVERSION_AUTO is still on" >&2; exit 1; }
make -j"$(nproc)" zImage modules dtbs
RELEASE=$(cat include/config/kernel.release)
case "$RELEASE" in *dirty*|*+) echo "Unexpected kernel release: $RELEASE" >&2; exit 1 ;; esac

cp arch/arm/boot/zImage "$OUT/"
cp "$DTS_DIR/zynq-antminer-s9.dtb" "$OUT/devicetree.dtb"
make INSTALL_MOD_PATH="$OUT/modules" modules_install >/dev/null
cp .config "$OUT/config"

# fit.itb (zImage + DTB): the kernel file the SD card and NAND boot from
# (scripts/make-fit-antminer-s9.sh, wiki/NAND-Install.md).
sh "$SCRIPT_DIR/make-fit-antminer-s9.sh" "$OUT/zImage" "$OUT/devicetree.dtb" "$OUT/fit.itb" "$RELEASE"
FIT_SIZE=$(stat -c %s "$OUT/fit.itb")
echo ">>> Done ($RELEASE): $OUT/zImage, devicetree.dtb, fit.itb ($FIT_SIZE bytes), modules/, config"
