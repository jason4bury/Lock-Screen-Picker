<p align="center">
  <img src="assets/Lock-Screen-Picker.png" alt="Lock Screen Picker icon" width="128">
</p>

# Lock Screen Picker

Choose the Windows lock screen picture from your own wallpapers, or have it change by itself.

![Version](https://img.shields.io/badge/version-v1.03-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Lock-Screen-Picker)

## ✨ Features

Lock Screen Picker is a PowerShell/WPF tool that puts your own wallpapers on the Windows lock screen: pick one, or have it change by itself.

- **Your wallpaper folders as pictures**: add folders (the folders inside them are looked through too) and every JPG, PNG and BMP shows as a thumbnail, with its size and a note on portrait ones.
- **Pick one**: double-click a picture, press Enter or **Use this one now**, and it's on the lock screen. **Next picture now** puts the next one on straight away.
- **Change it by itself**: each time you sign in, every hour, or every day at a time you choose, at random (not one of the last ten) or in name order. It runs with no window, from a link in your Startup folder or a Task Scheduler task made just for you; Off takes them away again. No admin needed.
- **Leave pictures out**: keep a picture from coming up by itself, while you can still use it yourself. Tabs show the pictures, the ones left out, and the ones used lately.
- **Spotlight pictures**: copies the big landscape photos Windows Spotlight has shown into a folder of your own, so they can come up here too. **Save the one on now** keeps a copy of what's on the lock screen.
- **On the lock screen now**: a preview of the picture on the lock screen, and when Lock Screen Picker put it there.
- **Light, dark or the same as Windows**, slim scroll bars, Help (F1) and About.

## 🖼️ Screenshots

![Lock Screen Picker main window](docs/screenshots/main-window.png)

![Used lately](docs/screenshots/used-lately.png)

![Dark look](docs/screenshots/dark.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.

## 📦 Installation

1. Download `Lock-Screen-Picker-v1.03.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Lock Screen Picker.cmd** in the unzipped folder. It makes a **Lock Screen Picker** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Lock Screen Picker.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry (if the version lives in a file of its own, add `"VersionFile": "src\\<file>.ps1"` to `build.json`; that file can call it `$script:<Name>Version`), runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Lock Screen Picker v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Lock Screen Picker.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start Lock Screen Picker (the shortcut, the Start menu, or **Lock Screen Picker.cmd**).
2. Press **Add folder...** and choose a folder of your wallpapers.
3. Pick a picture and press **Use this one now**. Press Windows+L to see it.
4. To have it change by itself, choose **Each time I sign in**, **Every hour** or **Every day at** under **Change it by itself**, and whether the next one is at random or in name order.
5. **Leave it out** keeps a picture you don't want from coming up by itself.

Using a picture from here switches the lock screen from Windows Spotlight or a slideshow to Picture; Windows Settings > Personalisation > Lock screen switches it back. If your PC is run by work or school, a policy may choose the lock screen picture, and then Windows ignores changes from here.

## ⚙️ Configuration

**Where settings live:** everything Lock Screen Picker stores is in `%APPDATA%\Lock Screen Picker\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it. Your pictures are never moved or changed, and nothing is sent anywhere.

- `pictures.json`: your folders, the pictures left out, how it changes by itself, and the last 30 pictures used.
- `settings.json`: the look and where the window was.
- `Lock Screen Picker.log`: each change of picture, and anything that went wrong.

Changing by itself uses a **Lock Screen Picker (next picture)** link in your Startup folder (each time you sign in) or a **Lock Screen Picker** task in Task Scheduler (every hour or every day). Both run `Lock-Screen-Picker.ps1 -Next`, which puts the next picture on and stops, with no window.

**Settings** has the look (Light, Dark or the same as Windows).

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
