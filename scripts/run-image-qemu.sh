#!/bin/sh
# Run an Antminer S9 SD-card image (from build-image-antminer-s9.sh) in QEMU
# without the board. QEMU emulates a generic Zynq-7000 (xilinx-zynq-a9); it does
# not run U-Boot or the S9 hardware: the kernel and DTB (unpacked from fit.itb)
# and the initramfs are taken from the image's FAT partition and passed to QEMU
# directly; the image is the SD card.
#
# Usage:   sh run-image-qemu.sh alpine-zynq-s9-tmpfs.img[.gz]
# Options (environment):
#   SNAPSHOT=1   (default) discard all writes on exit; the image is never modified
#   SNAPSHOT=0   keep writes in a copy "<image>.qemu.img" next to the image, so
#                a persistent-mode image keeps its data between runs
#   MEM_MIB=512  RAM size (as on the S9)     NET=1  add a user-mode NIC (GEM, NAT)
# The DTB is booted with its ethernet PHY moved to MDIO address 7: QEMU's Zynq GEM
# answers only there, and with the S9 address (1) eth0 cannot be opened, so
# udhcpc loops on "Network is down" and the boot never reaches a login prompt.
# Needs: qemu-system-arm mtools dtc dumpimage
#        (apt-get install qemu-system-arm mtools device-tree-compiler u-boot-tools)
# Exit the emulator with Ctrl+A, then X.
set -eu

IMG=${1:?usage: run-image-qemu.sh IMAGE[.gz]}
SNAPSHOT=${SNAPSHOT:-1}
MEM_MIB=${MEM_MIB:-512}
NET=${NET:-0}
BOOT_OFFSET_MIB=4   # the FAT partition starts at 4 MiB (see build-image-antminer-s9.sh)

for cmd in qemu-system-arm mcopy truncate dtc dumpimage; do
    command -v "$cmd" >/dev/null || { echo "Missing: $cmd" >&2; exit 1; }
done
[ -f "$IMG" ] || { echo "No such file: $IMG" >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

case "$IMG" in
    *.gz)
        RAW="$TMP/image.img"
        gzip -dc "$IMG" > "$RAW"
        [ "$SNAPSHOT" = 1 ] || { echo "SNAPSHOT=0 needs an unpacked .img" >&2; exit 1; }
        ;;
    *) RAW=$IMG ;;
esac

# Kernel, DTB and initramfs come from the image itself: fit.itb holds the
# zImage (image 0) and the DTB (image 1).
OFFSET=$((BOOT_OFFSET_MIB * 1048576))
for f in fit.itb uInitrd; do
    mcopy -i "$RAW@@$OFFSET" "::$f" "$TMP/$f" || { echo "Cannot read $f from the image" >&2; exit 1; }
done
dumpimage -T flat_dt -p 0 -o "$TMP/zImage" "$TMP/fit.itb" >/dev/null
dumpimage -T flat_dt -p 1 -o "$TMP/devicetree.dtb" "$TMP/fit.itb" >/dev/null
tail -c +65 "$TMP/uInitrd" > "$TMP/initramfs.cpio.gz"   # strip the 64-byte U-Boot header

# Move the ethernet PHY to address 7, where QEMU's GEM model has it (see above).
dtc -q -I dtb -O dts "$TMP/devicetree.dtb" |
    sed '/ethernet-phy@[0-9a-f]* {/,/};/ { s/ethernet-phy@[0-9a-f]*/ethernet-phy@7/; s/reg = <[^>]*>;/reg = <0x07>;/; }' |
    dtc -q -I dts -O dtb -o "$TMP/qemu.dtb" -

# QEMU's SD card model needs a power-of-two size, so the card is a padded copy.
if [ "$SNAPSHOT" = 1 ]; then
    CARD="$TMP/card.img"
else
    CARD="$RAW.qemu.img"
fi
if [ ! -f "$CARD" ]; then
    cp --sparse=always "$RAW" "$CARD"
    SIZE=$(stat -c %s "$CARD")
    PAD=1
    while [ "$PAD" -lt "$SIZE" ]; do PAD=$((PAD * 2)); done
    truncate -s "$PAD" "$CARD"
fi

NETARGS=
[ "$NET" = 1 ] && NETARGS="-nic user"

echo ">>> Starting QEMU (Ctrl+A, X to exit). Card: $CARD (snapshot=$SNAPSHOT)" >&2
# shellcheck disable=SC2086
exec qemu-system-arm -M xilinx-zynq-a9 -m "$MEM_MIB" \
    -kernel "$TMP/zImage" -dtb "$TMP/qemu.dtb" -initrd "$TMP/initramfs.cpio.gz" \
    -append "console=ttyPS0,115200 earlycon" \
    -drive "if=sd,format=raw,file=$CARD,snapshot=$([ "$SNAPSHOT" = 1 ] && echo on || echo off)" \
    $NETARGS \
    -display none -monitor none -serial null -serial mon:stdio
