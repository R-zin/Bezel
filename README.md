<p align="center">
  <img src="site/assets/logo.svg" width="96" height="96" alt="Bezel logo">
</p>

<h1 align="center">Bezel</h1>

<p align="center">
  <b>Your notch, finally useful.</b><br>
  A native Dynamic Island for the MacBook notch: music, files, meetings and focus, right where your eyes already are.
</p>

<p align="center">
  <a href="https://github.com/R-zin/Bezel/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/R-zin/Bezel?style=flat-square&color=000000&labelColor=000000&logo=github&logoColor=white"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift 5.9+" src="https://img.shields.io/badge/Swift-5.9%2B-000000?style=flat-square&logo=swift&logoColor=white">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-native-000000?style=flat-square">
  <img alt="19 MB memory" src="https://img.shields.io/badge/memory-19%20MB-000000?style=flat-square">
  <img alt="Under 1% CPU" src="https://img.shields.io/badge/CPU-%3C1%25-000000?style=flat-square">
</p>

<p align="center">
  <a href="https://github.com/R-zin/Bezel/releases/latest/download/Bezel.dmg">
    <img src="docs/assets/download-button.svg" width="264" height="56" alt="Download Bezel for macOS">
  </a>
</p>

<p align="center">
  <img src="docs/assets/hero.svg" width="720" alt="Animation of the Bezel island peeking and expanding from the MacBook notch">
</p>

<p align="center">
  <a href="#-features">Features</a> ·
  <a href="#-install">Install</a> ·
  <a href="#-build-from-source">Build</a> ·
  <a href="#-how-it-works">How it works</a> ·
  <a href="#-faq">FAQ</a>
</p>

---

## ✨ Features

<table>
  <tr>
    <td width="33%" valign="top">
      <h3>🎵 Now Playing</h3>
      Track, artwork and a live equalizer from <b>Apple Music</b> or <b>Spotify</b>. Play, pause, skip and scrub without leaving your app.
    </td>
    <td width="33%" valign="top">
      <h3>🗂️ File Shelf</h3>
      Drag files onto the notch, then drag them out, <b>AirDrop</b> or share them. Quick actions copy text from images (<b>OCR</b>), <b>zip</b> everything or make a <b>PDF</b>.
    </td>
    <td width="33%" valign="top">
      <h3>📋 Clipboard</h3>
      The last 8 things you copied: text, links, files, hex colors and images. Items marked concealed by password managers are never recorded.
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <h3>📅 Up Next</h3>
      Meetings in the next hour with a live countdown and one-click <b>Join</b> for Zoom, Google Meet, Teams and Webex.
    </td>
    <td width="33%" valign="top">
      <h3>🎛️ System</h3>
      Mic and camera status with <b>Mute Mic</b>, volume and brightness, CPU and network sparklines, and battery.
    </td>
    <td width="33%" valign="top">
      <h3>🍅 Focus</h3>
      A <b>Pomodoro</b> timer (25 min focus, 5 min break, auto-advancing) with a progress ring.
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <h3>🔀 GitHub</h3>
      New pull requests, review requests and <b>CI results</b> for the repos you choose. A ring like GitHub's tracks checks for the latest PR or push: green passed, red failed, yellow running, gray skipped. Click a row to open it in your browser. Optional; sign in from <b>Settings…</b> in the menu bar.
    </td>
  </tr>
</table>

**Scroll shortcuts:** scroll over the island to change the volume; hold ⌥ for the built-in display's brightness (without a controllable backlight, ⌥-scroll scrubs the track).

### Three states, one spring

| State | When | What you see |
| :-- | :-- | :-- |
| **Idle** | Nothing happening | Pure `#000000`, exactly the size of the hardware notch, so it's invisible |
| **Peek** | Hover, scroll, music, focus timer, a meeting within 5 minutes, mic/camera in use, charger plugged in, new GitHub activity | The island widens into "wings" showing art, countdowns, levels or indicators. Click to open the matching tab |
| **Expanded** | Click, or drag files toward the notch | A 380 pt panel with seven tabs: Now Playing, Shelf, Clipboard, Up Next, System, Focus and GitHub |

Every resize uses the same spring (`response: 0.35, dampingFraction: 0.78`).

### Built to stay out of your way

- 🫥 **Never steals focus.** The island is a non-activating panel, so clicking it keeps your current app in front.
- 🖱️ **Clicks pass through.** Menu-bar items beside the notch stay clickable; only the black shape takes the mouse.
- 🪟 **Every Space.** Works across desktops and full-screen apps.
- 🖥️ **No notch? No problem.** External displays get a tidy 180 × 32 pt pill instead.
- 🚀 **Starts with your Mac.** Asks once whether to launch at login; change it any time from the menu bar.

## 📦 Install

