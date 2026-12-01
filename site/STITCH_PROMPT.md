# Google Stitch prompt: Bezel launch site

Paste the block below into [Google Stitch](https://stitch.withgoogle.com) (Web, desktop) to model or iterate on the design. The hand-built version lives in this folder (`index.html`, `styles.css`, `main.js`).

---

Design a single-page launch website for **Bezel**, a free, open-source macOS utility that turns the MacBook camera notch into an interactive "Dynamic Island" for music, files and timers.

**Visual style**
- Strictly minimalist black and white. Pure black (#000000) background, white (#FFFFFF) text, greys only for secondary text (#8C8C8C) and hairline borders (#1E1E1E). No other colors anywhere.
- Typography: SF Pro Display / Inter, bold headings with tight negative letter-spacing, generous whitespace.
- Pill-shaped buttons: primary is solid white with black text; secondary is a transparent outline.
- Rounded cards (24px radius) with 1px dark borders on a near-black (#0A0A0A) surface.

**Logo**
- A white capital letter "B" in a bold geometric sans on a black rounded square (app-icon style), with a very subtle dark-grey outline so it reads on the black page.

**Sections, top to bottom**
1. **Sticky nav:** logo and "Bezel" wordmark on the left; Features, Performance, GitHub links and a small white "Download" pill on the right. Translucent black with blur.
2. **Hero (centered):** small uppercase eyebrow "For MacBooks with a notch — and without"; giant two-line headline "Your notch, finally useful."; grey subheading "Bezel turns the camera notch into a live, interactive island. Music, files and timers, right where your eyes already are."; buttons "Download for macOS" (white, Apple logo) and "View source" (outline); fine print "Free & open source · macOS 14 Sonoma or later · Apple silicon".
3. **Hero visual:** a large, dark MacBook screen mockup seen straight on, with a menu bar (Finder, File, Edit, View…; clock "Tue 9:41") and the black notch at top center. The notch is shown **expanded downward into a black rounded panel** displaying a now-playing card: monochrome album art, "Midnight Drive / Monochrome", a white progress bar, play controls and small equalizer bars. A white mouse cursor hovers on it. Caption below: "Hover to peek. Click to expand."
4. **Features:** heading "Three things, done well." Three cards, each with a small black notch-pill illustration at the top: **Now Playing** (album art + equalizer bars), **File Shelf** (two document icons + a dashed empty slot), **System HUD** (lightning bolt, "82%", timer "4:59"). Below them, a two-column list of hairline-separated points: "Never steals focus", "Clicks pass through", "Every Space", "No notch? No problem", "Starts with your Mac", "One-drag install".
5. **Performance:** heading "Light enough to forget." Three big stats in one bordered row: "19 MB — memory at steady state", "0.9 % — CPU while running", "0 leaks — growth over time". Fine print about the benchmark.
6. **Download:** the logo large and centered, heading "Get Bezel.", subheading "Free, open source, and under a megabyte.", buttons "Download Bezel.dmg" and "Build from source", then three numbered step cards: open the DMG and drag Bezel onto Applications; launch it (choose "Open Anyway" in Privacy & Security if macOS blocks it); Bezel now starts at login on its own.
7. **Footer:** small logo, "Not affiliated with Apple.", GitHub link.

**Motion (describe in the design notes)**
- The hero notch loops through a story: idle black notch → cursor hovers and it widens into a peek pill (album art + equalizer) → click and it springs down into the expanded now-playing panel → it tucks back in → a "⚡ 82%" charging pill appears → a file is dragged from the desktop onto the notch, which opens a shelf and the file drops in.
- Spring easing with slight overshoot on every island resize. Text and cards fade up with a light blur on scroll. Stats count up when visible.
