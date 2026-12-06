#!/bin/sh
# Pack zImage + DTB into fit.itb, the one kernel file of the Antminer S9:
# boot.scr loads it from the SD card, boot-nand.scr from the NAND "kernel"
# partition (16 MiB), both start it with bootm (wiki/NAND-Install.md).
# Usage: make-fit-antminer-s9.sh ZIMAGE DTB OUT_FIT [RELEASE]
# The zImage is a "kernel_noload" image: U-Boot runs it where the FIT lies
# (0x6000000) and its decompressor unpacks the kernel to 0x8000, well below.
# A raw Image is not used: in QEMU a raw Image started by bootm saw no RAM
# ("Ignoring memory block 0x0 - 0x20000000"), while this zImage FIT boots
# (scripts/test-uboot-qemu.py).
# Needs mkimage (u-boot-tools) and dtc.
set -eu

[ $# -ge 3 ] || { echo "Usage: $0 ZIMAGE DTB OUT_FIT [RELEASE]" >&2; exit 1; }
ZIMAGE=$1 DTB=$2 OUT_FIT=$3 RELEASE=${4:-}
for f in "$ZIMAGE" "$DTB"; do
    [ -f "$f" ] || { echo "Missing: $f" >&2; exit 1; }
done
command -v mkimage >/dev/null || { echo "Missing: mkimage (u-boot-tools)" >&2; exit 1; }

FIT_DIR=$(mktemp -d)
trap 'rm -rf "$FIT_DIR"' EXIT
cp "$ZIMAGE" "$FIT_DIR/zImage"
cp "$DTB" "$FIT_DIR/devicetree.dtb"
cat > "$FIT_DIR/fit.its" <<ITS
/dts-v1/;

/ {
	description = "Alpine Linux for the Antminer S9${RELEASE:+ (Linux $RELEASE)}";
	#address-cells = <1>;

	images {
		kernel-1 {
			description = "Linux${RELEASE:+ $RELEASE} (zImage)";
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
OUT_ABS=$(cd "$(dirname "$OUT_FIT")" && pwd)/$(basename "$OUT_FIT")
(cd "$FIT_DIR" && mkimage -f fit.its "$OUT_ABS" >/dev/null)
FIT_SIZE=$(stat -c %s "$OUT_ABS")
[ "$FIT_SIZE" -le 16777216 ] || {
    echo "fit.itb is $FIT_SIZE bytes, larger than the 16 MiB NAND kernel partition" >&2
    exit 1
}
echo ">>> $OUT_ABS: $FIT_SIZE bytes"
