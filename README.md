# Bezel

A native macOS menu-bar utility that turns the MacBook notch into an interactive "Dynamic Island".

- **Idle**: pure black, same size as the hardware notch (on displays without a notch, a 180×32 pt pill at the top center).
- **Peek**: hovering or a live activity widens the island into two "wings" beside the notch. In priority order it shows: the volume/brightness level while you scroll, a pill notification (charging, focus phase done), a meeting starting within 5 minutes, music (art + equalizer), the focus ring, and orange/green mic/camera dots (click to mute the mic).
- **Expanded**: click the island, or drag files toward it, to open a 380 pt wide panel that reaches 160 pt below the notch, with six tabs (three in each wing):
  - **Now Playing**: Apple Music / Spotify track info, artwork, play/pause, previous/next and a progress bar you can drag to seek.
  - **Shelf**: drop files to hold them, drag them back out, AirDrop or share them. Context-aware quick actions appear for what's on the shelf: **Text** (OCR images with Vision and copy the text), **Zip** (compress everything into one `.zip` that replaces the shelf items) and **PDF** (combine images and text/RTF/HTML files into one paginated PDF).
  - **Clipboard**: the last 8 things you copied (text, links, files, hex colors with swatches, images). Click a card to copy it again or drag it into any app. Items marked concealed by password managers are never recorded.
  - **Up Next**: meetings in the next hour from your calendars, with a live countdown and a **Join** button for Zoom, Google Meet, Teams and Webex links.
  - **System**: mic/camera status with a Mute Mic toggle, volume and brightness sliders, live CPU and network sparklines, and battery.
  - **Focus**: a Pomodoro timer (25 min focus / 5 min break, auto-advancing) with a progress ring.
- **Scroll shortcuts** over the island: scroll up/down to change the output volume; hold ⌥ to change the built-in display's brightness (on displays without a controllable backlight, ⌥-scroll scrubs the current track instead). Horizontal scrolling still moves the shelf and clipboard carousels.

Requires macOS 14+, Swift 5.9+.

## Install

