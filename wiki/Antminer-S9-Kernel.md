# Ядро Linux для Antminer S9 (Zynq-7010)

Сборка ядра для управляющей платы Antminer S9 по инструкции из [«Загрузочной цепочки», раздел 6](Boot-Chain.md#6-ядро-linux). Парная страница к [U-Boot для Antminer S9](Antminer-S9-U-Boot.md).

## Поддержка в mainline

В отличие от U-Boot, **в mainline Linux платы Antminer S9 нет** (проверено по дереву `torvalds/linux` на 16 ноября 2026 г.: в `arch/arm/boot/dts` нет файлов Bitmain/Antminer). Поэтому в репозитории лежит DTS `kernel/antminer-s9/zynq-antminer-s9.dts` — копия `bitmain-antminer-s9.dts` из mainline U-Boot без свойств, нужных только загрузчику (`bootph-all`). Остальное (UART1, GEM0 с PHY по адресу 1, SDHCI0, watchdog) берётся оттуда без изменений. Отличия от DTS U-Boot:

- `memory@0` — 512 МиБ вместо 1 ГиБ.
- NAND: `nand-ecc-mode = "on-die"`, `nand-on-flash-bbt`, тайминги и семь разделов раскладки NAND (`boot`, `u-boot`, `env`, `script`, `fpga`, `kernel`, `rootfs`, см. [Установку Alpine в NAND](NAND-Install.md#раскладка-nand)). On-die ECC — режим, в котором с этим чипом работает драйвер U-Boot `zynq_nand`. Без `on-die` драйвер pl35x берёт свой 1-битный ECC (`ECC used ... (1b/512B) is too weak ... (4b/512B)`) с другой раскладкой OOB и другим форматом таблицы плохих блоков. На плате ядро 6.6 без `on-die` не нашло уже записанную таблицу (`Bad block table not found`), просканировало чип и записало свою в те же последние блоки (`Bad block table written to 0x00000ffe0000`). Данные, записанные U-Boot, ядру были бы нечитаемы, и наоборот.

Запись страницы с OOB при on-die ECC. Драйвер Micron пишет страницу двумя операциями (данные, затем отдельно OOB), а у контроллера pl35x нет шаблона для отдельной передачи данных: каждая запись страницы с OOB падала с `-ENOTSUPP` (`-524`). На плате это выглядело так: таблица плохих блоков не записывается, после четырёх попыток `No space left to write bad block table`, `probe of e1000000.nand-controller failed with error -28`, NAND в системе нет. Патч `kernel/antminer-s9/patches/0001-mtd-rawnand-micron-on-die-ECC-monolithic-page-write.patch` (его применяет `build-kernel-antminer-s9.sh`) пишет такую страницу одной операцией через `nand_monolithic_write_page_raw()`, которую pl35x и так выбирает для on-die ECC. В mainline этого исправления нет. Без него ядро найденную таблицу читает, но создать или обновить её (например, когда блок испортится при работе) не может.

Подстраницы. Патч `0002-mtd-rawnand-pl35x-micron-subpage-read-write-with-on-die-ECC.patch` (по пропатченным драйверам `pl35x-nand-controller.c` и `nand_micron.c`, с которыми NAND этой платы работала раньше) включает при on-die ECC чтение и запись подстраницами по 512 байт: pl35x их разрешает, а драйвер Micron получает `read_subpage`/`write_subpage` (запись идёт через исправленную в `0001` запись страницы). Это важно для UBI: заголовок VID он кладёт по размеру подстраницы — 512 байт с этими изменениями, 2048 без них, — и тома с другим смещением не подключает. С `0002` подключаются UBI-тома, уже созданные на этой NAND с подстраницей 512 байт, а новые получают ту же раскладку. Сама NAND (разделы, таблица плохих блоков, `flash_erase`/`nanddump`/`nandwrite`) работает и без него. Проверить смещение на плате: `dmesg | grep -i "VID header offset"`.

### Если на плате уже грузилось ядро без этих исправлений

Две предыдущие версии оставили на NAND след:

1. Ядро без `on-die` записало таблицу плохих блоков в своём формате в последние блоки, на место прежней таблицы.
2. Ядро с `on-die`, но без патча, не смогло записать таблицу ни в один из четырёх последних блоков и пометило все четыре плохими (маркер в OOB). После этого таблицу некуда записать даже исправленному ядру.

Восстановление — в консоли U-Boot (так это прошло на плате 2026-12-06). Остановите автозагрузку и сразу остановите watchdog: U-Boot запускает его с таймаутом 200 с и не кормит, а консоль дольше этого — сброс платы.

```
run wdstop
nand bad
```

Если в списке есть `0x0ff80000`, `0x0ffa0000`, `0x0ffc0000`, `0x0ffe0000` (последние 4 блока по 128 КиБ — область таблицы), сотрите их со снятием маркеров, по одному блоку (`-y` — без вопроса):

```
nand scrub -y 0x0ffe0000 0x20000
nand scrub -y 0x0ffc0000 0x20000
nand scrub -y 0x0ffa0000 0x20000
nand scrub -y 0x0ff80000 0x20000
nand bad
```

Стирайте только эти четыре блока; другие адреса из `nand bad` — настоящие плохие блоки, их не трогать. Следующая `nand bad` пересканирует чип, и U-Boot сам запишет таблицу: эти блоки покажутся как `(bbt reserved)`. Формат таблицы у драйвера U-Boot (`zynq_nand.c`) тот же, что у pl35x в Linux при on-die ECC (`Bbt0`/`1tbB` по смещению 4, версия по смещению 20), и ядро её находит: `Bad block table found at page 131008` и зеркало `... 130944`.

## Что проверено

| Что | Результат |
|---|---|
| Сборка `v6.6.164` (тег из `gregkh/linux`) с `multi_v7_defconfig` + фрагмент конфигурации и патчами `0001`, `0002` | собирается: `fit.itb` (ядро + DTB), модули (CI, 2026-12-07; `0002` переложен на контекст 6.6.164) |
| Расположение DTS в `v6.6.164` | `arch/arm/boot/dts/xilinx/` (как указано в wiki) |
| Запуск в QEMU (`xilinx-zynq-a9`) с этим DTB | ядро стартует, `Machine model: Bitmain Antminer S9 Board`, консоль `ttyPS0`, `macb` (GEM) и SDHCI находятся; паника на монтировании корня — ожидаемо, rootfs не подключалась |
| Запуск на самой плате S9 | **проверено** на релизе v1.0.0 с ядром 6.6.155 и Alpine 3.20; сборка с 6.6.164 и Alpine 3.25 на плате ещё не запускалась (2026-12-06, управляющая плата S9, Micron MT29F2G08ABAEAWP): образ `alpine-zynq-s9-persistent.img` из CI целиком, без замены файлов — mainline SPL 2026.10 (`Trying to boot from MMC1`) → U-Boot 2026.10 (`DRAM: 512 MiB`, автозагрузка, distro boot нашёл `boot.scr`) → ядро 6.6.155 (видит 512 МиБ, `cpufreq` 666 МГц без ошибок) → SquashFS + OverlayFS (ext4 на `mmcblk0p3`) → OpenRC → вход root без пароля на `ttyPS0`. Найденные при этом недочёты (NAND, `sysctl`, суффикс `-dirty`) исправлены после этого запуска. Второй запуск (с `on-die`): `sysctl` и версия ядра в порядке, но драйвер NAND не поднялся — таблица плохих блоков не записывается (`-524`, см. выше). Третий и четвёртый запуски (патчи `0001` и `0002`): после `nand scrub` четырёх блоков таблица найдена, шесть разделов прежней раскладки NAND на месте; UBI, записанный на NAND раньше, подключился (`sub-page size 512`, `VID header offset: 512`), его том смонтирован на чтение; `nanddump` всех разделов — `ECC failed: 0` (одна исправленная on-die ECC ошибка). Таблицу плохих блоков записал U-Boot. Запись на NAND из Linux (код патча `0001`) проверена позже, при установке Alpine в NAND: `flash_erase`, `nandwrite` и `ubiformat` отработали без ошибок, система загрузилась с UBIFS ([Установка Alpine в NAND](NAND-Install.md#что-проверено)) |

## Сборка

```bash
sudo apt-get install -y build-essential bc bison flex libssl-dev libelf-dev \
    libncurses-dev gcc-arm-linux-gnueabihf device-tree-compiler kmod u-boot-tools
sh scripts/build-kernel-antminer-s9.sh
```

Скрипт `scripts/build-kernel-antminer-s9.sh` клонирует ядро (по умолчанию `v6.6.164`, меняется переменной `KERNEL_TAG`; свои драйверы вне репозитория добавляет `EXTRA_MODULE_DIRS`, см. [«Внешние модули»](#внешние-модули-драйверы-вне-репозитория)), копирует DTS, регистрирует его в `Makefile`, применяет `multi_v7_defconfig` и фрагмент `kernel/antminer-s9/antminer_s9.config`, затем собирает ядро, модули и DTB и упаковывает ядро вместе с DTB в один файл `fit.itb` (`scripts/make-fit-antminer-s9.sh`). Результат — `kernel-build/out/`: `fit.itb`, `modules/`, `config`. SD-карта и NAND грузят ядро только из `fit.itb` (`bootm`), отдельные файлы ядра и DTB на плату класть не нужно. Лежащие рядом промежуточные файлы, из которых собран `fit.itb`, использует только тест в QEMU (там ядро и DTB подаются эмулятору напрямую). В GitHub Actions то же делает workflow `build-kernel-s9.yml` (artifact `kernel-antminer-s9`).

Ядро внутри `fit.itb` — самораспаковывающийся `zImage` с типом `kernel_noload`: U-Boot запускает его прямо там, куда загружен FIT, и ядро само распаковывается. Поэтому в FIT не нужны адреса загрузки ядра, а `fit.itb` одинаково грузится с SD-карты и из NAND.

## Внешние модули (драйверы вне репозитория)

Свои драйверы можно собирать модулями против этого ядра, не добавляя их исходники в репозиторий. Каталоги с драйверами перечисляются в переменной `EXTRA_MODULE_DIRS` (через пробел, пути без пробелов); в каждом — `Kbuild` или `Makefile`:

```make
obj-m += foo.o
foo-y := foo_main.o foo_hw.o
```

```bash
EXTRA_MODULE_DIRS="$HOME/drivers/foo $HOME/drivers/bar" \
    WORKDIR=$HOME/s9-build/kernel sh scripts/build-kernel-antminer-s9.sh
```

Скрипт собирает ядро как обычно, затем каждый каталог (`make M=<каталог> modules`) и ставит модули в `out/modules/lib/modules/<версия>/extra/` с `depmod`. Каталоги собираются по порядку, и каждый следующий видит символы, экспортированные предыдущими (`KBUILD_EXTRA_SYMBOLS`), — модуль, который использует функции другого, ставьте в списке после него. Скрипт проверяет, что `vermagic` каждого модуля совпадает с версией ядра, и останавливается, если ни один модуль не установился. Объектные файлы остаются в каталогах драйверов. Механизм проверяется в CI (`build-kernel-s9.yml`) на двух тестовых модулях из `kernel/antminer-s9/extmod-test/`; в artifact и образы они не попадают.

Модуль загрузится только в ядро из того же дерева: тот же тег (`KERNEL_TAG`), те же патчи и тот же `.config`, то есть тот же коммит этого репозитория, из которого собрано ядро на плате. Лучше собирать одним компилятором и ядро, и модули: CI собирает на Ubuntu 24.04 (GCC 13), Ubuntu 22.04 даёт GCC 11. На 22.04 соберите ядро вместе с модулями и образ с этим ядром (ниже) либо используйте Ubuntu 24.04. Пакеты `gcc-*-plugin-dev` не ставьте: с ними ядро получит другие опции (`GCC_PLUGINS`), чем в CI.

**WSL.** Работайте в файловой системе Linux (`~/...`), а не в `/mnt/c/...`: в дереве ядра есть файлы, различающиеся только регистром (`xt_TCPMSS.h` и `xt_tcpmss.h`), на NTFS дерево ломается, и сборка там намного медленнее. Пакеты для Ubuntu 22.04 — как в разделе «Сборка», плюс для образа `squashfs-tools cpio gzip mtools dosfstools e2fsprogs fdisk`.

**Образ с драйверами.** `out/` — готовый `KERNEL_DIR` для `scripts/build-image-antminer-s9.sh`: `fit.itb` и `modules/` вместе с внешними модулями. Rootfs и загрузчик берутся из релиза: `alpine-zynq-rootfs.tar.gz` — файлом релиза, `BOOT.BIN` и `u-boot.img` — с FAT-раздела образа (раздел 1 начинается с сектора 8192, то есть со смещения 4194304 байт):

```bash
REPO=$HOME/alpine_linux_manual   # клон этого репозитория
cd ~/s9-build                    # сюда скачаны alpine-zynq-s9.img.gz и alpine-zynq-rootfs.tar.gz
gunzip -k alpine-zynq-s9.img.gz && mkdir -p uboot
mcopy -i alpine-zynq-s9.img@@4194304 ::BOOT.BIN ::u-boot.img uboot/
sudo env MODE=persistent OUT=$PWD/image ROOTFS_TAR=$PWD/alpine-zynq-rootfs.tar.gz \
    KERNEL_DIR=$PWD/kernel/out UBOOT_DIR=$PWD/uboot \
    sh "$REPO/scripts/build-image-antminer-s9.sh"
```

С этого образа `nand_install` переносит систему в NAND вместе с модулями. Образ с закрытыми драйверами — для себя; не выкладывайте его в публичные релизы.

**Только модуль, на работающую плату** (для отладки): скопируйте `.ko` в `/lib/modules/$(uname -r)/extra/`, затем `depmod -a && modprobe foo`. После перезагрузки модуль останется в образе `persistent` (раздел 3) и в системе в NAND, в образе `tmpfs` пропадёт.

**Загрузка при старте.** По `compatible` из Device Tree модуль загружает служба `hwdrivers` (mdev); иначе перечислите модули в `/etc/modules` (служба `modules` в уровне `boot`), параметры — в `/etc/modprobe.d/*.conf`. Драйвер IP-ядра в PL не должен обращаться к его регистрам, пока PL не сконфигурирована: если `system.bit` на карте может не оказаться, не загружайте такой модуль автоматически (`blacklist` в `/etc/modprobe.d/`) и подгружайте его своей службой после проверки `/sys/class/fpga_manager/fpga0/state` = `operating`.

**Лицензия.** Модулю с `MODULE_LICENSE`, не совместимой с GPL, недоступны символы `EXPORT_SYMBOL_GPL` (многие API DT, regmap, DMA, `devm_*`): modpost остановит сборку.

**Перенос драйверов с 5.15 на 6.6.** Частые изменения API: `class_create(THIS_MODULE, name)` → `class_create(name)` (6.4); `.probe_new` у I2C-драйверов → `.probe(struct i2c_client *)`; `PDE_DATA()` → `pde_data()` (5.17); изменение `vma->vm_flags` → `vm_flags_set()` (6.3); GPIO по номерам → `gpiod_*`.

## Установка

Ядро и модули ставятся вместе, из одной сборки: модули другой сборки ядро не загрузит.

1. **Образ SD-карты.** Обычный путь — собрать образ: `scripts/build-image-antminer-s9.sh` с `KERNEL_DIR=kernel-build/out` кладёт `fit.itb` на FAT-раздел, а модули — в SquashFS ([«SquashFS + OverlayFS», раздел 14](SquashFS-OverlayFS.md#14-готовый-образ-для-antminer-s9-скрипт-и-ci)). `boot.scr` образа сам загружает `fit.itb` и запускает ядро, задавать что-то в консоли U-Boot не нужно.
2. **NAND.** Загрузитесь с SD-карты с новым образом и выполните `nand_install`: он записывает `fit.itb` в раздел `kernel` и копирует систему с модулями в UBIFS ([Установка Alpine в NAND](NAND-Install.md)). `nand_install --no-rootfs` обновляет только загрузчик, скрипт загрузки и `fit.itb`, без модулей: так можно, если само ядро прежнее (менялись загрузчик или DTS).

Память: в DTS указано 512 МиБ (`memory@0`, `reg = <0x0 0x20000000>`), как на управляющей плате S9 (U-Boot печатает `DRAM: 512 MiB`). В DTS из U-Boot стоит 1 ГиБ; U-Boot, определивший 512 МиБ, всё равно переписывает этот узел перед запуском ядра, но QEMU с `-dtb` или загрузчик, доверяющий своему DTS, отдали бы ядру несуществующие 512 МиБ. Проверка после загрузки: `dmesg | grep Memory:` — `.../524288K`.

---

← [U-Boot для Antminer S9](Antminer-S9-U-Boot.md) · [Главная](Home.md)