1. **[Download `Bezel.dmg`](https://github.com/R-zin/Bezel/releases/latest/download/Bezel.dmg)**, open it and drag **Bezel** onto **Applications**.
2. Launch Bezel from Applications.
3. Choose whether Bezel should **start at login**, then look for the capsule icon in the menu bar.

<details>
<summary><b>macOS says it can't open Bezel?</b></summary>
<br>

Bezel isn't notarized yet, so Gatekeeper blocks it the first time. Open **System Settings › Privacy & Security**, scroll to the message about Bezel and click **Open Anyway**. You only need to do this once.
</details>

<details>
<summary><b>Turning off launch at login</b></summary>
<br>

Click the capsule icon in the menu bar and untick **Launch at Login**. Bezel only asks once. Copies run from the disk image or a build folder never ask.
</details>

## 🔐 Permissions

| Permission | Why | When it's asked |
| :-- | :-- | :-- |
| **Automation** (Music, Spotify) | Read what's playing and send play/pause/skip/seek | The first time a player is running |
| **Login item** | Start Bezel when you log in | Asked once on first launch from Applications |
| **Calendars** (optional) | Show your next meeting | When you click **Allow Calendar Access** |
| **Notifications** (optional) | Alert you to new PRs, review requests and CI failures | When you first turn on a “Notify on…” setting |
| **GitHub** (optional) | `notifications` scope; `repo` only if you include private repositories (GitHub has no read-only version of it) | When you sign in from Settings |
| ~~Microphone, camera~~ | *Not needed*: Bezel only reads whether another app is using them and toggles input mute | Never |
| ~~Accessibility~~ | *Not needed*: Bezel only watches mouse movement and clicks, never keystrokes | Never |

Bezel only talks to players that are **already running**, so it never launches Music or Spotify by itself.

## ⚡ Performance

Measured on an Apple-silicon MacBook with Spotify open, two-minute benchmark:

| Metric | Value |
| :-- | --: |
| Memory (steady state) | **19 MB** |
| CPU while running | **~0.9 %** |
| Memory growth over time | **0 MB** |
| Leaks | **0** |
| App size | **< 1 MB** (DMG: 248 KB) |

<details>
<summary><b>How it stays this light</b></summary>
<br>

- Music and Spotify are read through **ScriptingBridge** instead of compiling AppleScript every poll. That avoids an XProtect scan per call and ~13 MB of resident scan rules.
- Track metadata is cached per track; a poll reads only state, track ID and position.
- Player **notifications** drive instant updates; the fallback poll runs every 5 s and the progress bar interpolates in between.
- The battery monitor is event-driven via IOKit, with no polling.
</details>

## 🛠 Build from source

Works with just the **Command Line Tools** (no Xcode needed):

```bash
git clone https://github.com/R-zin/Bezel.git && cd Bezel

./scripts/build-app.sh      # release build → build/Bezel.app (ad-hoc signed)
open build/Bezel.app

./scripts/make-dmg.sh       # build/Bezel.dmg: app + Applications shortcut
```

**GitHub sign-in** needs an OAuth App client ID: register one, enable **Device Flow**, and paste the ID into `Sources/Bezel/GitHubConfig.swift` (steps are in the file). It never needs a client secret.

To publish a release, attach `build/Bezel.dmg` to a GitHub release (the website and the button above link to `releases/latest/download/Bezel.dmg`).

<details>
<summary><b>Setting it up as an Xcode project</b></summary>
<br>

1. *File › New › Project › macOS › App* (SwiftUI, Swift). Delete the generated `App`/`ContentView` files.
2. Add every file in `Sources/Bezel/` to the target. `AppDelegate.swift` holds the `@main` entry point.
3. **Info** tab:
   - `Application is agent (UIElement)` → `YES` (`LSUIElement`): no Dock icon.
   - `Privacy - AppleEvents Sending Usage Description` (`NSAppleEventsUsageDescription`) → e.g. *"Bezel controls Apple Music and Spotify to show what's playing."*
   - `Privacy - Calendars Full Access Usage Description` (`NSCalendarsFullAccessUsageDescription`) and `Privacy - Calendars Usage Description` (`NSCalendarsUsageDescription`) → e.g. *"Bezel shows your next meeting with a one-click Join button."*
4. **Signing & Capabilities**:
   - **Remove App Sandbox.** Apple Events to other apps and global mouse monitoring don't work inside it (`com.apple.security.app-sandbox` = `NO`, as in `Resources/Bezel.entitlements`).
   - **Hardened Runtime** → tick **Apple Events** (`com.apple.security.automation.apple-events`) and **Calendar** (`com.apple.security.personal-information.calendars`).
5. **Build Settings**: deployment target macOS 14.0.
</details>

<details>
<summary><b>Why <code>@State</code> looks different in a couple of views</b></summary>
<br>

Recent SDKs implement `@State` as a macro whose compiler plugin ships only with Xcode. To keep the package buildable with the Command Line Tools alone, the two views that need local state declare explicit `State<…>` storage instead.
</details>

## 🧪 Tests

```bash
swift test
```

With only the Command Line Tools installed, add `-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`.

## 🧭 How it works

```mermaid
flowchart LR
    AD["AppDelegate<br/>status item · event monitors"] --> P["NotchPanel<br/>borderless · non-activating"]
    P --> HV["NotchHostingView<br/>hit-test · hover · drop"]
    HV --> CV["NotchContainerView<br/>SwiftUI island"]
    G["NotchGeometry<br/>notch size · frames"] --> VM
    VM["NotchViewModel<br/>idle · peek · expanded"] --> CV
    VM --> M["MediaController<br/>ScriptingBridge"]
    VM --> S["ShelfStore<br/>QuickLook · AirDrop"]
    VM --> B["BatteryMonitor<br/>IOKit"]
    VM --> T["FocusTimer"]
    VM --> C["Clipboard · Calendar · Privacy<br/>System controls · Drop actions"]
    L["LaunchAtLogin<br/>SMAppService"] -.-> AD
```

**Click-through:** the panel is a fixed, transparent window big enough for the expanded island. A pointer monitor sets `ignoresMouseEvents = false` only while the cursor is over the island's current shape, and `hitTest` rejects everything outside it.

<details>
<summary><b>File-by-file</b></summary>
<br>

| File | Responsibility |
| --- | --- |
| `LaunchAtLogin.swift` | Registers/unregisters the `SMAppService` login item; asks once when installed in Applications |
| `AppDelegate.swift` | Entry point, status item (incl. Launch at Login toggle), global/local `NSEvent` monitors (hover, outside click, file-drag detection), toggles click-through |
| `NotchPanel.swift` | `NotchPanel` (borderless, non-activating, `.mainMenu + 3`, all Spaces) and `NotchHostingView` (hit-testing, `NSTrackingArea`, `NSDraggingDestination`) |
| `NotchGeometry.swift` | Notch detection via `safeAreaInsets` + auxiliary top areas, fallback pill, per-state sizes and screen rects |
| `NotchViewModel.swift` | idle / peek / expanded state machine, live-activity rules, spring animation, collapse debounce, pills, toasts, scroll shortcuts |
| `NotchContainerView.swift` | `RoundedCornerShape`, peek wings (priority order) and expanded layout, tab switcher, toast/level overlays |
| `MediaPlayerModule.swift` | ScriptingBridge polling + distributed notifications, artwork, transport, scrubber, equalizer |
| `FileShelfModule.swift` | Shelf store, QuickLook thumbnails, drag-out, AirDrop, `NSSharingServicePicker` |
| `SystemHUDModule.swift` | IOKit battery monitor and battery symbol |
| `PrivacyMonitorModule.swift` | CoreAudio / CoreMediaIO listeners for mic & camera activity, input mute toggle (falls back to input volume), indicator views |
| `ClipboardShelfModule.swift` | `changeCount` polling (0.5 s), last-8 history with type detection, copy-back and drag-out |
| `CalendarMeetingModule.swift` | EventKit upcoming events, meeting-link regex, countdowns, Join, permission fallback UI |
| `DropActionsModule.swift` | Context-aware shelf actions: Vision OCR, `/usr/bin/zip`, PDFKit + TextKit pagination |
| `SystemControlModule.swift` | CoreAudio output volume, DisplayServices brightness, `host_statistics` CPU and `getifaddrs` network sampling (only while the System tab is visible), sparklines |
| `FocusTimerModule.swift` | Pomodoro state machine and ring views |
| `GitHubConfig.swift` | OAuth client ID, scopes and endpoints |
| `GitHubAPI.swift` | REST models, requests, device-flow rules, Keychain token storage, rate-limit backoff |
| `GitHubState.swift` | Which PR/CI events are new, seen IDs, `Application Support/Bezel/github-state.json` |
| `GitHubModule.swift` | Sign-in, polling cycle and the GitHub card |
| `GitHubNotifier.swift` | macOS notifications for GitHub events |
| `SettingsWindow.swift` | Settings window: account, alerts and watched repositories |
</details>

## 🌐 Website

The launch site lives in [`site/`](site/): static HTML, CSS and vanilla JS with no build step. Preview it with `open site/index.html`.

**Deploy on Vercel:** import this repository at [vercel.com/new](https://vercel.com/new) and keep the defaults. The root `vercel.json` skips install/build, serves `site/`, and adds security and caching headers. Every push to `main` redeploys.

## ❓ FAQ

<details>
<summary><b>Does it work on Macs without a notch?</b></summary>
<br>

Yes. On external displays and notch-less Macs, Bezel shows a small 180 × 32 pt pill at the top center of the screen that behaves exactly like the island.
</details>

<details>
<summary><b>Will it launch Music or Spotify on its own?</b></summary>
<br>

No. Bezel checks which players are already running before talking to them.
</details>

<details>
<summary><b>Can I still click menu-bar items next to the notch?</b></summary>
<br>

Yes. Only the visible black island accepts clicks; everything around it passes straight through to the menu bar.
</details>

<details>
<summary><b>How do I quit it?</b></summary>
<br>

Click the capsule icon in the menu bar and choose **Quit Bezel** (⌘Q while the menu is open).
</details>

---

<p align="center">
  <img src="site/assets/logo.svg" width="28" height="28" alt=""><br>
  <sub>Made for the notch. Not affiliated with Apple. MacBook is a trademark of Apple Inc.</sub>
</p>
