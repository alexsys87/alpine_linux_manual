# Сборка корневой файловой системы Alpine Linux 3.25 (armv7) для Xilinx/AMD Zynq-7010

> Практический мануал: от загрузочной цепочки Zynq-7010 до готовой SD-карты с работающим Alpine Linux.
> Проверено по состоянию на **7 декабря 2026 г.** Версии пакетов, ядра и U-Boot меняются со временем — сверяйтесь с официальными источниками (раздел 19).

## Оглавление

1. [О документе](#1-о-документе)
2. [Прочитайте перед началом](#2-прочитайте-перед-началом)
3. [Как устроена загрузка Zynq-7010](#3-как-устроена-загрузка-zynq-7010)
4. [Требования](#4-требования)
5. [Разметка SD-карты](#5-разметка-sd-карты)
6. [Способ A: быстрый старт с alpine-minirootfs](#6-способ-a-быстрый-старт-с-alpine-minirootfs)
7. [Способ B: сборка rootfs "с нуля" через apk-tools-static](#7-способ-b-сборка-rootfs-с-нуля-через-apk-tools-static)
8. [Chroot-окружение: qemu-user-static + binfmt_misc](#8-chroot-окружение-qemu-user-static--binfmt_misc)
9. [Настройка системы внутри rootfs](#9-настройка-системы-внутри-rootfs)
10. [Ядро, Device Tree, U-Boot и FSBL](#10-ядро-device-tree-u-boot-и-fsbl)
11. [Перенос rootfs и загрузочных файлов на SD-карту](#11-перенос-rootfs-и-загрузочных-файлов-на-sd-карту)
12. [Параметры и сценарии загрузки U-Boot](#12-параметры-и-сценарии-загрузки-u-boot)
13. [Проверка в QEMU без реальной платы](#13-проверка-в-qemu-без-реальной-платы)
14. [Первая загрузка платы](#14-первая-загрузка-платы)
15. [Кросс-компиляция пользовательских программ и добавление в rootfs](#15-кросс-компиляция-пользовательских-программ-и-добавление-в-rootfs)
16. [Диагностика типичных проблем](#16-диагностика-типичных-проблем)
17. [Автоматизация: единый скрипт сборки rootfs](#17-автоматизация-единый-скрипт-сборки-rootfs)
18. [Что дальше](#18-что-дальше)
19. [Источники и ссылки](#19-источники-и-ссылки)
20. [Вики-документация](#20-вики-документация)

---

## 1. О документе

Этот мануал описывает полный цикл подготовки корневой файловой системы **Alpine Linux 3.25 (ветка v3.25)** под архитектуру **armv7** для одноплатных решений на базе **Xilinx (ныне AMD) Zynq-7010** (кристалл **XC7Z010**, двухъядерный ARM Cortex-A9) — например, Digilent Zybo Z7-10, MYIR Z-turn Lite, Trenz TE0715-02-10 или самодельная плата на этом кристалле.

Zynq — это SoC с жёстким ARM-процессорным ядром (Processing System, PS) и программируемой логикой FPGA (Programmable Logic, PL) на одном кристалле. Данный мануал целиком посвящён программной части (PS) — запуску Linux на ядрах Cortex-A9. Работа с PL (Vivado, IP-ядра, битстримы) затрагивается только в объёме, необходимом для загрузки (FSBL/бут-коллатераль).

Помимо сборки самой rootfs, мануал по необходимости описывает и соседние компоненты загрузочной цепочки (FSBL, U-Boot, ядро, Device Tree) — без них собранная файловая система физически не загрузится на плате. Эти разделы даны в объёме, достаточном для сквозной работоспособности, но не заменяют полную документацию по U-Boot/ядру/Vitis.

## 2. Прочитайте перед началом

> **ℹ️ Версия Alpine.** Мануал, скрипты и CI собраны под **Alpine 3.25** — актуальную стабильную ветку (3.25.0 вышла 3 декабря 2026 г., поддержка до 1 ноября 2028 г., сроки — [endoflife.date](https://endoflife.date/alpine-linux)). Ветки 3.20 и 3.21 уже сняты с поддержки (End-of-Life 1 апреля 2026 г. и 1 ноября 2026 г.) и патчей безопасности не получают. Чтобы собрать под другую поддерживаемую ветку, достаточно заменить номер версии во всех путях/URL (у скрипта — переменная `ALPINE_BRANCH`).
>
> **apk-tools 3.** Начиная с Alpine 3.23 пакетный менеджер — apk-tools 3.x. Команды, которые использует мануал (`apk add/del/update/upgrade`, `--root`, `--initdb`, `-X`, `--allow-untrusted`, `--arch`), не изменились. Разница при bootstrap'е: статический `apk.static` для хоста должен быть из той же ветки, что и rootfs, поэтому он берётся из пакета `apk-tools-static` этой ветки, а не по фиксированной ссылке на apk-tools 2.14.
>
> **Обновление уже установленной системы с 3.20.** На плате замените `v3.20` на `v3.25` в `/etc/apk/repositories`, затем `apk update && apk upgrade --available` и перезагрузку. Перед переходом сразу через несколько веток сделайте резервную копию; на S9 с SquashFS-корнем проще записать новый образ из релиза.

> **ℹ️ Почему `armv7`, а не `armhf`.** В Alpine Linux исторически есть **две разных** 32-битных ARM hard-float архитектуры (это Alpine-специфичное деление, не путайте с `armhf` у Debian/Ubuntu, который ближе к тому, что Alpine называет `armv7`):
> - **`armhf`** — базовый уровень **ARMv6 + VFPv2** (как у Raspberry Pi 1). Код без Thumb-2 и без NEON.
> - **`armv7`** — уровень **ARMv7-A + VFPv3-D16** (Cortex-A7/A8/A9/A15…), с Thumb-2, оптимизирован под более новые ядра.
>
> Cortex-A9 в Zynq-7010 — это ARMv7-A, поэтому весь мануал ниже собирает систему именно под **`armv7`**: это точно соответствует реальному ядру платы и даёт более компактный и быстрый код за счёт Thumb-2 и компиляции под VFPv3. У Alpine v3.25 есть полноценный репозиторий `armv7` (main/community) и готовые релизы `alpine-minirootfs`, так что переход не требует компромиссов. ARMv7 полностью обратно совместим с ARMv6 — если по какой-то причине понадобится именно `armhf` (например, сторонний бинарник собран только под него), достаточно заменить `armv7` → `armhf` во всех URL и командах ниже, остальные шаги идентичны.

## 3. Как устроена загрузка Zynq-7010

Прежде чем собирать rootfs, важно понимать, в какую цепочку она встраивается — rootfs не загружается сама по себе.

```mermaid
flowchart LR
    A["BootROM<br/>(маска в кристалле)"] --> B["FSBL<br/>First Stage Boot Loader<br/>(в OCM, 256 КБ)"]
    B -.->|опционально| C["Битстрим PL<br/>(.bit)"]
    B --> D["U-Boot<br/>(SSBL)"]
    D --> E["Linux Kernel<br/>zImage/uImage + DTB"]
    E --> F["Alpine rootfs<br/>ext4, /dev/mmcblk0p2"]
```

Пошагово:

1. **BootROM** — неизменяемый код в кристалле. При старте читает состояние MIO-пинов (boot mode) и загружает следующий образ. Для Zynq-7000 значение SD boot mode — `0x5` (младшие четыре бита `0101`); положение джамперов и порядок подписанных MIO сверяйте с руководством именно вашей платы.
2. **FSBL** (First Stage Boot Loader) — считывается из файла `BOOT.BIN` на первом разделе SD-карты (FAT32), выполняется в OCM. Инициализирует DDR-контроллер, тактирование, MIO, опционально конфигурирует PL битстримом, затем передаёт управление SSBL.
3. **U-Boot** (SSBL, second stage) — полноценный загрузчик: консоль, сеть, работа с SD/QSPI, переменные окружения, скрипты `boot.scr`/`uEnv.txt`. Загружает ядро, Device Tree Blob и (если используется) initramfs в DDR и передаёт управление ядру.
4. **Ядро Linux** распаковывается, инициализирует драйверы согласно Device Tree, монтирует корневую ФС по параметру `root=` из `bootargs` — это и есть та самая Alpine rootfs со второго раздела SD-карты (ext4), и запускает `/sbin/init` (OpenRC).

Разметка SD-карты, соответствующая этой схеме:

| № раздела | ФС | Назначение | Типичный размер |
|---|---|---|---|
| 1 | FAT32, флаг boot | `BOOT.BIN`, **также `u-boot.img` для SPL-пути**, `uImage`/`zImage`, `*.dtb`, `boot.scr`/`uEnv.txt` | 128–256 МБ |
| 2 | ext4 | Alpine rootfs (`/`) | остальное место на карте |

## 4. Требования

### 4.1 Хост-система и пакеты

Сборка выполняется на любом x86_64 Linux (примеры даны для Debian/Ubuntu; для Alpine-хоста и Fedora — см. сноски). Понадобится root/`sudo`.

```bash
sudo apt-get update
sudo apt-get install -y \
    build-essential git wget curl tar xz-utils rsync \
    qemu-user-static binfmt-support \
    parted dosfstools e2fsprogs util-linux \
    device-tree-compiler u-boot-tools \
    gcc-arm-linux-gnueabihf g++-arm-linux-gnueabihf \
    bc bison flex libssl-dev libncurses-dev python3 swig \
    cpio gzip bzip2 cmake pkg-config file
```

Команды пакетов выше проверяются на Debian/Ubuntu. Для **Alpine-хоста** нужен отдельный набор и Linux ARM-кросс-компилятор: `gcc-arm-none-eabi` предназначен для bare-metal и не является заменой `arm-linux-gnueabihf-` во всех шагах. Обычный динамический `qemu-arm` также не равнозначен `qemu-arm-static` для chroot. Выберите статический QEMU и подходящий Linux-тулчейн либо используйте подготовленный Debian/Ubuntu-хост; Alpine/Fedora-варианты здесь не проверялись сборкой.

### 4.2 Целевое оборудование

- Плата на базе Zynq-7010/XC7Z010 (в примерах — Digilent **Zybo Z7-10**; при другой плате замените имена dts/defconfig).
- microSD-карта от 4 ГБ (рекомендуется class 10 / UHS-I).
- USB-UART переходник 3.3 В (на большинстве отладочных плат уже встроен через USB-JTAG мост) и терминал (`minicom`, `picocom`, `screen`) на **115200 8N1**.
- Опционально — Ethernet-кабель (на PS Zynq есть встроенный Gigabit-контроллер Cadence GEM).

## 5. Разметка SD-карты

Определите устройство карты (**внимательно!** — ошибка здесь стирает не тот диск):

```bash
lsblk
```

Далее `$SDCARD` — это `/dev/sdX` (USB-картридер) либо `/dev/mmcblkX` (встроенный слот); в обоих случаях разделы у них называются по-разному (`sdX1`/`sdX2` против `mmcblkXp1`/`mmcblkXp2`) — учитывайте это в командах ниже.

```bash
export SDCARD=/dev/sdX   # ЗАМЕНИТЕ на реальное устройство!

sudo parted -s "$SDCARD" mklabel msdos
sudo parted -s "$SDCARD" mkpart primary fat32 4MiB 260MiB
sudo parted -s "$SDCARD" set 1 boot on
sudo parted -s "$SDCARD" mkpart primary ext4 260MiB 100%
sudo partprobe "$SDCARD"

case "$SDCARD" in *[0-9]) PART_PREFIX="${SDCARD}p" ;; *) PART_PREFIX="$SDCARD" ;; esac
export BOOT_PART="${PART_PREFIX}1" ROOT_PART="${PART_PREFIX}2"
sudo udevadm settle  # на хосте с udev; в контейнере создание /dev-узлов может быть недоступно
test -b "$BOOT_PART" && test -b "$ROOT_PART" || { echo "Разделы ещё не доступны"; exit 1; }
sudo mkfs.vfat -F 32 -n BOOT "$BOOT_PART"
sudo mkfs.ext4 -L rootfs "$ROOT_PART"
```

Отступ 4 МиБ от начала карты — стандартная практика выравнивания под erase-block; первый раздел не должен начинаться с сектора 0.

## 6. Способ A: быстрый старт с alpine-minirootfs

Alpine официально публикует готовые архивы `alpine-minirootfs` под armv7 — это самый быстрый путь получить рабочую базовую систему, которую затем донастраивают в chroot ([chroot-окружение](#8-chroot-окружение-qemu-user-static--binfmt_misc) и [настройка системы](#9-настройка-системы-внутри-rootfs)).

```bash
ALPINE_BRANCH=3.25
ALPINE_PATCH=3.25.0      # проверьте актуальный номер: dl-cdn.alpinelinux.org/alpine/v3.25/releases/armv7/
ARCH=armv7                 # см. пояснение в разделе 2 — при необходимости можно вернуть armhf

mkdir -p ~/alpine-zynq/rootfs && cd ~/alpine-zynq

wget "https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/releases/${ARCH}/alpine-minirootfs-${ALPINE_PATCH}-${ARCH}.tar.gz"
wget "https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/releases/${ARCH}/alpine-minirootfs-${ALPINE_PATCH}-${ARCH}.tar.gz.sha256"
sha256sum -c "alpine-minirootfs-${ALPINE_PATCH}-${ARCH}.tar.gz.sha256"

sudo tar -xzf "alpine-minirootfs-${ALPINE_PATCH}-${ARCH}.tar.gz" -C rootfs
```

На выходе — минимальная система (busybox, apk-tools, alpine-baselayout, musl) без OpenRC и других пакетов; их ставим уже в chroot ([раздел 9](#9-настройка-системы-внутри-rootfs)). Если вам подходит этот путь — переходите сразу к [разделу 8](#8-chroot-окружение-qemu-user-static--binfmt_misc), пропустив [раздел 7](#7-способ-b-сборка-rootfs-с-нуля-через-apk-tools-static).

## 7. Способ B: сборка rootfs "с нуля" через apk-tools-static

Этот способ ближе к буквальному смыслу "**сборки**" файловой системы: система инициализируется пакетным менеджером `apk` напрямую в пустой каталог, без готового архива. Официально описан в Alpine Wiki ("Bootstrapping Alpine Linux").

Для сборки rootfs «с нуля» нужен статически собранный пакетный менеджер `apk` под x86_64-хост: он устанавливает пакеты под armv7 прямо в каталог будущей rootfs, не требуя Alpine в роли хоста. Он должен быть из той же ветки Alpine, что и собираемая rootfs (с 3.23 — apk-tools 3.x), поэтому извлекаем его из пакета `apk-tools-static` этой ветки в рабочий каталог `~/alpine-zynq`. Подпись пакета здесь не проверяется (ключей Alpine на хосте ещё нет); загрузка идёт по HTTPS с официального зеркала:

```bash
mkdir -p ~/alpine-zynq && cd ~/alpine-zynq

# Статический apk для x86_64-хоста (собирает армовый rootfs с хоста) берём из
# пакета apk-tools-static той же ветки, что и rootfs: с Alpine 3.23 это
# apk-tools 3.x, его версия читается из индекса ветки.
BRANCH=v3.25
REPO="https://dl-cdn.alpinelinux.org/alpine/${BRANCH}/main/x86_64"
wget -O APKINDEX.tar.gz "$REPO/APKINDEX.tar.gz"
APK_VER=$(tar -xzOf APKINDEX.tar.gz APKINDEX |
    awk '/^$/ { p = 0 } $0 == "P:apk-tools-static" { p = 1 } p && /^V:/ { print substr($0, 3); exit }')
wget "$REPO/apk-tools-static-${APK_VER}.apk"
# .apk — это несколько склеенных gzip-tar; GNU tar читает их подряд.
tar --warning=no-unknown-keyword -xzf "apk-tools-static-${APK_VER}.apk" sbin/apk.static
mv sbin/apk.static . && rmdir sbin
./apk.static --version
# Порядок bootstrap'а: https://wiki.alpinelinux.org/wiki/Bootstrapping_Alpine_Linux
```

```bash
mkdir -p ~/alpine-zynq/rootfs && cd ~/alpine-zynq

ARCH=armv7
BRANCH=v3.25

sudo ./apk.static \
    --arch "$ARCH" \
    -X "https://dl-cdn.alpinelinux.org/alpine/${BRANCH}/main" \
    -X "https://dl-cdn.alpinelinux.org/alpine/${BRANCH}/community" \
    -U --allow-untrusted \
    --root "$(pwd)/rootfs" \
    --initdb add alpine-base
```

Пояснения к флагам:

- `--arch armv7` — целевая архитектура пакетов (не хоста!).
- `-X <url>` — источник пакетов; указываем main и community отдельно, оба нужны для дальнейшей установки пакетов вроде `openssh`, `chrony` и т.д.
- `-U --allow-untrusted` — на этом шаге в чистом каталоге ещё нет доверенных ключей подписи Alpine, поэтому первичная установка идёт без проверки подписей индекса **и пакетов**. Пакет `alpine-keys` при этом устанавливается вместе с `alpine-base`, и **все последующие** `apk add` внутри уже готовой системы будут проходить с полной проверкой подписи — `--allow-untrusted` используется только один раз, на bootstrap.
- `--initdb` — инициализировать базу данных apk в новом `--root`.

После этой команды `rootfs/` содержит `alpine-base`, включая OpenRC и служебные пакеты BusyBox. Способ A даёт более минимальный набор; следующий раздел добавляет недостающие компоненты.

## 8. Chroot-окружение: qemu-user-static + binfmt_misc

Оба способа bootstrap'а rootfs ([способ A](#6-способ-a-быстрый-старт-с-alpine-minirootfs) и [способ B](#7-способ-b-сборка-rootfs-с-нуля-через-apk-tools-static)) дают файлы под armv7, но выполнить что-либо *внутри* этой системы (chroot, `apk add`, `passwd` и т.д.) с x86_64-хоста напрямую нельзя — процессор хоста не умеет исполнять ARM-код. Решение — `qemu-user-static` в связке с `binfmt_misc`: ядро хоста прозрачно перенаправляет запуск ARM-бинарников в QEMU.

```bash
# Debian/Ubuntu: пакет qemu-user-static уже регистрирует binfmt автоматически.
# Проверить регистрацию:
sudo update-binfmts --display qemu-arm

# Если регистрации нет — включить вручную:
sudo update-binfmts --enable qemu-arm
```

На хостах без `binfmt-support` (например, Alpine) регистрацию делают вручную через `/proc/sys/fs/binfmt_misc/register` — самый надёжный способ это сделать одной командой:

```bash
docker run --rm --privileged multiarch/qemu-user-static -p yes
# Не используйте --reset без необходимости: он удаляет другие binfmt-регистрации.
# Для регистрации без Docker используйте printf, не echo:
# sudo mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc  # если ещё не смонтировано
# printf '%b\n' ':qemu-arm:M::\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x28\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-arm-static:F' | sudo tee /proc/sys/fs/binfmt_misc/register > /dev/null
```

Флаг `F` в binfmt-регистрации удерживает открытый интерпретатор, поэтому при такой регистрации копия внутри chroot не обязательна. Ниже копируем её для совместимости с регистрациями без `F` и прямого запуска QEMU:

```bash
ROOTFS=~/alpine-zynq/rootfs
QEMU_BIN="$(command -v qemu-arm-static)"
test -n "$QEMU_BIN" || { echo "Нет qemu-arm-static"; exit 1; }
sudo cp "$QEMU_BIN" "$ROOTFS/usr/bin/"
sudo cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
```

Монтируем псевдо-ФС и заходим в chroot:

```bash
sudo mount -t proc none "$ROOTFS/proc"
sudo mount -t sysfs none "$ROOTFS/sys"
sudo mount -o bind /dev "$ROOTFS/dev"
sudo mount --make-private "$ROOTFS/dev"
sudo mount -o bind /dev/pts "$ROOTFS/dev/pts"

sudo chroot "$ROOTFS" /bin/sh
```

Дальнейшие команды [раздела 9](#9-настройка-системы-внутри-rootfs) выполняются **уже внутри chroot** (приглашение вида `/ #`).

> Не забудьте по завершении работы ([раздел 9](#9-настройка-системы-внутри-rootfs)) размонтировать `proc`, `sys`, `dev/pts`, `dev` в обратном порядке — команды даны в конце [раздела 9](#9-настройка-системы-внутри-rootfs) и в скрипте автоматизации ([раздел 17](#17-автоматизация-единый-скрипт-сборки-rootfs)).

## 9. Настройка системы внутри rootfs

### 9.1 Репозитории apk

```sh
cat > /etc/apk/repositories <<'EOF'
https://dl-cdn.alpinelinux.org/alpine/v3.25/main
https://dl-cdn.alpinelinux.org/alpine/v3.25/community
EOF

echo "nameserver 1.1.1.1" > /etc/resolv.conf
echo "nameserver 8.8.8.8" >> /etc/resolv.conf

apk update
apk upgrade
```

### 9.2 Базовый набор пакетов

```sh
apk add alpine-base openrc alpine-conf \
    e2fsprogs e2fsprogs-extra dosfstools parted util-linux \
    kmod \
    openssh chrony tzdata \
    nano less \
    iproute2 iptables
```

Пояснения по выбору:

- `openrc` — система инициализации Alpine (обычно уже тянется как зависимость `alpine-base`, но явное добавление не повредит).
- `e2fsprogs`/`dosfstools`/`parted`/`util-linux` — работа с файловыми системами и разделами прямо с платы (полезно для обслуживания).
- `kmod` — загрузка модулей ядра, если часть драйверов собрана как `=m`.
- `openssh` — полноценный SSH-сервер; для более компактного варианта замените на `dropbear` (заметно меньше по размеру, распространённый выбор для embedded).
- `chrony` — синхронизация времени по NTP (на большинстве embedded-плат нет RTC с батарейкой, время после включения "уезжает" в 1970/2000 год).
- Устройства в `/dev` на Alpine по умолчанию управляются `mdev` (часть busybox) — отдельный пакет не требуется; `eudev` ставьте отдельно только если нужен полноценный udev с сложными правилами hotplug.

Опционально, под задачу:

```sh
apk add wpa_supplicant iw          # USB Wi-Fi адаптер (сам Zynq PS Wi-Fi не имеет)
apk add python3                     # скрипты на плате
apk add i2c-tools spi-tools usbutils # работа с периферией через PL/EMIO
```

### 9.3 hostname и fstab

```sh
echo "zynq7010" > /etc/hostname

cat > /etc/fstab <<'EOF'
/dev/mmcblk0p1  /boot     vfat    defaults          0  2
/dev/mmcblk0p2  /         ext4    defaults,noatime  0  1
proc            /proc     proc    defaults          0  0
sysfs           /sys      sysfs   defaults          0  0
devpts          /dev/pts  devpts  defaults          0  0
tmpfs           /tmp      tmpfs   defaults,nosuid,size=64m  0  0
EOF

mkdir -p /boot
```

### 9.4 Консоль: inittab и ttyPS0

Драйвер PS UART в mainline-ядре (`xuartps`/Cadence UART) регистрирует устройство как `/dev/ttyPS0` (иногда `ttyPS1` для второго UART) — не `ttyS0` и не `ttyAMA0`. Добавьте getty на этот терминал и уберите неиспользуемые виртуальные консоли, которых на безголовой плате не существует:

```sh
sed -i '/^tty[2-6]::/d' /etc/inittab
grep -q '^ttyPS0::' /etc/inittab || \
    echo 'ttyPS0::respawn:/sbin/getty -L 115200 ttyPS0 vt100' >> /etc/inittab
grep -qxF ttyPS0 /etc/securetty || echo ttyPS0 >> /etc/securetty
```

Последняя строка разрешает вход **root через физическую UART-консоль**. Без неё Alpine может сразу ответить `Login incorrect`, даже при правильном пароле. Это не разрешает парольный вход root по SSH: для SSH настройте ключи либо обычного пользователя отдельно.

### 9.5 Сеть

Встроенный в PS Zynq контроллер Gigabit Ethernet (Cadence GEM, драйвер `macb` в mainline-ядре) обычно виден в системе как `eth0`:

```sh
mkdir -p /etc/network
cat > /etc/network/interfaces <<'EOF'
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
EOF
```

### 9.6 Пароль root и пользователи

```sh
passwd root
# adduser myuser && addgroup myuser wheel   # при необходимости обычного пользователя
```

> Не оставляйте root без пароля на устройстве, доступном по сети (SSH включён в разделах [9.2](#92-базовый-набор-пакетов)/[9.8](#98-openrc--уровни-запуска)) — это открытый вход для кого угодно в вашей локальной сети.

### 9.7 Часовой пояс

```sh
ln -sf /usr/share/zoneinfo/Europe/Moscow /etc/localtime
echo "Europe/Moscow" > /etc/timezone
```
(замените `Europe/Moscow` на нужный пояс; список — `ls /usr/share/zoneinfo/`).

### 9.8 OpenRC — уровни запуска

Стандартный для Alpine набор сервисов по runlevel’ам:

```sh
rc-update add devfs sysinit
rc-update add dmesg sysinit
rc-update add mdev sysinit
rc-update add hwdrivers sysinit

rc-update add fsck boot
rc-update add root boot
rc-update add localmount boot
rc-update add hostname boot
rc-update add bootmisc boot
rc-update add hwclock boot
rc-update add modules boot
rc-update add sysctl boot
rc-update add syslog boot

rc-update add networking default
rc-update add sshd default
rc-update add chronyd default
rc-update add local default

rc-update add killprocs shutdown
rc-update add mount-ro shutdown
rc-update add savecache shutdown
```

Самой установки пакетов недостаточно для гарантированного наполнения runlevel: добавляйте службы явно, как выше. `alpine-base` нужен и для minirootfs: он устанавливает `busybox-openrc` (служба `syslog`) и `busybox-mdev-openrc` (служба `mdev`). `root` перемонтирует корень, `localmount` обрабатывает fstab. Проверьте список: `rc-update show`. Если на плате нет RTC, вместо `hwclock` выберите `swclock`.

Завершение работы с chroot:

```sh
exit
```
```bash
sudo umount "$ROOTFS/dev/pts" "$ROOTFS/dev" "$ROOTFS/sys" "$ROOTFS/proc"
```

На этом сама rootfs готова. Дальше — доведение её до реально загружающейся системы на плате: ядро и загрузчик ([раздел 10](#10-ядро-device-tree-u-boot-и-fsbl)), перенос на SD-карту и первая загрузка ([разделы 11–14](#11-перенос-rootfs-и-загрузочных-файлов-на-sd-карту)).

## 10. Ядро, Device Tree, U-Boot и FSBL
rootfs сама по себе не загрузится: нужны FSBL, U-Boot, ядро и dtb, уложенные на FAT-раздел согласно схеме из раздела 3. Здесь — минимально достаточный маршрут; каждый из компонентов при желании тюнится отдельно и заметно глубже, чем это уместно в мануале про rootfs.

### 10.1 Кросс-компилятор

Для сборки ядра и U-Boot (не самой rootfs — там уже musl/armv7 от Alpine) вполне подходит обычный glibc-кросс-тулчейн из дистрибутива хоста — он не линкуется в конечные бинарники ядра/U-Boot:

```bash
export ARCH=arm
export CROSS_COMPILE=arm-linux-gnueabihf-
```

(пакет `gcc-arm-linux-gnueabihf` уже поставили в [разделе 4.1](#41-хост-система-и-пакеты)).

### 10.2 FSBL

FSBL — единственный компонент цепочки, который практически всегда собирается штатными средствами Xilinx/AMD (**Vitis**, бесплатен), так как содержит инициализацию PS (DDR-тайминги, тактирование, MIO), сгенерированную из аппаратного описания платы (`.xsa`):

1. В Vivado откройте (или скачайте у производителя платы) базовый проект/платформу для вашей платы и экспортируйте hardware platform (`.xsa`).
2. В Vitis: **File → New → Application Project** → выбрать `.xsa` → шаблон **Zynq FSBL** → Build. На выходе — `fsbl.elf`.

Если не хотите ставить Vitis — почти все производители плат публикуют готовый `fsbl.elf`/`BOOT.BIN` в репозитории с "boot files"/"boot collateral" для своей платы (например, для Zybo Z7 — в GitHub-репозиториях Digilent). Для первого знакомства с системой это самый быстрый путь.

### 10.3 U-Boot

#### 10.3.1 Выбор источника и версии

Как и с ядром ([10.5.1](#1051-выбор-источника-и-версии-ядра)), два практических варианта:

- **Mainline (`source.denx.de/u-boot/u-boot.git`)** — чистое дерево, поддержка Zynq-7000 давняя и стабильная.
- **`github.com/Xilinx/u-boot-xlnx`** — форк AMD/Xilinx, обычно чуть богаче готовыми board-defconfig'ами и свежее по PS-специфичным патчам, но менее "чистый", чем mainline.

```bash
git clone https://source.denx.de/u-boot/u-boot.git
cd u-boot
git checkout v2026.04     # актуальный стабильный тег смотрите на source.denx.de/u-boot/u-boot/-/tags
```

Помимо кросс-компилятора, для этого тега на Debian нужны инструменты сборки и host-зависимости:

```bash
sudo apt-get install build-essential bison flex libssl-dev libgnutls28-dev \
    python3 python3-dev python3-setuptools swig device-tree-compiler
```

#### 10.3.2 FSBL или SPL: два пути к первой стадии загрузки

У Zynq-7000 (в отличие от ZynqMP, где это не работает) есть выбор, чем грузить U-Boot: штатным Xilinx-FSBL ([раздел 10.2](#102-fsbl)) или собственным SPL самого U-Boot, который может полностью заменить FSBL.

| | FSBL + bootgen (разделы [10.2](#102-fsbl), [10.7](#107-сборка-bootbin-bootgen)) | SPL самого U-Boot |
|---|---|---|
| Инструменты | Vitis/Vivado (или готовый `fsbl.elf` от вендора платы) + `bootgen` | только сам U-Boot, `bootgen` не нужен |
| Поддержка Xilinx | официальная | нет — в документации Xilinx прямо помечено как "for completeness, not supported"; тем не менее рабочий и распространённый community-путь именно для Zynq-7000 |
| Нужен `ps7_init_gpl.c` | не нужен (инициализацию PS делает сам FSBL) | нужен — но для популярных плат (Zedboard, MicroZed, ZC706, Zybo и др.) он уже лежит в дереве U-Boot, `board/xilinx/zynq/<board>/` |
| Загрузка битстрима PL до Linux | да, штатно через `boot.bif` | через команду `fpga load` в самом U-Boot, либо позже из Linux ([раздел 10.5.5](#1055-динамическая-загрузка-pl-из-linux-fpga-manager)) |
| Итоговый `BOOT.BIN` | собирается `bootgen`'ом ([раздел 10.7](#107-сборка-bootbin-bootgen)) | `spl/boot.bin` переименовывается в `BOOT.BIN`; **это только SPL**, рядом на FAT обязательно нужен `u-boot.img` |

Для знакомства с платформой и большинства популярных плат — путь через SPL проще и не требует Xilinx-инструментов вообще. FSBL-путь оставляйте для случаев, где нужно штатно зашивать битстрим PL в `BOOT.BIN` при каждой загрузке, либо когда для вашей платы в U-Boot нет готового `ps7_init_gpl.c` и генерировать его самому не хочется (тогда проще собрать FSBL в Vitis один раз).

#### 10.3.3 Конфигурация (defconfig)

В проверенном mainline U-Boot v2026.04 используется общий defconfig `xilinx_zynq_virt_defconfig`, конкретная плата задаётся переменной `DEVICE_TREE`:

```bash
make xilinx_zynq_virt_defconfig
export DEVICE_TREE=zynq-zybo-z7      # имя платы под arch/arm/dts/, замените под вашу плату
```

`zynq_zybo_z7_defconfig` в этом теге **нет**. В иных версиях/форках board-defconfig можно использовать только после проверки, что соответствующий файл существует в `configs/`.

#### 10.3.4 Сборка

```bash
make -j"$(nproc)"
```

Артефакты зависят от выбранного пути ([10.3.2](#1032-fsbl-или-spl-два-пути-к-первой-стадии-загрузки)):

- **SPL-путь**: `spl/boot.bin` (BootROM-образ **только первой стадии**), `spl/u-boot-spl.bin`, `u-boot.img` (U-Boot proper). На первый FAT-раздел нужны **оба** файла: `spl/boot.bin` как `BOOT.BIN` и `u-boot.img` без переименования. В проверенном defconfig SPL ищет именно `u-boot.img` (`CONFIG_SPL_FS_LOAD_PAYLOAD_NAME`). Один `BOOT.BIN` не содержит U-Boot proper.
- **FSBL-путь**: `u-boot.elf` (пойдёт в `boot.bif` вместе с `fsbl.elf` — [раздел 10.7](#107-сборка-bootbin-bootgen)); отдельный `u-boot.img` на SD для этого пути не требуется. Если SPL для платы не собирается, отключите `CONFIG_SPL` через `menuconfig`, затем пересоберите U-Boot.

```bash
# Только SPL-путь; BOOT — точка монтирования первого FAT-раздела:
cp spl/boot.bin "$BOOT/BOOT.BIN"
cp u-boot.img "$BOOT/u-boot.img"
```

#### 10.3.5 Своя плата или изменённая PL: собственный `ps7_init_gpl.c`

Если для вашей платы в дереве U-Boot нет каталога `board/xilinx/zynq/<board>/` с `ps7_init_gpl.c`, либо вы меняли конфигурацию PS в Vivado (тактирование, DDR, MIO) — файлы нужно сгенерировать самому, точно так же, как для FSBL ([раздел 10.2](#102-fsbl)):

1. В Vivado экспортируйте hardware platform (`.xsa`).
2. `.xsa` — это zip-архив; извлеките из него `ps7_init_gpl.c`/`ps7_init_gpl.h`:
   ```bash
   unzip design.xsa ps7_init_gpl.c ps7_init_gpl.h -d u-boot/board/xilinx/zynq/<ваша_плата>/
   ```
3. Заведите рядом свой `defconfig`/`.dts` по образцу ближайшей похожей платы (например, `zynq-zc702` как отправная точка).

При любом изменении PS-части проекта в Vivado эти файлы нужно перегенерировать и обновить — иначе плата будет вести себя так же, как при несовпадающем FSBL (см. диагностику в [разделе 16.1](#161-проблемы-загрузки-и-работы-системы-на-плате)).

#### 10.3.6 Переменные окружения: где и как сохраняются

`xilinx_zynq_virt_defconfig` умеет хранить окружение в нескольких местах (`CONFIG_ENV_IS_IN_FAT`, `CONFIG_ENV_IS_IN_SPI_FLASH` и т.д.) и в достаточно новых версиях U-Boot автоматически выбирает конкретное место по фактическому boot mode платы: при загрузке с SD — сохраняет как файл `uboot.env` на FAT-разделе, при загрузке с QSPI — в SPI-флеш.

```
=> printenv                 # текущее окружение
=> setenv myvar somevalue
=> saveenv                  # сохранить постоянно
=> printenv myvar           # после reset значение сохранится
```

Если в выводе `saveenv` видно `Saving Environment to FAT...` — окружение ушло файлом `uboot.env` на первый (FAT) раздел SD-карты, рядом с `BOOT.BIN`. Если значения не переживают перезагрузку — см. таблицу ошибок ниже ([10.3.8](#1038-типичные-ошибки-сборки-и-настройки-u-boot)).

#### 10.3.7 Быстрая проверка через JTAG (без перезаписи SD-карты)

Для отладки удобно не переписывать SD-карту на каждое изменение: `u-boot`/`u-boot.elf` можно докачать напрямую в DDR через JTAG (Vitis/Vivado Hardware Manager или XSDB, у многих отладочных плат JTAG выведен через встроенный USB-мост) уже после того, как PS инициализирован (например, залипанием на точке останова после `ps7_init` либо через отдельный JTAG-скрипт инициализации PS) — и запустить без участия SD-карты и FSBL вообще. Точный синтаксис команд зависит от версии инструментов — см. документацию AMD/Xilinx по JTAG-загрузке (Vitis/XSCT).

#### 10.3.8 Типичные ошибки сборки и настройки U-Boot

| Ошибка | Причина | Решение |
|---|---|---|
| `Please copy ps7_init.c/h from hw project` при сборке SPL | Для платы нет готового `ps7_init_gpl.c` в дереве U-Boot | Сгенерировать свой ([раздел 10.3.5](#1035-своя-плата-или-изменённая-pl-собственный-ps7_init_gplc)) либо перейти на FSBL-путь ([10.2](#102-fsbl)) |
| `saveenv` отрабатывает, но после перезагрузки значения теряются | Активный `CONFIG_ENV_IS_IN_*` не совпадает с реальным носителем загрузки (например, включён только `SPI_FLASH`, а грузитесь с SD) | Включить `CONFIG_ENV_IS_IN_FAT` для SD-загрузки в `menuconfig` ([раздел 10.3.6](#1036-переменные-окружения-где-и-как-сохраняются)) |
| После SPL — тишина, U-Boot proper не стартует | Отсутствует/неверен `u-boot.img` на FAT либо `ps7_init_gpl.c` не соответствует конфигурации PS | Сначала проверить наличие `u-boot.img` рядом с `BOOT.BIN`, затем обновить PS init под точный `.xsa` ([10.3.5](#1035-своя-плата-или-изменённая-pl-собственный-ps7_init_gplc)) |
| `DEVICE_TREE=...` не находится при сборке | Неверное имя платы в переменной | Сверить точное имя `.dts`-файла в `arch/arm/dts/` дерева U-Boot |
| Плата не грузится ни по одному из путей | В `BOOT.BIN` перепутаны артефакты разных путей (например, `fsbl.elf` + `spl/boot.bin` вместе) | Выбрать один путь ([10.3.2](#1032-fsbl-или-spl-два-пути-к-первой-стадии-загрузки)): либо `bootgen` с FSBL+`u-boot.elf`, либо переименованный `spl/boot.bin` **и отдельный `u-boot.img`** — не смешивать |

### 10.4 Device Tree

В mainline-ядре и U-Boot общая часть Zynq-7000 вынесена в `zynq-7000.dtsi`, которую подключают платозависимые файлы вида `zynq-<board>.dts` (например, `zynq-zc702.dts`, `zynq-zybo-z7.dts`). Путь у ядра — `arch/arm/boot/dts/` (в части версий — `arch/arm/boot/dts/xilinx/`), у U-Boot — `arch/arm/dts/`. Если вашей платы нет в апстриме — за основу берут ближайший похожий dts и правят под свою обвязку (память, периферию на PL и т.д.).

### 10.5 Ядро Linux

Апстрим не имеет отдельного Zynq-defconfig — используется общий `multi_v7_defconfig`, либо (проще для новичка, включает больше нужного "из коробки") board-defconfig от Xilinx `xilinx_zynq_defconfig`. Ниже — сборка от клонирования дерева до готовых `uImage`/`modules`/`dtbs`, с настройкой под периферию Zynq PS и типичными ошибками.

#### 10.5.1 Выбор источника и версии ядра

Два практических варианта:

- **Mainline (`github.com/torvalds/linux` или `git://git.kernel.org/...`)** — самый чистый и долгоживущий вариант, поддержка Zynq-7000 в апстриме с ~3.x. Берите LTS-ветку — дольше патчится, стабильнее API для модулей.
- **`github.com/Xilinx/linux-xlnx`** — форк AMD/Xilinx поверх mainline с доп. драйверами под их IP-ядра для PL (видео, DMA-контроллеры, специфичные кодеки и т.п.). Обычно на 1–2 релиза "младше" HEAD мейнлайна. Берите, если в PL стоит нестандартное Xilinx IP без драйвера в апстриме.

```bash
git clone --depth 1 --branch v6.6.164 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git
cd linux
# v6.6.164 — фиксированный пример stable/LTS, актуальные версии и сроки — kernel.org
```

Патч-теги `v6.6.x` находятся в **stable/linux**, а не в `torvalds/linux`: команда `git checkout v6.6.164` после клонирования дерева Torvalds не сработает. Альтернатива для фиксированного примера — официальный архив `https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.6.164.tar.xz`.

> Пакет `linux-lts` из репозитория Alpine ориентирован на массовые ARM-платы (Raspberry Pi и т.п.) и с высокой вероятностью не включает поддержку периферии Zynq PS (Cadence UART, GEM Ethernet, Arasan SDHCI) "из коробки" — поэтому для Zynq практически всегда нужна отдельная кросс-сборка ядра, а не `apk add linux-lts`.

#### 10.5.2 Базовая конфигурация (defconfig)

```bash
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- multi_v7_defconfig
# либо, только если брали форк Xilinx с этим defconfig:
# make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- xilinx_zynq_defconfig
```

Дальше — точечная донастройка через `menuconfig` ([раздел 10.5.3](#1053-периферия-zynq-ps-что-включить-в-menuconfig)) поверх взятого defconfig. Если правили конфиг вручную и хотите сохранить компактный diff для версионирования (а не полный `.config` на 10000+ строк):

```bash
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- savedefconfig
cp defconfig arch/arm/configs/my_zynq7010_defconfig
```

#### 10.5.3 Периферия Zynq PS: что включить в menuconfig

`multi_v7_defconfig` рассчитан на десятки разных плат сразу, поэтому часть периферии Zynq в нём выключена или собрана модулем. Откройте `make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- menuconfig`, ищите опцию по имени через `/` и сверяйтесь с таблицей:

| Периферия | CONFIG-опция | Драйвер | Примечание |
|---|---|---|---|
| Консоль UART | `CONFIG_SERIAL_XILINX_PS_UART` | `xilinx_uartps` | даёт `/dev/ttyPS0`; в `multi_v7_defconfig` обычно уже `=y` |
| Ethernet (GEM) | `CONFIG_MACB` | `macb` | без него не будет `eth0` |
| SD/MMC (загрузка/rootfs) | `CONFIG_MMC_SDHCI_OF_ARASAN` | `sdhci-of-arasan` | нужен как `=y` (не модулем), если rootfs не в initramfs — иначе ядру нечем примонтировать `root=` |
| I2C (PS) | `CONFIG_I2C_CADENCE` | `i2c-cadence` | датчики/EEPROM на I2C1/I2C0 |
| SPI (PS) | `CONFIG_SPI_CADENCE` | `spi-cadence` | SPI-периферия на PS |
| Аппаратный watchdog | `CONFIG_CADENCE_WATCHDOG` | `cadence_wdt` | полезно для автовосстановления при зависании |
| USB host/device | `CONFIG_USB_CHIPIDEA*` | `ci_hdrc` | контроллер ChipIdea; включайте `HOST`/`UDC` под нужный режим |
| CAN (если есть на плате/в PL) | `CONFIG_CAN_XILINXCAN` | `xilinx_can` | точное имя в Linux 6.6; требует также CAN core |
| FPGA Manager (динамическая загрузка PL) | `CONFIG_FPGA`, `CONFIG_FPGA_MGR_ZYNQ_FPGA` | `zynq-fpga` | см. [10.5.5](#1055-динамическая-загрузка-pl-из-linux-fpga-manager) |
| UIO для своей PL-периферии | `CONFIG_UIO`, `CONFIG_UIO_PDRV_GENIRQ` | `uio_pdrv_genirq` | см. [10.5.6](#1056-uio-для-собственной-pl-периферии) |
| DMA-буферы для PL (AXI DMA/VDMA и т.п.) | `CONFIG_CMA`, `CONFIG_DMA_CMA` | — | размер области — `CONFIG_CMA_SIZE_MBYTES` либо параметр ядра `cma=` |

Не включайте всё сразу "про запас" — лишние драйверы увеличивают время сборки и размер `modules`; включайте то, что реально распаяно/подключено на вашей плате и описано в её Device Tree ([раздел 10.4](#104-device-tree)).

Для загрузки ext4-rootfs **без initramfs** также нужны встроенные (`=y`) `CONFIG_MMC`, `CONFIG_MMC_BLOCK`, `CONFIG_MMC_SDHCI`, `CONFIG_MMC_SDHCI_PLTFM`, `CONFIG_EXT4_FS` и их зависимости; для консоли — `CONFIG_SERIAL_XILINX_PS_UART_CONSOLE=y`. В проверенном Linux 6.6.155 `multi_v7_defconfig` эти опции уже включены, но проверяйте итоговый `.config` после своих изменений.

При минимизации ядра для Alpine/OpenRC не убирайте `CONFIG_POSIX_TIMERS=y` и (для совместимости со старым 32-битным time ABI) `CONFIG_COMPAT_32BIT_TIME=y`: без поддержки времени OpenRC `swclock`/`settimeofday` могут завершаться с `Function not implemented`. Нужны также `CONFIG_PROC_FS=y`, `CONFIG_SYSFS=y`, `CONFIG_TMPFS=y`, `CONFIG_DEVTMPFS=y` и `CONFIG_BINFMT_ELF=y`. Если используется штатный OpenRC-сервис BusyBox mdev, записывающий `/sbin/mdev` в `/proc/sys/kernel/hotplug`, включите `CONFIG_UEVENT_HELPER=y`; без него этого sysctl нет. Альтернатива — настроенный netlink-демон mdev/udev вместо legacy hotplug helper, но это требует соответствующих изменений userspace, а не одного отключения опции.

Для запуска всей Alpine rootfs как initramfs с `swclock` сохраните `CONFIG_INITRAMFS_PRESERVE_MTIME=y`. Без него потерянный mtime `/sbin/openrc-run` может вызвать `settimeofday: Invalid argument` у `swclock` и не дать запуститься `syslog` (см. [проверку QEMU](#13-проверка-в-qemu-без-реальной-платы)). Это не требуется для сохранения меток обычного ext4-корня на SD.

#### 10.5.4 Сборка образов

```bash
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- UIMAGE_LOADADDR=0x8000 -j"$(nproc)" uImage modules dtbs
```

- `uImage` — ядро с заголовком U-Boot (см. вариант 1/2 загрузки в [разделе 12](#12-параметры-и-сценарии-загрузки-u-boot));
- `modules` — все `CONFIG_*=m` драйверы, устанавливаются в rootfs отдельной командой ([раздел 10.6](#106-модули-ядра-в-rootfs));
- `dtbs` — все `.dtb` из `arch/arm/boot/dts/`, включая нужный `zynq-<board>.dtb`.

Если U-Boot собран **с** `CONFIG_CMD_BOOTZ=y`, можно собрать `zImage` вместо `uImage` (без `UIMAGE_LOADADDR`) и грузить его командой `bootz` ([раздел 12](#12-параметры-и-сценарии-загрузки-u-boot), вариант 3). Без поддержки `bootz` этот вариант не работает: используйте `uImage` и загрузчик с `bootm`/поддержкой legacy image либо включите нужные опции. Для Linux 6.6.155 DTB платы лежит, например, в `arch/arm/boot/dts/xilinx/zynq-zybo-z7.dtb`; скопируйте его на FAT под именем `devicetree.dtb`, используемым ниже.

#### 10.5.5 Динамическая загрузка PL из Linux (FPGA Manager)

В отличие от статической схемы "FSBL один раз конфигурирует PL при старте" ([раздел 3](#3-как-устроена-загрузка-zynq-7010)), ядро с `CONFIG_FPGA_MGR_ZYNQ_FPGA` умеет перегружать PL на лету, без перезагрузки платы — через фреймворк FPGA Manager (`drivers/fpga/zynq-fpga.c`). Узел `devcfg@f8007000` (`compatible = "xlnx,zynq-devcfg-1.0"`) уже присутствует в общем `zynq-7000.dtsi`, отдельно прописывать в DT обычно не нужно — достаточно включить в конфиге:

```
CONFIG_FPGA=y
CONFIG_FPGA_MGR_ZYNQ_FPGA=y
```

**В mainline Linux 6.6 нет атрибута `/sys/class/fpga_manager/fpga0/firmware`**: FPGA Manager экспортирует только `name`, `state`, `status`. Простая запись имени файла в `firmware` не загружает PL. Загрузка вызывается из kernel-драйвера через `fpga_mgr_load()` либо инфраструктурой FPGA Region/Device Tree overlays, если конкретное дерево ядра и платформа предоставляют способ их применения. Наличие userspace/configfs-интерфейса нельзя предполагать для mainline; в vendor-ядрах оно зависит от версии и патчей.

Битстрим и его byte order должны соответствовать драйверу: `drivers/fpga/zynq-fpga.c` проверяет sync word и требует byte-swapped `.bin`, без контейнера `BOOT.BIN`. Конвертацию и применение overlay сверяйте с документацией используемого Vivado/vendor-ядра. После успешно выполненной загрузки состояние можно читать командой `cat /sys/class/fpga_manager/fpga0/state` (ожидается `operating`). Команда Vivado лишь создаёт битстрим и не предоставляет Linux-интерфейс загрузки.

Для partial reconfiguration и деталей API — `Documentation/driver-api/fpga/fpga-mgr.rst` в дереве ядра.

#### 10.5.6 UIO для собственной PL-периферии

Если в PL стоит собственное IP-ядро без штатного драйвера в апстриме, необязательно писать kernel-модуль: `CONFIG_UIO_PDRV_GENIRQ` (`drivers/uio/uio_pdrv_genirq.c`) мэпит регистры устройства, описанного в Device Tree, в `/dev/uioN`, дальше с ним работают из userspace через `mmap()`. Требуются `CONFIG_UIO=y` и `CONFIG_UIO_PDRV_GENIRQ=y`; синтаксис описания узла в DT — `Documentation/driver-api/uio-howto.rst` в дереве ядра.

В mainline таблица OF-match этого generic-драйвера задаётся параметром `of_id`. Для узла с `compatible = "generic-uio"` при встроенном драйвере добавьте `uio_pdrv_genirq.of_id=generic-uio` в `bootargs`; при модуле используйте `modprobe uio_pdrv_genirq of_id=generic-uio`. Один только DT-узел без этого параметра не обеспечивает привязку драйвера.

#### 10.5.7 Пересборка после изменений

После правки `.config` в `menuconfig` пересобирать всё с нуля не нужно — `make` соберёт только изменившееся:

```bash
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- oldconfig    # актуализировать .config после смены версии ядра
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- UIMAGE_LOADADDR=0x8000 -j"$(nproc)" uImage modules dtbs
```

#### 10.5.8 Типичные ошибки сборки ядра

| Ошибка | Причина | Решение |
|---|---|---|
| `fatal error: openssl/opensslv.h: No such file` | Не хватает `libssl-dev` (нужен для подписи модулей/certs) | Установить `libssl-dev` ([раздел 4.1](#41-хост-система-и-пакеты)) |
| `Cannot generate ELF output` / ругань на `libelf` | Не хватает `libelf-dev` (нужен `objtool`/`CONFIG_BPF`) | `sudo apt-get install libelf-dev` |
| `Warning (unit_address_vs_reg)` от DTC | Несоответствие `reg`/адреса узла в DTS | Обычно не критично; при желании поправить `unit-address` в DTS |
| `arm-linux-gnueabihf-gcc: command not found` | Тулчейн не установлен, либо `CROSS_COMPILE` без завершающего дефиса | Проверить `which arm-linux-gnueabihf-gcc`; значение — `arm-linux-gnueabihf-` (с `-` на конце) |
| Сборка прошла, но `uImage` не появился | На хосте нет `mkimage` (пакет `u-boot-tools`) | Установить `u-boot-tools` ([раздел 4.1](#41-хост-система-и-пакеты)) |
| `make menuconfig` падает с ошибкой ncurses | Не хватает `libncurses-dev` | Установить `libncurses-dev` ([раздел 4.1](#41-хост-система-и-пакеты)) |
| После сборки нет нужного `/dev/ttyPS0`/`eth0`/… | Опция периферии осталась выключенной или модулем без автозагрузки | Сверить с таблицей в [10.5.3](#1053-периферия-zynq-ps-что-включить-в-menuconfig), для модулей — `apk add kmod` и явный `modprobe` или запись в `/etc/modules` |

### 10.6 Модули ядра в rootfs

Следующая команда выполняется **из родительского каталога**, содержащего `linux/` (после сборки внутри `linux` сначала `cd ..`). `ROOTFS` должен быть непустым абсолютным путём к подготовленной целевой rootfs, не `/`:

```bash
: "${ROOTFS:?задайте абсолютный путь к целевой rootfs}"
sudo apt-get install kmod   # host depmod для modules_install
sudo make -C linux ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- \
    INSTALL_MOD_PATH="$ROOTFS" modules_install
```

### 10.7 Сборка BOOT.BIN (bootgen)

> Этот шаг нужен только для **FSBL-пути** ([раздел 10.3.2](#1032-fsbl-или-spl-два-пути-к-первой-стадии-загрузки)). Если U-Boot собирался со своим SPL — `bootgen` не требуется: скопируйте `spl/boot.bin` как `BOOT.BIN` **и отдельный `u-boot.img`** на FAT ([10.3.4](#1034-сборка)), затем переходите к [разделу 11](#11-перенос-rootfs-и-загрузочных-файлов-на-sd-карту).

`BOOT.BIN` — это FSBL (+опционально битстрим PL) + U-Boot, упакованные утилитой `bootgen` (входит в состав Vitis/Vivado). Файл `boot.bif`:

```
the_ROM_image : {
    [bootloader] fsbl.elf
    u-boot.elf
}
```

```bash
bootgen -image boot.bif -arch zynq -o BOOT.BIN -w on
```

Если в проекте используется PL-битстрим, добавьте его строкой между `[bootloader] fsbl.elf` и `u-boot.elf` — порядок файлов в `.bif` важен (см. схему в [разделе 3](#3-как-устроена-загрузка-zynq-7010)).

## 11. Перенос rootfs и загрузочных файлов на SD-карту

> **Antminer S9.** Здесь общая схема для плат Zynq-7010: ядро (`uImage`/`zImage`) и DTB лежат отдельными файлами. На Antminer S9 ядро и DTB собраны в один файл `fit.itb`, а всю загрузку делает `boot.scr` готового образа. Отдельные файлы ядра и DTB и ручные сценарии ниже для S9 не нужны: см. [«Ядро Linux для Antminer S9»](wiki/Antminer-S9-Kernel.md) и [«SquashFS + OverlayFS», раздел 14](wiki/SquashFS-OverlayFS.md#14-готовый-образ-для-antminer-s9-скрипт-и-ci).

Важно копировать rootfs с сохранением владельца, прав и спецфайлов (`cp -r` без флагов для этого **не годится**):

```bash
sudo mkdir -p /mnt/boot /mnt/root
# BOOT_PART и ROOT_PART заданы при разметке (см. раздел 5).
: "${BOOT_PART:?Укажите раздел FAT32}" "${ROOT_PART:?Укажите раздел ext4}"
sudo mount "$BOOT_PART" /mnt/boot
sudo mount "$ROOT_PART" /mnt/root

# До копирования размонтируйте псевдо-ФС chroot: иначе rsync скопирует хостовые /dev, /proc, /sys.
sudo rsync -aHAX --numeric-ids --one-file-system "$ROOTFS"/ /mnt/root/

sudo cp BOOT.BIN               /mnt/boot/
# Только для варианта SPL: второй этап обязателен (не требуется для FSBL BOOT.BIN с включённым u-boot.elf).
# sudo cp u-boot/u-boot.img /mnt/boot/
sudo cp linux/arch/arm/boot/uImage /mnt/boot/          # или zImage
sudo cp linux/arch/arm/boot/dts/xilinx/zynq-zybo-z7.dtb /mnt/boot/devicetree.dtb
sudo cp boot.scr               /mnt/boot/               # см. раздел 12

sync
sudo umount /mnt/boot /mnt/root
```

> **Продвинутый вариант** (без физической карты — например, для CI): те же образы можно собрать в файл через `dd if=/dev/zero of=sdcard.img bs=1M count=<N>`, разметить `losetup`/`kpartx` (`sudo losetup -fP sdcard.img`), затем работать с `/dev/loopXp1`/`p2` как с обычными разделами по инструкциям выше.

## 12. Параметры и сценарии загрузки U-Boot

> **Antminer S9.** Здесь общая схема для плат Zynq-7010: ядро (`uImage`/`zImage`) и DTB лежат отдельными файлами. На Antminer S9 ядро и DTB собраны в один файл `fit.itb`, а всю загрузку делает `boot.scr` готового образа. Отдельные файлы ядра и DTB и ручные сценарии ниже для S9 не нужны: см. [«Ядро Linux для Antminer S9»](wiki/Antminer-S9-Kernel.md) и [«SquashFS + OverlayFS», раздел 14](wiki/SquashFS-OverlayFS.md#14-готовый-образ-для-antminer-s9-скрипт-и-ci).

Ключевые параметры ядра в `bootargs`: консоль на `ttyPS0` и корень на втором разделе SD-карты с `rootwait` (ядро должно подождать, пока SD-контроллер проинициализируется, иначе получите панику "unable to mount root fs").

**Вариант 1 — `uEnv.txt`** (только если окружение вашей платы явно импортирует этот файл и запускает `uenvcmd`; один `CONFIG_DISTRO_DEFAULTS` этого **не гарантирует**, в проверенном mainline Zynq v2026.04 такого автоматического импорта нет):

```
bootargs=console=ttyPS0,115200 root=/dev/mmcblk0p2 rw rootwait
uenvcmd=fatload mmc 0 0x03000000 uImage; fatload mmc 0 0x02A00000 devicetree.dtb; bootm 0x03000000 - 0x02A00000
```

**Вариант 2 — `boot.scr`** (рекомендуется для проверенного `xilinx_zynq_virt_defconfig`; требуются `CONFIG_CMD_SOURCE`, MMC/FAT, `bootm` и поддержка формата образа, а автоматический запуск зависит от `bootcmd`/distro-окружения — не от одного наличия файла):

`boot.cmd`:
```
fatload mmc 0 0x03000000 uImage
fatload mmc 0 0x02A00000 devicetree.dtb
setenv bootargs console=ttyPS0,115200 root=/dev/mmcblk0p2 rw rootwait
bootm 0x03000000 - 0x02A00000
```

```bash
mkimage -A arm -O linux -T script -C none -a 0 -e 0 -n "boot script" -d boot.cmd boot.scr
```

Если автозапуск не настроен, выполните в консоли U-Boot (FAT на `mmc 0:1`, адрес должен быть свободен):

```
fatload mmc 0:1 ${scriptaddr} boot.scr
source ${scriptaddr}
```

**Вариант 3 — если собирали `zImage` вместо `uImage`** (без `mkimage`-обёртки, команда `bootz` вместо `bootm`):

```
fatload mmc 0 0x02000000 zImage
fatload mmc 0 0x02A00000 devicetree.dtb
setenv bootargs console=ttyPS0,115200 root=/dev/mmcblk0p2 rw rootwait
bootz 0x02000000 - 0x02A00000
```

Адреса загрузки (`0x02000000` и т.д.) — примеры, а не гарантия безопасности: проверьте объём DDR, размеры ядра/DTB/initramfs, область распаковки ядра и память, занятую U-Boot (`bdinfo`). Особенно не допускайте пересечения загруженного zImage и DTB. Номер `mmc 0:1`, `root=/dev/mmcblk0p2` и `ttyPS0` также сверяйте с вашей платой/DT и фактическим порядком контроллеров.

## 13. Проверка в QEMU без реальной платы

QEMU умеет эмулировать Zynq-7000 нативно (машина `xilinx-zynq-a9`: Cortex-A9, Cadence UART/GEM/SDHCI, DDR и т.д.) — удобно проверить, что rootfs и ядро в принципе поднимаются, ещё до прошивки на плату:

```bash
sudo apt-get install -y qemu-system-arm cpio gzip

# Быстрая проверка через initrd (без эмуляции SD-карты):
# Выполнять после размонтирования /proc, /sys, /dev в rootfs.
# bash pipefail не позволяет скрыть ошибку find/cpio за успешным gzip.
set -o pipefail
sudo bash -o pipefail -c 'cd "$1"; find . -xdev -print0 | cpio --null -o -H newc' _ "$ROOTFS" | gzip -n > rootfs.cpio.gz

qemu-system-arm -M xilinx-zynq-a9 -m 1G \
    -serial null -serial mon:stdio -nographic \
    -dtb linux/arch/arm/boot/dts/xilinx/zynq-zc702.dtb \
    -kernel linux/arch/arm/boot/zImage \
    -initrd rootfs.cpio.gz \
    -append "console=ttyPS0,115200 rdinit=/sbin/init rw earlycon"
```

Это **cpio initramfs**, не блочный ramdisk: параметр `root=/dev/ram` не нужен. В ядре обязательны `CONFIG_BLK_DEV_INITRD=y` и `CONFIG_RD_GZIP=y`; память должна вмещать распакованную rootfs. Для теста без SD-карты уберите только в копии rootfs записи `/dev/mmcblk0p1`/`p2` из fstab — на плате они нужны. Настройте тестовый пароль через `passwd` в chroot, не оставляйте его в производственном образе.

Для initramfs с OpenRC `swclock` оставьте также `CONFIG_INITRAMFS_PRESERVE_MTIME=y`: без него ядро заменяет временные метки файлов на раннее время загрузки. При отсутствии сохранённого `/var/lib/misc/openrc-shutdowntime` служба использует mtime `/sbin/openrc-run`; попытка выставить слишком раннее время может дать `Invalid argument` и заблокировать зависимый `syslog`. Это воспроизведено в QEMU и устранено пересборкой ядра с сохранением mtime; сам `cpio` уже содержит правильные метки.

Обратите внимание: `zynq-zc702.dtb` выбирает **UART1**, тогда как первый `-serial` в QEMU соответствует UART0. Поэтому сначала указан `-serial null`, затем консоль второго UART: без этого исправления окно может оставаться пустым при работающем ядре. Это проверяет базовую ОС/rootfs, но не специфичную для вашей реальной платы PL-периферию. Выход — `Ctrl+A`, затем `X`.

Более простая и уже пройденная проверка — то, что вы уже делали в [разделе 8](#8-chroot-окружение-qemu-user-static--binfmt_misc): если внутри chroot (через `qemu-arm-static`) команды вроде `apk`, `passwd`, `ls` отрабатывают без `Illegal instruction`/`exec format error`, значит сама rootfs собрана под правильную архитектуру и в целом работоспособна.

Готовый образ SD-карты для Antminer S9 (SquashFS + OverlayFS) запускается в QEMU одной командой — см. [«Запуск образа в QEMU без платы»](wiki/SquashFS-OverlayFS.md#запуск-образа-в-qemu-без-платы).

## 14. Первая загрузка платы

1. Вставьте SD-карту, подключите UART-переходник, откройте терминал на **115200 8N1**.
2. Убедитесь, что джампер/переключатель boot mode платы выставлен на **SD** (для Zybo Z7 — `JP5`, для других плат см. документацию производителя).
3. Подайте питание. Ожидаемая последовательность в терминале: сообщения FSBL → баннер U-Boot → автозагрузка (или её прерывание по нажатию любой клавиши в течение таймаута) → распаковка ядра → лог инициализации драйверов Linux → приглашение входа Alpine (`zynq7010 login:`).
4. Войдите как `root` с паролем, заданным в [разделе 9.6](#96-пароль-root-и-пользователи).
5. Проверьте сеть и репозитории:

```sh
ip addr show eth0
apk update
```

## 15. Кросс-компиляция пользовательских программ и добавление в rootfs

Rootfs, ядро и загрузчик — это фундамент; обычно на плате должна работать ещё и **своя** программа. Ниже — как собрать её под armv7/musl и доставить в систему.

### 15.1 Способы получить корректный бинарник

| | Сборка внутри chroot (qemu) | Кросс-тулчейн с musl (например, Bootlin) |
|---|---|---|
| Установка | `apk add build-base` внутри rootfs ([раздел 8](#8-chroot-окружение-qemu-user-static--binfmt_misc)) | скачать готовый архив с toolchains.bootlin.com |
| Скорость сборки | медленнее — под эмуляцией qemu | нативная скорость хоста |
| Совместимость ABI с целевой rootfs | гарантированная — это тот же rootfs | нужно явно выбрать `musl` как libc при скачивании тулчейна, не `glibc` |
| Когда уместно | небольшие утилиты, разовая сборка | крупные проекты, частые пересборки, CI |

> **Важно:** тулчейн `arm-linux-gnueabihf-`, который использовался для сборки ядра и U-Boot ([разделы 10.1](#101-кросс-компилятор) и [10.3.1](#1031-выбор-источника-и-версии)), собирает под **glibc** и **для запуска программ в самой Alpine rootfs не подходит** — Alpine поголовно на **musl**. Для ядра/U-Boot это не важно (они не линкуются с libc цели), а для пользовательских программ, которые должны *работать внутри* rootfs, — критично.

### 15.2 Способ A: сборка внутри chroot

```bash
sudo chroot "$ROOTFS" /bin/sh
apk add build-base    # внутри chroot, от root: gcc, g++, make, musl-dev, binutils
mkdir -p /usr/local/bin
cd /tmp
cat > hello.c <<'EOF'
#include <stdio.h>
int main(void) {
    printf("Hello from Zynq-7010!\n");
    return 0;
}
EOF
```

```c
/* hello.c */
#include <stdio.h>
int main(void) {
    printf("Hello from Zynq-7010!\n");
    return 0;
}
```

```sh
gcc -O2 -o /usr/local/bin/hello hello.c
/usr/local/bin/hello
exit
```

Бинарник уже лежит в `$ROOTFS/usr/local/bin/hello` — при переносе на SD-карту ([раздел 11](#11-перенос-rootfs-и-загрузочных-файлов-на-sd-карту)) уйдёт туда автоматически вместе со всей rootfs.

### 15.3 Способ B: кросс-тулчейн с musl (Bootlin)

```bash
# Проверенный существующий архив. Для нового релиза сверяйте имя в каталоге Bootlin.
TC=armv7-eabihf--musl--stable-2024.02-1
BASE_URL=https://toolchains.bootlin.com/downloads/releases/toolchains/armv7-eabihf/tarballs
wget "$BASE_URL/$TC.tar.bz2"
wget "$BASE_URL/$TC.sha256"
sha256sum -c "$TC.sha256"
tar xf "$TC.tar.bz2"

export TOOLCHAIN="$(pwd)/$TC"
export PATH="$TOOLCHAIN/bin:$PATH"
export CROSS_COMPILE=arm-buildroot-linux-musleabihf-
"${CROSS_COMPILE}gcc" -dumpmachine
```

`hello.c` должен находиться в текущем каталоге **хоста**: скопируйте его из `$ROOTFS/tmp/hello.c` либо создайте из примера выше. Путь внутри chroot не является путём хоста. Для одиночного переносимого примера используем статическую линковку:

```bash
cp "$ROOTFS/tmp/hello.c" ./hello.c
"${CROSS_COMPILE}gcc" -O2 -static -o hello hello.c
file hello
sudo cp hello "$ROOTFS/tmp/hello-cross"
sudo chroot "$ROOTFS" /tmp/hello-cross
```

Старая ссылка `stable-2025.08-1` возвращала 404. Для воспроизводимости здесь указан проверенный архив, а не выдуманный номер последнего релиза. Статический бинарник тоже должен соответствовать CPU/FPU/ABI платы; C++/сторонние библиотеки могут существенно увеличить его размер.

### 15.4 Перенос бинарника в rootfs и на плату

Если собирали вне chroot (способ B), скопируйте результат в rootfs так же, как модули ядра ([раздел 10.6](#106-модули-ядра-в-rootfs)):

```bash
sudo install -Dm755 hello "$ROOTFS/usr/local/bin/hello"
sudo chmod 755 "$ROOTFS/usr/local/bin/hello"
```

Если система уже развёрнута на SD-карте или плата уже в сети — можно доставить бинарник напрямую, без пересборки всего образа:

Нужен настроенный SSH-доступ по ключу. По умолчанию парольный вход root через OpenSSH Alpine запрещён; наличие пароля root для UART не меняет это правило. Не отключайте защиту ради примера: настройте ключ или используйте обычного пользователя и установку через повышение прав.

```bash
BOARD_IP=192.168.1.50  # замените адрес
scp hello "root@$BOARD_IP:/usr/local/bin/"
# либо примонтировав SD-карту с хоста, как в разделе 11
```

### 15.5 Динамическая линковка или статическая

Динамическая линковка (по умолчанию) требует на плате библиотек той же версии musl, что использовались при сборке — при сборке внутри chroot ([15.2](#152-способ-a-сборка-внутри-chroot)) это гарантировано автоматически (тот же rootfs); при кросс-тулчейне ([15.3](#153-способ-b-кросс-тулчейн-с-musl-bootlin)) версии musl обычно достаточно близки, но не гарантированы побайтово. `-static` снимает этот класс проблем полностью: благодаря musl (в отличие от glibc) статическая линковка даёт компактный бинарник без разбухания размера — хороший выбор для одиночных embedded-утилит, которые просто копируют на плату и запускают.

### 15.6 C++, Go, Rust

- **C++**: `apk add g++` внутри chroot либо `…-g++` из тулчейна; при динамической линковке на плате нужен пакет `libstdc++` (`apk add libstdc++`), либо линкуйте `-static-libstdc++ -static-libgcc` (или просто `-static`).
- **Go**: на хосте нужен Go (`sudo apt-get install golang-go`). Для ARMv7 без cgo явно задайте `CGO_ENABLED=0`; тогда внешние библиотеки и musl-тулчейн не нужны. Для cgo это не подходит: задайте musl-компилятор и проверьте зависимости.

```bash
mkdir -p go-hello
cd go-hello
cat > main.go <<'EOF'
package main
import "fmt"
func main() { fmt.Println("Hello from Go on Zynq!") }
EOF
CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -o hello-go main.go
sudo cp hello-go "$ROOTFS/tmp/hello-go"
sudo chroot "$ROOTFS" /tmp/hello-go
cd ..
```

- **Rust**: нужны установленные `rustup`/Cargo и выбранный musl-тулчейн из раздела 15.3. Одного `rustup target add` недостаточно: Cargo должен использовать **ARM musl linker**, а не `cc` хоста. Для crate с C/C++-частью дополнительно настройте его `CC`/`AR`.

```bash
rustup target add armv7-unknown-linux-musleabihf
cargo new --bin rust-hello
cd rust-hello
export CARGO_TARGET_ARMV7_UNKNOWN_LINUX_MUSLEABIHF_LINKER=arm-buildroot-linux-musleabihf-gcc
cargo build --release --target armv7-unknown-linux-musleabihf
sudo cp target/armv7-unknown-linux-musleabihf/release/rust-hello "$ROOTFS/tmp/rust-hello"
sudo chroot "$ROOTFS" /tmp/rust-hello
cd ..
```

Оба примера рассчитаны на **armv7**, не на ARMv6 `armhf`. Для другого CPU/ABI настройте цели отдельно.

### 15.7 Makefile и CMake под кросс-сборку

```makefile
CROSS_COMPILE ?= arm-buildroot-linux-musleabihf-
CC := $(CROSS_COMPILE)gcc
CFLAGS := -O2 -Wall
LDFLAGS := -static

hello: hello.c
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<
```

CMake toolchain-файл (`toolchain-armv7-musl.cmake`):

```cmake
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_C_COMPILER arm-buildroot-linux-musleabihf-gcc)
set(CMAKE_CXX_COMPILER arm-buildroot-linux-musleabihf-g++)
# Sysroot именно выбранного компилятора, не каталоги библиотек x86_64-хоста.
execute_process(COMMAND ${CMAKE_C_COMPILER} -print-sysroot
    OUTPUT_VARIABLE CMAKE_SYSROOT OUTPUT_STRIP_TRAILING_WHITESPACE)
set(CMAKE_FIND_ROOT_PATH "${CMAKE_SYSROOT}")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-static")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
```

Также создайте `CMakeLists.txt` рядом с `hello.c` (toolchain-файл сам по себе не описывает проект):

```cmake
cmake_minimum_required(VERSION 3.16)
project(hello_zynq C)
add_executable(hello hello.c)
```

```bash
make hello
cmake -S . -B build -DCMAKE_TOOLCHAIN_FILE=toolchain-armv7-musl.cmake
cmake --build build
```

### 15.8 Автозапуск через OpenRC

Продолжение [раздела 9.8](#98-openrc--уровни-запуска). Установите реальный `/usr/local/bin/myapp`; он должен работать в foreground, а фоновый запуск и PID берёт на себя OpenRC. Это не пример для мгновенно завершающегося `hello`:

```bash
sudo tee "$ROOTFS/etc/init.d/myapp" > /dev/null <<'EOF'
#!/sbin/openrc-run
name="myapp"
command="/usr/local/bin/myapp"
command_background=true
pidfile="/run/${RC_SVC_NAME}.pid"
EOF
sudo chmod +x "$ROOTFS/etc/init.d/myapp"
sudo chroot "$ROOTFS" rc-update add myapp default
```

### 15.9 Отладка на плате

```sh
# на плате (или заранее внутри chroot):
apk add gdb
# gdbserver входит в пакет gdb Alpine. Только в доверенной сети: нет аутентификации.
gdbserver 192.168.1.50:2345 /usr/local/bin/myapp
```

```bash
# на хосте:
sudo apt-get install gdb-multiarch
gdb-multiarch ./myapp
```

В интерактивной консоли GDB (не в shell) выполните `target remote 192.168.1.50:2345`, заменив адрес платы. Соберите приложение с `-g`, сохраните неурезанный ELF на хосте.

### 15.10 Типичные ошибки

| Ошибка | Причина | Решение |
|---|---|---|
| Бинарник на месте, но не запускается / `not found` | Собран под glibc (например, обычным `arm-linux-gnueabihf-gcc` с хоста) вместо musl | Собрать musl-тулчейном ([15.3](#153-способ-b-кросс-тулчейн-с-musl-bootlin)) либо внутри chroot ([15.2](#152-способ-a-сборка-внутри-chroot)) |
| `Exec format error` | Архитектура/битность не совпадает (aarch64 или x86 вместо armv7) | `file <бинарник>` — должно быть `ELF 32-bit ... ARM` |
| Динамический бинарник падает с ошибкой отсутствующей `.so` | Версия musl в тулчейне разошлась с версией на плате | Собрать статически (`-static`) либо внутри chroot ([15.2](#152-способ-a-сборка-внутри-chroot)) |
| `gcc: command not found` внутри chroot | Не установлен `build-base` | `apk add build-base` |
| `libstdc++.so.6: cannot open shared object file` | На плате нет пакета `libstdc++` | `apk add libstdc++` на плате, либо `-static-libstdc++` |

## 16. Диагностика типичных проблем

### 16.1 Проблемы загрузки и работы системы на плате

Таблица ниже — про проблемы на этапе загрузки/работы уже собранной системы на плате. Если падает сама сборка ядра (`make`), смотрите отдельную таблицу в [разделе 10.5.8](#1058-типичные-ошибки-сборки-ядра).

| Симптом | Вероятная причина | Что проверить |
|---|---|---|
| В терминале полностью тихо | Неверный boot mode/джампер; SD не FAT32; `BOOT.BIN` не в корне первого раздела | Джампер SD-boot, разметку карты ([раздел 5](#5-разметка-sd-карты)) |
| FSBL стартует, дальше тишина | Hardware handoff (PS7 init) не соответствует реальной ревизии платы | Пересобрать FSBL под точный `.xsa` вашей платы ([раздел 10.2](#102-fsbl)) |
| `Wrong Image Format for bootm command` | Перепутаны `uImage`/`zImage` и команда `bootm`/`bootz`, либо образ собран без `mkimage`-заголовка | Свериться с вариантами в [разделе 12](#12-параметры-и-сценарии-загрузки-u-boot) |
| `VFS: Unable to mount root fs on unknown-block(0,0)` | Неверный `root=` в `bootargs`, отсутствует `rootwait`, либо драйвер SD (`sdhci-of-arasan`) собран как модуль, а не встроен | `bootargs` из [раздела 12](#12-параметры-и-сценарии-загрузки-u-boot); в конфиге ядра драйвер SD/MMC должен быть `=y`, если initramfs не используется |
| `Kernel panic - not syncing: Attempted to kill init!` | Повреждена/не полностью скопирована rootfs, либо `/sbin/init` отсутствует | Проверить, что `rsync -aHAX` ([раздел 11](#11-перенос-rootfs-и-загрузочных-файлов-на-sd-карту)) отработал без ошибок, `busybox`/OpenRC на месте |
| Нет `eth0` / сеть не поднимается | dtb не описывает узел `gem0`, либо драйвер `macb` не собран | dtb под вашу плату ([раздел 10.4](#104-device-tree)), `menuconfig` ядра → `CONFIG_MACB=y` |
| `exec format error` при `apk`/командах в chroot | `qemu-arm-static` не зарегистрирован/отключён в `binfmt_misc`, при регистрации без `F` отсутствует внутри chroot; либо скачан бинарник другой архитектуры | [раздел 8](#8-chroot-окружение-qemu-user-static--binfmt_misc) |
| Предупреждения о недоверенных ключах при bootstrap | Ожидаемо на самом первом `--initdb` ([раздел 7](#7-способ-b-сборка-rootfs-с-нуля-через-apk-tools-static)) | `--allow-untrusted` нужен только на этом шаге; дальнейшие `apk add` идут с проверкой подписи |

### 16.2 Таблицы ошибок по темам

Типичные ошибки отдельных этапов собраны на тематических страницах:

- Сборка и настройка U-Boot — [раздел 10.3.8](#1038-типичные-ошибки-сборки-и-настройки-u-boot).
- Сборка ядра Linux — [раздел 10.5.8](#1058-типичные-ошибки-сборки-ядра).
- Кросс-компиляция пользовательских программ — [раздел 15.10](#1510-типичные-ошибки).
- Сборка `.apk`-пакетов через `abuild` — [«Сборка пакетов», раздел 11](wiki/Packaging.md#11-типичные-ошибки).
- Read-only корень на SquashFS + OverlayFS — [«SquashFS + OverlayFS», раздел 13](wiki/SquashFS-OverlayFS.md#13-типичные-ошибки).

## 17. Автоматизация: единый скрипт сборки rootfs

Скрипт автоматизирует bootstrap и настройку rootfs ([разделы 5–9](#5-разметка-sd-карты)). Он **не** собирает FSBL, U-Boot, ядро или Device Tree — они зависят от платы и описаны в [разделе 10](#10-ядро-device-tree-u-boot-и-fsbl).

Запускайте на подготовленном Debian/Ubuntu-хосте от root. Требуются `wget`, `tar`, `mount`, `mountpoint`, `chroot`, статический `qemu-arm-static` и включённый binfmt для ARM. Скрипт сначала проверяет исполнение ARM, затем монтирует псевдо-ФС. Очистка выполняется и при ошибке/прерывании. Не запускайте параллельно два экземпляра для одной rootfs.

Первый bootstrap использует `--allow-untrusted`: подписи индекса **и пакетов** на этом шаге не проверяются. URL скачиваются по HTTPS; это не замена независимой проверке происхождения. После установки `alpine-keys` обновления идут с проверкой подписей. Для особо строгой сборки заранее установите доверенные публичные ключи Alpine и уберите `--allow-untrusted`.

Скрипт лежит в репозитории отдельным файлом: [`scripts/build-alpine-zynq-rootfs.sh`](scripts/build-alpine-zynq-rootfs.sh). Запустите его из отдельного рабочего каталога:

```sh
sudo sh scripts/build-alpine-zynq-rootfs.sh
```

### Сборка в GitHub Actions (без WSL)

Workflow [`.github/workflows/build-rootfs.yml`](.github/workflows/build-rootfs.yml) запускает тот же скрипт на `ubuntu-24.04` (с `qemu-user-static` и binfmt) и публикует `alpine-zynq-rootfs.tar.gz` как artifact; при push тега `v*` архив прикрепляется к релизу. Запуск вручную: вкладка Actions → Build rootfs → Run workflow. Архив распаковывайте от root: `sudo tar --numeric-owner -xzf alpine-zynq-rootfs.tar.gz -C /mnt/rootfs`.

По умолчанию скрипт собирает ветку `v3.25` (`ALPINE_BRANCH`). Статический `apk.static` он берёт из пакета `apk-tools-static` той же ветки (x86_64; версию читает из `APKINDEX`), поскольку с Alpine 3.23 apk-tools — 3.x; `APK_STATIC_URL` задаёт готовый бинарник вместо этого. `WORKDIR` должен быть отдельным каталогом сборки. Для другой архитектуры задайте `ARCH=armhf`; меняйте ветку Alpine только после проверки совместимости. Не запускайте службы платы внутри chroot.

Настройки под Antminer S9, которые делает скрипт:

| Что | Зачем |
|---|---|
| `swclock` вместо `hwclock` в уровне `boot` | на S9 нет RTC: `hwclock` падает при каждой загрузке (`Cannot access the Hardware Clock`); `swclock` восстанавливает время по метке последнего выключения, дальше его уточняет `chronyd`. В образе S9 часы ещё раньше выставляет initramfs: не раньше сборки образа и последней работы платы, иначе OpenRC пишет `clock skew detected` ([«SquashFS + OverlayFS», раздел 14](wiki/SquashFS-OverlayFS.md#14-готовый-образ-для-antminer-s9-скрипт-и-ci)) |
| `/boot` в `fstab` с `noauto` | FAT-раздел нужен только загрузчику; ядро без `vfat` иначе давало ошибку `localmount` при каждой загрузке. Смонтировать вручную: `mount /boot` |
| служба `hw-watchdog` в уровне `boot` | U-Boot S9 запускает аппаратный watchdog (`WDT: Started watchdog@f8005000 without servicing (200s timeout)`), и без «кормления» плата перезагружается. Служба запускает `busybox watchdog` (`-T 60 -t 10`, настройки в `/etc/conf.d/hw-watchdog`); если `/dev/watchdog` нет, она только предупреждает и не валит загрузку. При чистой остановке watchdog получает magic close и выключается |
| пустой пароль root (`ROOT_PASSWORD_EMPTY=1`, по умолчанию) | вход с консоли `ttyPS0` сразу, пароль задаётся на плате командой `passwd`. По SSH так не войти: sshd в Alpine не принимает пустые пароли и не пускает root по паролю. `ROOT_PASSWORD_EMPTY=0` оставляет root заблокированным, как в Alpine по умолчанию |

## 18. Что дальше

- **Сборка собственных `.apk`-пакетов** под armv7/armhf из исходников (когда нужного пакета нет в `main`/`community`) делается через `abuild`/aports-дерево — подробно на странице [«Сборка пакетов»](wiki/Packaging.md).
- **QSPI-загрузка вместо SD** — тот же `BOOT.BIN`, только прошивается через U-Boot (`sf` команды) или Vivado/XSCT в QSPI flash; полезно для продакшена без SD-карты.
- **Squashfs/overlay для read-only корня** — если нужна защита от порчи ФС при внезапном отключении питания (типично для embedded), стоит посмотреть в сторону `overlayfs` поверх read-only ext4/squashfs — полностью разобрано на странице [«SquashFS + OverlayFS»](wiki/SquashFS-OverlayFS.md).
- **Secure Boot** — Zynq-7000 поддерживает аппаратное шифрование/подпись загрузочного образа (AES-256 + HMAC) через тот же `bootgen`; см. UG585 и UG1283 в [разделе 19](#19-источники-и-ссылки).

## 19. Источники и ссылки

Внешние источники, на которые опирается мануал. Версии пакетов, ядра и U-Boot меняются со временем — сверяйтесь с первоисточниками.

### Основной мануал: rootfs и загрузочная цепочка

- Alpine Wiki — Bootstrapping Alpine Linux: https://wiki.alpinelinux.org/wiki/Bootstrapping_Alpine_Linux
- Alpine — страница загрузок: https://alpinelinux.org/downloads/
- Alpine v3.25 releases (armv7): https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/armv7/
- endoflife.date — сроки поддержки веток Alpine: https://endoflife.date/alpine-linux
- AMD/Xilinx — Zynq-7000 SoC Technical Reference Manual (UG585)
- AMD/Xilinx Embedded Design Tutorials (GitHub): https://github.com/Xilinx/Embedded-Design-Tutorials
- Mainline Linux on Zynq (Xilinx/AMD Wiki): https://xilinx-wiki.atlassian.net/wiki/spaces/A/pages/18842076/Mainline+Linux+on+Zynq
- U-Boot — документация по плате Zynq: https://docs.u-boot.org/en/stable/board/xilinx/zynq.html
- U-Boot — исходники: https://source.denx.de/u-boot/u-boot.git
- Linux kernel — исходники: https://github.com/torvalds/linux
- Xilinx linux-xlnx (форк с доп. драйверами): https://github.com/Xilinx/linux-xlnx
- QEMU — модель платы xilinx-zynq-a9: https://qemu.readthedocs.io/en/stable/system/arm/xlnx-zynq.html

### Сборка пакетов

См. [«Сборка пакетов», раздел 12](wiki/Packaging.md#12-источники-и-ссылки).

### SquashFS + OverlayFS

См. [«SquashFS + OverlayFS», раздел 15](wiki/SquashFS-OverlayFS.md#15-источники-и-ссылки).

## 20. Вики-документация

Этот мануал вместе с дополнениями `PACKAGING.md` и `SQUASHFS-OVERLAY.md` также оформлен как структурированная вики в каталоге [`wiki/`](wiki/Home.md): материал разбит по темам на отдельные страницы (подготовка хоста, сборка rootfs, загрузочная цепочка, развёртывание, кросс-компиляция, сборка пакетов, SquashFS + OverlayFS, диагностика) со сквозными ссылками между ними. Начните с главной страницы: **[wiki/Home.md](wiki/Home.md)**.

Для платы **Bitmain Antminer S9** (Zynq-7010) есть готовые сборки U-Boot, ядра и SD-образа (SquashFS + OverlayFS) со скриптами и CI. Образ с Alpine 3.25 и ядром 6.6.164 проверен на самой плате 2026-12-07: загрузка mainline SPL → U-Boot → ядро → OpenRC с SD-карты, вход по UART, сеть, NAND видна. Установка в NAND и загрузка из неё проверены на плате с релизом v1.0.0 (Alpine 3.20, ядро 6.6.155, 2026-12-06); установка — командой `nand_install`. Готовые образы — в [релизах](https://github.com/alexsys87/alpine_linux_manual/releases): `alpine-zynq-s9.img.gz` (изменения сохраняются на разделе 3) и `alpine-zynq-s9-tmpfs.img.gz` (изменения пропадают при перезагрузке); root без пароля в консоли, для SSH задайте пароль `passwd`. Образ можно собрать из исходников одной командой на Ubuntu (в том числе в WSL): `sh scripts/build-all-antminer-s9.sh --install-deps` ([подробнее](wiki/SquashFS-OverlayFS.md#всё-одной-командой-ubuntu-wsl)). Свои патчи U-Boot и ядра (из каталога в репозитории или из своего каталога вне его) скрипты сборки накладывают сами, см. страницы U-Boot и ядра. Страницы: [U-Boot](wiki/Antminer-S9-U-Boot.md), [ядро](wiki/Antminer-S9-Kernel.md), [образ](wiki/SquashFS-OverlayFS.md#14-готовый-образ-для-antminer-s9-скрипт-и-ci), [установка в NAND](wiki/NAND-Install.md).
