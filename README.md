<div align="center">

<img src=".github/assets/icon.png" width="128" height="128" alt="Storage Council app icon">

# Storage Council

**See what fills your Mac's disk, and what you would lose by removing it.**

[![macOS 27 or later](https://img.shields.io/badge/macOS-27%20or%20later-1f6feb?style=flat-square&logo=apple&logoColor=white)](#requirements)
[![Apple silicon](https://img.shields.io/badge/chip-Apple%20silicon-444c56?style=flat-square)](#requirements)
[![Swift 6.4](https://img.shields.io/badge/Swift-6.4-f05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![MIT license](https://img.shields.io/badge/license-MIT-8250df?style=flat-square)](LICENSE)
[![Last commit](https://img.shields.io/github/last-commit/yabtesfu/storage-council?style=flat-square&color=2da44e)](https://github.com/yabtesfu/storage-council/commits/master)

[Features](#features) &nbsp;&nbsp; [Risk levels](#risk-levels) &nbsp;&nbsp; [Privacy](#privacy) &nbsp;&nbsp; [Cleanup](#how-cleanup-works) &nbsp;&nbsp; [Build it](#build-it)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/main-dark.webp">
  <img src=".github/assets/main-light.webp" width="920" alt="The main window: file types with their sizes on the left, the largest developer files in the middle, and the risk of removing the selected folder on the right">
</picture>

</div>

Storage Council is a native macOS app that measures your whole disk, sorts it by type and explains the large items it recognizes. Every risk level comes with a reason, so you can decide what to keep.

Two voices sit on the council. Built-in rules run on your Mac and need no account. If you add your own API key (a private code from an AI provider that links requests to your account), you can also ask Claude or OpenAI. When the two disagree, the app shows the higher risk along with both reasons.

## Features

| Feature | What it does |
|---|---|
| **Whole disk scan** | Measures the space files take on disk, other apps' data included, and says how many items it could not read. |
| **14 file types** | Apps, videos, developer files, AI models, caches, app data and more, each with its largest items. |
| **Risk with a reason** | For items it recognizes, shows what they are, how you would get them back and, for some, which app uses them. |
| **Git projects** | Recognizes your projects and warns about commits that may exist only on this Mac. |
| **AI answers, if you want them** | Ask about one item, or about the largest items of every type at once. You can edit the prompt. |
| **Move to Trash** | Works only in folders you allow, and only after you confirm the list. |
| **Low space alerts** | If you turn them on, tells you when free space drops below 20 GB, and again below 10 GB, while the app is running. |
| **Scan history** | Compares each scan with the one before it, type by type. |
| **Menu bar** | Shows free space and can open at login. |

## A closer look

<table>
  <tr>
    <td width="50%"><img src=".github/assets/details.webp" alt="App data list with a Docker disk image selected and marked High risk"></td>
    <td width="50%"><img src=".github/assets/send.webp" alt="Confirmation sheet listing the prompt and the item that would be sent"></td>
  </tr>
  <tr>
    <td align="center"><b>What it is and what you would lose</b></td>
    <td align="center"><b>Exactly what is sent, before it is sent</b></td>
  </tr>
  <tr>
    <td width="50%"><img src=".github/assets/trash.webp" alt="Trash confirmation with one item unchecked and one item refused"></td>
    <td width="50%"><img src=".github/assets/settings.webp" alt="Advisor settings with a saved API key and a model menu"></td>
  </tr>
  <tr>
    <td align="center"><b>A last check before anything moves</b></td>
    <td align="center"><b>Your own key, provider and model</b></td>
  </tr>
</table>

<div align="center"><sub>The files and sizes in these pictures are made up.</sub></div>

## Risk levels

| Level | If you remove it | Examples |
|---|---|---|
| **High** | You may lose data that exists nowhere else, or break an app or tool. | iPhone backups, Docker data, Git history, mail, your documents |
| **Medium** | It has to be rebuilt, downloaded or reinstalled, or you lose a setting. | Xcode build products, downloaded Ollama models, Gradle and Cargo caches, installed apps |
| **Low impact** | It is recreated or downloaded again at little cost. | npm and uv caches, Homebrew downloads, app logs (new ones start, old entries are lost) |

An item with no matching rule says "Not judged". The built-in rules never call anything safe to delete, and the app tells the AI not to either.

## Privacy

Scanning, risk rules, history and alerts all work offline. The app has no telemetry, and it connects to the internet only when you use an AI provider.

| Action | What leaves your Mac | Where it goes |
|---|---|---|
| Scan, browse, clean up | Nothing | Nowhere |
| Save or check an API key | The key, the model name, the app's name and technical settings | The provider you chose |
| Ask or Analyze, after you press Send | All of the above, plus your prompt, the app's fixed instructions, and each item's name, path, size, type and dates. For Git projects, also the project's name, whether it is on GitHub, its last activity and whether it may have commits you have not pushed | The provider you chose |

File contents are never sent. API keys are stored in the macOS Keychain.

<details>
<summary><b>Folders the app refuses to send anything about</b></summary>

<br>

* Mail, Messages, Safari, Calendars and Contacts
* Keychains
* App containers and shared app containers
* The iCloud Drive folder and other cloud storage folders
* Photos libraries
* The home folders of other people who use this Mac, and the Shared folder

Items in these places are judged by the built-in rules alone. A path that would reveal your account name is also left out.

If iCloud syncs your Desktop and Documents, the app treats those two as ordinary folders.

</details>

## How cleanup works

1. You choose the folders where cleanup is allowed. The list starts empty.
2. You select items and press the Trash button. The app checks each one and shows which it will move and which it refuses, with the reason.
3. You uncheck anything you want to keep, then confirm.
4. The app checks every item again just before moving it. If it finds that something changed or was replaced, it leaves it in place.

Symbolic links (shortcuts to other files), system folders, the Applications folder, the iCloud Drive folder and whole disks are always refused. If iCloud syncs your Desktop and Documents, files there count as ordinary files, and moving one to the Trash also removes it from your other devices. Storage Council cannot delete permanently and never empties the Trash, so you can put items back from Finder until you empty it yourself.

## Build it

There is no download yet, so you build the app from source.

### Requirements

* A Mac with Apple silicon and macOS 27 or later
* Xcode 27.3 or later

### Build and open

```bash
git clone https://github.com/yabtesfu/storage-council.git
cd storage-council
xcodebuild -project App/StorageCouncil.xcodeproj -scheme StorageCouncil \
  -configuration Release -derivedDataPath .build/xcode \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
open ".build/xcode/Build/Products/Release/Storage Council.app"
```

This signs the app for your own Mac, so you do not need a developer account.

### Full Disk Access

macOS keeps some folders private from apps. To include them, open System Settings, go to Privacy & Security, then Full Disk Access, and turn on Storage Council. The scan also works without it and tells you how many items it had to skip.

### Run the tests

```bash
swift test
```

Tests use temporary folders and a fake Trash. They never change your files, and never use your Keychain or a real AI provider.

## Command line

`council-scan` prints the same measurements in Terminal. It only reads.

```bash
swift run -c release council-scan ~/Downloads
swift run -c release council-scan --exclude ~/Downloads/Archive ~/Downloads
```

## Project layout

| Folder | What is inside |
|---|---|
| [`App`](App) | The Xcode project, app entry point and icon |
| [`Sources/StorageCouncilCore`](Sources/StorageCouncilCore) | The scanner and file types. It has no code that removes files. |
| [`Sources/StorageCouncilAdvisor`](Sources/StorageCouncilAdvisor) | Risk rules, privacy filter, Claude and OpenAI |
| [`Sources/StorageCouncilCleanup`](Sources/StorageCouncilCleanup) | Safety checks and the move to the Trash |
| [`Sources/StorageCouncilAlerts`](Sources/StorageCouncilAlerts) | Low space limits and scan history |
| [`Sources/StorageCouncilUI`](Sources/StorageCouncilUI) | The SwiftUI screens |
| [`Sources/council-scan`](Sources/council-scan) | The command line tool |

## Good to know

* Sizes are the space files take on disk, which can differ from the size Finder shows. Copies that share storage are each counted in full.
* AI requests use your own account with the provider, which may charge for them.
* An AI answer is an opinion based on names, sizes and dates. The AI has not seen what is in the file.

## License

[MIT](LICENSE). You may use, change and share the code, as long as you keep the copyright notice.
