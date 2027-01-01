<div align="center">
  <img src="Resources/AppIcon.png" width="96" height="96" alt="Arch" />
  <h1>Arch</h1>
  <p>A lightweight macOS-native Arc-inspired browser built with Swift, SwiftUI, AppKit, and WebKit</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15.0%2B-000000?logo=apple&logoColor=white" alt="macOS 15.0+" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6.0" />
    <img src="https://img.shields.io/badge/Engine-WebKit-006CFF?logo=safari&logoColor=white" alt="WebKit" />
    <img src="https://img.shields.io/badge/Package%20Manager-SwiftPM-F05138?logo=swift&logoColor=white" alt="SwiftPM" />
  </p>
  <p>
    <a href="README.md">日本語</a> | <strong>English</strong> | <a href="README.zh.md">中文</a>
  </p>
</div>

---

Arch is a native macOS browser that pairs an Arc-inspired workflow with WebKit's speed and power efficiency. Without relying on browser extensions, it ships with a built-in ad & tracker blocker, forced dark mode, on-device page translation, Bitwarden integration, and native passkey (WebAuthn) support.

## Features

- **Arc-style UI & Vertical Sidebar**
  - Frameless hidden-title-bar window themed with each Space's gradient color
  - Collapsible vertical sidebar (`⌘S`) featuring a shared Favorites grid, Pinned tabs & folders (`⌘⇧F`), and Today tabs with one-click clear (`⌘⇧K`)
  - Library drawer with History (`⌘Y`), Spaces management (`⌘⇧L`), and Activity Log
  - Drag-and-drop tab & folder organization, live background tabs, and audio-aware tab suspension to save power
- **Split View and Tab Cleanup**
  - Show two tabs side by side (`⌘E`), drag to resize, and switch panes with `⌘⇧E`
  - Slept tabs come back with their back / forward history and scroll position
  - Flow tabs you haven’t viewed for a while move to the history archive (24 hours by default, adjustable or off). Deleting tabs and spaces can be undone
- **Spaces with Profile Isolation**
  - Each Space uses its own `WKWebsiteDataStore(forIdentifier:)`, isolating cookies, login sessions, and storage across Spaces
- **Command Bar (`⌘T` / `⌘L`)**
  - Open URLs, search with suggestions, jump to open tabs across Spaces, or prefix with `>` to run built-in actions
- **Built-in Ad & Tracker Blocker**
  - Native WebKit `WKContentRuleList` engine combined with cosmetic CSS element hiding
  - Bundled build-time converted lists: EasyList, EasyPrivacy, Fanboy Annoyances, and Japanese supplements (`japan-ads` / `japan-trackers`) — totaling 111,396 network block rules, 40,933 global cosmetic selectors, and 27,673 domain-scoped selectors
  - Includes YouTube ad rules, per-site pause/resume (`⌘⇧B`), and custom uBlock/ABP-style filters (`||domain.com^`, `##.selector`, `domain.com##.selector`)
- **Page Colors (Dark / Light)**
  - Dark turns bright surfaces dark and dark text bright, keeping areas that are already dark; Light keeps them bright but softens harsh whites (Dynamic converts colors one by one, leaving vivid colors and photos intact). Auto follows the macOS appearance
  - Real-time live updates (no reload required) for Brightness, Contrast, Sepia, Grayscale, Dynamic/Filter strategy, and Custom CSS
  - Global + per-site overrides and quick toggle (`⌘⇧D`)
- **On-Device Page Translation (`⌘⌥T`)**
  - Powered by Apple's `NaturalLanguage` and `Translation` frameworks — translates visible page text locally on your Mac
  - Supports 10 target languages (Japanese, English, Simplified/Traditional Chinese, Korean, French, German, Spanish, Italian, Portuguese) with instant restore to original text
- **Bitwarden & Passkey (WebAuthn) Integration**
  - Connects to the official Bitwarden CLI (`bw`) for vault search, autofill, and TOTP generation
  - Keychain & Touch ID support plus concealed, auto-expiring clipboard handling (`org.nspasteboard.ConcealedType` / `TransientType`)
  - Native WebAuthn / Passkey support with canonical CBOR encoding via `SwiftCBOR`
- **Everyday Polish & Diagnostics**
  - Find in Page (`⌘F` / `⌘G` / `⌘⇧G`), Back/Forward snapshots, and overlay scrollbars
  - Open current page in Safari for DRM handoff (`⌘⇧O`)
  - Settings window (`⌘,`) with 7 categories: Appearance, Translation, Power, Page Colors, Ad Block, Passwords, and Experimental

## Requirements

- **OS**: macOS 15.0 (Sequoia) or later
- **Toolchain**: Swift 6 (Xcode 16+ or Command Line Tools)
  - On Command Line Tools–only setups, `Package.swift` automatically falls back to the `swift-testing` package
