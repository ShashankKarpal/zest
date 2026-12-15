<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)"  srcset="design/github/readme-banner-dark-1400x400.png">
    <source media="(prefers-color-scheme: light)" srcset="design/github/readme-banner-light-1400x400.png">
    <img alt="Zest" src="design/github/readme-banner-dark-1400x400.png" width="680">
  </picture>
</p>

<h1 align="center">Zest</h1>

<p align="center"><b>A native macOS menu bar battery command center. Power flow, health trends, ecosystem batteries, and alerts in one place.</b></p>

<p align="center">
  <img alt="Zest dropdown: charge, power flow and the apps using significant energy" src="docs/dropdown.png" width="420">
  <img alt="Zest Power Flow: adapter, battery and the Mac's own draw" src="docs/battery-health.png" width="420">
  <br><sub>These two are from v3.2.0 (December 2026). Every picture in this README is marked SAMPLE VIEW: app names, device names, addresses and times in them are made up.</sub>
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS%2014%2B-4D4323?style=flat-square">
  <img alt="Status" src="https://img.shields.io/badge/status-v3.3.1-4D4323?style=flat-square">
  <img alt="Local only" src="https://img.shields.io/badge/local-only-4D4323?style=flat-square">
  <img alt="Stack" src="https://img.shields.io/badge/built%20with-Swift-1A1917?style=flat-square">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-MIT-1A1917?style=flat-square"></a>
</p>

## Status

v3.3.1 is the current release. The event log now also writes the adapter's reading once it has settled after a plug-in, because the first reading can be too low, and it records the adapter's voltage. Every release is in [CHANGELOG.md](CHANGELOG.md).

No new features scheduled; small fixes only.

## What it does

- Replaces the built-in battery menu with a faster, richer one.
- Warns before you run low, and nudges at 80 percent.
- Names the apps draining the battery and grades them green, yellow, or red.
- Tracks battery aging with a capacity trendline and a months-to-80-percent projection.
- Shows your Apple devices in one place: the battery where the device reports it (AirPods, Magic accessories, other Bluetooth gear), presence where it does not (iPhone, iPad).
- Embeds your own Übersicht widgets as native panels.

## Features

### Menu bar and dropdown

- **iPhone-style battery pill** with the percent inside and a charging bolt on adapter.
- **Display options:** time remaining instead of percent, colors on or off, hide the number, dark glyph for light menu bars.
- **Optional panel readout** in the menu bar, pulled from one of your embedded panels (only when panels are configured, see Configuration).
- **Low Power Mode** state and toggle in the dropdown (toggle needs the optional helper).
- **Dropdown:** battery, charge state, power flow, health, devices, and the significant-energy list. It grows to fit its content and scrolls past 640 points. It closes on the first click outside it or on Escape. A click inside it never closes it.
- **Command Center window** with Battery, Energy, Devices, Ecosystem, iOS Health, Digest and Alerts sections.

<p align="center">
  <img alt="Zest battery pill in the menu bar, on adapter" src="docs/menu-bar-icon.png" width="68">
  <br>
  <img alt="Zest dropdown, lower half: end of the energy list, battery health, devices, charge limit and Low Power" src="docs/dropdown-lower.png" width="300">
</p>

### Alerts

- **Unlimited custom alerts** at any percent, falling or rising.
- **Per-alert configuration:** glow, persistence, sound, on-screen position, color.
- **Notification pills** plus a screen-edge glow on the active screen.
- **Lifecycle alerts:** plugged in, unplugged, charged above 80 percent, fully charged. Out of the box one alert covers 80 percent ("Charged to 80%"); the rising-80 rule is there but off. Alerts fire on a crossing, so a restart above a threshold does not repeat one; a start at or below a critical low alert still shows that alert once, at once on battery or at the first unplug.
- **Per-device low and full alerts.**
- **Quiet hours** with an option to still allow critical low-battery alerts.
- **Alert history:** up to 50 rows in the Command Center, newest first, including the alerts quiet hours silenced. A run of the same alert shares one row with its count and its first and latest times.

