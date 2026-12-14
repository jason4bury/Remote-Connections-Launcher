<p align="center">
  <img src="assets/Remote-Connections-Launcher.png" alt="Remote Connections Launcher icon" width="128">
</p>

# Remote Connections Launcher

Your Remote Desktop, VNC, SSH and WinSCP connections in one list.

![Version](https://img.shields.io/badge/version-v1.00-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Remote-Connections-Launcher)

## ✨ Features

Remote Connections Launcher is a PowerShell/WPF tool that keeps all your Remote Desktop, VNC, SSH and WinSCP connections in one list and opens each one with the right program in one go.

- **Four kinds in one list**: Remote Desktop (Windows' own Remote Desktop Connection, full screen or a window, all monitors if you want), VNC (TightVNC, RealVNC, TigerVNC or UltraVNC, found by itself), SSH (in Windows Terminal, or a window of its own) and WinSCP (SFTP, SCP, FTP, FTPS or WebDAV, a folder to open, or a site you've saved in WinSCP).
- **Is it on?** A green or grey dot on every connection, from a quick knock on its port when the app opens and when you press **Check who's on** (F5).
- **Wake it**: sends the Wake-on-LAN call to switch on a computer that's set up for it, then looks again to see if it came on.
- **Bring in**: adds the sites saved in WinSCP, the computers Remote Desktop Connection has connected to, and .rdp files. You tick the ones to add; nothing is changed in WinSCP or Remote Desktop.
- **No passwords kept**: Remote Desktop, WinSCP, SSH and your VNC viewer ask for them, or remember them, as they always do.
- **Tabs, groups, find and sort**: a tab for each kind, groups such as Home and Work, find with Clear, favourites at the top, and sort by name, most used, last opened or group.
- **Add a copy**: the same computer with Remote Desktop and WinSCP, say, in a couple of clicks.
- **Backups**: the list as a spreadsheet (CSV, Excel-safe) or everything in one zip, and Restore puts one back (keeping a copy of what you had).
- **Light, dark or the same as Windows**, slim scroll bars, Help (F1) and About.

## 🖼️ Screenshots

![Remote Connections Launcher main window](docs/screenshots/main-window.png)

![Adding a connection](docs/screenshots/add-connection.png)

![Dark look](docs/screenshots/dark.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- For VNC: a VNC viewer (TightVNC, RealVNC, TigerVNC or UltraVNC). For WinSCP connections: [WinSCP](https://winscp.net). SSH uses the OpenSSH client built into Windows 10 and 11.

## 📦 Installation

1. Download `Remote-Connections-Launcher-v1.00.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Remote Connections Launcher.cmd** in the unzipped folder. It makes a **Remote Connections Launcher** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Remote Connections Launcher.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry (if the version lives in a file of its own, add `"VersionFile": "src\\<file>.ps1"` to `build.json`; that file can call it `$script:<Name>Version`), runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Remote Connections Launcher v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Remote Connections Launcher.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start Remote Connections Launcher (the shortcut, the Start menu, or **Remote Connections Launcher.cmd**).
2. Press **Add connection** (Ctrl+N): a name, how to connect, the computer's name or IP address and your user name. Leave the port empty for the usual one. Or press **Bring in...** to add the ones WinSCP and Remote Desktop already know.
3. Double-click a connection (or press Enter, or **Open**) to connect.
4. The dots show which computers are on; **Wake it** switches one on if it has a network card address in its details.
5. **Backup...** now and then keeps a copy of the list.

## ⚙️ Configuration

**Where settings live:** everything Remote Connections Launcher stores is in `%APPDATA%\Remote Connections Launcher\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it. No passwords are kept, and nothing is sent anywhere.

- `connections.json`: the connections.
- `settings.json`: the settings below, the sort and where the window was.
- `Remote Desktop\`: the .rdp file it makes for each Remote Desktop connection.
- `Backups\`: what you had before a backup was put back.
- `Remote Connections Launcher.log`: anything that went wrong.

**Settings** has the VNC viewer to use (found by itself, or choose one), where WinSCP is, whether SSH opens in Windows Terminal or a window of its own, whether to check who's on when the app opens, and the look (Light, Dark or the same as Windows).

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
