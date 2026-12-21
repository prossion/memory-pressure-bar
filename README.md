# Memory Pressure Bar

See when your Mac is running short on memory. A small menu bar indicator shows the current pressure level. Click it to see the last five minutes, inspect RAM and swap, or open Activity Monitor.

![Example five-minute chart showing a transition from normal to warning to critical and back to normal](ChartPreview.png)

## Install

1. Download the [universal Mac app](https://github.com/prossion/memory-pressure-bar/releases/download/v1.0.0/MemoryPressureBar-macOS-universal.zip) for **macOS 13 or later** on Apple silicon or Intel.
2. Unzip the file. If an older copy is running, quit it from the menu bar.
3. Drag **Memory Pressure Bar.app** into Applications and open it. Look for the colored dot in the menu bar. The app has no Dock icon.

The app is signed locally with an ad hoc signature. Apple has not notarized it. If macOS blocks the download, you can build it from the source below. To check the ZIP against the included checksum, download the [SHA-256 file](https://github.com/prossion/memory-pressure-bar/releases/download/v1.0.0/MemoryPressureBar-macOS-universal.zip.sha256) into the same directory and run `shasum -a 256 -c MemoryPressureBar-macOS-universal.zip.sha256` there.

For automatic startup, add the installed app to **System Settings → General → Login Items → Open at Login**. To uninstall, remove that entry, quit the app and move it to the Trash.

## Read the indicator

| Indicator | Meaning |
| --- | --- |
| Green · one bar | Normal pressure |
| Yellow · two bars | Warning. Consider closing memory-intensive apps. |
| Red · three bars | Critical pressure. Close apps you can spare. |
| Gray · dash | Waiting for a confirmed reading |

The chart shows macOS memory pressure. A Mac can have little free RAM and still show green because macOS can reclaim cached memory. Gaps indicate missing samples, including during sleep. The chart above uses illustrative data.

The app runs locally, keeps its short history in memory and makes no network requests. It requires no background helper or administrator privileges.

## Build and test

On a Mac with Swift 6, the macOS SDK, Python 3 and Xcode or Command Line Tools, run the following from the repository root.

```sh
bash build.sh
open build/MemoryPressureBar-macOS-universal.zip
```

The script compiles both architectures and signs the bundle. It extracts the ZIP, verifies both signatures and architectures, runs the self-test, checks a live snapshot and writes the ZIP and its SHA-256 file to `build/`. A local build leaves the published release unchanged.

## How the readings work

The app subscribes to [macOS memory pressure events](https://developer.apple.com/documentation/dispatch/dispatchsourcememorypressure). It also reads the undocumented kernel setting `kern.memorystatus_vm_pressure_level` every five seconds, when the menu opens and after wake. This setting may change or disappear in future macOS versions. When a live reading is unavailable, the menu shows the last signal with a timestamp, or a gray indicator if there is no signal.

To disable the undocumented query, quit the app and run `open -a "Memory Pressure Bar" --args --public-api-only`. In this mode, the chart displays individual events and can remain empty until macOS sends a notification.

RAM figures use `host_statistics64` and the system page size. Compressor RAM measures physical space occupied by compressed pages. Swap figures come from `vm.swapusage`. Allocated swap can change over time. The rows do not add up to a total.

For diagnostics, run the following from the folder containing the extracted app. Neither command generates artificial memory pressure.

```sh
"Memory Pressure Bar.app/Contents/MacOS/MemoryPressureBar" --self-test
"Memory Pressure Bar.app/Contents/MacOS/MemoryPressureBar" --snapshot
```
