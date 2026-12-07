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
| Сборка `v6.6.164` (тег из `gregkh/linux`) с `multi_v7_defconfig` + фрагмент конфигурации и патчами `0001`, `0002` | собирается: `zImage`, `devicetree.dtb`, модули (CI, 2026-12-07; `0002` переложен на контекст 6.6.164) |
| Расположение DTS в `v6.6.164` | `arch/arm/boot/dts/xilinx/` (как указано в wiki) |
| Запуск в QEMU (`xilinx-zynq-a9`) с этим DTB | ядро стартует, `Machine model: Bitmain Antminer S9 Board`, консоль `ttyPS0`, `macb` (GEM) и SDHCI находятся; паника на монтировании корня — ожидаемо, rootfs не подключалась |
| Запуск на самой плате S9 | **проверено** на релизе v1.0.0 с ядром 6.6.155 и Alpine 3.20; сборка с 6.6.164 и Alpine 3.25 на плате ещё не запускалась (2026-12-06, управляющая плата S9, Micron MT29F2G08ABAEAWP): образ `alpine-zynq-s9-persistent.img` из CI целиком, без замены файлов — mainline SPL 2026.10 (`Trying to boot from MMC1`) → U-Boot 2026.10 (`DRAM: 512 MiB`, автозагрузка, distro boot нашёл `boot.scr`) → ядро 6.6.155 (видит 512 МиБ, `cpufreq` 666 МГц без ошибок) → SquashFS + OverlayFS (ext4 на `mmcblk0p3`) → OpenRC → вход root без пароля на `ttyPS0`. Найденные при этом недочёты (NAND, `sysctl`, суффикс `-dirty`) исправлены после этого запуска. Второй запуск (с `on-die`): `sysctl` и версия ядра в порядке, но драйвер NAND не поднялся — таблица плохих блоков не записывается (`-524`, см. выше). Третий и четвёртый запуски (патчи `0001` и `0002`): после `nand scrub` четырёх блоков таблица найдена, шесть разделов прежней раскладки NAND на месте; UBI, записанный на NAND раньше, подключился (`sub-page size 512`, `VID header offset: 512`), его том смонтирован на чтение; `nanddump` всех разделов — `ECC failed: 0` (одна исправленная on-die ECC ошибка). **Запись на NAND из Linux (код патча `0001`) на плате ещё не выполнялась**: таблицу записал U-Boot |

## Сборка

```bash
sudo apt-get install -y build-essential bc bison flex libssl-dev libelf-dev \
    libncurses-dev gcc-arm-linux-gnueabihf device-tree-compiler kmod
sh scripts/build-kernel-antminer-s9.sh
```

Скрипт `scripts/build-kernel-antminer-s9.sh` клонирует ядро (по умолчанию `v6.6.164`, меняется переменной `KERNEL_TAG`), копирует DTS, регистрирует его в `Makefile`, применяет `multi_v7_defconfig` и фрагмент `kernel/antminer-s9/antminer_s9.config`, затем собирает `zImage modules dtbs`. Результат — `kernel-build/out/`: `zImage`, `devicetree.dtb`, `fit.itb` (`zImage` + DTB, его собирает `scripts/make-fit-antminer-s9.sh`), `modules/`, `config`. Образ SD-карты и NAND грузят ядро только из `fit.itb` (`bootm`); `zImage` и `devicetree.dtb` отдельно нужны для запуска ядра в QEMU напрямую. В GitHub Actions то же делает workflow `build-kernel-s9.yml` (artifact `kernel-antminer-s9`).

Собирается именно **`zImage`**, а не `uImage` или «сырой» `Image`: внутри `fit.itb` он лежит как `kernel_noload` и сам распаковывает ядро. Вручную `zImage` можно загрузить и командой `bootz` (`CONFIG_CMD_BOOTZ=y` в U-Boot для S9).

## Установка

1. На FAT-раздел SD-карты (рядом с `BOOT.BIN` и `u-boot.img`) положите `zImage` и `devicetree.dtb`.
2. Модули распакуйте в rootfs: `sudo tar -xzf modules.tar.gz -C /mnt/rootfs`.
3. В консоли U-Boot задайте `bootargs` с `console=ttyPS0,115200 root=/dev/mmcblk0p2 rootwait` и загрузите ядро с `bootz`; подробности — [«Загрузочная цепочка», раздел 9](Boot-Chain.md#9-параметры-и-сценарии-загрузки-u-boot).

Память: в DTS указано 512 МиБ (`memory@0`, `reg = <0x0 0x20000000>`), как на управляющей плате S9 (U-Boot печатает `DRAM: 512 MiB`). В DTS из U-Boot стоит 1 ГиБ; U-Boot, определивший 512 МиБ, всё равно переписывает этот узел перед `bootz`, но QEMU с `-dtb` или загрузчик, доверяющий своему DTS, отдали бы ядру несуществующие 512 МиБ. Проверка после загрузки: `dmesg | grep Memory:` — `.../524288K`.

---

← [U-Boot для Antminer S9](Antminer-S9-U-Boot.md) · [Главная](Home.md)
