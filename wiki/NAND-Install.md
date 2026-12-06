# Установка Alpine в NAND (Antminer S9)

Как перенести Alpine с SD-карты во встроенную NAND управляющей платы Antminer S9 (Micron MT29F2G08ABAEAWP, 256 МиБ) так, чтобы плата грузилась без карты. Делается вручную, командами из работающего с SD Alpine; отдельного скрипта нет.

Принятая для таких плат схема: загрузчики, окружение и битстрим — в отдельных «сырых» разделах MTD, ядро — FIT-образом (ядро + DTB) в своём разделе, корневая ФС — UBIFS внутри UBI. Сырые разделы пишутся `nandwrite -p` (сам обходит плохие блоки), UBI — `ubiformat`/`ubimkvol`. `dd` на NAND не используют.

## Раскладка NAND

Разделы те же, что у OpenWrt-таргета S9 (`alexsys87/Antminer_S9_OpenWRT_23.05`, `zynq-s9.dts`); в DTS ядра Alpine они заданы так же.

| MTD | Раздел | Смещение, размер | Содержимое | При установке Alpine |
|---|---|---|---|---|
| mtd0 | `boot` | `0x0`, 512 КиБ | `BOOT.BIN` (FSBL/SPL), читает BootROM | не трогается |
| mtd1 | `uboot` | `0x80000`, 2,5 МиБ | `u-boot.img` | не трогается |
| mtd2 | `fpga` | `0x300000`, 4 МиБ | `system.bit.gz` | не трогается |
| mtd3 | `uboot_env` | `0x700000`, 512 КиБ | окружение U-Boot | не трогается |
| mtd4 | `kernel` | `0x780000`, 10 МиБ | `fit.itb` | **`fit.itb` Alpine** |
| mtd5 | `rootfs` | `0x1180000`, ~238 МиБ | UBI, том `rootfs` (UBIFS) | **UBI с системой Alpine** |

## Загрузчик — из OpenWrt-таргета

Загрузку из NAND делает проверенный на плате набор из OpenWrt-таргета S9: `verified-boot.bin` (SPL 2016.03) в `boot`, U-Boot 2025.01 из u-boot-xlnx в `uboot`, его окружение в `uboot_env`. Это окружение уже умеет грузить Linux с UBIFS:

```
bootcmd=if run loaduenv; then ... env import ...; fi; if test -n "${uenvcmd}"; then ... run uenvcmd; fi; echo Booting from NAND ...; run nandboot
nandboot=nand read 0x2000000 fpga; unzip 0x2000000 0x2100000; fpga loadb 0 0x2100000 ${filesize}; nand read 0x2000000 kernel; bootm 0x2000000
bootargs=console=ttyPS0,115200 ubi.mtd=5 root=ubi0:rootfs rootfstype=ubifs rootwait earlyprintk ${mtdparts}
```

Поэтому для Alpine достаточно заменить содержимое `kernel` и `rootfs`. Битстрим из `fpga` по-прежнему загружается, но в DTS Alpine нет узлов PL, ядро к нему не обращается.

Mainline U-Boot из этого репозитория для загрузки из NAND пока не подходит: в его SPL нет поддержки NAND (`SPL_NAND_SUPPORT`), в самом U-Boot нет команд UBI, а окружение в NAND он хранит по `CONFIG_ENV_OFFSET=0x300000` — это раздел `fpga` в раскладке выше.

Если загрузчика OpenWrt в NAND нет, его записывают из файлов пакета `uboot-antminer-s9-verified` OpenWrt-таргета (`verified-boot.bin`, `u-boot.img` из той же сборки, `uboot_env.bin`, `system.bit.gz`) так же, как ядро в шаге 3: `flash_erase /dev/mtdN 0 0 && nandwrite -p /dev/mtdN файл` для mtd0, mtd1, mtd3, mtd2. Это перезапись загрузчика: без резервной копии и рабочей SD-карты не делайте.

## `fit.itb`

