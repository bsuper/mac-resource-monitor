# Resource Monitor

Resource Monitor shows CPU usage, memory pressure, disk space, network throughput, and thermal state in a native macOS menu. It runs on Apple silicon and Intel Macs with macOS 13 Ventura or later.

## Install

1. Download **ResourceMonitor-macOS-universal.zip** from the [latest release](https://github.com/bsuper/mac-resource-monitor/releases/latest).
2. Unzip it and drag **Resource Monitor.app** into **Applications**.
3. Open the app and click the CPU percentage in the menu bar. A circle with an exclamation mark signals elevated load. A triangle with an exclamation mark signals a critical condition.

The release build uses ad hoc signing. If macOS asks for approval when you first open it, Apple explains the **Open Anyway** option in [Privacy & Security](https://support.apple.com/en-us/102445). You can also build the app locally using the instructions below.

Choose **Open Activity Monitor** to investigate individual processes or **Quit Resource Monitor** to close the app.

## Readings

| Reading | How Resource Monitor reports it |
| --- | --- |
| CPU | The current value covers the latest sampling interval across all cores. The chart shows the past minute. A 10-second average of at least 80% is elevated. An average of at least 95% is critical. |
| Memory | The app estimates RAM in use from app, wired, and compressed memory and displays swap separately. The warning follows macOS memory pressure. |
| Startup disk | The app shows available capacity, with an elevated warning below 15 GB and a critical warning below 5 GB. |
| Network | The arrows show download and upload rates across active Ethernet and Wi-Fi interfaces. |
| Thermals | The app displays the thermal state reported by macOS. A serious state is elevated and a critical state is critical. |

The app samples every two seconds and refreshes disk capacity every ten seconds. All metrics stay on the Mac.

## Build from source

Install Xcode with Swift 6, then run the following commands.

```sh
git clone https://github.com/bsuper/mac-resource-monitor.git
cd mac-resource-monitor
./build.sh
open "build/Resource Monitor.app"
```

The script builds a universal app with ad hoc signing. Pass a directory as the first argument to choose a different destination.

Apple documents [memory pressure in Activity Monitor](https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac) and [the macOS pressure levels used by the sampler](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_memorystatus_notify.c).
