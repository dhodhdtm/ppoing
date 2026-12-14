# Ppoing

![Ppoing — Instant macOS AI HUD](assets/Ppoing-cover.png)

**Pop a question from anywhere on macOS in 0.1s — and press `Esc` to jump right back to work.**

A tiny, native Swift 6 macOS AI thought bubble (`< 1 MB` DMG, `~20 MB` RAM). Press `⌥Space`, ask any concept, read a concise 3–5 line streaming answer, and press `Esc` to vanish.

## Highlights
- **Pure Native macOS HUD**: Crisp frosted-glass pill bar. Zero clutter, zero toolbars, zero Electron bloat.
- **Instant Streaming (~0.4s TTFT)**: Disables unnecessary thinking delay on Gemini 2.5 Flash so answers start streaming immediately.
- **No Monthly AI Subscription Required**: Connects directly to your free **Google Gemini API** tier (no credit card required — built-in 30-second setup).
- **100% Private & Local-First**: API key stays securely in **macOS Keychain**. Zero telemetry, zero tracking, zero middleman server.
- **Permission-Free Global Hotkey (`⌥Space`)**: Uses Carbon `RegisterEventHotKey` with automatic conflict detection.

## Download
- **Try on Windows / Mobile / Any Browser (PWA)**: **[https://dhodhdtm.github.io/ppoing/](https://dhodhdtm.github.io/ppoing/)**
- Support indie development on **[Gumroad (Pay What You Want — $0+)](https://dhodhdtm.gumroad.com/l/ppoing)**
- Or grab the latest `.dmg` from **[GitHub Releases](https://github.com/dhodhdtm/ppoing/releases/latest)**

### Installation (macOS 14.0+, Apple Silicon)
1. Open `Ppoing-v1.0.1-arm64.dmg` and drag `Ppoing.app` into `/Applications`.
2. On first launch (unnotarized indie build), if macOS Gatekeeper blocks opening, run once in Terminal:
   ```bash
   xattr -cr /Applications/Ppoing.app
   ```
3. Launch `Ppoing.app` and follow the 30-second free [Google AI Studio](https://aistudio.google.com/apikey) API key setup.

## Build from Source
```bash
./build.sh --test
./build.sh --install
open /Applications/Ppoing.app
```

## License
MIT
