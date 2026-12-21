<p align="center">
  <img src="AppIcon.png" width="96" alt="">
</p>

<h1 align="center">Memory Pressure Bar</h1>

<p align="center">Check memory pressure in your Mac’s menu bar. Hover over a spike to see which app’s memory use grew most and how swap changed.</p>

<p align="center">
  <a href="https://github.com/prossion/memory-pressure-bar/releases/download/v1.1.0/MemoryPressureBar-macOS-universal.dmg"><strong>Download DMG</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/prossion/memory-pressure-bar/releases/download/v1.1.0/MemoryPressureBar-macOS-universal.zip">Download ZIP</a> &nbsp;·&nbsp;
  <a href="https://github.com/prossion/memory-pressure-bar/releases/tag/v1.1.0">What’s new in 1.1.0</a> &nbsp;·&nbsp;
  <a href="#build-from-source">Build from source</a>
</p>

<p align="center">macOS 13 or later &nbsp;·&nbsp; Apple silicon and Intel &nbsp;·&nbsp; Free under the MIT license</p>

> **Before installing** &nbsp; The app is ad hoc signed. Apple has not notarized it, so macOS may block the first launch. [Verify your download](#verify-your-download).

## Investigate a pressure spike

Click the menu bar icon to see the last five minutes. A dot appears when macOS reports a rise from normal to warning or critical, or from warning to critical. **Hover over the dot** for the time, the change in pressure, the largest observed increase in an app’s resident memory, and swap usage.

<p align="center">
  <img src="ChartPreview.png" width="46%" alt="Sample chart with a yellow warning dot and a red critical dot">
  <img src="Spike-preview.png" width="46%" alt="Sample hover card showing a rise of 384 MB for Safari and a 256 MB increase in swap">
</p>

In this example, Safari’s resident memory grew by 384 MB over 15 seconds. That gives you a place to look. The readings alone cannot identify what caused system-wide pressure. Open **Recent pressure spikes** to review the last six rises and the five largest app groups at each one, even after the dots scroll off the chart.

The curves make transitions easier to follow. Each dot marks when the app detected the rise. Gaps indicate missing readings, including time asleep or before launch. Scrolling between readings respects Reduce Motion.

## Install or update

1. Download the [DMG](https://github.com/prossion/memory-pressure-bar/releases/download/v1.1.0/MemoryPressureBar-macOS-universal.dmg) or [ZIP](https://github.com/prossion/memory-pressure-bar/releases/download/v1.1.0/MemoryPressureBar-macOS-universal.zip). Both contain the same app.
2. If you’re upgrading, export any recording you want to keep and quit the running copy from the menu bar. Replace it in the same Applications folder.
3. For the DMG, drag **Memory Pressure Bar** to **Applications** and eject the disk image. For the ZIP, extract it and move the app to Applications.
4. Open **Memory Pressure Bar** from Applications. Look for its menu bar icon. The app has no Dock icon.

**Start at login** &nbsp; Choose **Launch at login** from the app menu. If you added the app manually before upgrading, check your existing login items first to avoid a duplicate.

**Language** &nbsp; The app follows your macOS language preferences. It supports English, French, German, Russian, Ukrainian, Polish and Romanian, with English as the fallback. For a per-app override, use **System Settings → General → Language & Region → Applications** and relaunch.

**Uninstall** &nbsp; Turn off Launch at login, remove any manually added login item, quit the app and move it to the Trash.

### Verify your download

Save the corresponding `.sha256` file from [Releases](https://github.com/prossion/memory-pressure-bar/releases/tag/v1.1.0) beside your download. Run the matching command in that folder.

```sh
# DMG
shasum -a 256 -c MemoryPressureBar-macOS-universal.dmg.sha256

# ZIP
shasum -a 256 -c MemoryPressureBar-macOS-universal.zip.sha256
```

A match confirms the file agrees with the published checksum. It does not verify the developer’s identity. You can review the [Swift source](MemoryPressureBar.swift) and [build locally](#build-from-source). If you trust the download and choose to open it, follow [Apple’s guidance for opening apps from outside the App Store](https://support.apple.com/en-us/102445). Stop if macOS reports malware or a damaged file.

## Read the menu

<p align="center">
  <img src="MenuLight.png" width="45%" alt="English menu in light mode showing normal pressure, RAM, swap and app history controls">
  <img src="MenuDark.png" width="45%" alt="Ukrainian menu in dark mode showing the same readings and controls">
</p>

macOS can reclaim cached memory, so low free RAM alone can be normal. The indicator follows the pressure level macOS reports.

| Default icon | Meaning |
| --- | --- |
| Green circle | Normal. macOS is handling the current workload. |
| Yellow triangle | Warning. Check **Top memory users** or open Activity Monitor. |
| Red diamond | Critical. Save your work and consider closing memory-heavy apps you can spare. |
| Gray ring | No confirmed reading is available. |

Under **Menu bar icon**, choose a size, turn off **Compact icon** to display the status in words, or turn off **Change shape with pressure** to use the original bars.

### Check apps and set alerts

- **Top memory users** ranks the five largest groups by resident memory (RSS), including helper processes grouped by outer app or executable name. Refresh the list to compare with the previous sample. The menu also counts Gradle daemons. Shared pages may count more than once, so totals can differ from Activity Monitor.
- **Top memory users → Process RAM alerts** lets you select 1, 2, 4 or 8 GiB, or 10%, 20% or 30% of physical RAM. After you allow notifications, an individual process must exceed the limit on two consecutive checks 15 seconds apart. An alert can repeat after the process falls below the limit or exits. Alerts start off each time you launch the app.

### Record and export

In **App memory history**, choose a 5, 15 or 60 second interval and select **Start recording**. The app keeps the newest 360 samples in memory. At 15 seconds per sample, that covers about 90 minutes. **Recent samples** shows up to 12 samples and the ten largest groups in each.

Stop recording before clearing the history. Starting another recording appends to the same history. **Export CSV** saves all recorded groups with UTC timestamps, names, resident memory and swap in bytes, and pressure levels. Review app names before sharing a CSV.

## Privacy

The app makes no network requests and never closes other apps. For spike comparisons it refreshes one rolling sample of app names and resident memory about every 15 seconds, including while the menu is closed. It also samples when pressure rises and can refresh stale readings when you open the menu. It uses the built-in `ps` utility and a targeted `pgrep` check for Gradle daemons.

Recording and alerts are optional and off by default. Quitting clears the chart, spike details and in-memory recordings. Exported files, notifications and preferences may remain.

<details>
<summary>How pressure and memory changes are measured</summary>

The app subscribes to [memory pressure events](https://developer.apple.com/documentation/dispatch/dispatchsourcememorypressure) and reads the undocumented kernel setting `kern.memorystatus_vm_pressure_level` every five seconds, when the menu opens and after wake. This setting may change or disappear. If there is no current reading, the menu shows the last signal and its time or a gray indicator.

To use only pressure notifications, quit the app and run `open -a "Memory Pressure Bar" --args --public-api-only`. This mode plots individual events and may stay empty until macOS sends a notification.

Each spike comparison uses matching app names from a reading up to 30 seconds before the rise and a reading within six seconds afterward. Newly opened apps can lack an earlier reading. When there is no comparable increase, the card shows the largest app at the time if available. Swap changes refer to the preceding pressure reading. An elevated first reading at launch or after a gap does not count as a rise.

RAM figures use `host_statistics64` and the system page size. Estimated RAM use combines non-purgeable internal pages, wired pages and compressor pages. Swap figures come from `vm.swapusage`. The rows overlap and should not be added together.

</details>

## Build from source

Use a Mac with Swift 6, Python 3 and Xcode or the Command Line Tools. The app uses Swift and AppKit without third-party libraries.

```sh
git clone https://github.com/prossion/memory-pressure-bar.git
cd memory-pressure-bar
bash build.sh
open build/MemoryPressureBar-macOS-universal.zip
```

The script builds a universal ZIP, verifies the extracted app’s signature and architectures, checks the seven language bundles and fallbacks, runs the self-tests and verifies a live memory snapshot. The ZIP and its SHA-256 file appear in `build/`.

Run these read-only diagnostics from the folder containing the extracted app.

```sh
"Memory Pressure Bar.app/Contents/MacOS/MemoryPressureBar" --self-test
"Memory Pressure Bar.app/Contents/MacOS/MemoryPressureBar" --snapshot
"Memory Pressure Bar.app/Contents/MacOS/MemoryPressureBar" --check-processes
"Memory Pressure Bar.app/Contents/MacOS/MemoryPressureBar" --check-language -AppleLanguages '(uk-UA)'
```

## Feedback and license

[Report a bug or suggest a change](https://github.com/prossion/memory-pressure-bar/issues). Include your macOS version, Mac chip and what you expected to see. Remove private details from screenshots or recordings.

[MIT License](LICENSE) · © 2026 prossion
