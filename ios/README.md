# Freesia for iPhone

Freesia for iPhone records what you say, sends the recording to the speech engine you
chose, formats the transcript in the style you picked and puts the text on the clipboard.
You paste it into whatever app you are writing in.

Version 0.1.0 · bundle id `com.freesia.app` · iOS 17 or newer · iPhone only.

## What it does, and what iOS does not allow

The desktop app pastes into the focused window and the Android app types through an
accessibility service. iOS gives apps neither: an app cannot type into another app, and a
custom keyboard cannot use the microphone. So the iPhone app works like this:

1. Open Freesia and tap the bloom, or press the Action Button (see Quick start below).
2. Speak, then tap the bloom again.
3. The formatted text is on the clipboard. Switch back and paste.

The rest matches the other clients:

- **Engines.** Freesia Cloud (your server address, username and password) or Google Gemini
  with your own API key. The selected engine does both recognition and formatting.
- **Styles.** The 12 desktop styles, with the same ids, names, icons and prompts. Native
  Language asks the server for English directly when it has a translation endpoint.
- **Vocabulary.** The dictionary is sent as spelling hints, and the vocabulary corrector
  runs after recognition and again after formatting. Corrections can be taught from any
  dictation.
- **Nothing is lost.** A take is written to app storage while you speak and is deleted only
  after its text is delivered. If the upload fails, it is retried after 2, 6 and 15 seconds.
  If it still fails the recording waits in History with a Try again button. A take cut
  short by a crash is repaired and listed on the next launch. If formatting fails, the raw
  transcript is delivered.
- **History.** Searchable, on the phone only.

### Quick start without opening the app

"Start dictation" is an App Shortcut, so it works without any setup in Siri, Spotlight
and the Shortcuts app. To put it on the Action Button: Settings → Action Button →
Shortcut → Freesia → Start dictation. On a phone without one, use Settings →
Accessibility → Touch → Back Tap. The link `freesia://dictate` does the same.

## How it is built

| Piece | File | What it does |
|---|---|---|
| Cloud client | `FreesiaKit/Sources/FreesiaKit/FreesiaAPI.swift` | Sign-in, `/v1/audio/transcriptions`, `/v1/audio/translations`, `/v1/chat/completions`. HTTP 401 clears only the Cloud token. |
| Gemini client | `FreesiaKit/…/GeminiAPI.swift` | Model discovery, inline audio, the Files API for recordings over 12 MB, fallback to the next model when one is busy. The key travels only in a header. |
| Pipeline | `FreesiaKit/…/Pipeline.swift` | Recognition with retries → vocabulary → formatting → vocabulary. A port of the Android `TranscriptPipeline`. |
| Vocabulary | `FreesiaKit/…/Vocab.swift` | A port of `src/renderer/js/vocab.js`, with the desktop's tests. |
| Styles and prompt | `FreesiaKit/…/Styles.swift`, `PromptBuilder.swift` | Same text as the desktop `buildFormatPrompt`. |
| Audio | `FreesiaKit/…/Audio.swift` | WAV header repair, and WAV → AAC-LC in ADTS at 32 kbps. |
| Storage | `FreesiaKit/…/Stores.swift` | Settings and history as JSON in Application Support. Secrets in the Keychain. |
| Recorder | `FreesiaKit/Sources/FreesiaUI/Recorder.swift` | `AVAudioRecorder`, 16 kHz mono 16-bit WAV, level metering, interruptions. |
| State | `FreesiaKit/Sources/FreesiaUI/AppModel.swift` | Record → transcribe → format → deliver, and everything the screens show. |
| Screens | `FreesiaKit/Sources/FreesiaUI/*View.swift` | SwiftUI. The orb is a port of `src/renderer/js/orb.js` to `Canvas`. |
| App target | `App/` | `@main`, the App Intent, `Info.plist`, the icon and the privacy manifest. |

`FreesiaKit` has no UI and builds for macOS too, so its tests run with `swift test` on a
Mac with Xcode, without a simulator.

### Recording format

A take is recorded as 16 kHz mono 16-bit WAV. For the upload it is encoded to AAC-LC in
an ADTS stream (`.aac`, about 4 KB a second), the format the Android app uploads. An
`.m4a` keeps its index at the end of the file, which a server decoding from a pipe cannot
read. If the phone cannot encode the take, the WAV is uploaded as it is.

### Privacy

- Settings, history and saved recordings stay in the app's container.
- The Cloud token and the Gemini key are separate Keychain entries
  (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). Signing out of Cloud keeps the
  Gemini key. The password is never stored.
- Before the first recording goes to an engine, Freesia shows what is sent, who receives
  it and why, and asks for permission. It asks again for a different server.
- There are no analytics, no error reports and no update checks in this version.
- Requests do not follow redirects and use no cookies or cache.

