# Arch

A lightweight macOS-native Arc-inspired browser built with **Swift + SwiftUI + AppKit + WebKit (`WKWebView`)** using SwiftPM.

## Features (MVP)

- **Arc-style UI & Vertical Sidebar**
  - Frameless full-bleed window themed with each Space's gradient color
  - Collapsible vertical sidebar (`⌘S`) with Favorites grid, Pinned tabs, and Today tabs (`Clear` button included)
  - Live background tabs (switching tabs keeps WebViews alive without reloading)
- **Spaces with Profile Isolation**
  - Each Space uses its own `WKWebsiteDataStore(forIdentifier:)`, isolating cookies, sessions, and storage across Spaces
- **Command Bar (`⌘T` / `⌘L`)**
  - Jump to open tabs across Spaces, open URLs, search Google, or type `>` to run built-in commands
- **Built-in Ad Blocker (uBlock-inspired)**
  - Native WebKit `WKContentRuleList` engine blocking major ad networks & trackers + cosmetic element hiding
  - Per-site pause/resume toggle
  - Custom uBlock/ABP-style filters (`||domain.com^`, `##.selector`, `domain.com##.selector`)
- **Built-in Forced Dark Mode (Dark Reader-inspired)**
  - Real-time live updates (no reload needed) for Brightness, Contrast, Sepia, Grayscale, Dynamic/Filter strategy, and Custom CSS
  - Global + per-site overrides

## Build & Run

Run directly with SwiftPM:

```bash
swift run
```

Run self-verification tests (including live WebKit `WKContentRuleList` compilation):

```bash
swift test
```

Package as a standalone `dist/Arch.app` bundle:

```bash
./scripts/bundle_app.sh
open dist/Arch.app
```

## Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘,` | Open Settings (Font Size, UI Size, Favorites Columns) |
| `⌘T` | Open Command Bar (New Tab) |
| `⌘L` | Open Command Bar (Edit Current URL) |
| `⌘D` | Pin / Unpin Active Tab (Pinned Shelf) |
| `⌘⇧F` | New Folder |
| `⌘W` | Close Today Tab / Sleep Pinned Tab |
| `⌘S` | Toggle Vertical Sidebar |
| `⌘Y` | Toggle History Slide Drawer |
| `⌘R` | Reload / Stop |
| `⌘+` / `⌘-` / `⌘0` | Zoom In / Zoom Out / Reset Page Zoom |
| `⌘[` / `⌘]` | Back / Forward |
| `⌘⌥↑` / `⌘⌥↓` | Previous / Next Tab |
| `⌘⌥←` / `⌘⌥→` | Previous / Next Space |
| `⌘⇧K` | Clear Today Tabs |
| `⌘⇧C` | Copy Current URL |
| `⌘⇧O` | Open Current Page in Safari (DRM Handoff) |
| `⌘⇧D` | Quick Toggle Forced Dark Mode |
| `⌘⇧B` | Toggle Ad Blocker on Current Site |
| `⌘⇧T` | Translate Current Page On-Device / Show Original |
| `⌘1`–`⌘9` | Switch Tab in Current Space |
| `⌃1`–`⌃9` | Switch Space |
