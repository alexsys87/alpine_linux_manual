#!/bin/sh
# Build a Linux kernel (zImage + dtb + modules) for the Bitmain Antminer S9,
# plus fit.itb (zImage + dtb) for the NAND "kernel" partition.
# The S9 is not in mainline Linux, so its DTS comes from kernel/antminer-s9/.
# Run on a Debian/Ubuntu host; root is needed only to install packages:
#   sudo apt-get install build-essential bc bison flex libssl-dev libelf-dev \
#       libncurses-dev gcc-arm-linux-gnueabihf device-tree-compiler kmod \
#       u-boot-tools
set -eu

KERNEL_TAG=${KERNEL_TAG:-v6.6.155}
KERNEL_URL=${KERNEL_URL:-https://github.com/gregkh/linux.git}
BOARD_DIR=$(cd "$(dirname "$0")/../kernel/antminer-s9" && pwd -P)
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

# fit.itb for the NAND "kernel" partition (10 MiB, see wiki/NAND-Install.md).
# It carries the same XZ zImage that boots from the SD card (bootz), as a
# "kernel_noload" image: U-Boot runs the zImage where the FIT lies (0x2000000
# after "nand read") and its decompressor unpacks the kernel to 0x8000, well
# below. A raw Image does not fit (28 MB, LZMA 7.6 MiB), and in QEMU a raw
# Image started by bootm saw no RAM ("Ignoring memory block 0x0 - 0x20000000"),
# while this zImage FIT boots (scripts/test-uboot-qemu.py, scenario fit).
FIT_DIR="$WORKDIR/fit"
rm -rf "$FIT_DIR"
mkdir -p "$FIT_DIR"
cp "$OUT/zImage" "$OUT/devicetree.dtb" "$FIT_DIR/"
cat > "$FIT_DIR/fit.its" <<ITS
/dts-v1/;

/ {
	description = "Alpine Linux for the Antminer S9 (Linux $RELEASE)";
	#address-cells = <1>;

	images {
		kernel-1 {
			description = "Linux $RELEASE (zImage)";
			data = /incbin/("zImage");
			type = "kernel_noload";
			arch = "arm";
			os = "linux";
			compression = "none";
			load = <0>;
			entry = <0>;
			hash-1 { algo = "crc32"; };
			hash-2 { algo = "sha1"; };
		};
		fdt-1 {
			description = "Bitmain Antminer S9 device tree";
			data = /incbin/("devicetree.dtb");
			type = "flat_dt";
			arch = "arm";
			compression = "none";
			hash-1 { algo = "crc32"; };
			hash-2 { algo = "sha1"; };
		};
	};

	configurations {
		default = "config-1";
		config-1 {
			description = "Antminer S9";
			kernel = "kernel-1";
			fdt = "fdt-1";
		};
	};
};
ITS
(cd "$FIT_DIR" && mkimage -f fit.its "$OUT/fit.itb" >/dev/null)
FIT_SIZE=$(stat -c %s "$OUT/fit.itb")
[ "$FIT_SIZE" -le 10485760 ] || \
    { echo "fit.itb is $FIT_SIZE bytes, larger than the 10 MiB NAND kernel partition" >&2; exit 1; }
echo ">>> Done ($RELEASE): $OUT/zImage, devicetree.dtb, fit.itb ($FIT_SIZE bytes), modules/, config"
