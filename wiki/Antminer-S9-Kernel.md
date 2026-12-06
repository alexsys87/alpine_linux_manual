# Ядро Linux для Antminer S9 (Zynq-7010)

Сборка ядра для управляющей платы Antminer S9 по инструкции из [«Загрузочной цепочки», раздел 6](Boot-Chain.md#6-ядро-linux). Парная страница к [U-Boot для Antminer S9](Antminer-S9-U-Boot.md).

## Поддержка в mainline

В отличие от U-Boot, **в mainline Linux платы Antminer S9 нет** (проверено по дереву `torvalds/linux` на 16 ноября 2026 г.: в `arch/arm/boot/dts` нет файлов Bitmain/Antminer). Поэтому в репозитории лежит DTS `kernel/antminer-s9/zynq-antminer-s9.dts` — копия `bitmain-antminer-s9.dts` из mainline U-Boot без свойств, нужных только загрузчику (`bootph-all`). Остальное (UART1, GEM0 с PHY по адресу 1, SDHCI0, watchdog) берётся оттуда без изменений. Отличия от DTS U-Boot:

- `memory@0` — 512 МиБ вместо 1 ГиБ.
- NAND — как в OpenWrt-таргете S9 (`alexsys87/Antminer_S9_OpenWRT_23.05`, `zynq-s9.dts`): `nand-ecc-mode = "on-die"`, `nand-on-flash-bbt`, тайминги и те же шесть разделов (`boot`, `uboot`, `fpga`, `uboot_env`, `kernel`, `rootfs`). Без `on-die` драйвер pl35x берёт свой 1-битный ECC (`ECC used ... (1b/512B) is too weak ... (4b/512B)`) с другой раскладкой OOB и другой формат таблицы плохих блоков: на плате ядро 6.6 не нашло таблицу OpenWrt (`Bad block table not found`), просканировало чип и записало свою в те же последние блоки (`Bad block table written to 0x00000ffe0000`), а ядро OpenWrt при следующем запуске сделало бы наоборот. Данные, записанные одной системой, второй были бы нечитаемы.

Если на плате уже загружалось ядро 6.6 со старым DTS: загрузите OpenWrt из NAND и проверьте `dmesg | grep -i "bad block"`. Ядро OpenWrt не найдёт свою таблицу, просканирует чип по заводским меткам и запишет таблицу заново; это штатно. Потеряются только блоки, которые испортились при эксплуатации и были отмечены лишь в таблице (у свежего NAND их обычно нет).

## Что проверено

| Что | Результат |
|---|---|
| Сборка `v6.6.155` (тег из `gregkh/linux`) с `multi_v7_defconfig` + фрагмент конфигурации | собирается: `zImage`, `devicetree.dtb`, модули |
| Расположение DTS в `v6.6.155` | `arch/arm/boot/dts/xilinx/` (как указано в wiki) |
| Запуск в QEMU (`xilinx-zynq-a9`) с этим DTB | ядро стартует, `Machine model: Bitmain Antminer S9 Board`, консоль `ttyPS0`, `macb` (GEM) и SDHCI находятся; паника на монтировании корня — ожидаемо, rootfs не подключалась |
| Запуск на самой плате S9 | **проверено** (2026-12-06, управляющая плата S9, Micron MT29F2G08ABAEAWP): образ `alpine-zynq-s9-persistent.img` из CI целиком, без замены файлов — mainline SPL 2026.10 (`Trying to boot from MMC1`) → U-Boot 2026.10 (`DRAM: 512 MiB`, автозагрузка, distro boot нашёл `boot.scr`) → ядро 6.6.155 (видит 512 МиБ, `cpufreq` 666 МГц без ошибок) → SquashFS + OverlayFS (ext4 на `mmcblk0p3`) → OpenRC → вход root без пароля на `ttyPS0`. Найденные при этом недочёты (NAND, `sysctl`, суффикс `-dirty`) исправлены после этого запуска |

## Сборка

```bash
sudo apt-get install -y build-essential bc bison flex libssl-dev libelf-dev \
    libncurses-dev gcc-arm-linux-gnueabihf device-tree-compiler kmod
sh scripts/build-kernel-antminer-s9.sh
```

Скрипт `scripts/build-kernel-antminer-s9.sh` клонирует ядро (по умолчанию `v6.6.155`, меняется переменной `KERNEL_TAG`), копирует DTS, регистрирует его в `Makefile`, применяет `multi_v7_defconfig` и фрагмент `kernel/antminer-s9/antminer_s9.config`, затем собирает `zImage modules dtbs`. Результат — `kernel-build/out/`: `zImage`, `devicetree.dtb`, `modules/`, `config`. В GitHub Actions то же делает workflow `build-kernel-s9.yml` (artifact `kernel-antminer-s9`).

Собирается именно **`zImage`**, а не `uImage`: штатный U-Boot для S9 включает `CONFIG_CMD_BOOTZ=y`, и ядро грузится командой `bootz`.

## Установка

1. На FAT-раздел SD-карты (рядом с `BOOT.BIN` и `u-boot.img`) положите `zImage` и `devicetree.dtb`.
2. Модули распакуйте в rootfs: `sudo tar -xzf modules.tar.gz -C /mnt/rootfs`.
3. В консоли U-Boot задайте `bootargs` с `console=ttyPS0,115200 root=/dev/mmcblk0p2 rootwait` и загрузите ядро с `bootz`; подробности — [«Загрузочная цепочка», раздел 9](Boot-Chain.md#9-параметры-и-сценарии-загрузки-u-boot).

Память: в DTS указано 512 МиБ (`memory@0`, `reg = <0x0 0x20000000>`), как на управляющей плате S9 (U-Boot печатает `DRAM: 512 MiB`). В DTS из U-Boot стоит 1 ГиБ; U-Boot, определивший 512 МиБ, всё равно переписывает этот узел перед `bootz`, но QEMU с `-dtb` или загрузчик, доверяющий своему DTS, отдали бы ядру несуществующие 512 МиБ. Проверка после загрузки: `dmesg | grep Memory:` — `.../524288K`.

---

← [U-Boot для Antminer S9](Antminer-S9-U-Boot.md) · [Главная](Home.md)
