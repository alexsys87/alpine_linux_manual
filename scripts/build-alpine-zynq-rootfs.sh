#!/bin/sh
set -eu

ALPINE_BRANCH=${ALPINE_BRANCH:-v3.25}
ARCH=${ARCH:-armv7}
WORKDIR=${WORKDIR:-"$(pwd)/alpine-zynq-build"}
MIRROR=${MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
# Empty (default): take apk.static from the apk-tools-static package of the
# same branch (x86_64), so the host apk matches the target's apk-tools (3.x
# since Alpine 3.23). Set a URL to use a prebuilt apk.static instead.
APK_STATIC_URL=${APK_STATIC_URL:-}
# 1 (default): root has an empty password and logs in without one on the serial
# console (ttyPS0 is in securetty; sshd refuses empty passwords). Set a password
# on the board later with passwd. 0: leave root locked as Alpine ships it.
ROOT_PASSWORD_EMPTY=${ROOT_PASSWORD_EMPTY:-1}

[ "$(id -u)" -eq 0 ] || { echo "Запустите скрипт от root" >&2; exit 1; }
case "$ARCH" in armv7|armhf) ;; *) echo "Поддерживаются armv7/armhf" >&2; exit 1 ;; esac
case "$ROOT_PASSWORD_EMPTY" in 0|1) ;; *) echo "ROOT_PASSWORD_EMPTY: 0 или 1" >&2; exit 1 ;; esac
for cmd in wget mount umount mountpoint chroot; do
    command -v "$cmd" >/dev/null || { echo "Нет $cmd" >&2; exit 1; }
done
QEMU_BIN=$(command -v qemu-arm-static || true)
[ -n "$QEMU_BIN" ] || { echo "Установите qemu-user-static" >&2; exit 1; }
mkdir -p "$WORKDIR"
cd "$WORKDIR"
WORKDIR=$(pwd -P)
ROOTFS="$WORKDIR/rootfs"
[ ! -L "$ROOTFS" ] || { echo "rootfs не должна быть симлинком" >&2; exit 1; }
mkdir -p "$ROOTFS"
for dir in proc sys dev dev/pts; do
    mountpoint -q "$ROOTFS/$dir" && { echo "Сначала размонтируйте $ROOTFS/$dir" >&2; exit 1; }
done