<p align="center">
  <img alt="Zest alert history in the Command Center" src="docs/command-center-alerts.png" width="420">
  <img alt="Zest alert rules in Settings" src="docs/settings-alerts.png" width="300">
</p>
<p align="center"><img alt="Zest notification pill: Charger connected" src="docs/alert-pill.png" width="364"></p>

### Battery health

- **Full health readout:** max capacity, cycle count, temperature, condition, voltage, design and full capacity, system thermal pressure.
- **Service recommendation** when capacity or condition warrants it.
- **Health history** with a capacity trendline, cycles per month, and a months-to-80-percent projection.

### Power flow

- **Live wattage diagram** from adapter to battery to Mac, animated: the adapter's rating, the watts going into or out of the battery, and what the Mac itself draws. On the adapter the Mac's draw comes from the battery controller's input-power reading, which macOS refreshes about once a minute; when that reading is missing, or still stale just after plugging in, the figure shows "--".
- **Voltage and amperage** shown live.
- **Underpowered-adapter warning** when the draw comes within 5 percent of the adapter's rating, or the battery drains while plugged in.

### Energy insights

- **Per-app energy** via powermetrics, with a ps-based estimate when the helper is not installed. Zest's own row is its measured cost, including the tools it runs; other apps' processes keep their own names.
- **Light while open:** with the Command Center open, Zest itself averaged about 24 ms/s over a minute, down from about 125 on the Battery page in v3.2.0; with the window closed, 3 to 4. Measured on an M4 Pro with the widget panels off; the tools it runs add about 10 in every case.
- **Live plus 24h, 7d, and 30d averages,** labeled by the real data span collected.
- **Using Significant Energy list** with real app icons.
- **Green, yellow, and red grading** per app and system-wide, with a threshold legend.
- **Misbehaving-app callout** when something runs above 100 ms/s and at more than twice its own 7-day average. A misbehaving app is never graded green, and turns red at 300 ms/s instead of 600.

<p align="center"><img alt="Zest energy use by app in the Command Center" src="docs/command-center-energy.png" width="560"></p>

### Devices and ecosystem

- **Auxiliary device battery:** AirPods with left, right, and case, Magic accessories, and other Bluetooth gear.
- **Curated ecosystem view:** this Mac plus your iPhone, iPad, Watch, AirPods, and other Macs.
- **Presence when battery is unavailable.** iPhones and iPads do not report battery over Bluetooth, so Zest shows connected-via-Bluetooth or on-Wi-Fi presence and remembers it.
- **Scan Bluetooth** to add a paired device with its address filled in.
- **iPhone and iPad battery health** over a USB cable, when libimobiledevice is installed with Homebrew (`brew install libimobiledevice`). Cycle count and capacity need the device unlocked and trusted.

<p align="center"><img alt="Zest ecosystem view in the Command Center" src="docs/command-center-ecosystem.png" width="560"></p>

### Data and local AI

- **Exports:** battery health CSV, energy CSV, full JSON, and a weekly Markdown report named by ISO week.
- **Local battery digest** from a local LM Studio model on `localhost:1234`. Fully on-device. When LM Studio is not reachable, Zest shows a plain local summary instead.
- **Late-night high-drain nudge.**

### Event log for local tools

- **Optional JSON Lines feed** (Settings > General > Event log): plugged in, unplugged, the adapter's settled reading after a plug-in, adapter changed while on power, fully charged, charge cycle, battery temperature bands with their peak and duration, a temperature reading every 10 minutes while warm or hot, Low Power Mode, thermal pressure, start and stop. One object per line, UTC timestamps, written to a folder you choose. Off by default; nothing leaves the Mac.

### Bring your own widgets

- **Übersicht widget panels** rendered as native panels, each running its original pipeline verbatim. Off until you choose a scripts folder in Settings (see Configuration).

### System

- **Menu bar only,** with a single-instance lock. To start at login, use Settings > General > Launch at login. If you build from source, you can use the optional LaunchAgent instead (see Build from source), which also restarts Zest if it ever quits.
- **VoiceOver labels** on the battery ring, the Power Flow row and the energy rows; with Reduce Motion on, the Power Flow dots stand still.
- **Local only:** no accounts, no license check, no telemetry.

