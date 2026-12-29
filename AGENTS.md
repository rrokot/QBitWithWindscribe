# AGENTS.md

Only what the code, tests and file layout do not show. Keep it that way.

## Rules from the user

- Everything except the Russian half of `README.md` is in English, including windows, logs and commit messages.
- Code documents itself: clear names, small functions, no comments or docstrings.
- `README.md` is for ordinary users: English first, then the same text in Russian. Change both together. Short plain sentences, one thought each. No troubleshooting, no narration of what happens on screen. Write no other documentation.
- Never send users to a command line. They double-click `.bat` files.
- Show no window unless the user has to act or must know the result.
- Commit only when the user asks.
- Never commit tokens, logs, real forwarded ports or personal paths.

## Working on this computer

- `%LOCALAPPDATA%\QBitWithWindscribe` is the user's working install. Keep it in step with the repository.
- To update it without windows, dot-source `src/Setup.ps1`, set `$config = Get-QbwConfig $installDir` and call `Install-Program`. It opens the browser only if the saved login is missing or rejected.
- Ask before running `uninstall.bat`, dropping the VPN or running `Renew-WindscribePort.ps1 -Force`, which replaces the port and reconnects the VPN.
- Warn the user before opening anything on their screen.
- Tests must not touch the network, the real qBittorrent profile or the VPN.

## Facts found by experiment

- Windows PowerShell 5.1 garbles non-ASCII text in files without a BOM, so scripts stay ASCII-only.
- Started from PowerShell 7, 5.1 inherits a `PSModulePath` that breaks its built-in modules. The `.bat` files clear it.
- `conhost.exe --headless` hides the console but loses the exit code, so tasks report failures through the log and a notification.
- Both installers record their folder in the registry. The Windscribe key name is a fixed id from its open-source installer.
- qBittorrent keeps its settings next to itself only if a `profile` folder is there; otherwise even an unpacked copy uses AppData.
- The PortableApps.com edition moves its settings in and out of AppData through its own launcher, so starting its `qbittorrent.exe` directly would show an empty torrent list. Setup refuses it.
- qBittorrent expects the Qt interface name, such as `iftype53_32769`, not the adapter name.
- After a VPN reconnect qBittorrent can stay at zero DHT nodes until DHT is switched off and on.
- Network event 10000 fires on every VPN reconnect, about ten times a day. The repair must stay silent when nothing is wrong and must not call the Windscribe API. Its task queues runs, because a stopped run could leave DHT off.
- The qBittorrent Web API cannot turn the Web UI off, so uninstall turns off password-free access instead.
- The Windscribe API is undocumented. Login uses the "Lazy Login" code of the official TV apps, found in their open-source code.
- In Inclusive mode the binding works even if qBittorrent is not in the list: Windscribe keeps a low-priority default route on its adapter. The list only affects RSS, update checks and other web requests.

## Decisions

- Login goes through the default browser. Never ask for the password, and never read browser cookies or saved passwords.
- Windscribe settings are never changed. Its CLI has no split tunneling commands, and the app keeps the setting in an encrypted registry value that it can overwrite.
- qBittorrent is closed through the Restart Manager and never killed, so that it saves its state.
- Uninstall keeps the VPN binding, so that torrents do not silently move to the normal connection.
- Only network errors and HTTP 5xx are retried, so that a rejected request is not repeated against the user's account.
- `LocalHostAuth=false` would expose the Web UI behind a reverse proxy on the same computer. The README warns about it.