mounted_proc=0
mounted_sys=0
mounted_dev=0
mounted_pts=0
cleanup() {
    status=$?
    trap - EXIT HUP INT TERM
    # Только собственные точки монтирования; обратный порядок обязателен.
    if [ "$mounted_pts" = 1 ]; then umount "$ROOTFS/dev/pts" || status=1; fi
    if [ "$mounted_dev" = 1 ]; then umount "$ROOTFS/dev" || status=1; fi
    if [ "$mounted_sys" = 1 ]; then umount "$ROOTFS/sys" || status=1; fi
    if [ "$mounted_proc" = 1 ]; then umount "$ROOTFS/proc" || status=1; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM

if [ ! -s apk.static ]; then
    if [ -n "$APK_STATIC_URL" ]; then
        wget -O apk.static.part "$APK_STATIC_URL"
    else
        # The apk-tools-static version is read from the branch's x86_64 index.
        HOST_REPO="$MIRROR/$ALPINE_BRANCH/main/x86_64"
        rm -rf apk-tools-static
        mkdir apk-tools-static
        wget -O apk-tools-static/APKINDEX.tar.gz "$HOST_REPO/APKINDEX.tar.gz"
        APK_TOOLS_VER=$(tar -xzOf apk-tools-static/APKINDEX.tar.gz APKINDEX |
            awk '/^$/ { p = 0 } $0 == "P:apk-tools-static" { p = 1 } p && /^V:/ { print substr($0, 3); exit }')
        [ -n "$APK_TOOLS_VER" ] || { echo "Нет apk-tools-static в $HOST_REPO" >&2; exit 1; }
        wget -O apk-tools-static/pkg.apk "$HOST_REPO/apk-tools-static-$APK_TOOLS_VER.apk"
        # .apk is a series of gzip'ed tar segments; GNU tar reads them all.
        tar --warning=no-unknown-keyword -xzf apk-tools-static/pkg.apk \
            -C apk-tools-static sbin/apk.static
        cp apk-tools-static/sbin/apk.static apk.static.part
        rm -rf apk-tools-static
        echo ">>> apk.static из apk-tools-static-$APK_TOOLS_VER ($ALPINE_BRANCH)"
    fi
    mv apk.static.part apk.static
fi
chmod +x apk.static
./apk.static --arch "$ARCH" \
    -X "$MIRROR/$ALPINE_BRANCH/main" \
    -X "$MIRROR/$ALPINE_BRANCH/community" \
    -U --allow-untrusted --root "$ROOTFS" --initdb add alpine-base

cp "$QEMU_BIN" "$ROOTFS/usr/bin/"
cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
cat > "$ROOTFS/etc/apk/repositories" <<EOF
$MIRROR/$ALPINE_BRANCH/main
$MIRROR/$ALPINE_BRANCH/community
EOF
chroot "$ROOTFS" /bin/sh -c 'apk --print-arch' || {
    echo "Не работает ARM binfmt/QEMU; см. Подготовка хоста" >&2
    exit 1
}

# Hardware watchdog feeder. U-Boot on the S9 starts the Zynq SWDT ("Started
# watchdog ... without servicing"); with nobody feeding it the board resets a
# few minutes after boot. The busybox watchdog applet (part of Alpine busybox)
# takes the device over and writes the magic close when stopped cleanly.
mkdir -p "$ROOTFS/etc/conf.d" "$ROOTFS/etc/init.d"
cat > "$ROOTFS/etc/conf.d/hw-watchdog" <<'EOF'
# Settings for /etc/init.d/hw-watchdog
WATCHDOG_DEV=/dev/watchdog
# Reset the board if the watchdog is not fed for this many seconds
WATCHDOG_TIMEOUT=60
# Feed period, seconds
WATCHDOG_INTERVAL=10
EOF
cat > "$ROOTFS/etc/init.d/hw-watchdog" <<'EOF'
#!/sbin/openrc-run
# Feed the hardware watchdog with busybox watchdog (/etc/conf.d/hw-watchdog).

description="Hardware watchdog feeder"

: "${WATCHDOG_DEV:=/dev/watchdog}"
: "${WATCHDOG_TIMEOUT:=60}"
: "${WATCHDOG_INTERVAL:=10}"

command=/sbin/watchdog
command_args="-F -T ${WATCHDOG_TIMEOUT} -t ${WATCHDOG_INTERVAL} ${WATCHDOG_DEV}"
command_background=true
pidfile="/run/${RC_SVCNAME}.pid"

depend() {
	after dev
}

start() {
	# No watchdog device (driver missing): nothing to feed, do not fail the boot
	if [ ! -c "$WATCHDOG_DEV" ]; then
		ewarn "$WATCHDOG_DEV not found, the watchdog is not fed"
		return 0
	fi
	default_start
}

stop() {
	[ -f "$pidfile" ] || return 0
	default_stop
}
EOF
chmod 755 "$ROOTFS/etc/init.d/hw-watchdog"

mkdir -p "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev/pts"
mount -t proc proc "$ROOTFS/proc"; mounted_proc=1
mount -t sysfs sysfs "$ROOTFS/sys"; mounted_sys=1
mount --bind /dev "$ROOTFS/dev"; mounted_dev=1
mount --make-private "$ROOTFS/dev"
mount --bind /dev/pts "$ROOTFS/dev/pts"; mounted_pts=1

# swclock instead of hwclock: the S9 has no RTC, hwclock fails on every boot.
chroot "$ROOTFS" /bin/sh -ec '
    apk update
    apk upgrade
    apk add e2fsprogs e2fsprogs-extra dosfstools parted util-linux kmod \
        busybox-static openssh chrony tzdata nano less iproute2 iptables \
        mtd-utils-ubi mtd-utils-flash mtd-utils-nand
    for svc in devfs dmesg mdev hwdrivers; do rc-update add "$svc" sysinit; done
    for svc in fsck root localmount hostname bootmisc swclock modules sysctl syslog hw-watchdog; do
        rc-update add "$svc" boot
    done
    for svc in networking sshd chronyd local; do rc-update add "$svc" default; done
    for svc in killprocs mount-ro savecache; do rc-update add "$svc" shutdown; done
    echo zynq7010 > /etc/hostname
    ln -sf /usr/share/zoneinfo/Europe/Moscow /etc/localtime
    echo Europe/Moscow > /etc/timezone
    mkdir -p /boot
'

# /boot is not mounted at boot (noauto): the FAT partition only holds boot files,
# and a kernel built without vfat would fail the mount.
# Mount it by hand when needed: mount /boot
cat > "$ROOTFS/etc/fstab" <<'EOF'
/dev/mmcblk0p1 /boot vfat noauto 0 0
/dev/mmcblk0p2 / ext4 defaults,noatime 0 1
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devpts /dev/pts devpts defaults 0 0
tmpfs /tmp tmpfs defaults,nosuid,size=64m 0 0
EOF
sed -i '/^tty[2-6]::/d' "$ROOTFS/etc/inittab"
grep -q '^ttyPS0::' "$ROOTFS/etc/inittab" || \
    echo 'ttyPS0::respawn:/sbin/getty -L 115200 ttyPS0 vt100' >> "$ROOTFS/etc/inittab"
grep -qxF ttyPS0 "$ROOTFS/etc/securetty" || echo ttyPS0 >> "$ROOTFS/etc/securetty"
mkdir -p "$ROOTFS/etc/network"
cat > "$ROOTFS/etc/network/interfaces" <<'EOF'
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
EOF

if [ "$ROOT_PASSWORD_EMPTY" = 1 ]; then
    # '|' never appears in a shadow field, so it is a safe sed delimiter.
    sed -i 's|^root:[^:]*:|root::|' "$ROOTFS/etc/shadow"
fi

echo ">>> rootfs готова: $ROOTFS"
if [ "$ROOT_PASSWORD_EMPTY" = 1 ]; then
    echo ">>> Пароль root пустой: вход с консоли ttyPS0 без пароля, задайте его на плате командой passwd"
else
    echo ">>> root заблокирован, задайте пароль: chroot \"$ROOTFS\" passwd root"
fi
echo ">>> Далее: Загрузочная цепочка и Развёртывание и первая загрузка"