1. Download `Bezel.dmg` from the [latest release](https://github.com/R-zin/Bezel/releases/latest), open it and drag **Bezel** onto **Applications**.
2. Launch Bezel. It isn't notarized, so macOS may block it the first time: open *System Settings › Privacy & Security* and click **Open Anyway**.
3. Bezel registers itself to **start at login** the first time it runs from Applications. Turn that off (or back on) with **Launch at Login** in the menu-bar capsule menu; Bezel remembers if you switch it off. Copies run from the disk image or a build folder never register themselves.

## Build & run (Command Line Tools or Xcode)

```bash
./scripts/build-app.sh          # release build → build/Bezel.app (ad-hoc signed)
open build/Bezel.app

./scripts/make-dmg.sh           # build/Bezel.dmg: Bezel.app + Applications shortcut, compressed
```

To publish a release, attach `build/Bezel.dmg` to a GitHub release. The website's download button points at `releases/latest/download/Bezel.dmg`.

`swift build` alone compiles the binary. The script also wraps it into a proper `.app` bundle using `Resources/Info.plist` and signs it with `Resources/Bezel.entitlements`. Use the status-bar capsule icon to open the island or shelf, clear the shelf, or quit.

## Permissions

- **Automation (Apple Events)**: the first time Bezel reads Music or Spotify, macOS asks for permission. Allow it, or enable it later under *System Settings › Privacy & Security › Automation › Bezel*. Bezel only queries players that are already running, so it never launches them. Ad-hoc signed rebuilds may ask again.
- **Calendars** (optional): only requested when you click **Allow Calendar Access** in the Up Next tab. If you decline, the tab offers a shortcut to *Privacy & Security › Calendars*.
- **No microphone or camera permission** is needed: Bezel only reads whether *another* app is using them and changes the input mute, it never records.
- No Accessibility permission is needed: Bezel only watches mouse movement and clicks, never keystrokes.

## Setting it up as an Xcode project

1. *File › New › Project › macOS › App* (Interface: SwiftUI, Language: Swift). Delete the generated `App`/`ContentView` files.
2. Add every file in `Sources/Bezel/` to the target. `AppDelegate.swift` contains the `@main` entry point.
3. **Info** tab (or `Info.plist`):
   - `Application is agent (UIElement)` → `YES` (`LSUIElement`), so there's no Dock icon.
   - `Privacy - AppleEvents Sending Usage Description` (`NSAppleEventsUsageDescription`) → e.g. *"Bezel controls Apple Music and Spotify to show what's playing."*
   - `Privacy - Calendars Full Access Usage Description` (`NSCalendarsFullAccessUsageDescription`) and `Privacy - Calendars Usage Description` (`NSCalendarsUsageDescription`) → e.g. *"Bezel shows your next meeting with a one-click Join button."*
4. **Signing & Capabilities**:
   - **Remove App Sandbox**. Sending Apple Events to other apps and watching global mouse events don't work inside the sandbox (or set `com.apple.security.app-sandbox` to `NO`, as in `Resources/Bezel.entitlements`).
   - **Hardened Runtime** → tick **Apple Events** (`com.apple.security.automation.apple-events`) and **Calendar** (`com.apple.security.personal-information.calendars`).
5. **Build Settings**: Deployment target macOS 14.0.

## Tests

```bash
swift test
```

Swift Testing suites cover meeting-link parsing and countdowns, hex-color parsing, the Pomodoro state machine, and the drop actions end to end (real Vision OCR on a rendered image, a real `zip` of files and folders, and multi-page PDF generation). The first OCR run on a machine can take a while as Vision loads its model.

## Website

The launch site is a static page in `site/` (HTML, CSS and vanilla JS, no build step). Preview it with `open site/index.html`.

**Deploy on Vercel:** import this repository at [vercel.com/new](https://vercel.com/new) and keep the defaults. The root `vercel.json` tells Vercel to skip install/build and serve `site/`, with security and caching headers. Every push to `main` then redeploys automatically.

## Architecture

| File | Responsibility |
| --- | --- |
| `LaunchAtLogin.swift` | Registers/unregisters the `SMAppService` login item; auto-enables once installed in Applications |
| `AppDelegate.swift` | Entry point, status item (incl. Launch at Login toggle), global/local `NSEvent` monitors (hover, outside click, file-drag detection), toggles click-through |
| `NotchPanel.swift` | `NotchPanel` (borderless, non-activating, `.mainMenu + 3`, all Spaces) and `NotchHostingView` (hit-testing, `NSTrackingArea`, `NSDraggingDestination`) |
| `NotchGeometry.swift` | Notch detection via `safeAreaInsets` + auxiliary top areas, fallback pill, per-state sizes and screen rects |
| `NotchViewModel.swift` | idle / peek / expanded state machine, live-activity rules, spring animation, collapse debounce, pills, toasts, scroll shortcuts |
| `NotchContainerView.swift` | `RoundedCornerShape`, peek wings (priority order) and expanded layout, six-tab switcher, toast/level overlays |
| `MediaPlayerModule.swift` | ScriptingBridge polling + distributed notifications, artwork, transport, scrubber, equalizer |
| `FileShelfModule.swift` | Shelf store, QuickLook thumbnails, drag-out, AirDrop, `NSSharingServicePicker` |
| `SystemHUDModule.swift` | IOKit battery monitor and battery symbol |
| `PrivacyMonitorModule.swift` | CoreAudio / CoreMediaIO listeners for mic & camera activity, input mute toggle (falls back to input volume), indicator views |
| `ClipboardShelfModule.swift` | `changeCount` polling (0.5 s), last-8 history with type detection, copy-back and drag-out |
| `CalendarMeetingModule.swift` | EventKit upcoming events, meeting-link regex, countdowns, Join, permission fallback UI |
| `DropActionsModule.swift` | Context-aware shelf actions: Vision OCR, `/usr/bin/zip`, PDFKit + TextKit pagination |
| `SystemControlModule.swift` | CoreAudio output volume, DisplayServices brightness, `host_statistics` CPU and `getifaddrs` network sampling (only while the System tab is visible), sparklines |
| `FocusTimerModule.swift` | Pomodoro state machine and ring views |

**Click-through:** the panel is a fixed, transparent window big enough for the expanded island. A pointer monitor sets `ignoresMouseEvents` to `false` only while the cursor is over the island's current shape, and `hitTest` rejects points outside it. Menu-bar items next to the notch therefore stay clickable.

**`@State` note:** recent SDKs implement `@State` as a macro whose compiler plugin ships only with Xcode. To keep the package buildable with the Command Line Tools alone, the two views that need local state declare explicit `State<…>` storage instead.