## Getting it onto an iPhone

The app is not on the App Store. These are the ways to run it, quickest first.

### 1. Xcode and your own Apple ID

Needs a Mac with Xcode 16 or newer. A free Apple ID works.

```bash
brew install xcodegen
cd ios && xcodegen generate && open Freesia.xcodeproj
```

In Xcode: Settings → Accounts → add your Apple ID. Select the Freesia target → Signing &
Capabilities → pick your team and change the bundle identifier to something of your own
(for example `com.yourname.freesia`). Plug in the iPhone, choose it as the destination and
press Run. On the phone, turn on Settings → Privacy & Security → Developer Mode when iOS
asks, then trust your certificate under Settings → General → VPN & Device Management.

With a free Apple ID the app stops opening after 7 days; press Run again to renew it. Your
settings and history are kept. A paid Apple Developer membership makes it last a year.

### 2. The unsigned build and a sideloading tool

Every run of the iOS workflow uploads `Freesia-unsigned.ipa` as the `freesia-ios-unsigned`
artifact. AltStore or Sideloadly can sign it with your Apple ID and install it from a
Windows PC or a Mac, with the same 7 day limit for free accounts. These tools are not made
by Apple or by this project, and they ask for your Apple ID. Use them only if you trust
them.

### 3. TestFlight

Needs the Apple Developer Program. Builds reach the team's own testers as soon as Apple
has processed them; outside testers wait for a Beta App Review of the first build.

## Build and test

```bash
cd ios/FreesiaKit && swift test          # engines, prompts, vocabulary, audio, storage
cd ios && xcodegen generate
xcodebuild -project Freesia.xcodeproj -scheme Freesia -destination 'generic/platform=iOS Simulator' build
```

`.github/workflows/ios.yml` runs the tests, builds for the simulator, launches the app
there as a fresh install and in eight sample states (`-FreesiaDemo <scene>`), uploads the
screenshots and builds the unsigned `.ipa`.

`ios/scripts/build-icon.cjs` renders `assets/icon-source.svg` as the 1024 px app icon.

## Before an App Store submission

These are the points a review is likely to raise. None of them is done by this folder alone.

- **A demo account.** Reviewers must be able to dictate. Freesia Cloud is a private
  server, so the review notes need working credentials or a Gemini key.
- **A privacy policy URL** and the App Privacy answers in App Store Connect. The app
  sends audio and transcripts to the engine the user chose, to provide the feature.
- **Third-party AI (guideline 5.1.2(i)).** Apps must say what personal data goes to a
  third-party AI service, name it and ask first. The permission screen is there for this.
- **Minimum functionality (4.2).** The app is a client for a server or a key the user
  brings. The review notes should explain that.
- **Background audio.** `UIBackgroundModes` includes `audio` so a take continues when the
  screen locks. Review asks for the reason.
- **Export compliance.** `ITSAppUsesNonExemptEncryption` is false: HTTPS only.
- **Bundle id, name and team.** `com.freesia.app` and the name Freesia must be registered
  by whoever publishes it.
- **Screenshots.** The `-FreesiaDemo` scenes are meant for them.

## What has been verified (2026-12-04)

- `swift test`: 50 tests on macOS in CI (Xcode 26.6), one of them the skipped live test.
  They cover the vocabulary and prompt ports against the desktop and Android test cases,
  both API clients against a scripted transport (multipart body, errors, retries, the
  Gemini Files API), the WAV repair and the AAC encoder (the output is an ADTS stream that
  decodes to the same length).
- The app builds without warnings for the simulator and for iPhone in CI.
- In the iPhone 17 Pro simulator (iOS 26.5) the app starts as a fresh install and in nine
  sample states, stays running, and the screenshots were checked by eye.
- The real network path (`URLSessionTransport`, the multipart upload, the AAC encoder and
  the whole pipeline) was run on a Mac against a stand-in server that parses uploads with
  a strict multipart parser. The audio arrived byte for byte, with the language and
  vocabulary fields, in all three flows: formatted, Verbatim, and Native Language falling
  back when the server has no translation endpoint. Redirects were not followed.
- The error bodies of a live Freesia Voice server for a wrong password and a missing
  token match what the client parses.

Not verified, because no iPhone and no account were available when this was written: a
real recording on a phone, a real sign-in and dictation against a live server, the Action
Button, an interruption by a phone call, and installation with a sideloading tool.
`LiveTests.swift` runs the sign-in, upload and formatting against a real server when
`FREESIA_LIVE_SERVER`, `FREESIA_LIVE_USERNAME` and `FREESIA_LIVE_PASSWORD` are set.

## Known limitations

- No typing into other apps; the text is pasted by hand.
- No keyboard extension, widget or Live Activity yet.
- Voice contributions, error reports, snippets and custom styles are not in this version.
- Dark appearance only. English interface only.
