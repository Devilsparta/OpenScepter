# OpenScepter

[![CI](https://github.com/Devilsparta/OpenScepter/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Devilsparta/OpenScepter/actions/workflows/ci.yml?query=branch%3Amain)
[![Latest Release](https://img.shields.io/github/v/release/Devilsparta/OpenScepter?display_name=tag&color=F36D1C)](https://github.com/Devilsparta/OpenScepter/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-18181B.svg)](LICENSE)

[简体中文](README.md) ｜ **English**

OpenScepter is an open-source macOS menu bar app for dictating and editing text by voice and switching between AI sessions and app windows.

https://github.com/user-attachments/assets/f5638fd7-8bd9-431c-b59f-dd9da7d19965

> [!TIP]
> **No handheld hardware? Works out of the box!**
>
> Use your Mac keyboard with the built-in mic, AirPods, or an external microphone. Plug in a WhisPrompt USB receiver and the handheld takes over. Unplug it and your keyboard shortcuts are ready again. There's no mode switch to remember.

## ✨ What OpenScepter Does in 60 Seconds

- **Hold to talk, release to type.** Connect a language model to cut filler words and put afterthoughts back where they belong, while keeping your tone.
- **Tap to draft or edit by voice.** Tell AI Mouthpiece what to write in an empty field, or select a sentence and say “Make this a little friendlier.”
- **Match your tone to the conversation.** Pick Work Chat for a colleague, Gentle Partner for a personal message, or Translate to English to dictate in another language.
- **Get back to the right conversation.** Use a shortcut or the handheld wheel to switch between Antigravity, Codex, and Claude Code sessions or jump to a Cursor window.

## 📖 Quick Links & User Guide

- **[📖 5-Minute Beginner User Guide](docs/USER_GUIDE.en.md)** ｜ [中文使用说明](docs/USER_GUIDE.md)
- **[📦 Download macOS Installer (.dmg)](https://github.com/Devilsparta/OpenScepter/releases/latest)** · Apple silicon, macOS 14 or later
- [✨ Get a DeepSeek API Key](https://platform.deepseek.com/api_keys) ｜ [DeepSeek Docs](https://api-docs.deepseek.com/)
- [🎙️ Volcengine Doubao Streaming ASR 2.0 setup](https://docs.volcengine.com/docs/doubao-voice/quick-start-old-console?lang=zh) (optional, in Chinese) ｜ [Console](https://console.volcengine.com/speech/app) ｜ [AppID and Access Token](https://console.volcengine.com/speech/service/10038)

**You can use macOS Native Speech with DeepSeek or any OpenAI-compatible Chat Completions endpoint without a Volcengine account.** For English dictation, choose `en-US` in the speech settings.

**Try dictation without an account or API key** · [Install](docs/USER_GUIDE.en.md#install) → [Grant permissions](docs/USER_GUIDE.en.md#permissions) → [Choose macOS speech](docs/USER_GUIDE.en.md#mac) → [Dictate your first sentence](docs/USER_GUIDE.en.md#practice)

## Download & Quick Start

**Homebrew** · Install from the official OpenScepter tap in Terminal.

```bash
brew install --cask devilsparta/tap/open-scepter
```

**Manual installation (DMG)**

1. Open the [latest GitHub release](https://github.com/Devilsparta/OpenScepter/releases/latest) and download `OpenScepter-v*-macos-arm64.dmg` under **Assets**.
2. Open the disk image, drag `OpenScepter.app` into Applications, and open it from there. If macOS displays a warning, see [installation and Gatekeeper help](docs/USER_GUIDE.en.md#install).

Official releases (v1.6.3+) — both DMG and app — are signed with Developer ID Application (`AK9547694P`) and notarized by Apple (with stapled tickets). Verify downloads against [SHA256SUMS.txt](https://github.com/Devilsparta/OpenScepter/releases/latest/download/SHA256SUMS.txt).

## First-Time Setup

The app's controls are in Chinese. Look for the labels in quotes.

1. **Grant access.** Click the OpenScepter menu bar icon → Open Main Console ("打开主控制台…") → Home ("首页"). Enable Microphone ("立即授权") and Accessibility ("开启辅助功能"). With WhisPrompt, also enable Input Monitoring ("开启输入监控"). [Permission walkthrough](docs/USER_GUIDE.en.md#permissions)
2. **Try dictation.** Go to Speech Engine ("语音引擎") → macOS Native Speech ("macOS 原生离线语音"). Under Recognition Language ("识别语言区域"), choose `en-US` for English. Click in the practice box at the bottom of Home, hold [Right Option ⌥](docs/USER_GUIDE.en.md#keyboard) or [button A](docs/USER_GUIDE.en.md#hardware), speak, and release. Allow Speech Recognition when prompted.
3. **Enable cleanup and editing (optional).** In AI Mouthpiece ("智能嘴替"), enter your DeepSeek `API Key`. Keep `https://api.deepseek.com` and `deepseek-flash` or enter another provider's settings. Click Test Primary Connection ("测试主云端连接"). Once connected, click Save Settings ("保存配置"). The test sends a real request and may incur charges. [Model setup](docs/USER_GUIDE.en.md#deepseek)
4. **Use Doubao for transcription (optional).** In Speech Engine, choose Doubao Streaming 2.0 ("火山引擎 · 豆包流式大模型 2.0"). Enter your `AppID` and `Access Token`. Set `Resource ID` to the hourly plan ("2.0 小时版", `volc.seedasr.sauc.duration`). Click Test Connection ("测试语音连接"), then Save Settings ("保存配置") once connected. [Volcengine setup](docs/USER_GUIDE.en.md#doubao)
5. **Compare Qwen engines.** Under Speech Engine, download [Qwen3-ASR for offline use on Apple silicon](docs/USER_GUIDE.en.md#qwen) or enter a regional API key for [Alibaba Cloud streaming](docs/USER_GUIDE.en.md#dashscope). The [local voice gate](docs/USER_GUIDE.en.md#vad) filters brief taps and skips transcription if it detects no speech.

Credentials live in `~/Library/Application Support/OpenScepter/credentials.json` with permissions `0600`. Other settings live in `config.json` alongside it. Once you enter a model key, the app may connect to the endpoint as you start dictating. You can turn off connection prewarming ("按键时零成本预热连接") in AI Mouthpiece. [Where your audio and text go](docs/USER_GUIDE.en.md#privacy)

## Requirements & Build from Source

The installer requires **macOS 14.0 Sonoma or later on Apple silicon**. You don't need Xcode to run the app. The Swift package uses Swift tools 5.10 or later. To run the tests, use a toolchain that includes Swift Testing, such as Xcode 16 or later.

```bash
git clone https://github.com/Devilsparta/OpenScepter.git
cd OpenScepter
swift test

# Build the release binary, generate the icon, and sign dist/OpenScepter.app
./scripts/bundle-app.sh

# Optional, build and install in /Applications/OpenScepter.app
./scripts/install-local.sh
```

If `xcode-select` points to Command Line Tools, run `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` to use Xcode for that command.

## Project Structure

Selected files and directories are shown below.

```text
OpenScepter/
├── Package.swift
├── README.md                            # Chinese overview
├── README.en.md                         # English overview
├── docs/
│   ├── USER_GUIDE.md                    # Chinese user guide
│   └── USER_GUIDE.en.md                 # English user guide
├── scripts/
│   ├── bundle-app.sh                    # Build, generate Info.plist, and sign
│   ├── install-local.sh                 # Local installation
│   └── package-release.sh               # DMG, ZIP, and checksums
├── Sources/
│   ├── OpenScepterCore/                 # Independently testable core library
│   │   ├── Config/AppConfig.swift       # Preferences and credential storage (0600)
│   │   ├── Hotkey/
│   │   │   ├── KeyCodeNames.swift
│   │   │   ├── HotkeyStateMachine.swift # Hold, tap, and double-tap handling
│   │   │   └── HotkeyInterceptor.swift  # CGEventTap and fallback handling
│   │   ├── Audio/
│   │   │   ├── VoiceActivityGate.swift
│   │   │   ├── AudioDeviceManager.swift # Core Audio discovery and hot-plug events
│   │   │   └── AudioCaptureService.swift # 16 kHz mono Int16 PCM, pre-roll, RMS
│   │   ├── ASR/
│   │   │   ├── GzipCodec.swift          # RFC 1952 gzip via libz
│   │   │   ├── ASRProvider.swift        # Speech recognition interface
│   │   │   ├── DashScopeRealtimeASR.swift
│   │   │   ├── LocalQwenASR.swift
│   │   │   ├── LocalQwenRuntimeManager.swift
│   │   │   ├── QwenRuntime/
│   │   │   ├── VolcengineProtocol.swift # Volcengine V3 binary frames
│   │   │   ├── VolcengineBigModelASR.swift
│   │   │   └── AppleNativeASR.swift     # Key-free SFSpeechRecognizer fallback
│   │   ├── Hardware/                    # Receiver, buttons, and device status
│   │   ├── Skills/                      # Context-specific skills and rewriting
│   │   ├── Switcher/                    # Session discovery, navigation, and selection
│   │   ├── LLM/
│   │   │   ├── LLMConnectionPrewarmer.swift # Shared connections and prewarming
│   │   │   └── MouthpieceService.swift  # Streaming AI edits with DeepSeek Flash
│   │   └── Bridge/FocusTextBridge.swift # Selection capture and text insertion
│   └── OpenScepter/                     # Menu bar app
│       ├── main.swift
│       ├── AppCoordinator.swift
│       ├── MicrophoneLevelPreviewer.swift # Live mic test
│       └── UI/
│           ├── FloatingCapsulePanel.swift # Nonactivating floating HUD
│           ├── StatusBarController.swift  # Menu bar icon and commands
│           ├── MainConsoleWindow.swift    # Console and navigation
│           ├── SwitcherPanel.swift        # Session and window carousel
│           └── Pages/
│               ├── HomePageView.swift           # Home, permissions, and practice
│               ├── KeyBindingPageView.swift     # Bindings and 3D handheld
│               ├── KeyboardWorkbench.swift      # Shared keyboard and mic controls
│               ├── VoiceEnginePageView.swift    # Speech recognition
│               ├── MouthpiecePageView.swift     # AI Mouthpiece
│               ├── SkillsPageView.swift         # Skills
│               └── HistoryAndVocabPageView.swift # History and vocabulary
└── Tests/OpenScepterTests/
    ├── HotkeyStateMachineTests.swift
    ├── VolcengineProtocolTests.swift
    ├── MouthpieceServiceTests.swift
    └── ConfigStoreTests.swift
```

## Release Highlights & Architecture Details

<details>
<summary><strong>📜 Expand release history & technical architecture (v0.3 – v1.6.4)</strong></summary>

These notes describe controls as they worked in each release. For current instructions, see the [v1.6.4 user guide](docs/USER_GUIDE.en.md).

- **v1.6.4 · Dual-cloud standby, remote sessions and Smart Mouthpiece skills** · [Full release notes](docs/RELEASE-1.6.4.md)
  - **Automatic failover.** If the primary times out or the service fails, the backup (Bailian `qwen4-max` by default) takes over in the same turn. After two failures, OpenScepter waits five minutes before probing the primary again. If both fail, dictation keeps the original transcript. Keys persist by Base URL across switches and restarts.
  - **Routing details.** Expand a history entry to see the route, model, latency and reason for switching. Persistent routing logs omit keys and user text.
  - **Completion alerts.** Antigravity checks live session state. Polling requires a clear transition to completion. Alerts wait for 2.5 seconds of stable completion. Approvals and input requests appear immediately.
  - **Remote sessions.** Antigravity sorts by sidebar times and reuses the last good list during brief gaps. Codex combines database records with sidebar history to reopen remote chats directly.
  - **Smart Mouthpiece.** Tap A to start, C to cycle skills or freeform, then A to confirm. A skill can rewrite text silently or follow spoken instructions. B or Esc cancels. The HUD and history show your skill.
  - **Portable profiles.** Merge or replace hotwords, pending vocabulary, skills, prompts and settings. Exports exclude API keys and dictation history.
  - **History scrolling.** The list renders rows on demand in batches of 40. Each row handles its own interactions to keep scrolling smooth with 500 records.

- **v1.6.3 · Passive approval companion, wheel step debounce, and precise Antigravity switching**
  - OpenScepter follows each agent’s approval policy and leaves native prompts visible. A pinned card at the bottom right mirrors pending approvals and questions. Click to return to the original session. The card disappears once you respond in the agent’s own interface.
  - The WhisPrompt wheel debounces repeated steps in the same direction for `180ms`. Focus stops at either end of the three-button row, so an extra notch never wraps around.
  - OpenScepter matches the `AXURL` of Antigravity sidebar items to switch to the right session even when titles are identical. Relative `app_data_dir` paths now resolve using the original database location.
  - The version badge in the app shows `v1.6.3` without the internal build number. The official DMG and app are signed with Developer ID and notarized by Apple.

- **v1.6.2 (build 34) · Session status and Agent alerts**
  - Antigravity discovery reads recent changes from SQLite’s write-ahead log (WAL) and uses a preview when a session has no title.
  - The switcher reads local Antigravity, Codex and Claude Code records without modifying them. Badges show Running, Waiting for input, Completed or Interrupted when available.
  - A porcelain-style card appears at the bottom right when an Agent finishes or needs input. Hover to pause dismissal or click to return. Alerts stay quiet by default when the host app is frontmost. Try both [test buttons](docs/USER_GUIDE.en.md#agent-alerts).
  - Everyday wheel reversal applies only to WhisPrompt. Other mice and trackpads keep their system settings.

- **v1.6.1 (build 32) · Preserve the start of speech and speed up local recognition**
  - The gate now votes across short windows and restores earlier audio once it detects speech. The mic stays ready for 25 seconds after pickup or key release. [How standby and pre-roll work](docs/USER_GUIDE.en.md#vad)
  - Managed Qwen3-ASR preloads automatically and prioritizes the full recording over unfinished previews on release.

- **v1.6.0 (build 31) · Local voice detection and four speech engines**
  - The voice gate measures speech-band energy, zero crossings and background noise. It keeps about 350 ms of pre-roll and stays open for 1.8 seconds after speech. Doubao now allows 1.6 seconds for a pause.
  - Local Qwen3-ASR runs the 0.6B or 1.7B model with Metal acceleration via MLX in an isolated Python environment. It supports live previews and an alternative WAV transcription endpoint. SwiftPM requires no third-party packages.
  - Qwen3-ASR-Flash streams draft text from Beijing or Singapore and preserves completed sentences across pauses.

- **v1.5.1 (build 30) · Lower standby power use for the handheld**
  - Connecting the receiver clears any lingering host lease. The 25-second lease renewal and device polling are gone. The only scheduled telemetry check looks for the official client on the Mac once a minute.
  - Sleep, boot, and motion notifications update handset status. A wireless battery query requires activity within the past five seconds and no offline indication. Fresh battery readings suppress repeat queries for three seconds.
  - Locking the Mac, turning off the display, putting the system to sleep, or quitting stops recording and pre-roll and releases both power leases. Unlocking or waking the Mac sends no handset query.

- **v1.5.0 (build 29) · Automatic switching when the receiver connects or disconnects**
  - With WhisPrompt connected, Home shows telemetry and firmware status. Key Bindings opens the 60 fps 3D handheld view. Button A (`F17`) and Protocol v2 take over by default. Keyboard Backup temporarily switches to the keyboard until you reconnect the receiver.
  - With no receiver, Home shows keyboard and mic controls. Hold Right Option to dictate or tap it for AI Mouthpiece. `⌥ S` switches AI sessions. `⌥ C` opens the skill picker and advances one item per press. `Esc` or `Return` exits. You can assign `⌥ W` to window switching in one click.
  - Key Bindings lets you choose and test a mic, record a trigger, swap tap and hold, and adjust the hold threshold. The local level meter stops after 15 seconds, when you switch mics, leave the page, or start recording. The menu bar lets you choose a mic or restore automatic selection.
  - Each mode remembers its trigger, mic, hold threshold, and tap and hold actions. Keyboard defaults `⌥ S` and `⌥ C` can be cleared or restored. Custom global shortcuts work in both modes. Keyboard mode leaves ordinary mouse scrolling unchanged.

- **v1.4.7 (build 28) · Natural word order and whole-sentence edits**
  - Global Skill moves trailing corrections and afterthoughts into place while keeping conversational particles such as “吧”. For instance, “He gave me a couple more requests, I guess” becomes “I guess he gave me a couple more requests.”
  - AI Mouthpiece limits a named replacement to that text. Asking it to “fix the word order” lets it restructure a sentence or paragraph while preserving code identifiers, paths, URLs, numbers, and formatting.
  - On first load, the two prompts migrate independently. The app replaces old defaults and blank global templates while keeping custom prompts, the generation template, and personal rules.

- **v1.4.6 · Fixed center pointer and fading carousel ticks**
  - The orange pointer and number stay level with the focused card. Inner ticks and outer cards share the same angular velocity, opening animation, and edge bounce. When the panel opens to the left, the scale moves to the right.
  - Each item has one major tick, with three subdivisions between items. Ticks fade away from the center and stop at the first and last items.
  - Hovering over a nearby card brightens and extends its tick without moving the pointer or readout. Click a card to switch. Click the scale or empty space to dismiss the panel.

- **v1.4.4 · Independent scroll directions**
  - Key Bindings → Wheel → Wheel Steps & Direction includes a toggle for reversing the WhisPrompt wheel. The 3D annotation reflects changes immediately. New installs and upgrades enable it by default and preserve an explicit opt-out.
  - Version 1.4.4 initially inverted all discrete wheels. This fix limits inversion to vertical wheel events from an identified WhisPrompt receiver. Other mice and unknown devices keep their system behavior. Horizontal movement, continuous trackpad and Magic Mouse scrolling, gestures, and momentum pass through unchanged. Pausing the app or using keyboard mode stops inversion.
  - While the switcher is open, only its own direction setting applies. Neither toggle changes the macOS system setting.

- **v1.4.3 · Window and AI session switcher glow**
  - The carousel panel grew to `544 × 612 pt`, leaving about 85 pt beyond the focused card for shadows and the orange glow to fade. Transparent padding around each card prevents clipping during 3D rotation and depth-of-field blur.
  - Placement still uses the original 468 pt visual width. Only rounded cards respond to hover and selection. Clicking the glow or empty space dismisses the panel.

- **v1.4.2 · Fresh drafts and safe cancellation with C**
  - In Electron and Chromium editors such as Antigravity, VS Code, and Cursor, AI Mouthpiece copies live text so stale pre-paste drafts can't overwrite subsequent edits or dictation. Even a quick stop waits for the current capture.
  - Tapping C during an edit recording cancels it and shows a confirmation without sending Backspace. C keeps its normal binding when idle.
  - The default became [DeepSeek-V4.1-Flash](https://api-docs.deepseek.com/quick_start/pricing/) (`deepseek-flash`). A one-time migration replaced `deepseek-chat` only on DeepSeek's official endpoint. Other providers, custom models, and later manual changes are preserved.

- **v1.4.1 · Zero-token connection prewarming**
  - At the start of pre-roll, button A or the keyboard trigger sends a background `HEAD` request to the configured endpoint. It has no body, API key, audio, or prompt and runs no inference. Prewarming is skipped without a configured key.
  - AI Mouthpiece and skill rewrites share a persistent `URLSession`. When HTTP/2 is available and the connection stays open, they can reuse the TLS connection established during recording. Savings depend on the network and server.
  - Only one probe runs per scheme, host, and port. HTTP headers, including 401, 404, and 405 responses, or successful streaming traffic start a 15-second cooldown. A four-second timeout or network failure leaves recording unaffected.

- **v1.4.0 · Global Skill and an eighth preset, Gentle Partner**
  - Skill selection follows four levels, in order of priority. A temporary choice made with C overrides an app-specific skill, followed by Global Skill (on by default) and finally verbatim output. With no app match, holding A applies filler removal, self-corrections, contextual homophone fixes, spoken instructions, and personal rules. Simple replies such as “Got it” bypass the model immediately. Short phrases containing fillers, corrections, or translation requests still get processed. Global Skill sits at the top of Skills with four settings cards and a live test area.
  - Gentle Partner (`gentle_partner`) follows Work Chat in the list and joins the C-button cycle by default. It rewrites even a four-character reply such as “随便你吧” in a warm, patient voice without sounding scripted or overly sentimental. Upgrades add it to `config.json` without changing existing custom rules.
- **v1.3.0 · Pick a skill before speaking**
  - WhisPrompt firmware suppresses B and C transmissions while A is held. The new default long press on C (`.skillQuickPicker`) lets you choose first. Existing configurations migrate automatically. With the picker closed, a tap still sends Backspace immediately and a double-tap sends `⌘Z`.
  - Hold C for about `0.25s` to open the frosted white picker at the first skill, such as Work Chat. Tap to advance one, double-tap to advance two, or cancel with B, `Esc`, or a click outside. It times out after six seconds. Holding A turns the picker into the dictation display with the chosen skill badge. Releasing A applies the skill even to short phrases, then resets the choice.
- **v1.2.2 · Apply the highlighted skill on release and count rapid taps**
  - Pressing C during dictation selected and locked the highlighted skill. Releasing A applied it immediately. The top badge and wider strip below stayed in sync. B dismissed the strip or selected the first skill directly.
  - `ChordedSkillGestureTracker` counted rapid presses across `trigger + trigger + double`, `trigger + double`, and the keyboard fallback `⌘Z`. Each physical press advanced exactly one skill, even when firmware grouped presses into double-taps.
- **v1.2.1 · Protocol fixes for switching skills by touch while holding A**
  - A `.trigger` from C or B updated the HUD at `0ms` and handled a sustained press (`.longStart`). On a C double-tap, `ChordedSkillGestureTracker` restored and locked the skill highlighted before the double-tap.
  - An early `A + C/B` chord during the first 0–300 ms of pre-roll immediately started dictation and opened the skill strip. In onboard keyboard mode (`Report ID 0x01`), `CGEventTap` mapped `F17` plus `Backspace`, `⌘Z`, or `Return` to the same selection actions. Ordinary typing passed through when idle.
- **v1.2.0 · 3D carousel physics and one-to-one HID wheel steps**
  - The IOHID callback reads physical wheel steps from `Report ID 0x02`, advancing one card per notch regardless of macOS acceleration or Logitech G HUB. `SwitcherScrollQuantizer` deduplicates `CGEvent` echoes within 160 ms, filters trackpad momentum, carries remainders across 12 pt increments, and supports reversing carousel direction.
  - The 120 Hz animation engine runs only while active. Cards use stable entry IDs, cylindrical projection, X/Y tilt, depth blur, interpolated orange focus lighting, a fan-out entrance, and an underdamped bounce at both ends. A curved rail and fine ticks respond to scroll speed.
- **v1.1.0 · Switch skills by touch during dictation**
  - Holding A, including during pre-roll, and tapping C opened a strip cycling through Verbatim and all enabled picker skills. B or a C double-tap confirmed without sending Return or Backspace. Releasing A after previewing alone kept the original choice. Confirmed selections bypassed the short-phrase threshold, including Work Chat, Translate to English, and Verbatim.
- **v1.0.0 · Keyboard-only controls**
  - Keyboard mode needs Microphone and Accessibility permissions. Since v1.5.0 it activates automatically without a receiver. `standaloneKeyboardMode` records a manual switch to keyboard backup.
  - `HotkeyInterceptor` watches `.flagsChanged` to support single modifiers such as Right Option (`61`) and Right Command (`54`), alongside keys such as `F5` and `F6`. Holding dictates and tapping starts an edit. System modifiers remain available. Another keystroke, such as Option plus an arrow or `⌥ + S`, silently cancels pre-roll or the active voice session.
  - Record `aiSessionSwitcherShortcut` and `windowSwitcherShortcut` to open the carousel. Navigate with a wheel, two-finger swipe, or arrow keys. Return confirms and `Esc` cancels.

- **Native stack** · Swift, AppKit, SwiftUI, Core Audio, and AVFoundation link directly to the system `libz`. The app has no Electron runtime or third-party runtime dependencies.
- **Three-way hardware trigger handling (`HotkeyStateMachine`)**
  - The default trigger is `F17` (key code `64`), configurable in Key Bindings. System `autorepeat` events are ignored.
  - **Hold to dictate.** A ring buffer starts on key-down to catch the first syllable. At the adjustable `240ms` threshold, live dictation starts. Release inserts the text.
  - **Tap for AI Mouthpiece.** A tap shorter than 240 ms starts a 180 ms window for the handheld's double-tap `⌘A`. If Select All arrives, the app steps aside. Otherwise it captures the selection or draft and starts an edit, or generates text for an empty field. Tap `F17` again to apply or press `Esc` to cancel.
- **USB microphone selection and hot-plug detection**
  - Core Audio matches both device names and UIDs. The default `WhisPrompt` keyword selects `WhisPrompt Mic Stream` and supports migration from earlier settings.
  - Unplugging the receiver falls back to the system input. Reconnecting restores the handheld mic. The Input Microphone menu allows a manual choice.
  - `AVAudioEngine` and `AVAudioConverter` resample to `16000 Hz / 16-bit PCM Int16 / Mono` in 100 ms frames of 3,200 bytes. Normalized RMS levels drive the HUD.
- **v0.3 · Read-only device telemetry (`DeviceTelemetryMonitor`)**
  - The USB CDC channel briefly opens `/dev/cu.usbmodem*` at `115200 8N1`, sends only `STATUS`, `PAIR INFO`, and `CHANNEL STATUS`, then closes. It reports receiver firmware such as `v0.5.13`, serial number, paired handheld MAC address, and 2.4 GHz channel.
  - On vendor HID `0xFF00`, a nonexclusive `IOHIDManager` reads 19-byte Protocol v2 frames. Home, the sidebar footer, and the menu bar display battery percentage, charging state, voltage, and online status.
  - If the official `WhisPrompt.app` is running, a single action quits it and reconnects HID battery monitoring and hotkeys. Telemetry sends no firmware writes, OTA, or factory commands.
- **Volcengine Doubao Streaming ASR 2.0 and key-free fallback**
  - The V3 SAUC binary WebSocket implementation handles RFC 1952 gzip initialization, audio chunks, final frames, responses with or without `sequence`, and errors. It injects vocabulary via `corpus.context` and provides a connection and authentication test.
  - `AppleNativeASR` uses `SFSpeechRecognizer` without an API key.
- **Low-latency AI Mouthpiece with DeepSeek Flash**
  - The OpenAI-compatible Chat Completions streaming client defaults to `deepseek-flash`, sends `"thinking": {"type": "disabled"}` at the top level, and ignores `reasoning_content`.
  - Modify edits existing text and Generate drafts in an empty field. Both prompts can be customized or reset in AI Mouthpiece.
- **Selection and full-draft capture**
  - In Electron, Chromium, and apps added in AI Mouthpiece, an explicit selection triggers only `⌘C`. If the clipboard is unchanged after 280 ms, Accessibility supplies a fallback.
  - With no selection and automatic full-text capture enabled, the app sends `⌘A`, waits 75 ms, sends `⌘C`, and waits up to 320 ms. For a nonempty draft it restores the clipboard, presses Right Arrow to collapse the selection, then selects all again before replacing the text. An empty copy enters Generate mode without consulting a potentially stale `AXValue`.
  - Other native Mac apps use Accessibility first for selections and drafts. Disabling automatic full-text capture restores the Accessibility path in Chromium when there is no selection.
  - The app backs up multiple clipboard formats, checks the foreground app before pasting, and waits for the editor to read the result. If focus has moved to another app, the result stays available for manual pasting.
- **v0.9.0 · Daily vocabulary review and app-specific skills**
  - `VocabularyMemoryMiner` and `VocabularyMemoryStore` extract word-level corrections locally with no network delay. Two safeguards keep a one-character correction from expanding into a phrase such as `你有毒吗 => 你有读吗` and respect ASCII word boundaries and adjacent proper names, as in `Melos CI => Melos CLI`. DeepSeek summarizes corrections daily, with local counts as a fallback when no key is set. Approved candidates become Doubao vocabulary hints.
  - `VoiceSkill`, `OfficialSkillsImporter`, and `SkillRewriteService` introduced seven presets for work chat, translation into English, AI prompts, coding instructions, weekly reports, professional email, and structured notes. The read-only importer preserves custom `tone`, `global.rule`, and app bindings from WhisPrompt's `skills.json`. By default, everyday phrases under 10 characters bypass rewriting, with translation exempt. Network failures fall back to the transcript. A two-column Skills page includes a live testing area.
- **v0.8.0 · Default settings, separate carousels, window activation, and parallel streaming**
  - A short wheel press opened the window switcher and a long press opened the AI session switcher, migrating the `v0.7.0` defaults. Adding Volcengine credentials selected `volcengine` unless the user explicitly chose native speech (`preferAppleNativeASR`). Twenty built-in developer terms and approved entries imported read-only from `personal-voice-vocabulary.json` went to Doubao and Apple's `contextualStrings`. `VocabularyCorrector` applied `misheard=>preferred` rules and common fixes such as `大模型绘画 → 大模型会话` and `anti-gravity → Antigravity` to live and final text.
  - With HID `0xFF00` online, the app suppressed keyboard echoes from `F17~F20` for HID `0x04` events. Keyboard fallback emitted `.longStart` after 240 ms. The `.windows` carousel selected the previous app at MRU `index = 1` for a quick Alt-Tab-style double press, excluding OpenScepter, small overlays, and empty utility windows. The `.aiSessions` carousel put working sessions first and supported both hold-scroll-release and long-press-then-click. A dark frosted arc beside the pointer displayed seven cards (`-3...+3`) with graduated scale, opacity, a glowing rail, and springy edges.
  - On macOS 14+, `NSApp.yieldActivation`, `activateIgnoringOtherApps`, and `kAXFrontmostAttribute` brought windows forward by `CGWindowID` or title. Codex `session_meta` supplied `cwd` and `source` to find existing terminal or IDE windows, avoiding cold launches of `ChatGPT.app` or `WhisPrompt.app`. Antigravity gained direct multiwindow switching. Accessibility traversal (`maxDepth=28, maxNodes=6000`) skipped the editor at `x > winX + 440` to reach the left sidebar in under 15 ms, followed by `⌘L` after 55 ms.
  - The listening HUD showed the active handheld or named mic and the Doubao 2.0 or native engine. `FocusTextBridge` rejected `AXWebArea` and containers taller than 240 pt, falling back to bottom center at `visibleFrame.minY + 72pt`. With permission granted, `AudioCaptureService` began feeding a FIFO `AsyncStream` at key-down in parallel with the WebSocket handshake.
- **v0.7.0 · Button mapping, live captions, remapping, and session switching**
  - The WebGL2 model corrected `PART_NAMES` (`A=按键1`, `B=按键2`, `C=按键3`), surface normals, and camera presets. Five noncrossing callouts placed B and C on the left and A, the wheel, and the touchpad on the right.
  - The app converted top-left Accessibility coordinates to bottom-left AppKit coordinates to place the HUD 14 pt above the focused field. It moved below when space was tight or 54 pt above the Dock if bounds were unavailable. `HUDTextFormatter.slidingTail` showed the latest text, and an explicit target width prevented initial clipping at 320 pt. A FIFO `AsyncStream` preserved audio order. Volcengine settings included `end_window_size=600` and `force_to_speech_time=500`.
  - Single, double, and long presses on A, B, C, and the wheel could invoke dictation, AI Mouthpiece, AI sessions, windows, a custom shortcut, or no action. A live `⌘/⌥/⌃/⇧` recorder and presets supported remapping. Shortcut-only actions left the mic off. Existing `v0.6.0` settings migrated automatically.
  - The wheel navigated Antigravity's read-only SQLite3 `conversation_summaries.db` (including `Running` sessions), Codex `session_index.jsonl`, Claude Code `.jsonl` files (excluding `-antigravity-bridge`), Cursor, and desktop windows. Antigravity navigation first tried an Accessibility sidebar click in under 40 ms and `⌘L`. The fallback used `⌘K`, pasted the search term, pressed `Return` and `⌘L`, and restored the clipboard.
- **v0.6.0 · Protocol and audio changes, plus a WebGL2 handheld view** (see `docs/OFFICIAL_REVERSE_SPEC.md`)
  - A Protocol v2 `Report ID 0x04` event of type `.trigger (5)` started pre-roll, sent a 19-byte `voice_inhibit` frame (`field=0x0A`) to wake the wireless mic, and armed a 2.0-second timeout for orphaned events. This fixed failed hold-to-dictate gestures and premature exits from tap-to-edit.
  - `AVCaptureSession` selected `WhisPrompt Mic Stream` through `AVCaptureDevice(uniqueID:)`, mixed all active stereo channels to mono, and applied 4.8× digital gain with `tanh` soft limiting to the quiet wireless input (about 0.6% RMS).
  - Switching apps warmed the Antigravity or Electron Accessibility tree. After pasting, the app waited for the editor to process the input. The AI Mouthpiece HUD added Done and Cancel buttons.
  - A self-contained offline WebGL2 renderer could load a locally installed ten-part CAD `.glb` in memory through macOS `Compression` (Brotli). Without it, ten procedural beveled meshes stood in. No proprietary model shipped in Git. Rendering included three- and four-step toon shading, cool highlights on dark displays and anti-glare glass, 2048 × 2048 PCF soft shadows, ACESFilmic tone mapping, four finishes with diagonal light sweeps, nine degrees of spring motion, and 60 fps anchor projection.
- **v0.5 · Faceted handheld, full-width callouts, and a settings drawer**
  - The `#F4F5F7` canvas featured a floating white 184 pt sidebar with an orange and black monospaced `/OpenScepter_` wordmark, charcoal `#1A1A1D` selection, and a pixel robot with a live status popover and compact controls.
  - Swift `NSBezierPath` and `SCNShape` modeled the asymmetric eight-vertex body at full scale. Details included a black anti-glare glass strip, bright orange touchpad, five 65° grille grooves, button A on a 45° upper-right shoulder, B on the upper-left ridge, C on the left wall, a knurled wheel projecting 2.2 mm on the right, and a metal USB-C port below.
  - A three-quarter view offered four finishes (orange, obsidian black, titanium blue-gray, and ceramic white). Five two-segment callouts spanned the borderless canvas. Selecting a control or label opened a 310 pt white drawer on the right.
- **v0.4.1 · Protocol v2 button events and host keepalive**
  - Direct handling of 13- and 19-byte `Report ID 0x04` frames mapped `single`, `double`, `longStart`, `longEnd`, and `trigger` on A, B, C, and the wheel. This supported `app-0.5.13` firmware when an all-zero `KEYMAP` produced no keyboard events.
  - HID and CDC sent `KEEPALIVE` every 25 seconds to renew the 90-second host-mode lease.
  - Default bindings kept B for Return or `Option+Return`, C for Backspace or `⌘Z`, and an A double-tap for `⌘A`.
  - The permission wizard highlighted Input Monitoring and offered a one-click restart. The 3D model and signal indicator reflected physical presses in real time.
- **v0.4 · Persistent local signing, permission setup, and a SceneKit model**
  - `scripts/generate-icon.swift` drew the orange pixel robot for `AppIcon.icns`. `scripts/bundle-app.sh` created a ten-year local certificate (`OpenScepter Local Signer`) with the designated requirement `identifier "com.openscepter.app" and certificate root` to help retain macOS TCC Accessibility grants across rebuilds. The build included a fallback for systems without Xcode or with a beta Command Line Tools SDK.
  - `scripts/install-local.sh` built the app, cleared stale `cdhash` permission entries, installed it in `/Applications/OpenScepter.app`, and launched it.
  - Home checked Microphone, Accessibility, and Input Monitoring every 0.6 seconds. A one-click `tccutil reset` helped repair stale Accessibility permissions.
  - Composite HID `0xFF00` battery monitoring checked both `PrimaryUsagePage` and the `DeviceUsagePairs` array and fell back from Output to Feature reports.
  - The 60 fps SceneKit model used physically based rendering, orange-white, slate-gray, and black finishes, damped drag rotation, camera focus on click, and buttons that lifted along their normals with an orange point light. Projected callouts tracked the model. Physical presses animated button travel and rebound.
  - A warm gray `#F3F4F6` background, 210 pt navigation column, and white canvas with 34 pt rounded corners framed a blinking SwiftUI vector pixel robot.
  - Five pages shipped in v0.4. Home showed the device, daily word and rewrite counts, time saved, and an `F17` practice area. Key Bindings offered four hardware anchors and a tap/hold swap. Speech Engine used two cards and revealable credentials. AI Mouthpiece offered a DeepSeek Flash non-thinking toggle, an allowlist of running apps, and two prompt templates. History & Vocabulary included expandable edits and vocabulary tags.
  - A standard macOS Edit menu let the `LSUIElement` menu bar app handle `⌘V`, `⌘C`, `⌘A`, and `⌘Z` in text fields.
- **Floating HUD that leaves keyboard focus in place**
  - A borderless, nonactivating `NSPanel` at `.statusBar` level floated across Spaces and full-screen apps while the active field kept focus.
  - Dictation displayed a pulsing black microphone and seven `#FF791B` bars driven by RMS levels. AI Mouthpiece used an orange and black pixel robot with a `#3975FF → #C893F1 → #FF9B4F` ring. Streaming output and the manual-copy fallback expanded into a 460 pt white result card.

</details>

## Disclaimer

1. **Independent project.** OpenScepter is a community-developed open-source project. It has no affiliation, partnership, authorization, or endorsement from WhisPrompt or its affiliates.
2. **Trademarks and interoperability.** WhisPrompt, Antigravity, Claude Code, Codex, Cursor, Volcengine, Doubao, and DeepSeek are named to identify compatible products and services. All trademarks belong to their respective owners. The app listens for button events, queries status, and maintains connections to user-owned devices. It does not flash firmware.
3. **Assets and data.** The repository contains no third-party closed-source binaries, proprietary 3D models, or real credentials. Credentials, history, and personal vocabulary are stored locally. Audio and text go directly to the selected services. OpenScepter operates no relay server.

## License

Released under the [MIT License](LICENSE).
