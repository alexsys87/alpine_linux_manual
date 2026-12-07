Alpine Linux для управляющей платы **Bitmain Antminer S9** (Zynq-7010, 512 МиБ DDR3, NAND Micron MT29F2G08ABAEAWP). Всё собрано скриптами этого репозитория в GitHub Actions и проверено в QEMU.

В этой версии Alpine 3.25 и ядро 6.6.164 проверены в QEMU (все тесты CI); на самой плате проверялся предыдущий релиз v1.0.0 (Alpine 3.20, ядро 6.6.155): загрузка с SD-карты и установка Alpine в NAND по шагам из `wiki/NAND-Install.md` с последующей загрузкой из NAND. `nand_install` делает те же шаги; в CI он прогоняется в QEMU на симуляторе NAND (nandsim) с ID и раскладкой разделов этой платы.

## Файлы

| Файл | Что это |
|---|---|
| `alpine-zynq-s9.img.gz` | образ SD-карты. Корень — SquashFS + OverlayFS, изменения сохраняются на разделе 3 (ext4) |
| `alpine-zynq-s9-tmpfs.img.gz` | тот же образ, но изменения живут в RAM и пропадают при перезагрузке |
| `alpine-zynq-rootfs.tar.gz` | rootfs Alpine для Zynq (armv7) без ядра |
| `SHA256SUMS` | контрольные суммы образов |

В образе: **Alpine Linux 3.25** (apk-tools 3), mainline U-Boot v2026.10 с патчами для загрузки из NAND (`BOOT.BIN` + `u-boot.img`), ядро Linux 6.6.164 с DTS S9 в одном файле `fit.itb`, `nand_install`.

## Обновление с Alpine 3.20 (релиз v1.0.0)

Запишите новый образ на SD-карту. Чтобы обновить систему в NAND, загрузитесь с этой карты и выполните `nand_install`: он перезапишет загрузчик, ядро и rootfs. `nand_install --no-rootfs` здесь не подходит — ядро сменилось (6.6.155 → 6.6.164), а модули лежат в rootfs. Сделайте копию нужных файлов из NAND заранее.

## Запись на SD-карту

```sh
sha256sum -c SHA256SUMS --ignore-missing
gunzip -c alpine-zynq-s9.img.gz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
```

Или balenaEtcher, он умеет писать `.img.gz` напрямую. Перемычку режима загрузки поставьте на SD. Консоль — UART, 115200 8N1.

## Вход

- **Консоль (UART):** пользователь `root`, пароль пустой.
- **SSH:** вход root по паролю разрешён, но пустой пароль sshd не принимает. Сначала задайте пароль в консоли командой `passwd`, затем `ssh root@<адрес платы>`. Адрес плата получает по DHCP: `ip addr show eth0`.

## Битстрим

Положите `.bit` из Vivado на FAT-раздел карты под именем `system.bit`, и `boot.scr` загрузит его в PL до старта ядра. На плате можно так: `mount -o remount,rw /boot && cp design.bit /boot/system.bit`. Если файла нет, PL остаётся ненастроенной.

## Установка в NAND одной командой

Загрузитесь с SD-карты и выполните:

```sh
nand_install
```

Скрипт показывает, что куда запишет, и ждёт `yes`. Затем он записывает `BOOT.BIN`, `u-boot.img`, `boot-nand.scr` и `fit.itb` и сверяет записанное. После этого форматирует UBI и копирует работающую систему в UBIFS.

После этого поставьте перемычку на NAND и выньте карту: если карта вставлена, загрузка идёт с неё.

Опции:
- `-y` — без вопроса;
- `--no-rootfs` — обновить только загрузчик, скрипт загрузки и ядро;
- `--bitstream FILE` — записать битстрим.

Подробнее — `wiki/NAND-Install.md`.