- **Optional**:
  - [Bitwarden CLI](https://bitwarden.com/help/cli/) (`brew install bitwarden-cli`) for password manager and passkey integration
  - [uv](https://docs.astral.sh/uv/) (Python 3.11+) for maintenance and diagnostic scripts

## Build & Run

### Run directly with SwiftPM

```bash
swift run
```

### Package as an `.app` bundle

Build and package `dist/Arch.app`:

```bash
./scripts/bundle_app.sh release
open dist/Arch.app
```

Pass `--install` to install directly to `/Applications/Arch.app`:

```bash
./scripts/bundle_app.sh release --install
```

Set `ARCH_CODESIGN_IDENTITY` to sign with a specific certificate (otherwise ad-hoc signing is used unless an `Arch Local Signing` identity is present).

## Tests

Use the local verification script (`./scripts/verify.sh`) for day-to-day checks. See [docs/local-ci-guide.md](docs/local-ci-guide.md) (Japanese) for the three-tier test layout and CI workflow split (`main` push only on GitHub Actions).

```bash
# Default local check (Pure parallel + Integration serial + Python tests)
./scripts/verify.sh

# Pure unit tests only (fastest loop)
./scripts/verify.sh --unit

# Full suite including heavy bundled AdBlock & YouTube layout audit tests
./scripts/verify.sh --full
```

Direct SwiftPM / pytest invocations:

```bash
swift test
ARCH_SKIP_SLOW_TESTS=1 swift test
uv run pytest
```

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘,` | Open Settings |
| `⌘T` | Open Command Bar (New Tab) |
| `⌘L` | Open Command Bar (Edit Current URL) |
| `⌘D` | Pin / Unpin Active Tab |
| `⌘⇧F` | New Folder |
| `⌘W` | Close Today Tab / Sleep Pinned Tab |
| `⌘S` | Toggle Vertical Sidebar |
| `⌘Y` | Library: Toggle History Drawer |
| `⌘⇧L` | Library: Toggle Spaces Drawer |
| `⌘F` / `⌘G` / `⌘⇧G` | Find in Page / Next / Previous |
| `⌘R` | Reload / Stop |
| `⌘+` (`⌘=`) / `⌘-` / `⌘0` | Zoom In / Zoom Out / Reset Zoom |
| `⌘[` / `⌘]` | Back / Forward |
| `⌘E` / `⌘⇧E` | Open or Close Split View / Move to Other Pane |
| `⌘⌥↑` / `⌘⌥↓` | Previous / Next Tab |
| `⌘⌥←` / `⌘⌥→` | Previous / Next Space |
| `⌘⇧N` | New Space |
| `⌘⇧K` | Clear Today Tabs |
| `⌘⇧C` | Copy Current URL |
| `⌘⇧O` | Open Current Page in Safari (DRM Handoff) |
| `⌘⇧D` | Cycle Page Colors (Off → Auto → Light → Dark) |
| `⌘⇧B` | Toggle Ad Blocker on Current Site |
| `⌘⌥T` | Translate Page On-Device / Show Original |
| `⌘⇧T` | Reopen Closed Tab |
| `⌘1`–`⌘9` | Switch Tab in Current Space |
| `⌃1`–`⌃9` | Switch Space |

## Maintenance Scripts

### Regenerate Bundled Ad Block Lists

Convert upstream lists from [easylist.to](https://easylist.to/) and `scripts/adblock/*.txt` into WebKit JSON resources:

```bash
python3 scripts/convert_adblock_lists.py \
  --source easylist=path/to/easylist.txt \
  --source easyprivacy=path/to/easyprivacy.txt \
  --source annoyances=path/to/fanboy-annoyance.txt \
  --source japan-ads=scripts/adblock/japan-ads.txt \
  --source japan-trackers=scripts/adblock/japan-trackers.txt \
  --out Sources/ArchCore/Resources/AdBlock
```

### Analyze Sleep Battery Drain

Correlate macOS `pmset -g log` sleep drain with Arch's BehaviorLog (JSONL):

```bash
uv run scripts/analyze_battery.py
```

## Project Layout

```text
arch/
├── Sources/
│   ├── Arch/              # Entry point, AppDelegate, menus & shortcuts
│   ├── ArchCore/
│   │   ├── Engine/        # WebKit, AdBlock, Dark Mode, Translation, Bitwarden, WebAuthn
│   │   ├── Models/        # Browser models, URL resolution, extension settings
│   │   ├── Resources/     # Converted AdBlock JSON rule lists & report
│   │   ├── State/         # BrowserStore (state, persistence, power, BehaviorLog)
│   │   └── Views/         # SwiftUI views (sidebar, command bar, settings, drawer)
│   └── ArchObjCBridge/    # Objective-C bridge
├── Tests/ArchCoreTests/   # Unit & WebKit integration tests
├── Resources/             # App icon (AppIcon.icns / AppIcon.png)
├── scripts/               # App bundler, AdBlock converter, battery analyzer
└── Package.swift          # SwiftPM manifest
```
