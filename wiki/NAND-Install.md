# Установка Alpine в NAND (Antminer S9)

Как перенести Alpine с SD-карты во встроенную NAND управляющей платы Antminer S9 (Micron MT29F2G08ABAEAWP, 256 МиБ) так, чтобы плата грузилась без карты. Всё, что для этого нужно, собирается из этого репозитория: `BOOT.BIN` и `u-boot.img` ([U-Boot для S9](Antminer-S9-U-Boot.md) с патчами `uboot/antminer-s9/patches`), `fit.itb` ([ядро](Antminer-S9-Kernel.md)), `boot-nand.scr` и rootfs (образ SD-карты). Установка делается из Alpine, загруженного с SD-карты: одной командой `nand_install` (ниже) или вручную по шагам 1–6. Команда выполняет шаги 3–5 (и проверки из шага 1); резервную копию (шаг 2) и переключение на NAND (шаг 6) вы делаете сами.

## Одной командой: `nand_install`

Скрипт `nand_install` есть в образе SD-карты (`/usr/sbin/nand_install`, исходник — `scripts/nand_install`). Загрузитесь с карты и выполните от root:

```sh
nand_install
```

Он находит разделы NAND по именам из `/proc/mtd` и проверяет их размеры по раскладке ниже. Файлы для записи берёт с FAT-раздела карты (`/boot`). Затем показывает, что куда запишет, и ждёт `yes`. После подтверждения:
1. Записывает `BOOT.BIN`, `u-boot.img`, `boot-nand.scr` и `fit.itb`, перечитывает каждый раздел и сравнивает с файлом.
2. Записывает в `fpga` битстрим с карты как есть: `system.bit` (файл `.bit` из Vivado), а если его нет — `system.bit.gz`. Если битстрима на карте нет, `fpga` стирается.
3. Стирает `env`. При первой загрузке из NAND `boot-nand.scr` сохранит в `env` окружение с новым MAC-адресом ([U-Boot для S9](Antminer-S9-U-Boot.md#mac-адрес)).
4. Форматирует `rootfs` в UBI (`ubiformat` сохраняет счётчики стираний), создаёт том `rootfs` и копирует в UBIFS работающую систему с `fstab` для NAND.

Потом поставьте перемычку на NAND и выньте карту. Если вставлена карта с образом, загрузка идёт с неё.

| Опция | Что делает |
|---|---|
| `-y` | не спрашивать подтверждение |
| `--no-rootfs` | записать только загрузчик, скрипт загрузки и ядро, систему в NAND не трогать (обновление) |
| `--bitstream FILE` | записать в `fpga` не битстрим с карты, а `FILE`: `.bit` из Vivado, его gzip (`.bit.gz`) или legacy-образ U-Boot (шаг 5) |
| `--no-bitstream` | стереть `fpga`, даже если на карте есть битстрим |
| `--boot-dir DIR` | брать файлы не из `/boot`, а из `DIR` |

Из системы, загруженной из NAND, скрипт работать отказывается: раздел `rootfs` переформатируется. Резервную копию прежнего содержимого (шаг 2) он не делает. CI прогоняет `nand_install -y` в QEMU на симуляторе NAND (`nandsim` с ID этого чипа и разделами этой раскладки) и проверяет результат: том UBIFS монтируется, в нём система и `fstab` для NAND, в `fpga` записан `system.bit.gz` из каталога загрузочных файлов.

Схема обычная для NAND: загрузчики, окружение, скрипт загрузки и битстрим лежат в отдельных «сырых» разделах MTD, ядро — FIT-образом (ядро + DTB) в своём разделе, корневая ФС — UBIFS внутри UBI. Сырые разделы пишутся `nandwrite -p`, который сам обходит плохие блоки, UBI — командами `ubiformat`/`ubimkvol`. `dd` на NAND не используют.

## Раскладка NAND

Раскладка задана в трёх местах, и они должны совпадать: патч U-Boot `0002` (`include/configs/bitmain_antminer_s9.h`, defconfig), DTS ядра (`kernel/antminer-s9/zynq-antminer-s9.dts`) и `boot-nand.scr` (`scripts/build-image-antminer-s9.sh`). Совпадение DTB с этой таблицей проверяет `scripts/test-image-qemu.py`. Блок — 128 КиБ.

| MTD | Раздел | Смещение | Размер | Содержимое |
|---|---|---|---|---|
| mtd0 | `boot` | `0x0` | 1 МиБ | `BOOT.BIN` (SPL, ~119 КиБ): его читает BootROM из первого блока |
| mtd1 | `u-boot` | `0x100000` | 2 МиБ | `u-boot.img` (~720 КиБ), его загружает SPL (`CONFIG_SYS_NAND_U_BOOT_OFFS`) |
| mtd2 | `env` | `0x300000` | 512 КиБ | окружение U-Boot: одна копия 128 КиБ (`CONFIG_ENV_OFFSET`); 4 блока, чтобы был запас на плохие (`CONFIG_ENV_RANGE`) |
| mtd3 | `script` | `0x380000` | 512 КиБ | `boot-nand.scr`; distro boot читает его отсюда (`script_offset_f`, из `CONFIG_BOOT_SCRIPT_OFFSET`) |
| mtd4 | `fpga` | `0x400000` | 2,5 МиБ | битстрим, необязательно: `system.bit` или `system.bit.gz` с карты как есть (или legacy-образ) |
| mtd5 | `kernel` | `0x680000` | 16 МиБ | `fit.itb` (~11 МиБ) |
| mtd6 | `rootfs` | `0x1680000` | ~233,5 МиБ | UBI, том `rootfs` (UBIFS) |

**Почему `fpga` — 2,5 МиБ.** Полный битстрим для xc7z010 занимает 2 083 740 байт при любом проекте. Сжатый (`BITSTREAM.GENERAL.COMPRESS`) бывает меньше, но его размер зависит от проекта, поэтому место рассчитано на полный. Это 16 блоков NAND. Раздел ровно на 2 МиБ — тоже 16 блоков, и при первом же плохом блоке битстрим перестал бы помещаться. Поэтому раздел — 20 блоков: 4 запасных.

**Почему `kernel` — 16 МиБ.** Сейчас `fit.itb` занимает ~11 МиБ (сжатое gzip ядро + DTB), так что остаётся ~5 МиБ на рост ядра. Скрипт сборки ядра падает, если `fit.itb` больше 16 МиБ.

Таблица плохих блоков живёт в последних 4 блоках чипа (внутри `rootfs`). UBI эти блоки не трогает: они помечены как зарезервированные. Формат таблицы общий у U-Boot и у ядра (on-die ECC, см. [Ядро Linux для Antminer S9](Antminer-S9-Kernel.md)).

## Как идёт загрузка из NAND

1. BootROM (перемычка режима загрузки — NAND) читает `BOOT.BIN` из блока 0 и запускает SPL.
2. SPL инициализирует DDR и загружает `u-boot.img` с `0x100000`, обходя плохие блоки по их меткам.
3. U-Boot берёт окружение из `0x300000`. Если раздел стёрт, U-Boot пишет `*** Warning - bad CRC, using default environment` и работает с окружением по умолчанию — это нормально. Затем `bootcmd` (`run distro_bootcmd`) перебирает `boot_targets`: `jtag mmc0 mmc1 nand pxe dhcp`. **SD-карта идёт раньше NAND**: если в слоте карта с образом Alpine, загрузится она.
4. `bootcmd_nand`: `nand read ${scriptaddr} 0x380000 0x40000`, затем `source` — выполняется `boot-nand.scr`:
   - останавливает watchdog U-Boot (`wdstop`); дальше его кормит служба `hw-watchdog` в Alpine;
   - при первой загрузке (нет переменной `ethaddr_saved`) сохраняет окружение в раздел `env` (`saveenv`), чтобы случайный MAC-адрес, выбранный U-Boot, остался прежним и в следующих загрузках ([U-Boot для S9](Antminer-S9-U-Boot.md#mac-адрес));
   - `nand read 0x4000000 0x400000 0x280000` читает весь раздел `fpga`, а формат определяется по первым байтам (`itest`): `.bit` (`00 09 0f f0`) загружается командой `fpga loadb`, которая сама разбирает заголовок; gzip (`1f 8b`) распаковывается командой `unzip` в `0x2000000` и загружается так же; legacy-образ (`27 05 19 56`) — командой `fpga loadmk`. Если раздел стёрт, PL остаётся ненастроенным, и загрузка идёт дальше;
   - `nboot 0x6000000 0 0x680000`, затем `bootm 0x6000000` — загружает `fit.itb`. `nboot` читает ровно размер образа из его заголовка, обходя плохие блоки;
   - параметры ядра: `console=ttyPS0,115200 earlycon ubi.mtd=rootfs root=ubi0:rootfs rootfstype=ubifs rw rootwait ${bootargs_extra}`.

Тот же `BOOT.BIN` и тот же `u-boot.img` грузятся и с SD-карты: SPL сам выбирает, откуда читать `u-boot.img`, по режиму загрузки.

## Шаг 1. Загрузиться с SD-карты и проверить NAND

Нужен образ SD-карты с этими изменениями: в нём U-Boot с патчами, на FAT-разделе лежат `fit.itb` и `boot-nand.scr`, а у ядра — новая раскладка NAND. Загрузитесь с карты и проверьте:

```sh
dmesg | grep -i -E "nand|bad block"
cat /proc/mtd
```

Нужно увидеть `Bad block table found at page 131008` (и зеркало), без `ECC ... too weak` и `probe ... failed`, а в `/proc/mtd` — семь разделов из таблицы выше. Если таблица не находится или последние 4 блока помечены плохими, восстановление в консоли U-Boot описано в [Ядро Linux для Antminer S9](Antminer-S9-Kernel.md#если-на-плате-уже-грузилось-ядро-без-этих-исправлений).

Нужные утилиты (`mtd-utils-ubi`, `mtd-utils-flash`, `mtd-utils-nand`) в образ уже входят. Файлы для записи лежат на FAT-разделе:

```sh
mount /boot
ls -l /boot/BOOT.BIN /boot/u-boot.img /boot/boot-nand.scr /boot/fit.itb
```

## Шаг 2. Резервная копия прежнего содержимого NAND

Установка переписывает всю NAND, кроме таблицы плохих блоков, а прежняя раскладка разделов была другой. Копию проще снимать по разделам новой раскладки: вместе они покрывают весь чип. Дампы сразу забирайте на компьютер, на плате для них нет места. На плате сначала задайте пароль (`passwd`), потому что sshd не пускает с пустым паролем. Затем на компьютере:

```sh
for i in 0 1 2 3 4 5 6; do ssh root@<адрес платы> "nanddump -q /dev/mtd$i" > mtd$i.bin; done
ls -l mtd*.bin      # 1 МиБ, 2 МиБ, 512 КиБ, 512 КиБ, 2,5 МиБ, 16 МиБ, ~233,5 МиБ
```

Чтобы вернуть прежнее содержимое (из Alpine, загруженного с SD), каждый дамп записывается в свой раздел:

```sh
flash_erase /dev/mtdN 0 0 && nandwrite -p /dev/mtdN mtdN.bin    # N = 0..6
```

## Шаг 3. Загрузчик, скрипт загрузки и ядро

```sh
flash_erase /dev/mtd0 0 0 && nandwrite -p /dev/mtd0 /boot/BOOT.BIN
flash_erase /dev/mtd1 0 0 && nandwrite -p /dev/mtd1 /boot/u-boot.img
flash_erase /dev/mtd2 0 0                                   # окружение: по умолчанию
flash_erase /dev/mtd3 0 0 && nandwrite -p /dev/mtd3 /boot/boot-nand.scr
flash_erase /dev/mtd4 0 0                                   # битстрим: нет (шаг 5)
flash_erase /dev/mtd5 0 0 && nandwrite -p /dev/mtd5 /boot/fit.itb
```

Если `flash_erase` сообщает о плохом блоке (`Skipping bad block`), это нормально: `nandwrite` его тоже пропустит, а SPL, U-Boot и `nboot` при чтении обходят такие блоки так же. Блок 0 производитель гарантирует годным.

Проверка записанного: перечитать и сравнить с исходным файлом. Сравнение верно, если в начале раздела нет плохих блоков (`nanddump` их пропускает):

```sh
chk() { SIZE=$(stat -c %s "/boot/$2"); nanddump -q -s 0 -l "$SIZE" -f /tmp/chk.bin "/dev/mtd$1" && head -c "$SIZE" /tmp/chk.bin | cmp - "/boot/$2" && echo "mtd$1 $2 OK"; }
chk 0 BOOT.BIN; chk 1 u-boot.img; chk 3 boot-nand.scr; chk 5 fit.itb; rm -f /tmp/chk.bin
```

Каждая команда записана в одну строку: если вставить в консоль многострочный цикл, строки могут склеиться, и `SIZE=...` окажется приставкой к `nanddump` (переменная будет пустой, `nanddump` напишет `unable to parse the number ''`).

## Шаг 4. Корневая ФС

```sh
ubidetach -p /dev/mtd6 2>/dev/null
ubiformat /dev/mtd6 -y              # сохраняет счётчики стираний, если UBI уже был
ubiattach -p /dev/mtd6
ubimkvol /dev/ubi0 -N rootfs -m     # том на всё место; имя rootfs — из параметров ядра
mkdir -p /tmp/nand /tmp/root
mount -t ubifs ubi0:rootfs /tmp/nand
mount --bind / /tmp/root            # корень без /proc, /sys, /dev и прочих точек монтирования
cp -a /tmp/root/. /tmp/nand/
cat > /tmp/nand/etc/fstab <<'EOF'
ubi0:rootfs / ubifs defaults,noatime 0 0
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devpts /dev/pts devpts defaults 0 0
tmpfs /tmp tmpfs defaults,nosuid,size=64m 0 0
EOF
sync
umount /tmp/root /tmp/nand
ubidetach -p /dev/mtd6
```

Смонтированный UBIFS не кладите в `/mnt`: в образе SquashFS + OverlayFS там точки монтирования initramfs (`/mnt/lower`, `/mnt/upper`). При загрузке с SD корень — overlay, и `mount --bind /` даёт его объединённый вид, то есть систему со всеми изменениями. В `fstab` нет `/boot`: в NAND-системе FAT-раздела нет.

`ubiattach` должен показать `sub-page size 512` и `VID header offset 512`: с патчем ядра `0002` UBI на этой NAND работает с подстраницами (`dmesg | grep -E "sub-page size|VID header offset"`).

## Шаг 5. Битстрим (необязательно)

Для консольной системы битстрим не нужен: в DTS пока нет узлов PL. Когда он понадобится, в `fpga` кладётся файл `.bit` из Vivado без всякого преобразования или его gzip — те же файлы, что `boot.scr` загружает с SD-карты (`system.bit`, `system.bit.gz`, см. [SquashFS + OverlayFS](SquashFS-OverlayFS.md)). Проще всего положить файл на FAT-раздел карты и запустить `nand_install` (или `nand_install --no-rootfs`): он запишет его сам. Вручную на плате:

```sh
flash_erase /dev/mtd4 0 0 && nandwrite -p /dev/mtd4 /boot/system.bit
```

Полный `.bit` для xc7z010 занимает ~2 МиБ, gzip — обычно в несколько раз меньше. `boot-nand.scr` определяет формат по первым байтам раздела (см. выше) и загружает битстрим перед ядром. Прежний формат — legacy-образ U-Boot с `.bin` (`mkimage -A arm -T firmware -C none -n bitstream -d design.bin fpga.img`) — тоже загружается (`fpga loadmk`).

## Шаг 6. Загрузка из NAND

Переставьте перемычку режима загрузки на NAND и **выньте SD-карту**: distro boot пробует SD раньше NAND (см. выше). В консоли должно быть примерно так:

```
U-Boot SPL 2026.10 ...
Trying to boot from NAND
U-Boot 2026.10 ...
*** Warning - bad CRC, using default environment
...
NAND: Trying to boot script at 0x3000000
Booting Alpine from NAND (UBIFS root)
...
Loading from nand0, offset 0x680000
Fit image detected...
## Loading kernel from FIT Image at 06000000 ...
   Using 'config-1' configuration
...
Starting kernel ...
ubi0: attached mtd6 (name "rootfs", ...)
VFS: Mounted root (ubifs filesystem) ...
```

Дальше стартует OpenRC и появляется приглашение для входа root. Если что-то пошло не так, верните перемычку на SD и вставьте карту: система на карте не меняется.

Обновить потом загрузчик, скрипт загрузки и ядро: загрузитесь с SD-карты с новым образом и выполните `nand_install --no-rootfs`; вручную ядро пишется так: `flash_erase /dev/mtd5 0 0 && nandwrite -p /dev/mtd5 fit.itb`, U-Boot — так же в mtd0 и mtd1. Модули ядра лежат в корневой ФС в NAND, поэтому `--no-rootfs` годится, только пока версия ядра (`uname -r`) не меняется. Новое ядро другой версии ставьте полной установкой `nand_install` с нового образа: иначе модули в `/lib/modules` не подойдут к ядру. Делайте это, только если под рукой есть рабочая SD-карта: с испорченным загрузчиком в NAND плата загрузится лишь с карты.

## Что проверено

| Что | Результат |
|---|---|
| Сборка U-Boot v2026.10 с патчами (`scripts/build-uboot-antminer-s9.sh`) | SPL с драйвером NAND: `spl/boot.bin` 122 420 байт, меньше блока NAND (скрипт это проверяет). В DT SPL есть `memory-controller@e000e000` и `nand-controller@0,0`. В окружении по умолчанию: `script_offset_f=0x380000`, `script_size_f=0x40000` |
| `scripts/test-uboot-qemu.py`, сценарий `spl` | SPL стартует, загружает `u-boot.img` с SD-карты и запускает его (первая версия патча, упавшая на плате с `### ERROR ### Please RESET the board ###`, на этом тесте падает так же) |
| `scripts/test-uboot-qemu.py`, сценарий `nand` (QEMU без NAND) | окружение по умолчанию и `bootcmd_nand`, команды `fpga loadb`, `fpga loadmk` и `unzip`, `boot-nand.scr` — корректный образ скрипта, выполняется до конца и при первой загрузке сохраняет окружение с MAC-адресом; его строка битстрима (с чтением файла с карты вместо NAND) различает `.bit`, gzip, legacy-образ и стёртый раздел; `fit.itb` загружается через `bootm` с `0x6000000`, OpenRC стартует |
| `scripts/test-image-qemu.py` | в DTB on-die ECC и разделы из таблицы выше |
| Сборка `fit.itb` | ядро (gzip) + DTB, `kernel_noload`, размер проверяется при сборке |
| NAND на плате (2026-12-06), прежнее содержимое | таблица плохих блоков найдена, чтение и `nanddump` без неисправленных ошибок ECC, UBI подключается с подстраницей 512 |
| Запись NAND по шагам 1, 3, 4 и загрузка Alpine из NAND | **проверено на плате** (2026-12-06). Шаги 1, 3 и 4 выполнены из Alpine, загруженного с SD-карты; `flash_erase`/`nandwrite` прошли без плохих блоков, `ubiformat` нашёл только 4 зарезервированных блока таблицы. Загрузка с перемычкой на NAND и без карты: SPL (`Trying to boot from NAND`) прочитал `u-boot.img` (0xb4000 байт) → U-Boot (`bad CRC, using default environment`, `NAND: 256 MiB`) → `bootcmd_nand` прочитал `boot-nand.scr` → пустой `fpga` пропущен (`no bitstream in fpga`) → `fit.itb` через `nboot` (хеши crc32 и sha1 сошлись) → `bootm` с `0x6000000` → ядро 6.6.155 → `ubi0: attached mtd6` (подстраница 512) → `VFS: Mounted root (ubifs filesystem)` → OpenRC (ни одна служба не упала, сеть по DHCP, sshd) → приглашение входа. Первые три версии SPL на плате не работали, их ошибки описаны на странице [U-Boot для S9](Antminer-S9-U-Boot.md). Битстрим в `fpga` (шаг 5) не проверялся |
| `nand_install` и загрузка из NAND со сборкой Alpine 3.25 (ядро 6.6.164) | **проверено на плате** (2026-12-07, образ из `build-image-s9.yml`, run 47885512086). `nand_install` из Alpine, загруженного с SD-карты: `BOOT.BIN` (122 420 байт), `u-boot.img` (737 000), `boot-nand.scr` (917) и `fit.itb` (11 392 188) записаны и сверены, `env` и `fpga` стёрты, UBI отформатирован, система (55 МиБ) скопирована. Загрузка с перемычкой на NAND: SPL (`Trying to boot from NAND`) → U-Boot 2026.10 (`bad CRC, using default environment` — `env` только что стёрт) → `boot-nand.scr` → Alpine из NAND до входа root, сеть по DHCP. Следующая загрузка: окружение из NAND (`Loading Environment from NAND... OK`, сохранено `boot-nand.scr` вместе с MAC-адресом), MAC и IP те же; пустой `fpga` пропущен (`no bitstream in fpga`), `fit.itb` (хеши crc32 и sha1 сошлись) → корень `ubi0:rootfs` (UBIFS, 4 зарезервированных блока) → OpenRC без ошибок и без `clock skew`. `reboot` из системы в NAND проходит чисто (`mount-ro` перемонтирует корень) |
