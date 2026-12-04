# Восстановление Napi Linux с USB-флешки (NAPI-C)

Флешка записывает чистую Napi Linux 0.5.0 во внутреннюю память (SD NAND) платы NAPI-C.
Экран и консоль не нужны: достаточно флешки и петли (loopback-заглушки) для Ethernet.

**Внимание: внутренняя память перезаписывается полностью, все настройки и данные на ней стираются.**

## Восстановить плату

1. Скачайте `napi-recovery-usb-….img.xz` из [Releases](../../releases) и запишите на флешку USB 2.0
   от 2 ГБ, например через balenaEtcher (распаковывать не нужно).
2. Выключите плату. Вставьте петлю во встроенный Ethernet и флешку в USB, включите плату.
3. Дождитесь, пока синий светодиод загорится ровно.
4. Выключите плату, **выньте флешку и петлю**, включите снова. Загрузится Napi Linux.
   Если в плате есть SD-карта с системой, без петли загрузится она.

| Синий светодиод | Значит |
|---|---|
| очень часто мигает | идёт запись, питание не выключать |
| горит ровно | готово |
| мигает раз в секунду | ошибка, журнал на флешке в `/napirecovery/log` |

Сама плата не перезагружается. Если включить её, не вынув флешку и петлю, сразу после
восстановления, повторной записи не будет. Но если Napi Linux уже запускалась, флешка с петлёй
восстановят память заново.

## Что нужно на плате

U-Boot во внутренней памяти, который проверяет петлю и с ней грузит USB первым. Он есть в
Napi Linux 0.5.0. Для других систем — патчи в
[napi-uboot-loopback](https://github.com/lab240/napi-uboot-loopback).

## Собрать образ самому

Нужен Linux с `sudo`, `curl`, `xz`, `zip`, `rsync`, `e2fsprogs`, `sfdisk`, `uuidgen`, `dpkg-deb`.

1. Соберите Armbian compact, на нём работает флешка:

   ```sh
   git clone -b napi-boards https://github.com/napilab/build
   git clone https://github.com/lab240/napi-armbian-compact
   napi-armbian-compact/build.sh "$PWD/build" RELEASE=trixie BOARD=napi-c-sdnand
   ```

   Образ появится в `build/output/images`. Опубликованная флешка собрана из коммита `04b8fecfb`;
   в нём пришлось удалить патч ядра `general-can-1-skb-…`: он уже есть в ядре 6.18.66.

2. Подготовьте Napi Linux (скачается с download.napilinux.ru, контрольная сумма проверяется):

   ```sh
   ./build-napilinux-zip.sh
   ```

3. Соберите образ флешки:

   ```sh
   ./build-usb-image.sh <armbian-compact.img> out/napilinux-napi-rk3308b-s-0.5.0
   ```

   Чтобы заходить на плату по ssh во время восстановления, добавьте свой ключ:
   `SSH_KEY=~/.ssh/id_ed25519.pub ./build-usb-image.sh …`. Без ключа вход по ssh закрыт.

## Файлы

| Путь | Что |
|---|---|
| `src/napi-recovery-nand.sh`, `.service` | служба на флешке, которая пишет внутреннюю память |
| `build-napilinux-zip.sh` | упаковка Napi Linux и контрольные суммы разделов |
| `build-usb-image.sh` | сборка образа флешки |
| `layout.sfdisk` | разметка Napi Linux 0.5.0, раздел Data до конца памяти |
| `debs/` | `unzip` для arm64 из Debian trixie |