Сборка ядра (`scripts/build-kernel-antminer-s9.sh`) кладёт его рядом с `zImage`, сборка образа — на FAT-раздел SD-карты (на плате: `/boot/fit.itb` после `mount /boot`); в CI он в artifact `kernel-antminer-s9`.

| Вариант | Размер | Вывод |
|---|---|---|
| `zImage` с gzip | ~11,1 МБ | не помещается в 10 МиБ |
| `Image` в FIT с gzip | 10,48 МиБ | не помещается |
| `Image` в FIT с LZMA | 7,61 МиБ | помещается, но в QEMU ядро, запущенное `bootm` из такого FIT, не видит память (`OF: fdt: Ignoring memory block 0x0 - 0x20000000`) |
| **`zImage` с XZ в FIT (`kernel_noload`)** | ~7,4 МиБ | помещается; тот же `zImage`, что грузится с SD через `bootz`; в QEMU грузится и через `bootm` FIT |

Поэтому ядро собирается с `CONFIG_KERNEL_XZ=y`, а `fit.itb` содержит `zImage` как `kernel_noload` (U-Boot запускает его прямо там, куда `nandboot` прочитал FIT, — `0x2000000`; распаковщик кладёт ядро в `0x8000`) и DTB. Скрипт сборки падает, если `fit.itb` больше 10 МиБ. Проверить:

```sh
mkimage -l fit.itb    # Kernel Image (no loading done) + Flat Device Tree, config-1
```

## Шаг 1. Проверить NAND

Загрузите Alpine с SD-карты (образ из CI с патчами NAND `0001` и `0002`, см. [Ядро Linux для Antminer S9](Antminer-S9-Kernel.md)) и проверьте:

```sh
dmesg | grep -i -E "nand|bad block"
cat /proc/mtd
```

