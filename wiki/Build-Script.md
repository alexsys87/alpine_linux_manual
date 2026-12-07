# Автоматизация: единый скрипт сборки rootfs

Скрипт автоматизирует bootstrap и настройку [rootfs](Rootfs-Build.md). Он **не** собирает FSBL, U-Boot, ядро или Device Tree — они зависят от платы и описаны в [«Загрузочной цепочке»](Boot-Chain.md).

Запускайте на подготовленном Debian/Ubuntu-хосте от root. Требуются `wget`, `tar`, `mount`, `mountpoint`, `chroot`, статический `qemu-arm-static` и включённый binfmt для ARM. Скрипт сначала проверяет исполнение ARM, затем монтирует псевдо-ФС. Очистка выполняется и при ошибке/прерывании. Не запускайте параллельно два экземпляра для одной rootfs.

Первый bootstrap использует `--allow-untrusted`: подписи индекса **и пакетов** на этом шаге не проверяются. URL скачиваются по HTTPS; это не замена независимой проверке происхождения. После установки `alpine-keys` обновления идут с проверкой подписей. Для особо строгой сборки заранее установите доверенные публичные ключи Alpine и уберите `--allow-untrusted`.

Скрипт лежит в репозитории отдельным файлом: [`scripts/build-alpine-zynq-rootfs.sh`](../scripts/build-alpine-zynq-rootfs.sh). Запустите его из отдельного рабочего каталога:

```sh
sudo sh scripts/build-alpine-zynq-rootfs.sh
```

## Сборка в GitHub Actions (без WSL)

Workflow [`.github/workflows/build-rootfs.yml`](../.github/workflows/build-rootfs.yml) запускает тот же скрипт на `ubuntu-24.04` (с `qemu-user-static` и binfmt) и публикует `alpine-zynq-rootfs.tar.gz` как artifact; при push тега `v*` архив прикрепляется к релизу. Запуск вручную: вкладка Actions → Build rootfs → Run workflow. Архив распаковывайте от root: `sudo tar --numeric-owner -xzf alpine-zynq-rootfs.tar.gz -C /mnt/rootfs`.

По умолчанию скрипт собирает ветку `v3.25` (`ALPINE_BRANCH`). Статический `apk.static` он берёт из пакета `apk-tools-static` той же ветки (x86_64; версию читает из `APKINDEX`), поскольку с Alpine 3.23 apk-tools — 3.x; `APK_STATIC_URL` задаёт готовый бинарник вместо этого. `WORKDIR` должен быть отдельным каталогом сборки. Для другой архитектуры задайте `ARCH=armhf`; меняйте ветку Alpine только после проверки совместимости. Не запускайте службы платы внутри chroot.

Настройки под Antminer S9, которые делает скрипт:

| Что | Зачем |
|---|---|
| `swclock` вместо `hwclock` в уровне `boot` | на S9 нет RTC: `hwclock` падает при каждой загрузке (`Cannot access the Hardware Clock`); `swclock` восстанавливает время по метке последнего выключения, дальше его уточняет `chronyd`. В образе S9 часы ещё раньше выставляет initramfs: не раньше сборки образа и последней работы платы, иначе OpenRC пишет `clock skew detected` ([«SquashFS + OverlayFS», раздел 14](SquashFS-OverlayFS.md#14-готовый-образ-для-antminer-s9-скрипт-и-ci)) |
| `/boot` в `fstab` с `noauto` | FAT-раздел нужен только загрузчику; ядро без `vfat` иначе давало ошибку `localmount` при каждой загрузке. Смонтировать вручную: `mount /boot` |
| служба `hw-watchdog` в уровне `boot` | U-Boot S9 запускает аппаратный watchdog (`WDT: Started watchdog@f8005000 without servicing (200s timeout)`), и без «кормления» плата перезагружается. Служба запускает `busybox watchdog` (`-T 60 -t 10`, настройки в `/etc/conf.d/hw-watchdog`); если `/dev/watchdog` нет, она только предупреждает и не валит загрузку. При чистой остановке watchdog получает magic close и выключается |
| пустой пароль root (`ROOT_PASSWORD_EMPTY=1`, по умолчанию) | вход с консоли `ttyPS0` сразу, пароль задаётся на плате командой `passwd`. По SSH так не войти: sshd в Alpine не принимает пустые пароли и не пускает root по паролю. `ROOT_PASSWORD_EMPTY=0` оставляет root заблокированным, как в Alpine по умолчанию |

---

← [SquashFS + OverlayFS](SquashFS-OverlayFS.md) · [Главная](Home.md) · [Диагностика](Troubleshooting.md) →
