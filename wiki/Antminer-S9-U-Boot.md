# U-Boot для Antminer S9 (Zynq-7010)

Сборка U-Boot для управляющей платы Bitmain Antminer S9 (Zynq XC7Z010) по инструкции из [«Загрузочной цепочки», раздел 4](Boot-Chain.md#4-u-boot). Страница одновременно служит проверкой этой инструкции.

## Поддержка в mainline

Плата входит в mainline U-Boot начиная с **v2026.07**: `configs/bitmain_antminer_s9_defconfig`, каталог `board/bitmain/antminer_s9/` (в нём собственный `ps7_init_gpl.c`) и `arch/arm/dts/bitmain-antminer-s9.dts`. В `v2026.04` её ещё нет. Поэтому используется **SPL-путь** ([раздел 4.2](Boot-Chain.md#42-fsbl-или-spl-два-пути-к-первой-стадии-загрузки)): Xilinx FSBL и `bootgen` не нужны.

## Патчи для загрузки из NAND

В mainline SPL для Zynq не умеет читать NAND, поэтому из NAND плата с ним не загрузится. Скрипт сборки накладывает патчи из `uboot/antminer-s9/patches` (третий и четвёртый — про то, как PS настраивает связь с PL, см. [«Частоты FCLK для PL»](#частоты-fclk-для-pl) и [«Ширина портов S_AXI_HP»](#ширина-портов-s_axi_hp)):

| Патч | Что делает |
|---|---|
| `0001-mtd-rawnand-zynq-load-U-Boot-from-NAND-in-SPL.patch` | Драйвер `zynq_nand` (тот же, что в U-Boot, с on-die ECC для этого Micron) собирается и в SPL. В этом режиме он даёт `nand_spl_load_image()` для `common/spl/spl_nand.c`: в режиме загрузки NAND SPL читает `u-boot.img` из NAND, обходя плохие блоки по меткам. Таблицу плохих блоков SPL не читает и не пишет (`NAND_SKIP_BBTSCAN`). Патч включает и `SPL_MTD`: без класса устройств MTD в SPL драйвер не привязывается, и вся модель драйверов SPL не поднимается (`dm_init_and_scan() returned error -96`). Тогда SPL ещё до своего баннера выводит `### ERROR ### Please RESET the board ###` — так было на плате с первой версией патча. Ещё патч включает `SPL_OF_TRANSLATE`. Узел контроллера NAND лежит внутри `ranges` SMC (`reg = <0 0 0x1000000>`), и без трансляции адресов SPL считает базу NAND равной `0x0`. Тогда команды NAND уходят в OCM, где работает сам SPL: чип не отвечает (`timeout while waiting for chip to become ready`), и SPL зависает после `Trying to boot from NAND` — так было на плате со второй версией. В QEMU с отладочным выводом база была `0x0`, с исправлением стала `0xe1000000`. Наконец, чтение идёт через `mtd_read()`/`mtd_block_isbad()` из ядра MTD (оно есть в SPL благодаря `SPL_MTD`). Указатель `mtd->_read` U-Boot для NAND не заполняет, только `_read_oob`, и прямой вызов уходил на адрес `0x0`, то есть SPL перезапускался (третья версия на плате: снова `<debug_uart>` после `DBG load`) |
| `0002-arm-zynq-antminer_s9-boot-from-NAND.patch` | Узлы `smcc` и `nfc0` в DT для SPL (`bitmain-antminer-s9-u-boot.dtsi`), `CONFIG_SPL_NAND_SUPPORT`, `u-boot.img` по `0x100000`, окружение по `0x300000` с запасом на плохие блоки (`CONFIG_ENV_RANGE=0x80000`). Для distro boot — скрипт загрузки в NAND по `0x380000`. Смещение задаётся через `CONFIG_BOOT_SCRIPT_OFFSET`: `board_late_init_xilinx()` при каждом запуске записывает его в `script_offset_f` поверх окружения, а по умолчанию для Zynq там `0xfc0000`. Размер (`script_size_f=0x40000`) берётся из окружения по умолчанию. Раскладка NAND — в комментарии `include/configs/bitmain_antminer_s9.h` |
| `0003-arm-zynq-antminer_s9-FCLK0-at-100-MHz.patch` | FCLK0 = 100 МГц вместо 50 МГц в `ps7_init_gpl.c` платы, см. [«Частоты FCLK для PL»](#частоты-fclk-для-pl) |
| `0004-arm-zynq-antminer_s9-keep-S_AXI_HP0-64-bit.patch` | S_AXI_HP0 остаётся 64-битным: из `ps7_post_config()` платы убраны две записи, переводившие его в 32-битный режим, см. [«Ширина портов S_AXI_HP»](#ширина-портов-s_axi_hp) |

С патчами SPL вырос с ~59 до ~119 КиБ: он должен помещаться в первый блок NAND (128 КиБ), и скрипт сборки это проверяет. Загрузка с SD-карты от патчей не меняется, `BOOT.BIN` и `u-boot.img` одни и те же для SD и NAND. Установка в NAND описана в [Установке Alpine в NAND](NAND-Install.md).

## Что проверено

| Что | Результат |
|---|---|
| Сборка по wiki на `v2026.04` (`xilinx_zynq_virt_defconfig`, `DEVICE_TREE=zynq-zybo-z7`) | собирается, получены `spl/boot.bin`, `u-boot.img`, `u-boot.elf` |
| Сборка для S9 на `v2026.10` (`bitmain_antminer_s9_defconfig`) | собирается, получены `spl/boot.bin` (→ `BOOT.BIN`) и `u-boot.img`; то же в GitHub Actions |
| Сборка с патчами для NAND | собирается. `spl/boot.bin` — 122 420 байт. В SPL есть драйвер NAND и узлы контроллера в DT. В окружении по умолчанию есть место скрипта загрузки (проверяется в QEMU, сценарий `nand`) |
| SPL в QEMU (`spl-qemu-test.bin`, сценарий `spl` в `scripts/test-uboot-qemu.py`) | SPL с патчами стартует, загружает `u-boot.img` с SD-карты и запускает его. Тест повторяет ошибку первой версии патча, а с исправлением (`SPL_MTD`) проходит. Если тестовой сборке подставить режим NAND, SPL доходит до `Trying to boot from NAND`; дальше в QEMU нет NAND (`Unable detect NAND based on MIO settings`) |
| Загрузка из NAND на плате | **проверено** (2026-12-06): SPL из NAND → `u-boot.img` из NAND → `boot-nand.scr` → `fit.itb` → Alpine с корнем на UBIFS до приглашения входа (подробнее в [Установке Alpine в NAND](NAND-Install.md#что-проверено)). Ошибки трёх первых версий SPL на плате нашлись по отладочному выводу. Первая: нет класса MTD, SPL падал до баннера. Вторая: нет трансляции адресов, база NAND `0x0`, зависание. Третья: вызов пустого `mtd->_read`, перезапуск SPL. Все три исправлены в патче `0001` |
| Запуск на самой плате S9 | **проверено** на релизе v1.0.0 (Alpine 3.20, ядро 6.6.155; U-Boot тот же v2026.10), первый запуск — 2026-12-06, управляющая плата S9, Micron MT29F2G08ABAEAWP: образ `alpine-zynq-s9-persistent.img` из CI целиком, без замены файлов — mainline SPL 2026.10 (`Trying to boot from MMC1`) → U-Boot 2026.10 (`DRAM: 512 MiB`, автозагрузка, distro boot нашёл `boot.scr`) → ядро 6.6.155 (видит 512 МиБ, `cpufreq` 666 МГц без ошибок) → SquashFS + OverlayFS (ext4 на `mmcblk0p3`) → OpenRC → вход root без пароля на `ttyPS0`. Найденные при этом недочёты (NAND, `sysctl`, суффикс `-dirty`) исправлены после этого запуска |
| Запуск сборки с Alpine 3.25 на плате S9 | Сборка с Alpine 3.25 и ядром 6.6.164 **проверена на плате** 2026-12-07: образ `alpine-zynq-s9-persistent.img` из CI (`build-image-s9.yml`, run 47821128063) целиком — SPL 2026.10 (`Trying to boot from MMC1`) → U-Boot (`DRAM: ECC disabled 512 MiB`, `NAND: 256 MiB`, автозагрузка, distro boot нашёл `boot.scr`) → `fit.itb` (хеши crc32 и sha1 сошлись) и `uInitrd`, `bootm` → ядро 6.6.164 (`Memory: 407828K/524284K`, `cpufreq` 666 МГц, NAND: таблица плохих блоков найдена, 7 разделов) → SquashFS + OverlayFS (ext4 на `mmcblk0p3`) → OpenRC (ни одна служба не упала: `hw-watchdog`, сеть по DHCP, `chronyd`, `sshd`) → вход root без пароля на `ttyPS0`. Второй запуск в тот же день — образ из `build-image-s9.yml` (run 47885512086, с сохранением MAC-адреса и часами в initramfs): SPL и U-Boot с версией `2026.10` без `-dirty`, загрузка с SD-карты до входа root. Затем с карты выполнен `nand_install`: `BOOT.BIN`, `u-boot.img`, `boot-nand.scr` и `fit.itb` записаны и сверены, `env` и `fpga` стёрты, UBI отформатирован, система (55 МиБ) скопирована в UBIFS. После перезагрузки с перемычкой на NAND: SPL `Trying to boot from NAND` → U-Boot с окружением по умолчанию (`bad CRC`: раздел `env` стёрт) → Alpine из NAND до входа root, сеть по DHCP. **Установка в NAND и загрузка из неё с этой сборкой проверены.** Не проверялись битстрим и внешние модули. В баннерах SPL и U-Boot этой сборки была версия `2026.10-dirty`, после неё исправлено. |
| FCLK0 = 100 МГц (патч `0003`) | **проверено на плате** (2026-12-10): сборка из `main` с патчами `0003` и `0004`, загрузка с SD с bitstream пользователя, без `preboot` — `fclk0` = 99999999 (100 МГц), видеовыход PL работает на правильной частоте. Ранее, **на плате до патча** (2026-12-09, SD, свой bitstream): `fclk0` в `clk_summary` — 50000000, то есть значение Bitmain (делитель 20). С патчем: сборка с ним даёт `BOOT.BIN` того же размера (122 420 байт), в таблице `ps7_init` SPL у `0xf8000170` значение `0x00100a00` вместо `0x00101400`; QEMU, сценарии `spl` и `autoboot` проходят (SPL в QEMU работает без `ps7_init`, поэтому сама запись регистра там не выполняется). Запись `0x00100a00` в `FPGA0_CLK_CTRL` из U-Boot (`preboot`) в QEMU сохраняется до Linux, и `clk_summary` показывает новый делитель. **На плате** (2026-12-09) та же запись регистра из U-Boot через `preboot` (`0x00100a00` в `0xf8000170` до `fpga loadb`) дала в Linux `fclk0` = 99999999, то есть 100 МГц. Это подтвердило значение до сборки с патчем |
| S_AXI_HP0 64-битный (патч `0004`) | **проверено на плате** (2026-12-10): та же сборка, без ручных записей в AFI — HP0 64-битный, картинка кадрового буфера по HP0 (заливки, IceWM) без полос. Ранее, **на плате до патча** (2026-12-09, SD, свой bitstream с 64-битным AXI-мастером на HP0): `RDCHAN_CTRL`/`WRCHAN_CTRL` AFI0 = `0x1`, на мониторе вертикальные полосы на любой заливке, кроме чёрной. После записи `0` в оба регистра из Linux (`unbind` драйвера, `devmem2 ... w 0`, `bind`) заливки чистые. С патчем: в таблице `ps7_post_config` SPL нет записей в `0xf8008000`/`0xf8008014`, `BOOT.BIN` 122 396 байт; QEMU, сценарии `spl` и `autoboot` проходят. Это подтвердило причину до сборки с патчем |
| Сохранение MAC-адреса (`boot.scr`, `boot-nand.scr`) | в QEMU (`test-uboot-qemu.py`, сценарии `mac` и `nand`, 2026-12-07, локально и в CI `build-image-s9.yml`, run 47875005826): при первой загрузке случайный адрес сохраняется `saveenv` в `uboot.env`, после повторного запуска на той же карте тот же адрес в U-Boot и у `eth0` в Linux, см. [«MAC-адрес»](#mac-адрес). **На плате** (2026-12-07): после первой загрузки окружение читается из `uboot.env` на SD-карте (`Loading Environment from FAT... OK`) и из раздела `env` NAND (`Loading Environment from NAND... OK`), случайного адреса нет, MAC и IP не меняются |

## Частоты FCLK для PL

Частоты тактов FCLK0–FCLK3, которые PS подаёт в PL, задаёт настройка PS (`ps7_init`), а не bitstream: значения из блок-дизайна Vivado попадают только в `ps7_init`, который генерирует сам Vivado (для FSBL). SPL этой сборки берёт `ps7_init_gpl.c` платы из mainline (значения Bitmain), где FCLK0 = IO PLL 1000 МГц / 20 = **50 МГц**. В Vivado по умолчанию FCLK_CLK0 = 100 МГц, и PL-дизайн, сделанный под 100 МГц, с таким SPL работает вдвое медленнее, а Clocking Wizard, рассчитанный на вход 100 МГц, может не захватить частоту. Патч `0003` ставит FCLK0 = 1000 / 10 / 1 = **100 МГц**. Остальные такты — как у платы:

| Такт | Регистр SLCR | Частота |
|---|---|---|
| FCLK0 | `FPGA0_CLK_CTRL` (`0xf8000170`) = `0x00100a00` | 100 МГц (патч `0003`) |
| FCLK1 | `FPGA1_CLK_CTRL` (`0xf8000180`) = `0x00100a00` | 100 МГц |
| FCLK2 | `FPGA2_CLK_CTRL` (`0xf8000190`) = `0x00101e00` | 33,3 МГц |
| FCLK3 | `FPGA3_CLK_CTRL` (`0xf80001a0`) = `0x00101400` | 50 МГц |

Частота в Linux: `mount -t debugfs none /sys/kernel/debug; grep fclk /sys/kernel/debug/clk/clk_summary` (на плате после загрузки `clk_summary` без этого `mount` не находится). FCLK0 = 100 МГц ядро показывает как `99999999`: опорная частота PS в DTS — 33 333 333 Гц. Чтобы Linux не выключил используемый PL такт как ненужный (`clk: Disabling unused clocks`), в DTS нужен `fclk-enable` в `&clkc` (бит n — FCLKn) или ссылка на такт из узла устройства (`clocks = <&clkc 15>` для FCLK0).

Новое значение действует после замены `BOOT.BIN`: на SD-карте — файлом на FAT-разделе (вместе с `u-boot.img` из той же сборки), в NAND — `nand_install --no-rootfs` с карты с новой сборкой (или вручную записью раздела `boot`, см. [Установку в NAND](NAND-Install.md)). Другую частоту FCLK0 без пересборки можно поставить из U-Boot до загрузки bitstream, переменной `preboot` (`setenv preboot '...'; saveenv`): `mw.l 0xf8000008 0xdf0d` (снять защиту SLCR), `mw.l 0xf8000170 <значение>`, `mw.l 0xf8000004 0x767b` (вернуть защиту). `preboot` выполняется при каждом старте до автозагрузки, то есть до `fpga loadb` в `boot.scr`.

## Ширина портов S_AXI_HP

Ширину высокопроизводительных портов S_AXI_HP0–HP3, через которые PL читает и пишет DDR, тоже задаёт PS, а не bitstream: биты `32BitEn` в регистрах AFI `RDCHAN_CTRL` и `WRCHAN_CTRL` (`0xf8008000`/`0xf8008014` для HP0, у HP1–HP3 по адресам `0xf8009000`, `0xf800a000`, `0xf800b000` и +`0x14`). После сброса все четыре порта 64-битные, и это ширина по умолчанию в Vivado. `ps7_post_config()` платы (значения Bitmain, вызывается в SPL) переводил HP0 в 32-битный режим под майнинговый дизайн. 64-битный AXI-мастер на HP0 при этом получает верной только половину каждого слова. На плате это выглядело так: кадровый буфер, читаемый по HP0, давал мелкие вертикальные полосы на любом цвете, кроме чёрного, а тот же bitstream под загрузчиком с `ps7_init` из Vivado показывал чистую картинку. Патч `0004` убирает эти две записи, и все HP-порты остаются 64-битными. Включение level shifter'ов и снятие сброса PL в `ps7_post_config()` не меняются.

Если в дизайне HP-порт настроен на 32 бита, `32BitEn` нужно выставить самому до первого обращения PL к памяти, например в `preboot` U-Boot: `mw.l 0xf8008000 1; mw.l 0xf8008014 1` для HP0 (регистры AFI не за защитой SLCR). Прочитать текущие значения в Linux: `devmem2 0xf8008000 w` (`apk add devmem2`; апплета `devmem` в BusyBox Alpine нет).

## Сборка

```bash
sudo apt-get install -y build-essential bison flex libssl-dev libgnutls28-dev \
    python3 python3-dev python3-setuptools swig device-tree-compiler \
    gcc-arm-linux-gnueabihf bc
sh scripts/build-uboot-antminer-s9.sh
```

Скрипт `scripts/build-uboot-antminer-s9.sh` клонирует U-Boot (тег по умолчанию `v2026.10`, меняется переменной `UBOOT_TAG`), накладывает патчи из `uboot/antminer-s9/patches`, выполняет `make bitmain_antminer_s9_defconfig && make` и кладёт `BOOT.BIN` (это `spl/boot.bin`) и `u-boot.img` в `uboot-build/out/`. В GitHub Actions то же делает workflow `build-uboot-s9.yml`, результат — artifact `uboot-antminer-s9`.

Версия в баннерах SPL и U-Boot — `2026.10`, как у тега. Патчи оставляют дерево git изменённым, и с `CONFIG_LOCALVERSION_AUTO` (в defconfig он включён) U-Boot дописывал бы `-dirty`: `U-Boot SPL 2026.10-dirty`. Скрипт выключает эту опцию и задаёт пустой `LOCALVERSION`, как для ядра, и проверяет, что версия чистая. Сборки до 2026-12-07 показывают `-dirty`; на работу это не влияет.

## Свои патчи и опции U-Boot

Скрипт подхватывает патчи так же, как скрипт ядра ([«Свои патчи и опции ядра»](Antminer-S9-Kernel.md#свои-патчи-и-опции-ядра)):

| Где | Для чего |
|---|---|
| `uboot/antminer-s9/patches/` в репозитории | изменения для всех сборок. Новый `NNNN-описание.patch` скрипт и CI подхватывают сами |
| каталоги из `EXTRA_PATCH_DIRS` вне репозитория | свои изменения, которые не должны попасть в репозиторий |

Порядок: патчи платы, затем каталоги из `EXTRA_PATCH_DIRS` в указанном порядке (через пробел, пути без пробелов), в каждом — файлы `*.patch` в порядке имён. Патчи — вывод `git diff` или `git format-patch` с путями от корня дерева U-Boot; они должны ложиться на `UBOOT_TAG` (`v2026.10`) с уже наложенными патчами платы. Опции — фрагменты конфигурации в `EXTRA_CONFIG` (строки `CONFIG_FOO=y`), они сливаются после `bitmain_antminer_s9_defconfig`; скрипт сверяет каждую опцию с итоговым `.config`.

```bash
EXTRA_PATCH_DIRS="$HOME/s9-uboot-patches" EXTRA_CONFIG="$HOME/s9-uboot-patches/extra.config" \
    sh scripts/build-uboot-antminer-s9.sh
```

Ограничения те же, что у штатной сборки: опции, без которых не работает загрузка из NAND и автозагрузка (`CONFIG_SPL_NAND_SUPPORT`, `CONFIG_SPL_MTD`, смещения NAND, `CONFIG_BOOTCOMMAND` и др.), скрипт проверяет после слияния фрагментов, и изменить их фрагментом нельзя. SPL должен остаться не больше одного блока NAND (128 КиБ) — это тоже проверяется. Каждый запуск возвращает `WORKDIR/u-boot` к склонированному тегу и заново накладывает патчи, поэтому удалённый патч не остаётся в дереве, а ручные правки в этом дереве пропадают. Патч удобнее готовить в отдельном клоне U-Boot с закоммиченными патчами платы (`git format-patch`), как для ядра. В CI (`build-uboot-s9.yml`) механизм проверяется тестовым патчем и фрагментом из `uboot/antminer-s9/extpatch-test/`: переменная в окружении по умолчанию и команда `time` должны оказаться в `u-boot.img` тестовой сборки и не оказаться в artifact.

## Установка и первый запуск

1. Скопируйте **оба** файла на FAT-раздел SD-карты: `BOOT.BIN` и `u-boot.img` ([раздел 4.4](Boot-Chain.md#44-сборка)). Одного `BOOT.BIN` недостаточно — он содержит только SPL.
2. Подключите UART-консоль (115200 8N1) и загрузитесь с SD-карты (выбор источника загрузки на S9 задаётся перемычками платы — см. документацию на вашу ревизию).
3. Ожидаемый результат — баннер SPL (`Trying to boot from MMC1`), затем U-Boot с отсчётом автозагрузки. Если на карте есть `boot.scr` (он есть в образе SD-карты), U-Boot сам загружает систему ([«Автозагрузка»](#автозагрузка-bootcmd)). Без `boot.scr` и без загрузочного скрипта в NAND U-Boot остаётся в консоли с приглашением `antminer> `; туда же можно попасть, нажав любую клавишу во время отсчёта.

## Тестовая сборка для QEMU

`QEMU_TEST_ELF=1 sh scripts/build-uboot-antminer-s9.sh` дополнительно собирает `spl-qemu-test.bin` — SPL платы с патчем `uboot/antminer-s9/qemu-test/spl-qemu.patch`: без `ps7_init` (у QEMU нет модели контроллера DDR) и с загрузкой с SD при любом режиме загрузки. По нему сценарий `spl` проверяет, что SPL стартует и загружает `u-boot.img`. Ещё собирается `u-boot-qemu-test.elf` — тот же U-Boot с патчем `uboot/antminer-s9/qemu-test/u-boot-qemu.patch`. Он нужен только `scripts/test-uboot-qemu.py`. QEMU запускает U-Boot proper без SPL и сообщает режим загрузки QSPI, для которого у S9 нет места окружения, поэтому штатная сборка останавливается на `initcall env_init() failed`. Патч хранит окружение в `uboot.env` на FAT-разделе карты, как при загрузке платы с SD. Ещё он переносит PHY на адрес MDIO 7: модель GEM в QEMU отвечает только на нём, иначе у U-Boot нет `eth0`. На плату эту сборку не ставить: там PHY на адресе 1, и сеть в U-Boot не заработает. В CI она собирается всегда и лежит в artifact `uboot-antminer-s9`.

## Автозагрузка (`bootcmd`)

В mainline `bitmain_antminer_s9_defconfig` выключен `CONFIG_USE_BOOTCOMMAND`, поэтому во встроенном окружении нет `bootcmd`: на SD-карте без сохранённого окружения U-Boot не начинает отсчёт и останавливается на `antminer>`. Скрипт сборки после defconfig включает `CONFIG_USE_BOOTCOMMAND` с `CONFIG_BOOTCOMMAND="run distro_bootcmd"` (и проверяет, что значение попало в `.config`): distro boot находит `boot.scr` на SD-карте, а без загрузочной SD-карты выполняет скрипт загрузки из NAND (`bootcmd_nand`). Проверяется в QEMU сценарием `autoboot` из `scripts/test-uboot-qemu.py`; сборка без этой правки на той же проверке до отсчёта не доходит.

Если на карте уже лежит `uboot.env` от старой сборки (сохранённый `saveenv`), он важнее встроенного окружения. `boot.scr` создаёт этот файл при первой загрузке, когда сохраняет MAC-адрес. Сброс с сохранением адреса описан в разделе [«MAC-адрес»](#mac-адрес).

## MAC-адрес

У S9 нет микросхемы с MAC-адресом, а в окружении U-Boot по умолчанию нет `ethaddr`. Поэтому U-Boot при каждом старте придумывает случайный адрес (`CONFIG_NET_RANDOM_ETHADDR`), в консоли это `Warning: ethernet@e000b000 (eth0) using random MAC address - ...`. Адрес попадает в переменную `ethaddr`, а `bootm` передаёт его ядру в DTB (`local-mac-address` узла с алиасом `ethernet0`), так что у Linux тот же адрес. Пока он не сохранён, при каждой загрузке адрес новый, и DHCP-сервер выдаёт плате новый IP.

`boot.scr` и `boot-nand.scr` сохраняют адрес сами. Если `ethaddr` задан, а переменной `ethaddr_saved` нет, скрипт выставляет `ethaddr_saved=1` и выполняет `saveenv`, до загрузки битстрима и ядра:

```
boot.scr: first boot, saving MAC address 36:e9:17:a4:b8:44 in the environment
Saving Environment to FAT... OK
boot.scr: MAC address saved
```

При следующих загрузках U-Boot берёт `ethaddr` из сохранённого окружения: предупреждения о случайном адресе нет, и скрипт ничего не сохраняет. Где лежит окружение:

- при загрузке с SD-карты — файл `uboot.env` на FAT-разделе карты, в обоих вариантах образа. В `tmpfs` это тоже так: запись `uboot.env` — единственное, что U-Boot пишет на карту;
- при загрузке из NAND — раздел `env` (`0x300000`).

Это два разных окружения, поэтому с карты и из NAND плата получает разные адреса. `nand_install` стирает раздел `env`, и при первой загрузке из NAND сохраняется новый адрес. Новая запись образа на карту тоже удаляет `uboot.env`, и адрес меняется. Свой адрес (например, прежний) задаётся в консоли U-Boot:

```
setenv ethaddr 02:12:34:56:78:9a; setenv ethaddr_saved 1; saveenv
```

У своего адреса первый байт должен быть чётным (младший бит — признак группового адреса). Установленный второй бит, как в `02`, означает локально назначенный адрес, такие же выдаёт U-Boot.

`saveenv` сохраняет всё окружение, а не только `ethaddr`. Если потом заменить `BOOT.BIN` и `u-boot.img` новой сборкой, её окружение по умолчанию не применится, пока на карте лежит старый `uboot.env`. Сброс с сохранением адреса: посмотрите адрес (`printenv ethaddr`), затем `env default -a; setenv ethaddr <адрес>; setenv ethaddr_saved 1; saveenv`. Если `saveenv` не сработал, скрипт пишет `saveenv failed, the MAC address changes at every boot`, снимает метку и грузит систему дальше; адрес остаётся случайным.

Проверено в QEMU сценарием `mac` из `scripts/test-uboot-qemu.py`. Первый старт со свежей картой: случайный адрес и `saveenv`. Затем QEMU запускается снова на той же карте: U-Boot читает `uboot.env`, нового случайного адреса нет, `ethaddr` прежний, скрипт больше не сохраняет, у `eth0` в Linux тот же адрес. Сценарий `nand` проверяет, что `boot-nand.scr` сохраняет окружение так же (в QEMU — в `uboot.env`, NAND там нет). На плате (2026-12-07, загрузка из NAND после `nand_install`): при первой загрузке `boot-nand.scr` сохранил окружение в раздел `env`. При следующей загрузке U-Boot пишет `Loading Environment from NAND... OK`, предупреждения о случайном адресе нет, у `eth0` тот же адрес `12:df:ad:77:d1:14`, DHCP выдал тот же IP. С SD-карты (тот же день, образ `persistent`): U-Boot пишет `Loading Environment from FAT... OK`, предупреждения о случайном адресе нет, `boot.scr` окружение повторно не сохраняет, у `eth0` при каждой загрузке один и тот же адрес. Сохранение работает и в `uboot.env` на SD-карте, и в разделе `env` NAND.

## Свой `BOOT.BIN` + U-Boot из репозитория

`u-boot.img` этой сборки — legacy-образ с адресом загрузки и входа `0x04000000`. Его может загрузить и другая первая стадия, которая читает `u-boot.img` с FAT-раздела. Положите в `UBOOT_DIR` для `build-image-antminer-s9.sh` свой `BOOT.BIN` и `u-boot.img` отсюда. Окружение этот U-Boot хранит в `uboot.env` на FAT-разделе, а при загрузке из NAND — в разделе `env`. Такие связки на плате не проверялись. Mainline SPL из этого репозитория на плате работает (см. «Что проверено»).

Особенности штатного конфига: окружение хранится в FAT при загрузке с SD и в NAND при загрузке из NAND (`CONFIG_ENV_IS_IN_FAT`, `CONFIG_ENV_IS_IN_NAND`), консоль — UART1, Ethernet — GEM0 с PHY по адресу 1, поддержка NAND включена. **Не перезаписывайте NAND**, пока не убедились, что загрузка с SD работает.

Если вывода нет, проверьте источник загрузки и консольный UART; см. также [«Диагностику»](Troubleshooting.md).

---

← [Загрузочная цепочка](Boot-Chain.md) · [Ядро для S9](Antminer-S9-Kernel.md) · [Главная](Home.md)