Нужно: `Bad block table found at page 131008` (и зеркало), без `ECC ... too weak` и `probe ... failed`, в `/proc/mtd` — шесть разделов. Если таблица не находится или последние 4 блока помечены плохими — восстановление в консоли U-Boot описано в [Ядро Linux для Antminer S9](Antminer-S9-Kernel.md#если-на-плате-уже-грузилось-ядро-без-этих-исправлений).

Если в `rootfs` лежит UBI от OpenWrt, он должен подключаться — это заодно проверка патча подстраниц:

```sh
ubiattach -p /dev/mtd5
dmesg | grep -E "sub-page size|VID header offset"   # 512 и 512
mkdir -p /tmp/nand && mount -t ubifs -o ro ubi0:rootfs /tmp/nand && ls /tmp/nand
umount /tmp/nand; ubidetach -p /dev/mtd5
```

`mtd-utils-ubi`, `mtd-utils-flash`, `mtd-utils-nand` в образ уже входят; в старых образах — `apk add mtd-utils-ubi mtd-utils-flash mtd-utils-nand`.

## Шаг 2. Резервная копия

```sh
mkdir -p /root/nand-backup && cd /root/nand-backup
for i in 0 1 2 3 4 5; do nanddump -f mtd$i.bin /dev/mtd$i; done
ls -l
```

В каждом разделе должно быть `ECC failed: 0`. Дамп `rootfs` — около 238 МиБ: в режиме `persistent` он ложится на `mmcblk0p3`, проверьте место (`df -h /`). Сразу унесите копию с платы — перезапись SD-карты новым образом её сотрёт. С компьютера (на плате сначала `passwd`: sshd не пускает с пустым паролем):

```sh
scp -r root@<адрес платы>:/root/nand-backup .
```

Возврат из копии (из Alpine, загруженного с SD):

```sh
flash_erase /dev/mtdN 0 0 && nandwrite -p /dev/mtdN mtdN.bin   # N = 0..4
ubiformat /dev/mtd5 -y -f mtd5.bin                             # UBI, счётчики стираний сохраняются
```

## Шаг 3. Ядро

```sh
mount /boot
mkimage -l /boot/fit.itb | head -5     # если есть mkimage; не обязательно
flash_erase /dev/mtd4 0 0
nandwrite -p /dev/mtd4 /boot/fit.itb
```

Проверка записанного (если в разделе нет плохих блоков):

```sh
SIZE=$(stat -c %s /boot/fit.itb)
nanddump -s 0 -l "$SIZE" -f /tmp/k.bin /dev/mtd4 && head -c "$SIZE" /tmp/k.bin | cmp - /boot/fit.itb && echo OK
```

## Шаг 4. Корневая ФС

```sh
ubidetach -p /dev/mtd5 2>/dev/null
ubiformat /dev/mtd5 -y              # сохраняет счётчики стираний
ubiattach -p /dev/mtd5
ubimkvol /dev/ubi0 -N rootfs -m     # том на всё место; имя rootfs — из bootargs
mkdir -p /tmp/nand /tmp/root
mount -t ubifs ubi0:rootfs /tmp/nand
mount --bind / /tmp/root            # корень без /proc, /sys, /dev и прочих точек монтирования
cp -a /tmp/root/. /tmp/nand/
rm -rf /tmp/nand/root/nand-backup   # копия NAND в NAND не нужна
cat > /tmp/nand/etc/fstab <<'EOF'
ubi0:rootfs / ubifs defaults,noatime 0 0
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devpts /dev/pts devpts defaults 0 0
tmpfs /tmp tmpfs defaults,nosuid,size=64m 0 0
EOF
sync
umount /tmp/root /tmp/nand
ubidetach -p /dev/mtd5
```

Смонтированный UBIFS не кладите в `/mnt`: в образе SquashFS + OverlayFS там точки монтирования initramfs (`/mnt/lower`, `/mnt/upper`). При загрузке с SD корень — overlay, и `mount --bind /` даёт его объединённый вид, то есть систему со всеми изменениями.

UBI в Alpine (с патчем `0002`) создаётся с подстраницей 512 байт, как в OpenWrt: том подключится и ядром OpenWrt.

## Шаг 5. Загрузка из NAND

Переставьте перемычку режима загрузки на NAND и **выньте SD-карту**: `bootcmd` U-Boot из NAND сначала ищет `uEnv.txt` на карте, а на карте с образом Alpine он есть и загрузил бы систему с карты. Без карты `bootcmd` переходит к `nandboot`. В консоли должно быть:

```
Booting from NAND ...
## Loading kernel from FIT Image at 02000000 ...
   Using 'config-1' configuration
     Type:         Kernel Image (no loading done)
...
Starting kernel ...
Linux version 6.6.155 ...
ubi0: attached mtd5 (name "rootfs", ...)
UBIFS (ubi0:0): ...
VFS: Mounted root (ubifs filesystem) ...
```

и дальше — OpenRC и вход root. Если что-то не так — перемычка обратно на SD, карта на место: система с карты и копия NAND остаются.

U-Boot из NAND тоже запускает watchdog (200 с) и в `nandboot` его не останавливает; в Alpine его подхватывает служба `hw-watchdog` в уровне `boot`, через несколько секунд после старта ядра.

## Что проверено

| Что | Результат |
|---|---|
| Сборка `fit.itb` (CI и локально, ядро 6.6.155) | `zImage` с XZ ~7,4 МиБ + DTB, `mkimage -l`: `Kernel Image (no loading done)`, `Flat Device Tree`, `config-1`; размер проверяется при сборке |
| `bootm` этого `fit.itb` через U-Boot в QEMU (`scripts/test-uboot-qemu.py`, сценарий `fit`, тем же способом, что `nandboot`: FIT с адреса `0x2000000`) | ядро и DTB из FIT загружаются, OpenRC стартует |
| NAND на плате (2026-12-06): таблица плохих блоков, разделы, чтение, UBI от OpenWrt | работает: таблица найдена, 6 разделов, UBI подключается (подстраница 512), `nanddump` всех разделов без неисправленных ошибок ECC |
| Запись на NAND из Linux (шаги 3–4), загрузка Alpine из NAND | **на плате ещё не выполнялись** |
