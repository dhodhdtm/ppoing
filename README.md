# Ppoing

![Ppoing — Instant macOS AI HUD](assets/Ppoing-cover.png)

**Pop a question from anywhere on macOS in 0.1s — and press `Esc` to jump right back to work.**

A tiny, native Swift 6 macOS AI thought bubble (`< 1 MB` DMG, `~20 MB` RAM). Press `⌥Space`, ask any concept, read a concise 3–5 line streaming answer, and press `Esc` to vanish.

## Highlights
- **Pure Native macOS HUD**: Crisp frosted-glass pill bar. Zero clutter, zero toolbars, zero Electron bloat.
- **Instant Streaming**: Answers start streaming in about a second.
- **Bring Your Own AI — four engines**:
  - **Google Gemini API** (default for new installs): free tier, no credit card — built-in 30-second key setup (`gemini-3.1-flash-lite` / `3.8-flash` / `4-hydrogen`).
  - **Claude Code**, **Antigravity (`agy`)** or **Codex** CLI: if one is already signed in on your Mac, Ppoing uses it directly — no API key at all.
- **Automatic Fallback**: With a CLI engine, when one hits its usage limit Ppoing answers through the next signed-in CLI (Claude Code → AGY → Codex) and tells you which one answered.
- **No Middleman Server**: Questions go directly from your Mac to the provider you pick (Google, Anthropic or OpenAI) under your own key or login. Your Gemini key stays in **macOS Keychain**. Zero telemetry, zero tracking. The provider's terms apply to what you send — avoid entering sensitive data.
- **Permission-Free Global Hotkey (`⌥Space`)**: Uses Carbon `RegisterEventHotKey` with automatic conflict detection.

## Download
- **Try on Windows / Mobile / Any Browser (PWA)**: **[https://dhodhdtm.github.io/ppoing/](https://dhodhdtm.github.io/ppoing/)**
- Support indie development on **[Gumroad (Pay What You Want — $0+)](https://dhodhdtm.gumroad.com/l/ppoing)**
- Or grab the latest `.dmg` from **[GitHub Releases](https://github.com/dhodhdtm/ppoing/releases/latest)**

### Installation (macOS 14.0+, Apple Silicon)
1. Open `Ppoing-v1.0.6-arm64.dmg` and drag `Ppoing.app` into `/Applications`.
2. On first launch (unnotarized indie build), if macOS Gatekeeper blocks opening, run once in Terminal:
   ```bash
   xattr -cr /Applications/Ppoing.app
   ```
3. Launch `Ppoing.app` and follow the 30-second free [Google AI Studio](https://aistudio.google.com/apikey) API key setup — or pick Claude Code / AGY / Codex in Settings (`⌘,`) if one is installed.

## Build from Source
```bash
./build.sh --test
./build.sh --install
open /Applications/Ppoing.app
```

## License
MIT
