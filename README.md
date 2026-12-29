# QBitWithWindscribe

A program for Windows. It makes qBittorrent download torrents only through Windscribe VPN.

## Why you need it

Torrents go through the VPN, and the rest of your internet works as usual. Windscribe has Split Tunneling in Inclusive mode for this.

But the Windscribe port for torrents (Ephemeral Port Forwarding) lasts 7 days, then you have to change it by hand. And after a VPN drop qBittorrent may stop downloading.

The program takes care of this:

- Renews the port and sets it in qBittorrent.
- Restores the connection after a VPN drop.
- Starts qBittorrent when the VPN connects.
- Keeps torrents from going around the VPN.

In Inclusive mode, add qBittorrent to the list. Then its RSS and updates also go through the VPN.

## What you need

- Windows 10 or 11
- [qBittorrent](https://www.qbittorrent.org/), started at least once. If yours is portable, start it before installing.
- [Windscribe](https://windscribe.com/) with a paid Pro plan

## Installation

1. At the top of this page, click **Code**, then **Download ZIP**.
2. Extract the archive.
3. Double-click `install.bat`. If Windows shows a warning, click "More info" → "Run anyway".
4. Windscribe opens in your browser. Log in and confirm the code.

To update: download the new version and run `install.bat` again.

To remove: run `uninstall.bat`. qBittorrent and your torrents stay.

## Good to know

- This program is unofficial. Windscribe may restrict your account for automated requests. Use it at your own risk.
- The program protects only torrents. Everything else depends on your Windscribe settings.
- The program turns on browser control of qBittorrent. It works without a password from your computer. If yours is open to the internet, do not install the program.

---

## Русский

Программа для Windows. С ней qBittorrent качает торренты только через VPN Windscribe.

### Зачем это нужно

Торренты идут через VPN, а остальной интернет работает как обычно. Для этого в Windscribe есть Split Tunneling, режим Inclusive.

Но порт для торрентов в Windscribe (проброс портов, Ephemeral Port Forwarding) живёт 7 дней, потом его надо менять вручную. А после обрыва VPN qBittorrent может перестать качать.

Программа следит за этим сама:

- Обновляет порт и ставит его в qBittorrent.
- Восстанавливает связь после обрыва VPN.
- Запускает qBittorrent, когда VPN подключился.
- Не даёт торрентам идти мимо VPN.

В режиме Inclusive добавьте qBittorrent в список. Тогда его RSS и обновления тоже пойдут через VPN.

### Что нужно

- Windows 10 или 11
- [qBittorrent](https://www.qbittorrent.org/), запущенный хотя бы один раз. Если он портативный, запустите его перед установкой.
- [Windscribe](https://windscribe.com/) с платным тарифом Pro

### Установка

1. Вверху этой страницы нажмите **Code**, затем **Download ZIP**.
2. Распакуйте архив.
3. Дважды щёлкните `install.bat`. Если Windows покажет предупреждение, нажмите «Подробнее» → «Выполнить в любом случае».
4. В браузере откроется Windscribe. Войдите и подтвердите код.

Обновить: скачайте новую версию и снова запустите `install.bat`.

Удалить: запустите `uninstall.bat`. qBittorrent и торренты останутся.

### Важно знать

- Программа неофициальная. Windscribe может ограничить ваш аккаунт за автоматические запросы. Риск на вас.
- Программа защищает только торренты. Остальное зависит от настроек Windscribe.
- Программа включает управление qBittorrent через браузер. С вашего компьютера оно работает без пароля. Если оно у вас открыто для интернета, не ставьте программу.
