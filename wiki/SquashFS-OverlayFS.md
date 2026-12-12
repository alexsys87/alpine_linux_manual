# Squashfs + OverlayFS: неизменяемый (read-only) корень для Alpine на Zynq-7010

> Дополнение к основному мануалу «Сборка корневой файловой системы Alpine Linux 3.25 (armv7) для Zynq-7010» ([главная страница вики](Home.md)). Там, в разделе [«Что дальше»](Home.md#что-дальше), был пункт «Squashfs/overlay для read-only корня — если нужна защита от порчи ФС при внезапном отключении питания» — вот эта тема полностью.

## Оглавление

1. [О документе и зачем это нужно](#1-о-документе-и-зачем-это-нужно)
2. [Общая схема](#2-общая-схема)
3. [Stateless (tmpfs) или persistent (отдельный раздел)](#3-stateless-tmpfs-или-persistent-отдельный-раздел)
4. [Необходимые опции ядра](#4-необходимые-опции-ядра)
5. [Разметка SD-карты](#5-разметка-sd-карты)
6. [Сборка SquashFS-образа из готовой rootfs](#6-сборка-squashfs-образа-из-готовой-rootfs)
7. [Кастомный initramfs](#7-кастомный-initramfs)
8. [U-Boot: загрузка initramfs](#8-u-boot-загрузка-initramfs)
9. [Первая загрузка и проверка](#9-первая-загрузка-и-проверка)
10. [Персистентность при stateless-варианте](#10-персистентность-при-stateless-варианте)
11. [Альтернатива: штатный diskless-режим Alpine](#11-альтернатива-штатный-diskless-режим-alpine)
12. [Обновление образа](#12-обновление-образа)
13. [Типичные ошибки](#13-типичные-ошибки)
14. [Готовый образ для Antminer S9: скрипт и CI](#14-готовый-образ-для-antminer-s9-скрипт-и-ci)
15. [Источники и ссылки](#15-источники-и-ссылки)

## 1. О документе и зачем это нужно

По умолчанию основной мануал ([«Сборка rootfs»](Rootfs-Build.md)) разворачивает rootfs на обычный ext4-раздел, доступный на запись (`root=/dev/mmcblk0p2 rw`) — это самый простой вариант, но SD-карты плохо переживают внезапное отключение питания во время записи: даже журналируемый ext4 не гарантирует целостность, если питание пропало посреди записи метаданных. Embedded-устройства обычно выключают именно так — по питанию, а не через `poweroff`.

Стандартное решение — сделать корень **read-only** через SquashFS (сжатая, доступная только для чтения ФС) и добавить сверху записываемый слой через **OverlayFS**, куда уходят все runtime-изменения. Это исключает записи в базовую ФС во время обычной работы, но не гарантирует сохранность самой SD-карты: сбой её контроллера, износ или обрыв питания во время обновления образа могут повредить и read-only данные.

## 2. Общая схема

```mermaid
flowchart TB
    A["SquashFS read-only<br/>раздел 2 SD-карты"] -->|lowerdir| C["OverlayFS"]
    B["tmpfs или раздел 3<br/>upperdir + workdir"] -->|upperdir/workdir| C
    C -->|switch_root| D["/sbin/init (OpenRC)<br/>обычный запуск системы"]
```

Загрузка теперь выглядит иначе, чем в [обычной схеме](Boot-Chain.md#1-как-устроена-загрузка-zynq-7010): U-Boot грузит **три** файла вместо двух — ядро, dtb и **initramfs**. Initramfs собирает overlay ещё до запуска настоящего init'а и передаёт ему управление через `switch_root` — только после этого начинается обычная жизнь системы (OpenRC, сеть и т.д. из [«Сборка rootfs», раздел 4](Rootfs-Build.md#4-настройка-системы-внутри-rootfs)).

## 3. Stateless (tmpfs) или persistent (отдельный раздел)

| | Вариант A: tmpfs (stateless) | Вариант B: отдельный раздел (persistent) |
|---|---|---|
| upperdir/workdir | tmpfs (RAM) | ext4 на отдельном разделе SD-карты |
| Изменения переживают перезагрузку? | Нет — при каждой загрузке система «как новая» | Да |
| Риск повреждения при обрыве питания | Нет runtime-записей в корень на SD (RAM исчезает); аппаратные сбои носителя всё ещё возможны | Записываемый ext4 может повредиться и помешать загрузке; базовый squashfs не изменяется программно, но от сбоя SD не защищён |
| Когда уместно | Устройство не обязано помнить состояние (либо важные данные хранятся отдельно, см. раздел 10) | Нужны логи/конфиг/данные между перезагрузками |

Ниже описаны оба варианта — отличаются только тем, что именно монтируется как upperdir в скрипте `/init` (раздел 7.3).

## 4. Необходимые опции ядра

Дополнение к таблице периферии на странице [«Загрузочная цепочка», раздел 6.3](Boot-Chain.md#63-периферия-zynq-ps-что-включить-в-menuconfig) — без этого overlay-схема не соберётся:

| Опция | Назначение |
|---|---|
| `CONFIG_SQUASHFS=y` | Поддержка SquashFS |
| `CONFIG_SQUASHFS_ZSTD=y` | Компрессия zstd — хороший баланс скорости распаковки и степени сжатия для Cortex-A9 (в `multi_v7_defconfig` обычно по умолчанию включена только `CONFIG_SQUASHFS_ZLIB`) |
| `CONFIG_OVERLAY_FS=y` | Поддержка OverlayFS |
| `CONFIG_TMPFS=y`, `CONFIG_TMPFS_XATTR=y` | tmpfs для backing mounts и upper варианта A; xattr необходимы для корректных copy-up/whiteout. Без них при удалении lower-файлов возможен `I/O error` |
| `CONFIG_PROC_FS=y`, `CONFIG_SYSFS=y` | Псевдо-ФС, которые монтирует `/init` |
| `CONFIG_BLK_DEV_INITRD=y` | Поддержка загрузки initramfs/initrd ядром — без неё загруженный initramfs будет просто проигнорирован |
| `CONFIG_RD_GZIP=y` | Распаковка gzip-сжатого cpio из раздела 7.4 |
| `CONFIG_DEVTMPFS=y` | Автозаполнение `/dev` в initramfs без mdev (обычно уже включено в `multi_v7_defconfig`) |

Драйверы MMC/SD Zynq (`CONFIG_MMC`, `CONFIG_MMC_BLOCK`, `CONFIG_MMC_SDHCI`, `CONFIG_MMC_SDHCI_PLTFM`, `CONFIG_MMC_SDHCI_OF_ARASAN`), а для варианта B также `CONFIG_EXT4_FS`, должны быть встроены (`=y`): этот минимальный initramfs не содержит модулей и не запускает `modprobe`.

## 5. Разметка SD-карты

Новая схема (для варианта B; для A — просто нет третьего раздела):

| # | ФС | Содержимое |
|---|---|---|
| 1 | FAT32 | `BOOT.BIN`, `uImage`/`zImage`, `devicetree.dtb`, `uInitrd`, `boot.scr` |
| 2 | squashfs | боевая rootfs (read-only образ, пишется как есть, не через `mkfs`) |
| 3 (только вариант B) | ext4 | upperdir/workdir overlay (persistent) |

```bash
export SDCARD=/dev/sdX   # ЗАМЕНИТЕ на реальное устройство!

# ВНИМАНИЕ: далее уничтожается разметка и содержимое выбранной карты.
# Сначала размонтируйте все её разделы и проверьте устройство через lsblk.
# Суффиксы ниже рассчитаны на /dev/sdX; для /dev/mmcblkN нужны p1/p2/p3.

sudo parted -s "$SDCARD" mklabel msdos
sudo parted -s "$SDCARD" mkpart primary fat32 4MiB 260MiB
sudo parted -s "$SDCARD" set 1 boot on
sudo parted -s "$SDCARD" mkpart primary 260MiB 760MiB
sudo parted -s "$SDCARD" mkpart primary ext4 760MiB 100%    # только вариант B

sudo mkfs.vfat -F 32 -n BOOT "${SDCARD}1"
# раздел 2 НЕ форматируется обычным mkfs -- в него целиком заливается готовый squashfs-образ (раздел 6)
sudo mkfs.ext4 -L overlay "${SDCARD}3"   # только вариант B
```

Размер раздела 2 (в примере 500 МиБ) подбирайте по фактическому размеру `rootfs.squashfs` из раздела 6, с небольшим запасом — партицию под squashfs, в отличие от обычной ФС, потом не расширить «на лету».

## 6. Сборка SquashFS-образа из готовой rootfs

Из уже собранной по страницам [«Подготовка хоста»](Host-Build-Environment.md) и [«Сборка rootfs»](Rootfs-Build.md) rootfs:

```bash
# На Debian/Ubuntu-хосте, не внутри ARM-chroot:
sudo apt-get install squashfs-tools cpio gzip u-boot-tools
sudo mksquashfs "$ROOTFS" rootfs.squashfs -comp zstd -b 256K -noappend
```

Перед сборкой выйдите из chroot и размонтируйте bind mount `/dev`, `/proc`, `/sys` и прочие временные ФС внутри `$ROOTFS`: они не должны попасть в образ. В `$ROOTFS/etc/fstab` не оставляйте старую запись `/dev/mmcblk0p2 / ext4 ...` и автоматическое монтирование разделов 2/3, уже занятых initramfs. Альтернатива на Alpine-хосте — `apk add squashfs-tools`; `$ROOTFS` здесь всегда путь к исходному дереву на хосте, не путь внутри chroot.

`-comp zstd` — быстрая распаковка на Cortex-A9 при хорошей степени сжатия (не забудьте `CONFIG_SQUASHFS_ZSTD=y` из раздела 4, иначе ядро не сможет смонтировать такой образ); `-b 256K` — размер блока (крупнее — чуть лучше сжатие, чуть больше RAM на кэш блоков при чтении).

Записать образ на раздел 2 — побайтово, не через обычное копирование в файловую систему:

```bash
sudo dd if=rootfs.squashfs of="${SDCARD}2" bs=4M conv=fsync status=progress
```

## 7. Кастомный initramfs

### 7.1 Компоненты

Внутри armv7-chroot ([«Подготовка хоста», раздел 3](Host-Build-Environment.md#3-chroot-окружение-qemu-user-static--binfmt_misc)):

```sh
apk add busybox-static
```

Точное имя файла внутри пакета отличается от дистрибутива к дистрибутиву — проверьте его прежде, чем копировать:

```sh
apk info -L busybox-static
```

### 7.2 Дерево initramfs

```bash
mkdir -p initramfs
mkdir -p initramfs/bin initramfs/proc initramfs/sys initramfs/dev
mkdir -p initramfs/mnt initramfs/newroot

cp "$ROOTFS"/bin/busybox.static initramfs/bin/busybox   # имя файла — см. 7.1
chmod +x initramfs/bin/busybox
```

### 7.3 Скрипт `/init`

```sh
cat > initramfs/init << 'EOF'
#!/bin/busybox sh
set -eu
export PATH=/bin:/sbin
/bin/busybox --install -s /bin
rescue() {
    echo 'initramfs: ошибка загрузки; аварийная shell (exit не продолжает загрузку)' >&2
    exec /bin/busybox sh
}
trap rescue EXIT

wait_device() {
    n=0
    while [ ! -b "$1" ]; do
        n=$((n + 1))
        [ "$n" -lt 30 ] || return 1
        sleep 1
    done
}

mount -t proc none /proc
mount -t sysfs none /sys
mount -t devtmpfs none /dev

wait_device /dev/mmcblk0p2
# Отдельная точка монтирования позволяет перенести всё дерево backing mounts.
mount -t tmpfs -o size=1M tmpfs /mnt
mkdir -p /mnt/lower /mnt/upper
mount -t squashfs -o ro /dev/mmcblk0p2 /mnt/lower

# --- Вариант A: stateless (tmpfs) ---
mount -t tmpfs tmpfs /mnt/upper
# --- Вариант B: persistent -- закомментируйте mount tmpfs выше и включите обе строки:
# wait_device /dev/mmcblk0p3
# mount -t ext4 /dev/mmcblk0p3 /mnt/upper

mkdir -p /mnt/upper/data /mnt/upper/work
mount -t overlay overlay \
    -o lowerdir=/mnt/lower,upperdir=/mnt/upper/data,workdir=/mnt/upper/work \
    /newroot

test -x /newroot/sbin/init
mkdir -p /newroot/mnt /newroot/dev /newroot/proc /newroot/sys
mount --move /mnt /newroot/mnt
mount --move /dev /newroot/dev
mount --move /proc /newroot/proc
mount --move /sys /newroot/sys
exec switch_root /newroot /sbin/init
EOF
chmod +x initramfs/init
```

`switch_root` (апплет busybox) должен вызываться именно из initramfs — это отдельная временная rootfs-в-RAM, которую ядро распаковывает по указанию бутлоадера ещё до монтирования настоящего корня.

При ошибке скрипт останавливается в аварийной shell, а не продолжает загрузку с неверным корнем. Ожидание устройств ограничено примерно 30 секундами; `rootwait` ядра не заменяет это ожидание в пользовательском `/init`. Перенос `/dev`, `/proc`, `/sys` сохраняет их после смены корня, а `/mnt` делает backing mounts доступными для диагностики. Для persistent-варианта при повреждении ext4 сначала нужна его офлайн-проверка/восстановление; автоматического `fsck` или отката на tmpfs здесь нет. Размер tmpfs upper по умолчанию ограничен половиной RAM; запись больших файлов и `apk add` расходуют память, а не место на SD.

### 7.4 Упаковка и обёртка под U-Boot

```bash
cd initramfs
find . -print0 | cpio --null -o -H newc --owner=0:0 | gzip -9 > ../initramfs.cpio.gz
cd ..
mkimage -A arm -O linux -T ramdisk -C gzip -d initramfs.cpio.gz uInitrd
```

## 8. U-Boot: загрузка initramfs

> **Antminer S9.** Здесь общая схема для плат Zynq-7010: ядро (`uImage`/`zImage`) и DTB лежат отдельными файлами. На Antminer S9 ядро и DTB собраны в один файл `fit.itb`, а всю загрузку делает `boot.scr` готового образа. Отдельные файлы ядра и DTB и ручные сценарии ниже для S9 не нужны: см. [«Ядро Linux для Antminer S9»](Antminer-S9-Kernel.md) и [раздел 14](#14-готовый-образ-для-antminer-s9-скрипт-и-ci).

Копируем `uInitrd` на boot-раздел вместе с остальным ([«Развёртывание и первая загрузка», раздел 1](Deployment.md#1-перенос-rootfs-и-загрузочных-файлов-на-sd-карту)), меняем сценарий загрузки ([«Загрузочная цепочка», раздел 9](Boot-Chain.md#9-параметры-и-сценарии-загрузки-u-boot)):

```
fatload mmc 0 0x03000000 uImage
fatload mmc 0 0x02A00000 devicetree.dtb
fatload mmc 0 0x04000000 uInitrd
setenv bootargs console=ttyPS0,115200
bootm 0x03000000 0x04000000 0x02A00000
```

Ключевое отличие от [обычного сценария загрузки](Boot-Chain.md#9-параметры-и-сценарии-загрузки-u-boot): вместо `-` (нет ramdisk) теперь реальный адрес `uInitrd`, а в `bootargs` **не нужны** `root=`/`rootwait` — какой раздел монтировать как корень теперь решает сам initramfs (раздел 7.3), а не ядро напрямую через `root=`.

Адреса приведены как пример: проверьте по размерам файлов и карте RAM, что ядро, dtb, initramfs и области распаковки не перекрываются. Для `zImage` используется `bootz`, а способ передачи ramdisk (legacy `uInitrd` либо raw cpio с `адрес:размер`) зависит от конфигурации U-Boot. Эти команды не заменяют проверку на конкретной плате.

## 9. Первая загрузка и проверка

После входа стоит убедиться, что корень действительно overlay:

```sh
mount | grep -E 'overlay| / '
```

Ожидаемая строка — что-то вроде `overlay on / type overlay (rw,...,lowerdir=/mnt/lower,upperdir=...)`.

Сначала проверьте обычную перезагрузку: создайте файл, выполните `sync`, перезагрузитесь — при варианте A файл исчезнет, при варианте B должен сохраниться. Испытания обрывом питания проводите только на запасной карте с резервной копией: они могут повредить SD/записываемый ext4, и ни сохранность файла, ни успешная загрузка не гарантированы. Одного такого испытания недостаточно для доказательства устойчивости.

## 10. Персистентность при stateless-варианте

Полностью stateless-система обычно всё равно не может позволить себе терять абсолютно всё (ключи SSH-хоста, накопленные данные приложения). Практичный подход — держать *отдельные* пути на persistent-хранилище через bind mount поверх уже собранного overlay, ещё до запуска основных сервисов:

```sh
mkdir -p /mnt/data /var/lib/myapp
mount -t ext4 /dev/mmcblk0p3 /mnt/data
mkdir -p /mnt/data/var-lib-myapp
mount --bind /mnt/data/var-lib-myapp /var/lib/myapp
```

Для этой комбинации нужен третий ext4-раздел даже при tmpfs-upper (раздел 5). Не используйте одновременно раздел 3 как upper и как отдельное data-хранилище. Сервис должен зависеть от `localmount` и запускаться до приложения; сам bind mount без существующего целевого каталога завершается ошибкой.

Такой bind mount можно сделать отдельным ранним OpenRC-сервисом (по образцу [«Кросс-компиляция», раздел 8](Cross-Compilation.md#8-автозапуск-через-openrc)) — тогда для приложения путь `/var/lib/myapp` выглядит как обычная директория, но физически она на persistent-разделе, а всё остальное дерева `/` при перезагрузке сбрасывается.

## 11. Альтернатива: штатный diskless-режим Alpine

У Alpine есть собственный, «из коробки», механизм именно для этого паттерна — **diskless mode**: `mkinitfs` собирает initramfs с поддержкой поиска/распаковки образов, а `lbu` (Local Backup Utility) сохраняет и восстанавливает изменения `/etc` (и других отмеченных путей) через архив `*.apkovl.tar.gz`, который автоматически ищется и применяется при каждой загрузке (`lbu include /path`, `lbu commit`).

Изначально рассчитан на ISO/USB-загрузку (тот же механизм используют официальные Live-образы Alpine), но применялся и для SBC — есть готовые проекты вроде `alpine-diskless-headless` (Raspberry Pi, Rock Pro 64), использующие тот же приём сборки через qemu+chroot с x86_64-хоста, что и весь основной мануал.

Плюсы: меньше кода писать самому, `lbu` — готовый документированный интерфейс для персистентности конфигурации. Минусы: рассчитан прежде всего на «стандартную» загрузку (initramfs ищет корень по метке/UUID через собственный `nlplug-findfs`, ожидает определённую раскладку) — под кастомный U-Boot-стенд его придётся адаптировать, а у механизма репутация «многих подвижных частей» (найти apkovl, применить, домонтировать по новому fstab, доустановить пакеты, продолжить загрузку). Часть опытных пользователей Alpine в продакшене в итоге пишут свой минимальный init, как в разделах 6–8 этого документа, именно ради предсказуемости.

Для знакомства с механизмом живьём — на «обычном» (не Zynq/U-Boot) железе `setup-alpine` с ответом `disk=none` включает diskless-режим со всеми штатными скриптами.

## 12. Обновление образа

Поменяли что-то в rootfs ([«Сборка rootfs», раздел 4](Rootfs-Build.md#4-настройка-системы-внутри-rootfs)) или добавили свой пакет ([«Сборка пакетов»](Packaging.md)) — пересоберите squashfs и перезалейте раздел 2 (раздел 6). Initramfs пересобирать нужно только при изменении самой логики overlay/разметки разделов, а не при обычных обновлениях содержимого rootfs.

Нельзя выполнять `dd` поверх squashfs, который сейчас смонтирован как lower работающего корня: загрузитесь с другого носителя/в recovery либо обновляйте карту на хосте при размонтированных разделах. Обрыв питания при `dd` оставит неполный, незагрузочный образ; для атомарных обновлений нужна отдельная A/B-схема. Persistent-upper может скрывать новые файлы lower старыми копиями и whiteout: перед обновлением предусмотрите резервное копирование данных и сброс/миграцию upper/work при размонтированном overlay.

## 13. Типичные ошибки

| Ошибка | Причина | Решение |
|---|---|---|
| `VFS: Cannot open root device` / initramfs не запускается вовсе | Забыт `CONFIG_BLK_DEV_INITRD=y`, либо `uInitrd` не указан в `bootm`/`bootz` | Раздел 4 (конфиг ядра), раздел 8 (адрес в `bootm`) |
| `mount: mounting /dev/mmcblk0p2 on /mnt/lower failed: Invalid argument` | `CONFIG_SQUASHFS`/`CONFIG_SQUASHFS_ZSTD` не собраны в ядро, либо раздел 2 не содержит squashfs-образ | Раздел 4; проверить, что раздел 2 действительно залит образом (раздел 6) |
| `switch_root: failed to mount moving /newroot to /: Invalid argument` | `mount -t overlay` не отработал (упал раньше по цепочке), либо скрипт запускается не из initramfs | Проверить каждую строку `/init` по отдельности (раздел 7.3); `switch_root` работает только из initramfs |
| Изменения пропадают при варианте B (должны сохраняться) | В `/init` активна строка `mount -t tmpfs` вместо `mount -t ext4 /dev/mmcblk0p3` | Раздел 7.3 — раскомментировать нужный вариант |
| `Kernel panic - not syncing: Attempted to kill init` сразу после `switch_root` | В squashfs нет `/sbin/init` — скорее всего, в `mksquashfs` (раздел 6) попал не тот каталог | Проверить содержимое `$ROOTFS` перед сборкой образа |
| `WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!` при SSH на плату после перезагрузки | Образ `tmpfs`: ключи SSH-хоста создаются заново при каждой загрузке | `ssh-keygen -R <адрес платы>` на компьютере; постоянные ключи — `MODE=persistent` ([раздел 14](#14-готовый-образ-для-antminer-s9-скрипт-и-ci), «Ключи SSH-хоста в `tmpfs`») |
| `apk add` и обычная работа с пакетами не работают | Read-only тут ни при чём — overlay сам по себе полностью доступен на запись; ищите обычные причины (сеть, репозитории) как на странице [«Диагностика»](Troubleshooting.md#1-проблемы-загрузки-и-работы-системы-на-плате) | — |

## 14. Готовый образ для Antminer S9: скрипт и CI

Шаги разделов 5–8 автоматизированы скриптом `scripts/build-image-antminer-s9.sh`: он собирает образ SD-карты **из готовых артефактов**, ничего не компилируя. Собрать всё из исходников одной командой — [«Всё одной командой»](#всё-одной-командой-ubuntu-wsl) ниже.

| Вход | Откуда |
|---|---|
| `ROOTFS_TAR` — `alpine-zynq-rootfs.tar.gz` | [скрипт rootfs](Build-Script.md); в нём должен быть пакет `busybox-static` (он добавлен в список пакетов скрипта) |
| `KERNEL_DIR` — `fit.itb` (ядро + DTB), `modules.tar.gz` или `modules/` | [ядро для S9](Antminer-S9-Kernel.md); `fit.itb` с другим DTB собирает `scripts/make-fit-antminer-s9.sh` |
| `UBOOT_DIR` — `BOOT.BIN`, `u-boot.img` | [U-Boot для S9](Antminer-S9-U-Boot.md) |

```bash
sudo apt-get install -y squashfs-tools cpio gzip u-boot-tools mtools dosfstools e2fsprogs fdisk
sudo MODE=tmpfs ROOTFS_TAR=... KERNEL_DIR=... UBOOT_DIR=... sh scripts/build-image-antminer-s9.sh
```

`MODE=tmpfs` (по умолчанию) — вариант A, `MODE=persistent` — вариант B с третьим ext4-разделом. Дополнительно: `BOOT_SIZE_MIB` (64), `DATA_SIZE_MIB` (128), `OUT`, `CONSOLE`, `ROOT_PASSWORD_HASH` (хеш по `openssl passwd -6`), `ROOT_PASSWORD_EMPTY` (`1` по умолчанию — пустой пароль root, если хеш не задан; `0` — оставить `/etc/shadow` из rootfs как есть). Скрипт делает всё без loop-устройств (отдельные файлы разделов собираются через `mkfs.vfat`/`mcopy`/`mke2fs` и записываются в образ через `dd`), но запускается от root, чтобы сохранить владельцев файлов rootfs. Результат — `alpine-zynq-s9-<режим>.img`: запишите его на SD-карту целиком (`dd` или balenaEtcher).

Внутри образа на FAT-разделе: `BOOT.BIN`, `u-boot.img`, `fit.itb` (ядро + DTB), `uInitrd`, `boot.scr`, а для установки в NAND — `boot-nand.scr` (скрипт загрузки для раздела `script`), см. [Установку Alpine в NAND](NAND-Install.md). Ядро и DTB лежат только в `fit.itb`: этот же файл записывается в раздел `kernel` NAND, так что с SD-карты и из NAND грузится одно и то же ядро; SquashFS (zstd, блок 256K) с запасом 20 % на разделе 2; при `persistent` — ext4 на разделе 3.

Вся загрузка — в `boot.scr`. Скрипт загружает `fit.itb` в `0x6000000` (до 16 МиБ, сборка образа проверяет размер) и `uInitrd` в `0x5000000`, затем выполняет `bootm 0x6000000 0x5000000`: ядро запускается прямо из FIT (`kernel_noload`), DTB берётся из FIT. Сам `boot.scr` лежит в `0x3000000`. Те же адреса использует `boot-nand.scr`.

**Битстрим с SD-карты.** Если на FAT-разделе есть файл `system.bit` (`.bit` из Vivado как есть), `boot.scr` до ядра загружает его в PL: `load` в `0x2000000`, затем `fpga loadb`. В консоли появится `boot.scr: system.bit loaded into the PL`. Если `system.bit` нет, но есть `system.bit.gz` (тот же файл, сжатый gzip), скрипт загружает его в `0x4000000`, распаковывает командой `unzip` в `0x2000000` и загружает так же (`boot.scr: system.bit.gz loaded into the PL`). Если нет ни того, ни другого, PL остаётся ненастроенной. Если загрузка не удалась (например, битстрим для другой микросхемы), скрипт пишет `boot.scr: loading system.bit failed, booting without it` и грузит систему дальше. Положить файл можно с компьютера или с платы: `mount -o rw /boot` (в `fstab` раздел записан с `ro,noauto`: по умолчанию он не смонтирован; если уже смонтирован только для чтения — `mount -o remount,rw /boot`), затем `cp design.bit /boot/system.bit` (или `gzip -c design.bit > /boot/system.bit.gz`). Для загрузки из NAND `nand_install` записывает этот же файл как есть в раздел `fpga` ([Установка Alpine в NAND](NAND-Install.md), шаг 5). `fdt_high`/`initrd_high` из окружения переносят DTB и initrd ниже `0xefff000`. Переменные `devtype`/`devnum`/`distro_bootpart` выставляет только distro boot; если скрипт запущен вручную, берётся SD-карта, раздел 1. Параметры ядра можно дополнить без пересборки образа переменной `bootargs_extra`: `setenv bootargs_extra ...; saveenv` в консоли U-Boot. Перед загрузкой ядра скрипт выполняет `run wdstop` (переменная есть в окружении S9): U-Boot запускает watchdog с таймаутом 200 с и не кормит его, дальше его подхватывает служба `hw-watchdog` в rootfs.

**MAC-адрес.** У S9 нет сохранённого MAC-адреса, и U-Boot при каждом старте придумывает случайный. При первой загрузке `boot.scr` сохраняет окружение U-Boot с этим адресом (`saveenv`, файл `uboot.env` на FAT-разделе). Дальше адрес не меняется, и DHCP выдаёт плате тот же IP. Подробности и как задать свой адрес — [U-Boot для S9](Antminer-S9-U-Boot.md#mac-адрес).

**Часы.** На S9 нет RTC, и Linux стартует с часами на 1970 году. Раньше OpenRC видел файлы rootfs «из будущего» и при каждой загрузке писал `Clock skew detected` и `WARNING: clock skew detected!`. `swclock` при этом не спасал: он ставит время по метке последнего выключения (`/var/lib/misc/openrc-shutdowntime`), а без неё — по дате `openrc-run`, которая старше образа. Метки нет при первой загрузке, в `tmpfs` и после отключения питания без `poweroff`. Теперь часы выставляет `/init` в initramfs. До монтирования разделов он ставит время не раньше сборки образа (дата записывается в `/init` при сборке). После сборки overlay он берёт самую позднюю из меток: метку выключения и `/var/log/messages` (в `persistent` они остались с прошлой загрузки, `messages` — и после обрыва питания). Затем он обновляет метку выключения, чтобы `swclock` оставил это время. Точное время выставляет `chronyd`, когда появляется сеть; до этого часы показывают время сборки образа или последней работы платы. CI проверяет, что предупреждений нет ни при обычной загрузке, ни после жёсткого выключения. На плате (2026-12-07, образ `persistent` с SD-карты) OpenRC загружается без `clock skew`.

U-Boot находит `boot.scr` через встроенный `bootcmd` (`run distro_bootcmd`, его включает `build-uboot-antminer-s9.sh`): distro boot ищет `boot.scr` на SD-карте. Скрипт убирает из rootfs `qemu-arm-static`, пишет свой `fstab` без записи корня и подставляет в `/init` нужный вариант upper (вместо ручного комментирования строк из раздела 7.3).

Workflow `build-image-s9.yml` (запуск вручную или push тега `v*`; тег ещё и публикует образы в релиз) собирает rootfs, U-Boot и ядро существующими workflow, затем собирает оба образа и **прогоняет их в QEMU** скриптом `scripts/test-image-qemu.py`. Образ `tmpfs` проверяется с пустым паролем root, `persistent` — с временным паролем, так что проверены оба пути входа. Кроме overlay тест проверяет настройку rootfs: ни одна служба OpenRC не упала при загрузке, `swclock` вместо `hwclock`, служба `hw-watchdog` запущена, `/boot` не смонтирован, при загрузке нет ошибок `sysctl`, у версии ядра нет суффикса `-dirty`, узел NAND в DTB использует on-die ECC, а разделы NAND совпадают с раскладкой, ядро видит не больше 512 МиБ. Проверяется и SSH: sshd пускает root по паролю и не пускает с пустым паролем (вход по SSH проверяется в `persistent`, где пароль задан). В образе `tmpfs` тест ещё и выполняет `nand_install -y` на эмулированной NAND (`nandsim`): сверяет записанные разделы с файлами и монтирует получившийся UBIFS. Затем тот же образ грузится через U-Boot в QEMU (`scripts/test-uboot-qemu.py`, см. ниже). Опубликованные образы (artifact `alpine-zynq-s9-images`, `*.img.gz`) собираются с пустым паролем root.

### Всё одной командой (Ubuntu, WSL)

`scripts/build-all-antminer-s9.sh` собирает из исходников U-Boot, ядро, rootfs Alpine и образ SD-карты — по порядку, теми же скриптами, что и CI. Подходит Ubuntu 22.04 или 24.04, в том числе в WSL2:

```bash
git clone https://github.com/alexsys87/alpine_linux_manual.git ~/alpine_linux_manual
cd ~/alpine_linux_manual
sh scripts/build-all-antminer-s9.sh --install-deps   # первый раз: ставит пакеты через apt
sh scripts/build-all-antminer-s9.sh                  # дальше — без --install-deps
```

Результат — `s9-build/alpine-zynq-s9-persistent.img`: образ для записи на карту, изменения сохраняются на разделе 3. Запускайте от обычного пользователя: пароль `sudo` спросят для сборки rootfs (chroot, монтирование) и образа (владельцы файлов). Нужны интернет и около 10 ГБ свободного места, больше всего времени уходит на ядро. Повторный запуск пересобирает U-Boot и ядро инкрементально, а rootfs — заново (свежие пакеты Alpine).

| Переменная | Что задаёт |
|---|---|
| `BUILD_DIR` | каталог сборки, по умолчанию `./s9-build` |
| `MODES` | `persistent` (по умолчанию), `tmpfs` или `"tmpfs persistent"` — какие образы собрать |
| `ROOT_PASSWORD_HASH` | пароль root (`openssl passwd -6`); без него пароль пустой, вход с консоли без пароля |
| `KERNEL_EXTRA_PATCH_DIRS`, `KERNEL_EXTRA_CONFIG`, `EXTRA_MODULE_DIRS` | свои патчи, опции и внешние модули ядра ([«Ядро Linux для Antminer S9»](Antminer-S9-Kernel.md#свои-патчи-и-опции-ядра)) |
| `UBOOT_EXTRA_PATCH_DIRS`, `UBOOT_EXTRA_CONFIG` | свои патчи и опции U-Boot ([U-Boot для S9](Antminer-S9-U-Boot.md#свои-патчи-и-опции-u-boot)) |
| `ROOTFS_TAR`, `UBOOT_DIR` | взять готовые rootfs (`alpine-zynq-rootfs.tar.gz` из релиза) или `BOOT.BIN` + `u-boot.img` вместо сборки |
| `KERNEL_TAG`, `UBOOT_TAG`, `ALPINE_BRANCH` | другие версии (по умолчанию проверенные `v6.6.164`, `v2026.10`, `v3.25`) |

Например, образ со своими драйверами и паролем root:

```bash
KERNEL_EXTRA_PATCH_DIRS="$HOME/s9-patches" KERNEL_EXTRA_CONFIG="$HOME/s9-patches/drivers.config" \
    EXTRA_MODULE_DIRS="$HOME/drivers/foo" ROOT_PASSWORD_HASH="$(openssl passwd -6)" \
    sh scripts/build-all-antminer-s9.sh
```

**WSL.** Собирайте в файловой системе Linux (`~/...`): на диске Windows (`/mnt/c/...`) дерево ядра ломается, и скрипт откажется там работать. ARM-программы в chroot исполняются через `binfmt_misc` и `qemu-arm-static`; без systemd в WSL регистрация пропадает после перезапуска WSL, и скрипт сам включает её снова (`update-binfmts --enable qemu-arm`). Картридер WSL обычно не видит: скопируйте образ в Windows (`cp s9-build/alpine-zynq-s9-persistent.img /mnt/c/Users/<пользователь>/`) и запишите balenaEtcher или Rufus. В Linux — `sudo dd if=s9-build/alpine-zynq-s9-persistent.img of=/dev/sdX bs=4M conv=fsync status=progress` (устройство проверьте через `lsblk`).

Проверить образ без платы: `sh scripts/run-image-qemu.sh s9-build/alpine-zynq-s9-persistent.img` (ниже). В CI этот путь проверяет workflow `build-all-s9.yml` на Ubuntu 22.04: пакеты через `--install-deps`, сборка одной командой, затем образ загружается в QEMU (`test-image-qemu.py`). Первый прогон (2026-12-07): всё собрано за 24 минуты на 4-ядерном раннере GitHub (GCC 11.4), в QEMU 20 проверок из 20, включая вход по SSH.

### Запуск образа в QEMU без платы

Образ можно запустить без платы: QEMU эмулирует обобщённую плату Zynq-7000 (машина `xilinx-zynq-a9`: Cortex-A9, Cadence UART/GEM, SDHCI), а образ подключается к ней как SD-карта. Скрипт `scripts/run-image-qemu.sh` берёт `fit.itb` и `uInitrd` из FAT-раздела самого образа и достаёт из `fit.itb` `zImage` и DTB (`dumpimage`), поэтому нужен один файл — `alpine-zynq-s9-<режим>.img` (или `.img.gz` из artifact `alpine-zynq-s9-images`).

```bash
sudo apt-get install -y qemu-system-arm mtools device-tree-compiler u-boot-tools
sh scripts/run-image-qemu.sh alpine-zynq-s9-tmpfs.img.gz
```

Выход из эмулятора — `Ctrl+A`, затем `X`. Консоль — второй UART QEMU (`ttyPS0`, UART1), поэтому в команде QEMU первым стоит `-serial null`.

| Переменная | Значение |
|---|---|
| `SNAPSHOT=1` (по умолчанию) | все записи отбрасываются при выходе, сам образ не меняется |
| `SNAPSHOT=0` | записи сохраняются в копии `<образ>.qemu.img` рядом с образом (нужен распакованный `.img`); так в persistent-образе данные переживают перезапуск эмулятора |
| `MEM_MIB=512` | объём RAM (как на S9) |
| `NET=1` | добавляет сетевую карту в режиме NAT (`-nic user`) |

Что делает скрипт: достаёт из FAT-раздела (смещение 4 МиБ) `fit.itb` и `uInitrd`, распаковывает из `fit.itb` ядро и DTB (`dumpimage -p 0` и `-p 1`; QEMU нужны отдельные файлы), отрезает 64-байтный заголовок U-Boot у `uInitrd` (QEMU нужен «сырой» `cpio.gz`), делает копию DTB с PHY Ethernet на MDIO-адресе 7 (`qemu.dtb`, см. ниже), дополняет копию карты до степени двойки (модель SD-карты в QEMU принимает только такие размеры) и запускает:

```bash
qemu-system-arm -M xilinx-zynq-a9 -m 512 \
    -kernel zImage -dtb qemu.dtb -initrd initramfs.cpio.gz \
    -append "console=ttyPS0,115200 earlycon" \
    -drive if=sd,format=raw,file=card.img,snapshot=on \
    -display none -monitor none -serial null -serial mon:stdio
```

**Почему нужен отдельный DTB.** В DTS S9 PHY Ethernet описан на MDIO-адресе 1 (`ethernet-phy@1`), а модель GEM в QEMU (`xilinx-zynq-a9`) жёстко отвечает только на адресе 7, на остальных читается `0xffff`. С исходным DTB ядро не находит PHY, `eth0` не поднимается (`ip link set eth0 up` завершается ошибкой), а `udhcpc` из сервиса `networking` бесконечно печатает `read error: Network is down, reopening socket` — из-за ошибки в busybox таймаут в этом случае не уменьшается, `-b` не срабатывает, и `openrc default` не завершается, поэтому приглашение `login:` не появляется. На самой S9 PHY действительно на адресе 1, поэтому исправляется только копия DTB для QEMU; образ не меняется.

После загрузки убедитесь, что корень — overlay поверх SquashFS:

```sh
mount | grep -E ' / | /mnt/lower '
```

**Вход в систему.** По умолчанию у root пустой пароль (`ROOT_PASSWORD_EMPTY=1`): на приглашение `login:` введите `root`, пароль не спрашивается. По SSH с пустым паролем не войти: sshd не принимает пустые пароли (`PermitEmptyPasswords no`), и это оставлено так, чтобы плата в сети не была открыта без пароля. Вход root по паролю сборка образа разрешает (`PermitRootLogin yes` в `/etc/ssh/sshd_config`; у Alpine по умолчанию только по ключу), поэтому для SSH достаточно задать пароль в консоли (UART) командой `passwd`, затем `ssh root@<адрес платы>` (адрес — `ip addr show eth0`). CI это проверяет: вход по SSH с паролем проходит, с пустым паролем — отклоняется. Пароль задаётся на плате командой `passwd`, но в режиме `tmpfs` верхний слой живёт в RAM, и после перезагрузки пароль снова пустой; чтобы он сохранялся, используйте `MODE=persistent`.

**Ключи SSH-хоста в `tmpfs`.** По той же причине в образе `tmpfs` ключи хоста (`/etc/ssh/ssh_host_*`) создаются заново при каждой загрузке (`ssh-keygen: generating new host keys`). После перезагрузки платы SSH-клиент откажется подключаться: `WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!`. Здесь это не атака, а свойство режима: у платы новые ключи. Удалите старый ключ на компьютере и подключитесь снова, клиент спросит, доверять ли новому:

```bash
ssh-keygen -R 192.168.1.50   # адрес платы, здесь пример
```

В своей сети можно не запоминать ключ вовсе: `ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@<адрес платы>`. Так клиент перестаёт проверять подлинность платы, поэтому только для своей сети. Класть ключи в образ нельзя: у всех плат, записанных с одного образа (например, из релиза), были бы одинаковые ключи. Нужны постоянные ключи — используйте `MODE=persistent` (ключи создаются при первой загрузке и хранятся на разделе 3) или вынесите `/etc/ssh` на постоянный раздел ([раздел 10](#10-персистентность-при-stateless-варианте)).

Сразу собрать образ с паролем (хеш — `openssl passwd -6`):

```bash
sudo ROOT_PASSWORD_HASH="$(openssl passwd -6)" MODE=tmpfs \
    ROOTFS_TAR=... KERNEL_DIR=... UBOOT_DIR=... \
    sh scripts/build-image-antminer-s9.sh
```

Автоматическая проверка (то, что делает CI): `scripts/test-image-qemu.py` загружает образ дважды (с тем же исправленным DTB и сетью `-nic user`) и проверяет overlay, запись в upper-слой и поведение после перезагрузки (в `tmpfs` файл исчезает, в `persistent` сохраняется). Полный вывод консоли каждой загрузки сохраняется в `*.qemu-boot<N>.log` рядом с образом; в CI эти логи публикуются как artifact `qemu-test-logs`.

**Загрузка через U-Boot.** `scripts/test-image-qemu.py` подаёт ядро в QEMU напрямую, поэтому отдельно есть `scripts/test-uboot-qemu.py`: он запускает в QEMU сам U-Boot для S9 (тестовая сборка `u-boot-qemu-test.elf`, см. [U-Boot для S9](Antminer-S9-U-Boot.md)) и проверяет загрузку шестью сценариями. `bitstream`: на карту кладётся синтетический `system.bit`, `boot.scr` должен его найти, прочитать, вызвать `fpga loadb` и загрузить ядро при любом результате (PL в QEMU нет, так что сама загрузка в PL проверяется только на плате). `spl`: SPL платы из тестовой сборки (`spl-qemu-test.bin`) стартует, загружает `u-boot.img` с SD-карты и запускает его. `autoboot`: ничего не вводится, встроенный `bootcmd` (`run distro_bootcmd`) сам находит `boot.scr` и запускает ядро. `distro`: то же через `boot` после остановки отсчёта, до входа root. `nand`: то, что из загрузки через NAND можно проверить без NAND (её в QEMU нет). Проверяется, что в окружении по умолчанию есть место скрипта загрузки в NAND и команда `fpga loadmk`, что `boot-nand.scr` — корректный образ скрипта, что `boot-nand.scr` сохраняет окружение с MAC-адресом и что `fit.itb` грузится через `bootm` с адреса `0x6000000`, как это делает `boot-nand.scr` (до старта OpenRC). `mac`: при первом старте `boot.scr` сохраняет случайный MAC-адрес в `uboot.env`; после повторного запуска QEMU на той же карте адрес тот же в U-Boot и у `eth0` в Linux, а скрипт больше не сохраняет окружение. Пути со входом проверяют, что ядро видит не больше 512 МиБ. QEMU грузит U-Boot proper без SPL и не сообщает режим загрузки с SD, поэтому тестовая сборка хранит окружение в `uboot.env` на FAT-разделе карты, как при загрузке платы с SD, а PHY в её DT перенесён на адрес 7 (`uboot/antminer-s9/qemu-test/u-boot-qemu.patch`). На плату её не ставить. Каждый сценарий начинается с чистой копии образа, то есть с окружения по умолчанию. Особенность эмуляции: после U-Boot (в отличие от прямой подачи ядра) драйвер `cpufreq-dt` в QEMU не может сменить частоту CPU и падает в `BUG()`, поэтому тест передаёт ядру `cpufreq.off=1` через `bootargs_extra`.

**Ограничения.** Не проверить в QEMU: `BOOT.BIN`/SPL, инициализацию DDR, выбор источника загрузки перемычками, сохранение окружения в NAND, сам watchdog S9 (модели SWDT в QEMU нет), настоящую NAND (`nand_install` проверяется только на `nandsim`), PL, реальные тайминги DDR. Эмуляция проверяет U-Boot proper с `boot.scr`, ядро, DTB, initramfs, SquashFS/OverlayFS и запуск пользовательского пространства.

### Что проверено

| Проверка | Результат |
|---|---|
| Ядро `v6.6.164` + фрагмент (`SQUASHFS`, `SQUASHFS_ZSTD`, `OVERLAY_FS`, `BLK_DEV_INITRD` и др.) | собирается; `OVERLAY_FS` и `SQUASHFS_ZSTD` в `multi_v7_defconfig` по умолчанию **выключены** — без фрагмента ядро не смонтирует такой корень |
| Сборка образов обоих режимов | образы собираются; `/init` из раздела 7.3 в таком виде работает |
| Загрузка в QEMU (`xilinx-zynq-a9`, ядро и initramfs подаются напрямую, образ — как SD-карта) на тестовом ARM-rootfs (статический BusyBox) | `/` — overlay (`lowerdir=/mnt/lower`), нижний слой — read-only squashfs, запись попадает в upper; tmpfs: файл исчезает после перезагрузки, persistent: сохраняется |
| Загрузка полного Alpine rootfs из CI | Alpine 3.25 + ядро 6.6.164: оба режима проходят все проверки `test-image-qemu.py` (2026-12-07); актуальный результат — workflow `build-image-s9.yml` |
| `boot.scr` через U-Boot в QEMU (`test-uboot-qemu.py` в CI: образ `tmpfs`, ядро 6.6.164, U-Boot v2026.10) | все шесть сценариев проходят (2026-12-07, run 47875005826; `mac`: адрес `fe:0d:07:51:32:4f` сохранён при первой загрузке, после повторного запуска тот же в U-Boot и у `eth0`). `distro` загружает `fit.itb` (ядро и DTB) через `bootm` вместе с initrd, доходит до входа root без пароля, ядро видит 512 МиБ (`MemTotal` 476032 kB). Контрольный прогон со **старым** `boot.scr` (с `${fdt_addr_r}`/`${ramdisk_addr_r}`) воспроизводит ошибку: `FDT and ATAGS support not compiled in`, U-Boot перезагружается |
| Запуск на плате S9 | **проверено** на релизе v1.0.0 (Alpine 3.20, ядро 6.6.155); первый запуск — 2026-12-06, управляющая плата S9, Micron MT29F2G08ABAEAWP: образ `alpine-zynq-s9-persistent.img` из CI целиком, без замены файлов — mainline SPL 2026.10 (`Trying to boot from MMC1`) → U-Boot 2026.10 (`DRAM: 512 MiB`, автозагрузка, distro boot нашёл `boot.scr`) → ядро 6.6.155 (видит 512 МиБ, `cpufreq` 666 МГц без ошибок) → SquashFS + OverlayFS (ext4 на `mmcblk0p3`) → OpenRC → вход root без пароля на `ttyPS0`. Найденные при этом недочёты (NAND, `sysctl`, суффикс `-dirty`) исправлены после этого запуска |
| Запуск сборки с Alpine 3.25 на плате S9 | Сборка с Alpine 3.25 и ядром 6.6.164 **проверена на плате** 2026-12-07: образ `alpine-zynq-s9-persistent.img` из CI (`build-image-s9.yml`, run 47821128063) целиком — SPL 2026.10 (`Trying to boot from MMC1`) → U-Boot (`DRAM: ECC disabled 512 MiB`, `NAND: 256 MiB`, автозагрузка, distro boot нашёл `boot.scr`) → `fit.itb` (хеши crc32 и sha1 сошлись) и `uInitrd`, `bootm` → ядро 6.6.164 (`Memory: 407828K/524284K`, `cpufreq` 666 МГц, NAND: таблица плохих блоков найдена, 7 разделов) → SquashFS + OverlayFS (ext4 на `mmcblk0p3`) → OpenRC (ни одна служба не упала: `hw-watchdog`, сеть по DHCP, `chronyd`, `sshd`) → вход root без пароля на `ttyPS0`. Второй запуск в тот же день — образ из `build-image-s9.yml` (run 47885512086, с сохранением MAC-адреса и часами в initramfs): SPL и U-Boot с версией `2026.10` без `-dirty`, загрузка с SD-карты до входа root. Затем с карты выполнен `nand_install`: `BOOT.BIN`, `u-boot.img`, `boot-nand.scr` и `fit.itb` записаны и сверены, `env` и `fpga` стёрты, UBI отформатирован, система (55 МиБ) скопирована в UBIFS. После перезагрузки с перемычкой на NAND: SPL `Trying to boot from NAND` → U-Boot с окружением по умолчанию (`bad CRC`: раздел `env` стёрт) → Alpine из NAND до входа root, сеть по DHCP. **Установка в NAND и загрузка из неё с этой сборкой проверены.** Не проверялись битстрим и внешние модули. В баннерах SPL и U-Boot этой сборки была версия `2026.10-dirty`, после неё исправлено. |

Замечания по результатам проверки: образ для QEMU приходится дополнять до степени двойки (тестовый скрипт делает это сам на временной копии); `sync` перед отключением питания обязателен даже в persistent-режиме.

## 15. Источники и ссылки

- Kernel docs — Overlay Filesystem: https://docs.kernel.org/filesystems/overlayfs.html
- SquashFS-tools (исходники, документация по опциям mksquashfs): https://github.com/plougher/squashfs-tools
- Alpine Wiki — Diskless Mode: https://wiki.alpinelinux.org/wiki/Diskless_Mode
- alpine-conf (реализация `lbu`, `setup-alpine`): https://github.com/alpinelinux/alpine-conf
- mkinitfs — генератор initramfs Alpine: https://github.com/alpinelinux/mkinitfs
- Пример адаптации diskless-режима под SBC: https://github.com/vincentserpoul/alpine-diskless-headless

---

← [Сборка пакетов](Packaging.md) · [Главная](Home.md) · [Скрипт сборки rootfs](Build-Script.md) →
