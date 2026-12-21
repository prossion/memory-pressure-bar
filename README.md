<p align="center">
  <img src="AppIcon.png" width="100" alt="">
</p>

<h1 align="center">Memory Pressure Bar</h1>

<p align="center">See when your Mac is struggling with memory. Click the menu bar dot for the last five minutes.</p>

<p align="center">
  <a href="https://github.com/prossion/memory-pressure-bar/releases/download/v1.0.0/MemoryPressureBar-macOS-universal.dmg"><strong>Download DMG</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/prossion/memory-pressure-bar/releases/download/v1.0.0/MemoryPressureBar-macOS-universal.zip">Download ZIP</a> &nbsp;·&nbsp;
  <a href="#build-from-source">Build from source</a>
</p>

<p align="center">macOS 13+ &nbsp;·&nbsp; Apple silicon and Intel &nbsp;·&nbsp; Free under the MIT license</p>

> **Before installing** &nbsp; The app is ad hoc signed and Apple has not notarized it. macOS may block the first launch. [How to check your download](#verify-your-download)

<p align="center">
  <img src="MenuLight.png" width="46%" alt="Light mode. Green status dot, five minutes of normal memory pressure, RAM and swap figures, and Activity Monitor shortcut.">
  <img src="MenuDark.png" width="46%" alt="Dark mode. The menu shows pressure history, free, wired and compressed memory, and swap.">
</p>

## What does the dot mean?

macOS can use spare RAM for caches and reclaim it when needed. Even with very little free RAM, your Mac can still be under normal memory pressure. The dot shows the pressure level reported by macOS.

| Indicator | What it means |
| --- | --- |
| 🟢 One bar | Normal. macOS is handling the current workload. |
| 🟡 Two bars | Warning. Check Activity Monitor for apps using a lot of memory. |
| 🔴 Three bars | Critical. Save your work and close memory-heavy apps you can spare. |
| Gray dash | No confirmed reading yet. |

The chart refreshes every five seconds. Gaps show when the app had no reading, including before launch or during sleep. The menu also shows physical, free, wired and compressed RAM, swap usage and a shortcut to Activity Monitor.

**Privacy** &nbsp; The app makes no network requests. It keeps its five-minute history in memory and discards it on quit. There is no account, login service or background helper.

## Install

1. Download the [DMG](https://github.com/prossion/memory-pressure-bar/releases/download/v1.0.0/MemoryPressureBar-macOS-universal.dmg) or the [ZIP](https://github.com/prossion/memory-pressure-bar/releases/download/v1.0.0/MemoryPressureBar-macOS-universal.zip). Both contain the same app.
2. Quit any older copy. Open the DMG and drag **Memory Pressure Bar** to **Applications**, then eject the disk image. If you chose the ZIP, extract it and move the app to Applications.
3. Open **Memory Pressure Bar** from Applications. Look for the dot in your menu bar. The app has no Dock icon.

**Start at login** &nbsp; Add the app to **System Settings → General → Login Items → Open at Login**.

**Uninstall** &nbsp; Remove the login item if you added one, quit from the menu bar, then move the app to the Trash.

### Verify your download

The app has a local signature without an Apple Developer ID. If macOS cannot verify the developer, you can review the [Swift source](MemoryPressureBar.swift) and [build it locally](#build-from-source). If you trust the download and choose to open it, follow [Apple’s guidance for opening apps from outside the App Store](https://support.apple.com/en-us/102445). Stop if macOS reports malware or a damaged file.

To check for a corrupted download, save the matching `.sha256` file from [Releases](https://github.com/prossion/memory-pressure-bar/releases/tag/v1.0.0) in the same folder. Run the matching command in that folder.

```sh
# DMG
shasum -a 256 -c MemoryPressureBar-macOS-universal.dmg.sha256

# ZIP
shasum -a 256 -c MemoryPressureBar-macOS-universal.zip.sha256
```

A match confirms that your file agrees with the published checksum. It does not establish who signed the app.

## Build from source

Use a Mac with Swift 6, Python 3 and Xcode or the Command Line Tools. The app uses Swift and AppKit without third-party libraries.

```sh
git clone https://github.com/prossion/memory-pressure-bar.git
cd memory-pressure-bar
bash build.sh
open build/MemoryPressureBar-macOS-universal.zip
```

The script builds a universal ZIP, checks the extracted app’s signature and architectures, runs the self-test, and verifies a live memory snapshot. The ZIP and its SHA-256 file appear in `build/`.

## How the readings work

<details>
<summary>Pressure sources, chart behavior and diagnostics</summary>

The app subscribes to [memory pressure events](https://developer.apple.com/documentation/dispatch/dispatchsourcememorypressure) and reads the undocumented kernel setting `kern.memorystatus_vm_pressure_level` every five seconds, when the menu opens and after wake. That setting may change or disappear. When a live reading is unavailable, the menu displays the last signal with its timestamp or a gray indicator if no signal has arrived.

To use only documented pressure notifications, quit the app and run `open -a "Memory Pressure Bar" --args --public-api-only`. The chart shows individual events in this mode and can stay empty until macOS sends a notification.

The illustration below uses sample data to show all three levels.

![Example of a transition from normal through warning and critical and back to normal](ChartPreview.png)

RAM figures use `host_statistics64` and the system page size. Compressor RAM measures the space occupied by compressed pages. Swap figures come from `vm.swapusage`. Allocated swap can change. The rows do not add up to a total.

Run these commands from the folder containing the extracted app. Neither command generates artificial memory pressure.

```sh
"Memory Pressure Bar.app/Contents/MacOS/MemoryPressureBar" --self-test
"Memory Pressure Bar.app/Contents/MacOS/MemoryPressureBar" --snapshot
```

</details>

## Feedback and license

[Report a bug or suggest a change](https://github.com/prossion/memory-pressure-bar/issues). Include your macOS version, Mac chip and what you expected to see. Omit private details from screenshots.

[MIT License](LICENSE) · © 2026 prossion
