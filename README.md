# Bezel

A native macOS menu-bar utility that turns the MacBook notch into an interactive "Dynamic Island".

- **Idle**: pure black, same size as the hardware notch (on displays without a notch, a 180×32 pt pill at the top center).
- **Peek**: hovering, music playing, a running timer or a pill notification widens the island to show album art and an animated equalizer (or charging/timer status).
- **Expanded**: click the island, or drag files toward it, to open a 380 pt wide panel that reaches 160 pt below the notch, with three tabs:
  - **Now Playing**: Apple Music / Spotify track info, artwork, play/pause, previous/next and a progress bar you can drag to seek.
  - **Shelf**: drop files to hold them temporarily, drag them back out, AirDrop them in one click or share via the system picker.
  - **System**: battery gauge and a countdown timer. Plugging in the charger shows a brief "charging" pill.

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
- No Accessibility permission is needed: Bezel only watches mouse movement and clicks, never keystrokes.

## Setting it up as an Xcode project

1. *File › New › Project › macOS › App* (Interface: SwiftUI, Language: Swift). Delete the generated `App`/`ContentView` files.
2. Add every file in `Sources/Bezel/` to the target. `AppDelegate.swift` contains the `@main` entry point.
3. **Info** tab (or `Info.plist`):
   - `Application is agent (UIElement)` → `YES` (`LSUIElement`), so there's no Dock icon.
   - `Privacy - AppleEvents Sending Usage Description` (`NSAppleEventsUsageDescription`) → e.g. *"Bezel controls Apple Music and Spotify to show what's playing."*
4. **Signing & Capabilities**:
   - **Remove App Sandbox**. Sending Apple Events to other apps and watching global mouse events don't work inside the sandbox (or set `com.apple.security.app-sandbox` to `NO`, as in `Resources/Bezel.entitlements`).
   - **Hardened Runtime** → tick **Apple Events** (`com.apple.security.automation.apple-events`).
5. **Build Settings**: Deployment target macOS 14.0.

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
| `NotchViewModel.swift` | idle / peek / expanded state machine, spring animation, collapse debounce, pills |
| `NotchContainerView.swift` | `RoundedCornerShape`, peek and expanded SwiftUI layouts, tab switcher |
| `MediaPlayerModule.swift` | ScriptingBridge polling + distributed notifications, artwork, transport, scrubber, equalizer |
| `FileShelfModule.swift` | Shelf store, QuickLook thumbnails, drag-out, AirDrop, `NSSharingServicePicker` |
| `SystemHUDModule.swift` | IOKit battery monitor, countdown timer, HUD views |

**Click-through:** the panel is a fixed, transparent window big enough for the expanded island. A pointer monitor sets `ignoresMouseEvents` to `false` only while the cursor is over the island's current shape, and `hitTest` rejects points outside it. Menu-bar items next to the notch therefore stay clickable.

**`@State` note:** recent SDKs implement `@State` as a macro whose compiler plugin ships only with Xcode. To keep the package buildable with the Command Line Tools alone, the two views that need local state declare explicit `State<…>` storage instead.
