#!/bin/sh
# Build a Linux kernel (zImage + dtb + modules) for the Bitmain Antminer S9,
# plus fit.itb (zImage + dtb): the kernel file the SD card and NAND boot from.
# The S9 is not in mainline Linux, so its DTS comes from kernel/antminer-s9/.
# Run on a Debian/Ubuntu host; root is needed only to install packages:
#   sudo apt-get install build-essential bc bison flex libssl-dev libelf-dev \
#       libncurses-dev gcc-arm-linux-gnueabihf device-tree-compiler kmod \
#       u-boot-tools
# Options: KERNEL_TAG, KERNEL_URL, WORKDIR, OUT, EXTRA_PATCH_DIRS,
# EXTRA_CONFIG, EXTRA_MODULE_DIRS (below)
#
# Patches: every *.patch in kernel/antminer-s9/patches is applied in name
# order (board patches; a new one there is picked up automatically), then
# the *.patch files of EXTRA_PATCH_DIRS: a space-separated list of
# directories outside this repository (no spaces in the paths), in the given
# order, the files of each in name order. Patches are git diff / git
# format-patch output against the tree of KERNEL_TAG. Each run starts from
# the clean tag (WORKDIR/linux is reset), so a removed or changed patch does
# not stay in the tree; build outputs are kept.
# EXTRA_CONFIG: space-separated config fragments ("CONFIG_FOO=y" lines)
# merged after kernel/antminer-s9/antminer_s9.config, e.g. to enable a driver
# a patch adds; the build fails if an option does not make it into .config.
#   EXTRA_PATCH_DIRS="$HOME/s9-patches" EXTRA_CONFIG="$HOME/s9-patches/drivers.config" \
#       sh scripts/build-kernel-antminer-s9.sh
#
# EXTRA_MODULE_DIRS: out-of-tree drivers kept outside this repository, a
# space-separated list of directories (no spaces in the paths), each with a
# Kbuild or Makefile ("obj-m += foo.o"). They are built against this kernel
# tree after the kernel and installed into OUT/modules under
# lib/modules/<release>/extra, so modules.tar.gz and the image carry them.
# A later directory sees the symbols the earlier ones export. Example:
#   EXTRA_MODULE_DIRS="$HOME/drivers/foo $HOME/drivers/bar" \
#       sh scripts/build-kernel-antminer-s9.sh
set -eu

