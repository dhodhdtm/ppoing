# Bloop

![Bloop — Instant macOS AI HUD](assets/Bloop-cover.png)

**Pop a question from anywhere on macOS in 0.1s — and press `Esc` to jump right back to work.**

A tiny, native Swift 6 macOS AI HUD (`< 1 MB` DMG, `~20 MB` RAM) inspired by the effortless feel of a thought bubble popping up while you work.

## Highlights
- **Ultra-Clean Native HUD**: Pure Swift 6 / AppKit glass pill bar. Zero clutter, zero toolbars, zero Electron bloat.
- **Instant Streaming (~0.4s TTFT)**: Disables unnecessary thinking overhead on Gemini 2.5 Flash so 3–5 line answers start streaming immediately.
- **No Monthly AI Subscription Required**: Connects directly to your free **Google Gemini API** tier (no credit card required — built-in 30-second setup).
- **100% Private & Local-First**: API key stays securely in **macOS Keychain**. Zero telemetry, zero tracking, zero middleman server.
- **Permission-Free Global Hotkey (`⌥Space`)**: Uses Carbon `RegisterEventHotKey` with automatic conflict detection.

## Download
- Support indie development on **[Gumroad (Pay What You Want — $0+)](https://dhodhdtm.gumroad.com/l/bloop)**
- Or grab the latest `.dmg` from **[GitHub Releases](https://github.com/dhodhdtm/bloop/releases/latest)**

### Installation (macOS 14.0+, Apple Silicon)
1. Open `Bloop-v1.0.1-arm64.dmg` and drag `Bloop.app` into `/Applications`.
2. On first launch (unnotarized indie build), if macOS Gatekeeper blocks opening, run once in Terminal:
   ```bash
   xattr -cr /Applications/Bloop.app
   ```
3. Launch `Bloop.app` and follow the 30-second free [Google AI Studio](https://aistudio.google.com/apikey) API key setup.

## Build from Source
```bash
./build.sh --test
./build.sh --install
open /Applications/Bloop.app
```

## License
MIT