## Stack

- App: Swift, SwiftUI, AppKit; Swift Package, no Xcode project
- Battery data: IOKit power sources and the IORegistry (both key layouts, including the one macOS 27 uses). system_profiler, run hourly, supplies Maximum Capacity and condition, the same figures System Settings shows. On macOS 27 the battery temperature comes from the SMC sensors (read-only, as your user, no helper).
- Energy data: powermetrics (with the helper) or a ps-based estimate
- Privileged helper (`zest-smc`; the name is historical, it has no SMC access since v3.1): Swift, installed to a root-owned path. It answers a probe and runs `pmset -a lowpowermode 0|1`, nothing else. Per-app energy runs `powermetrics` through `sudo` under the same sudoers entry, not through the helper.
- Optional inference: a local LM Studio model on localhost
- Tests: XCTest (`swift test`), run by CI with a release build on every push

## Install

**Requirements:** Apple Silicon, macOS 14 or later.

With Homebrew:

    brew install --cask shashankkarpal/tap/zest

Or download the `Zest-v<version>-macOS.zip` asset from the [latest release](https://github.com/ShashankKarpal/zest/releases/latest), unzip, and move `Zest.app` to `/Applications`. Its SHA-256 is in the release notes; the cask pins the same value.

Signed with an Apple Developer ID and notarized by Apple, so it opens without Gatekeeper warnings. No Xcode required. Release builds carry no build paths: `build.sh release` fails if the bundle contains a home folder path or the build user's name as a path component.

**Optional root helper (true per-app energy and the Low Power Mode toggle):** the app itself never asks for a password. True per-app energy needs `powermetrics` and the Low Power Mode toggle needs `pmset -a lowpowermode`; macOS lets only root run either. The helper's installer adds a `sudoers` entry for both: the helper binary runs pmset, and Zest runs powermetrics itself with that one fixed argument vector. Until you install it from a clone of this repo, Zest estimates per-app energy from `ps` and the Low Power toggle is off:

    cd zest-smc && ./build.sh && sudo bash install-helper.sh

Read `install-helper.sh` first (about 80 lines). It installs one root-owned binary and a `sudoers` entry that allows exactly four commands without a password, each with fixed arguments: the helper's `probe`, `lowpowermode 0` and `lowpowermode 1`, and `powermetrics` with the argument vector Zest uses. Nothing else. `bash zest-smc/install-helper.sh --print-sudoers "$USER"` prints that entry without installing anything. If you installed the helper before v3.1, run the install again: the older entry allowed the helper with any arguments. To undo it: `sudo bash zest-smc/uninstall-helper.sh`. Without the helper, Zest falls back to a `ps`-based estimate for per-app energy and disables the Low Power toggle.

That helper is also why Zest cannot ship on the Mac App Store: the sandbox forbids both root helpers and `powermetrics`, so a notarized direct download is the correct distribution channel.

**Verify it yourself:**

    shasum -a 256 Zest-v*-macOS.zip
    ditto -x -k Zest-v*-macOS.zip .
    xcrun stapler validate Zest.app
    spctl -a -vvv Zest.app

Expect the SHA-256 from the release notes and `source=Notarized Developer ID`.

### Build from source

Requires Xcode Command Line Tools.

```bash
git clone https://github.com/ShashankKarpal/zest.git
cd zest
bash build.sh release install
open ~/Applications/Zest.app
```

`build.sh` assembles `Zest.app` inside the checkout; `install` copies it to `~/Applications` with an atomic swap (`ZEST_INSTALL_DIR` to choose another folder). Run the installed copy, not the in-tree one: the next build deletes and recreates the in-tree bundle. Unsigned builds are ad hoc signed and run fine on your own machine. To sign with your own Developer ID, set `ZEST_SIGN_IDENTITY` before building. `swift test` runs the unit tests; the `build` workflow runs them and a release build on every push.

Autostart (points launchd at `~/Applications/Zest.app` when it exists):

```bash
bash scripts/install-launchagent.sh
```

After every `build.sh install`, reload the agent so it runs the new build: `launchctl bootout gui/$(id -u)/com.zest.app; launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.zest.app.plist` (launchd pins the program's code identity, so `kickstart -k` refuses a rebuilt binary). `scripts/install-launchagent.sh` does exactly that, so re-running it is the simplest reload.

While the LaunchAgent is loaded, quitting Zest from its menu does not stop it: launchd starts it again within about two seconds. To stop it, run `bash scripts/uninstall-launchagent.sh`.

## Configuration

Settings live in `~/Library/Application Support/Zest/config.json`, created on first launch and never committed. Energy history (`energy/`, hourly for seven days then daily, UTC keys), health history, alert history and exports live in the same folder. History keys are UTC, so a timezone change never shifts a bucket.

**Event log** (`eventLogDir`, Settings > General): when set, Zest appends `zest-events.jsonl` in that folder, one line per event such as `{"ts":"2026-09-05T04:47:51Z","source":"zest","host":"...","event":"plugged_in","percent":40,"adapterWatts":96}`. Events: `plugged_in`, `unplugged`, `fully_charged`, `charge_cycle` (cycles, maxCapacityPercent), `battery_temp`, `battery_temp_sample`, `adapter_settled`, `power_source_changed`, `low_power_mode` (on), `thermal_state` (nominal / fair / serious / critical), `zest_start`, `zest_stop` (version). At most one line per event type per minute, except `battery_temp`, `adapter_settled`, `zest_start` and `zest_stop`; the file rotates at 1 MB keeping one previous generation. Later versions add keys and event types and never rename a key.

- `battery_temp`, when the battery moves to another band: `level` (normal / warm / hot) and `tempC` are the new band and the reading that crossed into it. `peakC`, `peakAt` (UTC) and `minutesInBand` describe the band that just ended: its highest reading, when that was, and how long it lasted in clock minutes (time asleep counts; the first band starts when Zest starts). They are left out when Zest starts on an already warm battery, because no band ended.
- `battery_temp_sample`, at most every 10 minutes while warm or hot: `level`, `tempC`.
- `plugged_in`: `percent`, and the adapter as macOS reads it at that instant: `adapterWatts`, `adapterVoltageV` (volts, one decimal) and `adapterName`. This first reading can be lower than what the adapter settles on.
- `adapter_settled`, once per plug-in: `watts`, `voltageV`, `name`, `secondsAfterPlug` (time asleep counts), `plugWatts` and `plugVoltageV` (the reading at the instant of the plug-in), `changedSincePlug` (true when the watts differ from that reading, or the volts by half a volt or more) and `settled`. The first battery check at least 10 seconds after the plug-in has to be confirmed by the next one, 8 seconds later. If no two checks in a row agree within 30 seconds, the latest reading is written with `settled` false. If the Mac sleeps in between, the wait starts again when it wakes; if it sleeps a second time, the next reading is written with `settled` false. A `secondsAfterPlug` well above 30 therefore means the Mac slept, and the adapter may have been swapped meanwhile. Nothing is written when the adapter is unplugged first, when macOS reports neither watts nor volts for it, or when Zest starts on power. A replug within a minute of the last `plugged_in` line has no `plugged_in` line of its own, but it does have this one.
- `power_source_changed`, when the adapter's watts, volts (by half a volt or more) or name change while the Mac stays on power and the new values hold for two battery checks, 8 seconds apart (a second change within a minute is written once the minute is over, if it still holds): `fromWatts`, `toWatts`, `fromVoltageV`, `toVoltageV`, `fromName`, `toName`, `percent`. After a plug-in, changes are counted from the `adapter_settled` reading.

An adapter value macOS does not report is left out (`adapterWatts` can be null), and never counts as a change.

The bands are warm from 35 C and hot from 40 C; a band ends 2 C below its threshold. To change them, set `"eventLog": {"tempWarmC": 35, "tempHotC": 40}` in `config.json`. Both must be 25 to 60 with hot above warm, or Zest uses the defaults. Zest reads the file at launch and writes it again when it quits, so edit it while Zest is stopped.

**Widget panels are off by default.** The four extra Command Center sections (two account panels, System Vitals, Claude Code) only appear after you point Zest at a folder of panel scripts in Settings > General > Widget panels. Until then Zest never runs a script, and the menu bar readout picker that depends on them is hidden. Even when configured, a panel script runs only while the Command Center is open (or, for the account panels, while the menu bar readout uses it), so panels cost nothing in the background. To build that folder: copy `panels/panels.example.json` to `panels/panels.local.json` (gitignored, machine-specific), edit the widget paths to match your own Übersicht setup, run `panels/extract-panels.py`, then choose the `panels/` folder in Settings. The scripts run under your account exactly as extracted; Zest never rewrites them.

## Permissions and flags

Each of these is off until granted, and each is a deliberate choice.

- **Low Power Mode toggle and true per-app powermetrics energy need root.** The toggle runs through the `zest-smc` helper, and powermetrics runs through `sudo` directly; both rely on the validated `sudoers` entry that install-helper.sh writes, granting passwordless invocation of four fixed commands: the helper's `probe`, `lowpowermode 0` and `lowpowermode 1`, and `powermetrics` with one argument vector. Until that entry exists, the app never calls it. If the helper predates v3.1 (its entry allowed any arguments), the Charge Limit card in the Command Center says so and asks for a re-install. Review `zest-smc/install-helper.sh` before running it.
- **Charge limit is deferred to the macOS 80 percent setting,** the safest option. Zest never writes charge state, and since v3.1 the helper has no command that could (the `limit-set` experiment is gone).

## Uninstall

With Homebrew, `brew uninstall --cask zest` quits Zest, removes the app, and boots out and deletes the `com.zest.app` LaunchAgent if you installed one; `--zap` also removes the settings and history folder. brew upgrade and reinstall also remove the LaunchAgent; if you use it, run `bash scripts/install-launchagent.sh` again afterwards. Otherwise:

1. Quit Zest and delete `Zest.app` (`/Applications` for the release download, `~/Applications` for `build.sh install`).
2. If you installed the LaunchAgent: `bash scripts/uninstall-launchagent.sh` (otherwise a KeepAlive job would keep relaunching a missing app).
3. If you installed the root helper: `sudo bash zest-smc/uninstall-helper.sh` removes the sudoers entry and the helper.
4. App data (config, battery history, energy samples, alert history, exports) is in `~/Library/Application Support/Zest`; delete it if you want a clean slate. If you turned on the event log, also delete `zest-events.jsonl` from the folder you chose.

## Project structure

```
Sources/Zest/       app: menu bar, alerts, battery, energy, devices, data (event log, exports), UI
Tests/ZestTests/    unit tests (swift test); CI runs them plus a release build
zest-smc/           privileged helper, its installer, and test-helper.sh
scripts/            LaunchAgent installer and uninstaller, release path check and its test
panels/             widget extraction (generated pipelines are gitignored)
design/             brand assets, tokens, BRAND.md
docs/               screenshots and engineering notes (2026-10-29 render loop and battery keys)
build.sh            build, assemble, sign; `install` copies to ~/Applications
notarize.sh         notarize, staple and zip a release build
```

## Privacy

Everything is local. No accounts, no telemetry, no license server. The only network use is, if you enable the digest feature, a request to LM Studio on localhost. The optional root helper grants passwordless `sudo` for four fixed commands; see Permissions and flags above for exactly what that means. The optional widget panels run scripts you extracted from your own Übersicht widgets; whatever those scripts do (some widgets check the network) is theirs, and Zest runs none of them until you choose a folder in Settings. The optional event log writes a plain text file to a folder you choose and nowhere else.

## License

MIT for the source code; see [LICENSE](LICENSE). The name, logos, icons and other brand assets are not covered; see [TRADEMARKS.md](TRADEMARKS.md).

## Author

Built by Shashank Karpal.

> Designed and built with Claude (Anthropic).