KERNEL_TAG=${KERNEL_TAG:-v6.6.164}
KERNEL_URL=${KERNEL_URL:-https://github.com/gregkh/linux.git}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
BOARD_DIR=$(cd "$SCRIPT_DIR/../kernel/antminer-s9" && pwd -P)
WORKDIR=${WORKDIR:-"$(pwd)/kernel-build"}
OUT=${OUT:-"$WORKDIR/out"}
EXTRA_MODULE_DIRS=${EXTRA_MODULE_DIRS:-}
EXTRA_PATCH_DIRS=${EXTRA_PATCH_DIRS:-}
EXTRA_CONFIG=${EXTRA_CONFIG:-}
. "$SCRIPT_DIR/lib-patches.sh"

for cmd in git make arm-linux-gnueabihf-gcc bc bison flex dtc depmod mkimage; do
    command -v "$cmd" >/dev/null || { echo "Missing: $cmd" >&2; exit 1; }
done

# Absolute paths (make M= needs them), resolved before the cd below.
PATCH_DIRS=$(resolve_dirs EXTRA_PATCH_DIRS "$EXTRA_PATCH_DIRS")
CONFIGS=$(resolve_files EXTRA_CONFIG "$EXTRA_CONFIG")
EXTRA_DIRS=
for dir in $EXTRA_MODULE_DIRS; do
    [ -d "$dir" ] || { echo "EXTRA_MODULE_DIRS: no directory $dir" >&2; exit 1; }
    dir=$(cd "$dir" && pwd -P)
    [ -f "$dir/Kbuild" ] || [ -f "$dir/Makefile" ] || {
        echo "EXTRA_MODULE_DIRS: $dir has no Kbuild or Makefile" >&2; exit 1; }
    EXTRA_DIRS="$EXTRA_DIRS $dir"
done

mkdir -p "$WORKDIR" "$OUT"
if [ ! -d "$WORKDIR/linux/.git" ]; then
    git clone --depth 1 --branch "$KERNEL_TAG" "$KERNEL_URL" "$WORKDIR/linux"
fi
cd "$WORKDIR/linux"
reset_tree

# DTS directory is arch/arm/boot/dts/xilinx on 6.5+ and arch/arm/boot/dts before.
if [ -d arch/arm/boot/dts/xilinx ]; then DTS_DIR=arch/arm/boot/dts/xilinx; else DTS_DIR=arch/arm/boot/dts; fi
cp "$BOARD_DIR/zynq-antminer-s9.dts" "$DTS_DIR/"
grep -q 'zynq-antminer-s9.dtb' "$DTS_DIR/Makefile" || \
    sed -i '0,/zynq-zc702.dtb/s//zynq-antminer-s9.dtb \\\n\tzynq-zc702.dtb/' "$DTS_DIR/Makefile"
grep -q 'zynq-antminer-s9.dtb' "$DTS_DIR/Makefile" || { echo "Cannot register DTB in $DTS_DIR/Makefile" >&2; exit 1; }

# Board patches, then the external ones (EXTRA_PATCH_DIRS).
# shellcheck disable=SC2086
apply_patch_dirs "$BOARD_DIR/patches" $PATCH_DIRS

export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
# Set but empty: with CONFIG_LOCALVERSION_AUTO off (antminer_s9.config) the
# release then gets no "+"/"-dirty" suffix from the Makefile edited above.
export LOCALVERSION=
make multi_v7_defconfig
# shellcheck disable=SC2086
scripts/kconfig/merge_config.sh -m .config "$BOARD_DIR/antminer_s9.config" $CONFIGS
make olddefconfig
# shellcheck disable=SC2086
check_config_fragments "$BOARD_DIR/antminer_s9.config" $CONFIGS
grep -qx '# CONFIG_LOCALVERSION_AUTO is not set' .config || \
    { echo "CONFIG_LOCALVERSION_AUTO is still on" >&2; exit 1; }
make -j"$(nproc)" zImage modules dtbs
RELEASE=$(cat include/config/kernel.release)
case "$RELEASE" in *dirty*|*+) echo "Unexpected kernel release: $RELEASE" >&2; exit 1 ;; esac

cp arch/arm/boot/zImage "$OUT/"
cp "$DTS_DIR/zynq-antminer-s9.dtb" "$OUT/devicetree.dtb"
# Modules of an earlier run (a removed patch or external driver, another
# kernel version) must not stay behind in OUT.
rm -rf "$OUT/modules"
make INSTALL_MOD_PATH="$OUT/modules" modules_install >/dev/null

# Out-of-tree modules (EXTRA_MODULE_DIRS). modules_install runs depmod.
SYMS=
for dir in $EXTRA_DIRS; do
    echo ">>> External modules: $dir"
    make -j"$(nproc)" M="$dir" KBUILD_EXTRA_SYMBOLS="$SYMS" modules
    make M="$dir" INSTALL_MOD_PATH="$OUT/modules" INSTALL_MOD_DIR=extra modules_install >/dev/null
    SYMS="${SYMS:+$SYMS }$dir/Module.symvers"
done
if [ -n "$EXTRA_DIRS" ]; then
    found=0
    for ko in "$OUT/modules/lib/modules/$RELEASE/extra"/*.ko*; do
        [ -e "$ko" ] || continue
        found=1
        magic=$(modinfo -F vermagic "$ko")
        case "$magic" in "$RELEASE "*) ;; *)
            echo "$ko: vermagic '$magic', kernel $RELEASE" >&2; exit 1 ;;
        esac
        echo ">>>   $(basename "$ko") ($magic)"
    done
    [ "$found" = 1 ] || { echo "EXTRA_MODULE_DIRS: no module was installed" >&2; exit 1; }
fi
cp .config "$OUT/config"

# fit.itb (zImage + DTB): the kernel file the SD card and NAND boot from
# (scripts/make-fit-antminer-s9.sh, wiki/NAND-Install.md).
sh "$SCRIPT_DIR/make-fit-antminer-s9.sh" "$OUT/zImage" "$OUT/devicetree.dtb" "$OUT/fit.itb" "$RELEASE"
FIT_SIZE=$(stat -c %s "$OUT/fit.itb")
echo ">>> Done ($RELEASE): $OUT/zImage, devicetree.dtb, fit.itb ($FIT_SIZE bytes), modules/, config"
[ -z "$EXTRA_DIRS" ] || echo ">>> External modules in $OUT/modules/lib/modules/$RELEASE/extra"
