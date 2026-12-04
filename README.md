<p align="center">
  <img src="assets/readme-header.png" alt="Freesia README header" width="100%">
</p>

# Freesia

Free, open source voice dictation for Windows, macOS and Linux, with an Android app. Speak freely. Write beautifully.

<p>
  <a href="https://github.com/Arash-san/freesia/releases/latest">
    <img alt="Download for Windows" src="https://img.shields.io/badge/Download_for_Windows-Freesia_Setup-8B5CF6?style=for-the-badge">
  </a>
  <a href="https://github.com/Arash-san/freesia/releases">
    <img alt="View releases" src="https://img.shields.io/badge/View_All_Releases-GitHub-EC4899?style=for-the-badge">
  </a>
</p>

[![Release](https://github.com/Arash-san/freesia/actions/workflows/release.yml/badge.svg)](https://github.com/Arash-san/freesia/actions/workflows/release.yml)
[![macOS](https://github.com/Arash-san/freesia/actions/workflows/macos.yml/badge.svg)](https://github.com/Arash-san/freesia/actions/workflows/macos.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

Freesia lives in your tray. Press a shortcut in any app, talk, press it again, and your words are typed where your cursor is. A style decides how the text reads: faithful, casual, a formal email, bullet points, or anything you describe yourself.

Freesia 3 no longer needs a paid API. It can transcribe with a self hosted server, with a model that runs on your own PC, or with Google Gemini if you already have a key.

## Android

Freesia for Android dictates into any app through an accessibility service: focus a text field, tap the floating bloom, speak, and the text lands at your cursor. Choose Freesia Cloud or Gemini in Settings → Speech engine → Configure. Gemini uses your Google AI Studio API key for transcription and formatting. The app keeps every recording until its text is delivered so a failed take can be retried, and updates itself from GitHub. Download `Freesia-Android-<version>.apk` from the newest [android release](https://github.com/Arash-san/freesia/releases?q=android&expanded=true). Details are in [android/README.md](android/README.md).

## iPhone

Freesia for iPhone records what you say, formats it in your style with Freesia Cloud or Gemini, and puts the text on the clipboard for you to paste. iOS does not let an app type into other apps, so there is no floating bloom. "Start dictation" works from the Action Button, Back Tap, Siri and the Shortcuts app. Every recording is kept until its text is delivered, so a failed take can be retried. The app is not on the App Store. Build it with Xcode and your own Apple ID, or sign the `freesia-ios-unsigned` artifact of the [iOS workflow](https://github.com/Arash-san/freesia/actions/workflows/ios.yml) with a sideloading tool. It needs iOS 17 or newer. Details are in [ios/README.md](ios/README.md).

## macOS

Freesia also runs on macOS 11 or newer, on Apple silicon and Intel Macs. The default shortcuts are `⌘⇧Space` for dictation and `⌘⌥⇧Space` for command mode. On first use, macOS asks for two permissions. Allow **Microphone**. Then turn Freesia on under System Settings → Privacy & Security → **Accessibility**, so it can paste into other apps. Without Accessibility the text stays on your clipboard for `⌘V`. The on device engine uses llama.cpp: with Metal on Apple silicon, on the processor on Intel Macs. The disk images are ad-hoc signed and not notarized, so macOS blocks Freesia the first time you open it. On macOS 15 or newer, open System Settings → Privacy & Security and choose **Open Anyway**. On older versions, right-click the app and choose Open. Running `xattr -cr /Applications/Freesia.app` in Terminal works on all of them. Automatic updates are off on macOS, so install a newer disk image by hand. After each new version, turn Accessibility off and on again for Freesia, because macOS treats it as a new app.

Every desktop release after 3.1.1 includes two disk images: `Freesia-<version>-mac-arm64.dmg` for Apple silicon and `Freesia-<version>-mac-x64.dmg` for Intel. Until that release is out, take them from the `freesia-macos` artifact of the newest [macOS workflow](https://github.com/Arash-san/freesia/actions/workflows/macos.yml) run on `main`, or build them on a Mac with `npm run package:mac`. The workflow builds both images for every desktop change, checks their signature, and starts the packaged app. A release is published only when that passes.

## Linux

Freesia runs on Linux on 64-bit Intel and AMD processors. It was built and tested on Arch Linux with Hyprland (Omarchy); other desktops have had less testing.

On Arch, build and install the package from a checkout:

```bash
npm run package:arch
sudo pacman -U dist/freesia-*.pkg.tar.zst
```

On other distributions, `npm run package:linux` builds an AppImage and a `tar.gz`.

A Wayland app cannot grab keys or type into another window by itself, so Freesia asks the desktop. On Hyprland it registers its two shortcuts as binds while it runs, pastes through Hyprland, and uses Ctrl+Shift+V in terminals. Nothing is written to your Hyprland config. Install `wl-clipboard` so Freesia can use the clipboard from the background. On other Wayland desktops Freesia asks the desktop portal for its shortcuts and pastes with `wtype`; if your desktop has no such portal, bind a key to `freesia --dictate` (and `freesia --command`, `freesia --cancel`) in its settings. On X11 it uses `xdotool`.

Sign-in tokens and keys are encrypted with the Secret Service keyring (gnome-keyring, KeePassXC and similar). Without a keyring they are stored unencrypted in `~/.config/freesia/config.json`. Automatic updates are off on Linux, so install a newer package by hand.

## Speech engines

| Engine | Model | Where audio goes | Setup |
|---|---|---|---|
| Freesia Cloud | Qwen3-ASR 1.7B on vLLM | A Freesia Voice server you trust | Server address, username and password |
| On this PC | Qwen3-ASR 1.7B or 0.6B (GGUF) through llama.cpp | Never leaves your computer | One download of 1 to 2.5 GB |
| Google Gemini | Gemini Flash models | Google | Your own API key |

Qwen3-ASR 1.7B was the most accurate open speech model on the Hugging Face Open ASR Leaderboard when Freesia 3 shipped (4.3% average English WER), and it also understands Persian, Arabic, Chinese and about thirty other languages. On our tests with LibriSpeech audio it transcribed a 130 second recording in about one second on an RTX 5090 server, and in under four seconds on the same card through the bundled runtime.

If the chosen engine fails, Freesia tries the other engines you have set up. If all of them fail, the recording is saved and you can retry it from History. Nothing you say is lost.

### On this PC

The on device engine downloads a llama.cpp build (32 MB with Vulkan on Windows, 11 MB on macOS) and the Qwen3-ASR weights into `%APPDATA%\freesia\engines` (`~/Library/Application Support/freesia/engines` on macOS, `~/.config/freesia/engines` on Linux), checks every file against a pinned SHA-256, and starts a private server on `127.0.0.1` protected by a random key. It picks your strongest graphics card automatically and falls back to the CPU. The 1.7B model needs about 3.6 GB of GPU memory, so an RTX 4060 laptop runs it comfortably. The 0.6B model suits older laptops and CPU only machines.

### Smart formatting

Styles, snippets, spelling cleanup, spoken emoji and polish are applied by a language model after transcription. Freesia uses the Freesia Cloud formatter when you are signed in, then Gemini if you added a key. You can also turn formatting off and get the raw transcript.

## Features

Dictation works in every Windows app, including remote desktop sessions, because Freesia pastes with hardware scan codes. On macOS it pastes with `⌘V` key events. Command mode edits the text you selected: select a paragraph, press `Ctrl+Shift+Alt+Space` (`⌘⌥⇧Space` on macOS) and say "make this friendlier". A floating pill shows your live voice level, and Escape cancels. You can change both shortcuts in Settings.

Your personal dictionary is sent to the speech model as vocabulary hints, so names and jargon are spelled right. Snippets expand only when you clearly mean them. Styles can switch automatically by app, and you can write your own or let an AI agent write them (see [AGENTS.md](AGENTS.md)). History is searchable and stays on your PC, and the home screen shows words, time saved, streaks and the last thirty days of activity.

## Privacy

Settings stay on your PC. The Gemini key and the Freesia Cloud token are encrypted with your Windows account, or with the macOS Keychain, through Electron `safeStorage` and never reach the interface process. The Freesia Voice server stores no audio and no transcripts.

Optional error reports contain the app version, the operating system, the engine name and the error text, plus an anonymous install ID. They never contain audio, transcripts, keys or tokens. New installs enable them by default with a visible switch on the first setup screen.

## Requirements

Windows 10 or newer, macOS 11 or newer, or a recent 64-bit Linux. For the on device engine, any GPU with Vulkan support and 4 GB of memory is ideal, and a CPU works too. Node.js 22 is only needed for development.

## First run

1. Install Freesia from the latest release.
2. Choose an engine. Sign in to Freesia Cloud with your server address, username and password, download the on device model, or paste a Gemini key.
3. Pick your microphone and watch the level meter move.
4. Press `Ctrl+Shift+Space` in any app, speak, and press it again.

Upgrading from 2.x keeps your Gemini key, dictionary, snippets, styles and history.

## Freesia Cloud

Freesia Cloud connects to a Freesia Voice server: a small authenticated service that runs Qwen3-ASR on a GPU and speaks the OpenAI transcription API. Enter the server address, username and password you were given on the Engines page. The server itself is not part of this repository.

## Development

```bash
git clone https://github.com/arash-san/freesia.git
cd freesia
npm install
npm start
```

| Script | Purpose |
|---|---|
| `npm test` | Unit tests for the renderer, engines, WAV splitting and updates |
| `npm run test:native` | Electron smoke test with a fake microphone |
| `npm run shots` | Screenshots of every view in dark and light themes into `.tmp/shots` |
| `node test/run-e2e.cjs` | End to end run on real speech (needs local test assets) |
| `npm run package` | Build the Windows installer |
| `npm run package:mac` | Build the macOS disk images (on a Mac) |
| `npm run package:arch` | Build the Arch Linux package (on Arch) |
| `npm run package:linux` | Build the Linux AppImage and `tar.gz` (on Linux) |

## Project layout

```text
src/main/            Electron main process, engines, app scanner, key helper, updater
src/renderer/        Interface: index.html, app.js, js/ (orb, ui, audio, vocab), styles/, fonts/
scripts/             Icon and installer art generators
android/             Freesia for Android
ios/                 Freesia for iPhone
test/                Unit, native, screenshot and end to end tests
```

## Releases and updates

Bump the version with `npm version`, then push the commit and tag with `git push origin main --follow-tags`. GitHub Actions first builds and checks the macOS app, then builds the Windows installer and publishes it with `latest.yml`, and attaches the macOS disk images to the same release. Installed copies of Freesia on Windows find the update through `electron-updater`. Freesia checks at startup, every five minutes, after sleep and when you reopen it, and it only installs after you confirm.

## License

MIT, see [LICENSE](LICENSE). Bundled fonts (Geist, Geist Mono, Instrument Serif, Vazirmatn) are under the SIL Open Font License; their licenses are in `src/renderer/fonts`.
