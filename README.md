# QuickAsk

![QuickAsk macOS Spotlight AI HUD](assets/QuickAsk-cover.png)


**Ask any concept from anywhere on macOS in 0.1s — just like Spotlight.**

A lightweight, native Swift 6 macOS Spotlight-style HUD for instant concept Q&A. Press `⌥Space`, ask your question, read a concise 3–5 line explanation, and press `Esc` to return straight to your work.

## Highlights
- **Pure macOS Spotlight UX**: Native Swift 6 / AppKit (~20 MB RAM, < 1 MB DMG). Zero clutter, zero Electron bloat.
- **No Monthly AI Subscription Required**: Connects directly to the free **Google Gemini API** tier (no credit card required — 30-second built-in setup).
- **100% Private & Local-First**: API key is stored securely in **macOS Keychain**. No telemetry, no middleman server.
- **Permission-Free Global Hotkey (`⌥Space`)**: Uses Carbon `RegisterEventHotKey` (no Accessibility permission required, with conflict detection).
- **Keyboard-First**: `Enter` send, `Esc` cancel/dismiss, `↑`/`↓` prompt history, `⌘⇧C` copy latest answer, `⌘K` new conversation, `⌘,` settings.

## Download
- Support indie development on **[Gumroad (Pay What You Want — $0+)](https://dhodhdtm.gumroad.com/l/quickask)**
- Grab the latest `.dmg` from **[GitHub Releases](https://github.com/dhodhdtm/quickask/releases/latest)**.

### Installation (macOS 14.0+, Apple Silicon)
1. Open `QuickAsk-v1.0.0-arm64.dmg` and drag `QuickAsk.app` into `/Applications`.
2. On first launch (unnotarized indie build), if macOS Gatekeeper blocks opening, run once in Terminal:
   ```bash
   xattr -cr /Applications/QuickAsk.app
   ```
3. Launch `QuickAsk.app` and follow the 30-second free [Google AI Studio](https://aistudio.google.com/apikey) API key setup.

## Build from Source
```bash
./build.sh --test
./build.sh --install
open /Applications/QuickAsk.app
```

## License
MIT
