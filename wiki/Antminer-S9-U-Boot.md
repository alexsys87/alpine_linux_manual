# U-Boot для Antminer S9 (Zynq-7010)

Сборка U-Boot для управляющей платы Bitmain Antminer S9 (Zynq XC7Z010) по инструкции из [«Загрузочной цепочки», раздел 4](Boot-Chain.md#4-u-boot). Страница одновременно служит проверкой этой инструкции.

## Поддержка в mainline

Плата входит в mainline U-Boot начиная с **v2026.07**: `configs/bitmain_antminer_s9_defconfig`, каталог `board/bitmain/antminer_s9/` (в нём собственный `ps7_init_gpl.c`) и `arch/arm/dts/bitmain-antminer-s9.dts`. В `v2026.04` её ещё нет. Поэтому используется **SPL-путь** ([раздел 4.2](Boot-Chain.md#42-fsbl-или-spl-два-пути-к-первой-стадии-загрузки)): Xilinx FSBL и `bootgen` не нужны.

## Что проверено

| Что | Результат |
|---|---|
| Сборка по wiki на `v2026.04` (`xilinx_zynq_virt_defconfig`, `DEVICE_TREE=zynq-zybo-z7`) | собирается, получены `spl/boot.bin`, `u-boot.img`, `u-boot.elf` |
| Сборка для S9 на `v2026.10` (`bitmain_antminer_s9_defconfig`) | собирается, получены `spl/boot.bin` (→ `BOOT.BIN`) и `u-boot.img`; то же в GitHub Actions |
| Запуск на самой плате S9 | **проверено** (2026-12-06, управляющая плата S9, Micron MT29F2G08ABAEAWP): образ `alpine-zynq-s9-persistent.img` из CI целиком, без замены файлов — mainline SPL 2026.10 (`Trying to boot from MMC1`) → U-Boot 2026.10 (`DRAM: 512 MiB`, автозагрузка, distro boot нашёл `boot.scr`) → ядро 6.6.155 (видит 512 МиБ, `cpufreq` 666 МГц без ошибок) → SquashFS + OverlayFS (ext4 на `mmcblk0p3`) → OpenRC → вход root без пароля на `ttyPS0`. Найденные при этом недочёты (NAND, `sysctl`, суффикс `-dirty`) исправлены после этого запуска |

## Сборка

```bash
sudo apt-get install -y build-essential bison flex libssl-dev libgnutls28-dev \
    python3 python3-dev python3-setuptools swig device-tree-compiler \
    gcc-arm-linux-gnueabihf bc
sh scripts/build-uboot-antminer-s9.sh
```

Скрипт `scripts/build-uboot-antminer-s9.sh` клонирует U-Boot (тег по умолчанию `v2026.10`, меняется переменной `UBOOT_TAG`), выполняет `make bitmain_antminer_s9_defconfig && make` и кладёт `BOOT.BIN` (это `spl/boot.bin`) и `u-boot.img` в `uboot-build/out/`. В GitHub Actions то же делает workflow `build-uboot-s9.yml`, результат — artifact `uboot-antminer-s9`.

## Установка и первый запуск

1. Скопируйте **оба** файла на FAT-раздел SD-карты: `BOOT.BIN` и `u-boot.img` ([раздел 4.4](Boot-Chain.md#44-сборка)). Одного `BOOT.BIN` недостаточно — он содержит только SPL.
2. Подключите UART-консоль (115200 8N1) и загрузитесь с SD-карты (выбор источника загрузки на S9 задаётся перемычками платы — см. документацию на вашу ревизию).
3. Ожидаемый результат — приглашение `antminer> ` в консоли.

## Тестовая сборка для QEMU

`QEMU_TEST_ELF=1 sh scripts/build-uboot-antminer-s9.sh` дополнительно собирает `u-boot-qemu-test.elf` — тот же U-Boot с `CONFIG_ENV_IS_NOWHERE=y`. Он нужен только `scripts/test-uboot-qemu.py`: QEMU запускает U-Boot proper без SPL и не сообщает режим загрузки с SD, из-за чего штатная сборка останавливается на `initcall env_init() failed`. На плату эту сборку не ставить: она не сохраняет окружение. В CI она собирается всегда и лежит в artifact `uboot-antminer-s9`.

## Загрузчик из OpenWrt-таргета S9

Проверенный на плате набор из OpenWrt-таргета S9 (`BOOT.BIN` = `verified-boot.bin`, `u-boot.img` из u-boot-xlnx, `uboot_env.bin`) тоже грузит образ из этого репозитория: его `bootcmd` читает `uEnv.txt` с SD-карты, а `uEnv.txt` образа запускает тот же `boot.scr`, что и mainline U-Boot. Подробнее — [SquashFS + OverlayFS](SquashFS-OverlayFS.md#14-готовый-образ-для-antminer-s9-скрипт-и-ci).

## Автозагрузка (`bootcmd`)

В mainline `bitmain_antminer_s9_defconfig` выключен `CONFIG_USE_BOOTCOMMAND`, поэтому во встроенном окружении нет `bootcmd`: на SD-карте без сохранённого окружения U-Boot не начинает отсчёт и останавливается на `antminer>`. Скрипт сборки после defconfig включает `CONFIG_USE_BOOTCOMMAND` с `CONFIG_BOOTCOMMAND="run distro_bootcmd"` (и проверяет, что значение попало в `.config`): distro boot находит `boot.scr` на SD-карте. Проверяется в QEMU сценарием `autoboot` из `scripts/test-uboot-qemu.py`; сборка без этой правки на той же проверке до отсчёта не доходит.

Если на карте уже лежит `uboot.env` от старой сборки (сохранённый `saveenv`), он важнее встроенного окружения. Сбросить: `env default -a; saveenv`.

## Свой `BOOT.BIN` + U-Boot из репозитория

`u-boot.img` этой сборки — legacy-образ с адресом загрузки и входа `0x04000000`, его загружает и SPL из `verified-boot.bin` OpenWrt-таргета (`U-Boot SPL 2016.03`, читает `u-boot.img` с FAT). Положите в `UBOOT_DIR` для `build-image-antminer-s9.sh` свой `BOOT.BIN` и `u-boot.img` отсюда, **без** `uboot_env.bin`: этот U-Boot хранит окружение в `uboot.env` и файл OpenWrt не читает. Связка SPL 2016.03 + U-Boot 2026.10 на плате не проверялась; mainline SPL из этого репозитория на плате работает (см. «Что проверено»).

## Загрузка из NAND

Mainline U-Boot из репозитория грузиться из NAND пока не может: в SPL нет поддержки NAND, в U-Boot нет команд UBI, окружение в NAND лежит по `0x300000` (раздел `fpga` в раскладке OpenWrt). Для NAND используется загрузчик OpenWrt-таргета — см. [Установка Alpine в NAND](NAND-Install.md).

Особенности штатного конфига: окружение хранится в FAT и NAND (`CONFIG_ENV_IS_IN_FAT`, `CONFIG_ENV_IS_IN_NAND`), консоль — UART1, Ethernet — GEM0 с PHY по адресу 1, поддержка NAND включена. **Не затирайте штатный NAND**, пока не убедились, что загрузка с SD работает.

Если вывода нет, проверьте источник загрузки и консольный UART; см. также [«Диагностику»](Troubleshooting.md).

---

← [Загрузочная цепочка](Boot-Chain.md) · [Ядро для S9](Antminer-S9-Kernel.md) · [Главная](Home.md)
