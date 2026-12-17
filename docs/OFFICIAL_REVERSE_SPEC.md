# OpenScepter v0.6.0 — Official Binary Reverse-Verification & Engineering Specification

> **Compliance Notice**: This document records purely read-only engineering specifications verified against the locally installed macOS binary `/Applications/WhisPrompt.app/Contents/MacOS/WhisPrompt` (Rust + Objective-C + Tauri). No proprietary binary assets, `.glb` mesh data, or private credentials are copied into or distributed by this repository.

---

## 1. Protocol v2 Hardware Gesture FSM & Wireless `voice_inhibit`

### 1.1 Report ID `0x04` Real-World Button Timing
Verified symbols:
- `whisprompt_lib::commands::scepter_key::GestureRouter` (`handle_edge`, `has_trigger`, `press_claimed`, `cancel_trigger`)
- `gesture_detect::Detector` (`on_edge`, `on_tick`, `next_deadline`)
- `asr_service start_push_to_talk_from_trigger`

Real firmware timing on USB Vendor HID (`VID=0x303A`, `PID=0x8001`, `UsagePage=0xFF00`, `Usage=0x01`, `Report ID 0x04`, 13/19 bytes):

| Byte Offset | Field | Values |
|---|---|---|
| `0` | `report_id` | `0x04` |
| `1` | `protocol_version` | `0x02` |
| `2` | `button` | `0=buttonC`, `1=buttonB`, `2=buttonA`, `3=wheel` |
| `3` | `gesture` | `1=single`, `2=double`, `3=long_start`, `4=long_end`, `5=trigger` |
| `4..11` | `sequence` | `u64` little-endian monotonic sequence |
| `12` | `is_synthetic` | `0` physical, `1` synthetic |

**Critical Sequence Semantics**:
1. At `t = 0ms` (physical press edge), firmware emits `gesture = 5 (trigger)` **before** deciding whether the press is a tap, double-tap, or hold.
2. `trigger (5)` MUST ONLY arm audio pre-roll (`beginPreRoll()`) + RF microphone wake (`voice_inhibit(active: true)`) + 3D press feedback, accompanied by a **`2000ms` orphan pre-roll watchdog timer**. If no follow-up `single / double / long_start` arrives within `2000ms`, pre-roll is silently cancelled and `voice_inhibit` is released (`false`).
3. If the user holds past the hold threshold: firmware emits `long_start (3)` -> promote pre-roll seamlessly into `holdDictation` (or `holdMouthpiece` when swapped) with `includePreRoll: true`, preserving the first syllable. On release, firmware emits `long_end (4)` -> finish hold session.
4. If the user releases quickly: firmware emits `single (1)` -> start or stop tap toggle mode (`tapMouthpiece` / `tapDictation`).
5. If the user double-taps: firmware emits `double (2)` -> cancel pre-roll silently & emit `⌘A` (on primary Button A when double-tap select-all is enabled).

> Treating `trigger (5)` as `single (1)` causes a fatal state-machine race where every press immediately enters tap-mouthpiece mode and breaks both hold-to-dictate and single-tap mouthpiece toggle.

### 1.2 Wireless Handset RF Sleep Inhibit (`voice_inhibit`)
Verified symbols:
- `whisprompt_lib::commands::device_io::voice_inhibit::DeviceIoWorker::advance_voice_inhibit`
- `whisprompt_lib::commands::device_io::voice_inhibit::DeviceIoWorker::release_voice_inhibit`

19-byte Protocol v2 Output Report (`Report ID 0x03`, `protocol 0x02`, `target 0x01`, `op 0x02` Write, `field 0x0A` Voice Sleep Inhibit):

```text
[0x03, 0x02, 0x01, 0x02, 0x0A, seqLo, seqHi, 0x00, 0x01, 0x00, active ? 0x01 : 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
```

- Set `active = true` whenever `beginPreRoll` or `startStreaming` begins capturing audio, keeping the 2.4G RF audio uplink awake.
- Set `active = false` whenever recording finishes, cancels, or orphan pre-roll times out.

---

## 2. Audio Capture Pipeline (`ScepterAvCaptureRecorder` + AGC)

Verified symbols:
- `-[ScepterAvCaptureRecorder initWithConfig:]`
- `-[ScepterAvCaptureRecorder captureOutput:didOutputSampleBuffer:fromConnection:]`
- `-[ScepterAvCaptureRecorder appendConvertedBytes:byteCount:]`
- `-[ScepterAvCaptureRecorder flushRemainingAudio]`
- `whisprompt_lib::asr::processors`

### 2.1 Capture Engine Architecture
- Uses `AVCaptureSession` + `AVCaptureDeviceInput` + `AVCaptureAudioDataOutput` instead of `AVAudioEngine`.
- Binds directly to the selected microphone via `AVCaptureDevice(uniqueID: uid)` (matching `WhisPrompt Mic Stream`), falling back to `AVCaptureDevice.default(for: .audio)` when unavailable.
- Avoids CoreAudio `AVAudioEngine` non-default input device sample-rate / channel negotiation bugs that yield all-zero silent buffers.

### 2.2 Stereo-to-Mono Downmix & Soft-Limiter Digital Gain (AGC)
- `WhisPrompt Mic Stream` provides 2-channel input with raw low-level wireless audio (`~0.6% RMS`).
- **Multi-Channel Mixing**: Mixes all active channels into mono prior to/during `16kHz Int16 Mono` conversion. If one channel is silent while the other carries signal, preserves the active channel's full amplitude instead of halving or discarding `ch1`.
- **Soft-Limiter Digital Gain**: Applies smooth `tanh`-shaped soft-limiting gain before quantizing to `Int16 [-32768, 32767]`:
  - WhisPrompt wireless mic (name or UID contains `"WhisPrompt"`): **`4.8x`** digital gain (aligns with official `~5x` boost).
  - Standard macOS microphones: **`1.6x`** gentle gain.
  - Soft limiter formula: `y = tanh(x * gain)` (with smooth headroom scaling so normal speech stays linear while peaks asymptotically approach `±1.0` without hard clipping).
- Emits fixed `100ms` frames (`1600 samples × 2 bytes = 3200 bytes`) plus perceptual RMS metering for the HUD waveform.

---

## 3. Accessibility Prewarm (`AXManualAccessibility`), Capture Priority & `guard_hold`

Verified symbols & strings:
- `whisprompt_lib::machine::platform::macos::editable_target::capture::ax_prewarm` (`Watcher::poll`, `read_candidate`, `same_window`)
- String constant: `"AXManualAccessibility"`
- `whisprompt_lib::services::text_commit::diagnostics::record_guard_hold`
- Strings: `post_paste_verify`, `ax_write_unverified`, `claim_target`

### 3.1 Electron / Chromium Accessibility Prewarm
- On foreground application activation and immediately prior to reading focus context, sets attribute `"AXManualAccessibility"` = `kCFBooleanTrue` on `AXUIElementCreateApplication(pid)`.
- Activates native `AXTextArea` / `AXTextField` exposure inside Electron/Chromium apps (Antigravity, VS Code, Cursor, Chrome, Slack, Lark) without requiring VoiceOver.

### 3.2 Zero-Flash Mouthpiece Context Capture Priority
1. **`.selection`**: Read `kAXSelectedTextAttribute`. If non-empty, rewrite only the user's explicit selection.
2. **`.wholeField`**: If selection is empty and the focused element is editable (or `autoSelectAllEnabled` is on), read `kAXValueAttribute` directly, rejecting placeholder text (`value == kAXPlaceholderValueAttribute`). Zero `⌘A` flash, zero clipboard mutation.
3. **`.selectAllCopy` (fallback)**: Only when `AXValue` is unavailable/empty AND the frontmost bundle ID matches `autoSelectAllBundleIDs`, back up pasteboard -> `⌘A` -> wait `50ms` -> `⌘C` -> poll `changeCount` -> restore pasteboard.

### 3.3 Write-Back Replacement, `post_paste_verify` & `guard_hold`
- When replacing a `.wholeField` draft (`replaceWholeField = true`) with zero current selection length, select the full field first (prefer setting `kAXSelectedTextRangeAttribute` to `CFRange(0, length)` or synthesizing `⌘A` + `40ms` settle delay) so `⌘V` cleanly **replaces** the draft instead of appending.
- After posting `⌘V`, poll `kAXValueAttribute` up to **`900ms`** (`post_paste_verify`) to observe the target field updating, while enforcing a minimum **`420ms` `guard_hold`** floor for Electron/Chromium/Antigravity apps before restoring `PasteboardSnapshot`.

---

## 4. 3D Stage (`BindingsDeviceStage` & `class qd`) Visual & Shader Spec

Verified directly from embedded `BindingsPage-*.js` and `/models/wp-handheld-device-1.0.glb` container metadata.

### 4.1 Local Dual-Mode CAD `.glb` Container Layout
- Embedded inside `/Applications/WhisPrompt.app/Contents/MacOS/WhisPrompt` as a Brotli stream immediately following the ASCII path literal `"/models/wp-handheld-device-1.0.glb"`.
- Stream decompression via Apple `Compression` framework (`compression_stream_init` / `compression_stream_process` with `COMPRESSION_BROTLI`):
  - Compressed stream: `~4.57 MB`
  - Uncompressed glTF 2.0 binary (`.glb`): `13,302,608` bytes (`magic = "glTF"`, `version = 2`, `total_len = 13302608`).
- 10 named scene nodes, each scaled `[0.001, 0.001, 0.001]`:

| Node Index | Node Name | Control Key | Lift/Anchor Normal | Indexed? |
|---|---|---|---|---|
| 0 | `外壳` | `shell` | — | Indexed (`UINT32`) |
| 1 | `屏幕` | `screen` | — | Indexed (`UINT32`) |
| 2 | `AG玻璃` | `glass` | — | Indexed (`UINT32`) |
| 3 | `触控版` | `Touch` | `normalize(0, 0.86, -0.5)` | Indexed (`UINT32`) |
| 4 | `按键1` | `C` | `(-1, 0, 0)` | Non-indexed triangles |
| 5 | `按键2` | `B` | `(0, 1, 0)` | Non-indexed triangles |
| 6 | `按键3` | `A` | `(1, 0, 0)` | Non-indexed triangles |
| 7 | `金属滑轮` | `Wheel` | `(-1, 0, 0)` | Non-indexed triangles |
| 8 | `声学网` | `acoustic` | — | Indexed (`UINT32`) |
| 9 | `typec接口金属边缘` | `typec` | — | Indexed (`UINT32`) |

- Normalization: compute combined bounding box size `V`, scale uniformly by `3.1 / max(V.x, V.y, V.z)`, and translate by `-center` to center at `(0, 0, 0)`.

### 4.2 Camera, Tone Mapping & Three-Point Studio Lighting
- **Camera**: Perspective `FOV = 32°`, `near = 0.1`, `far = 100`, Retina pixel ratio up to `2x`.
- **Tone Mapping**: `ACESFilmic`, `exposure = 0.9`, sRGB output encoding (Three.js linear color values directly from hex palette).
- **Shadow Map**: `2048 × 2048` PCF soft shadow map (`bias = -0.00035`, `normalBias = 0.035`, ortho bounds `[-5, 5] × [-4, 6]`, `near = 1`, `far = 22`).
- **Lights**:
  - Ambient: `#FFFFFF`, intensity `0.4`
  - Warm Key Directional: `#FFFDF8` (`16776696`), intensity `1.18`, position `(-4.6, 3.5, 6.2)`
  - Cool Rim Directional: `#DDE3FF` (`14542575`), intensity `0.30`, position `(4.0, 1.4, -3.5)`

### 4.3 Material & Shader Pipeline
- **Toon Stepped Industrial Shading** (nearest-neighbor stepped lighting ramp):
  - 3-step gradient `[92, 174, 255] / 255`: `shell`, `touch`, `C`, `B`
  - 4-step gradient `[78, 138, 196, 255] / 255`: `A`
- **Touchpad Edges**: `28°` crease-angle edge lines (`opacity = 0.48`), colored by `Kd[theme]`; when touchpad is disabled, `touch` mesh alpha drops to `0.28`.
- **Black Screen & AG Glass GLSL Shader**:
  - Pure black base with sharp high-threshold cool specular highlight:
    `highlight = pow(smoothstep(0.87, 0.965, max(dot(N, H), 0.0)), 3.0) * 0.19`
- **Metallic PBR Parts**:
  - `金属滑轮`: `roughness = 0.45`, `metalness = 0.38`, color `#17181A`
  - `typec接口金属边缘`: `roughness = 0.32`, `metalness = 0.68`, color `#696969`
  - `声学网`: matte `#080808`
- **4 Official Palettes (`an`), Touch Outlines (`Kd`), & Skin-Wipe Accents (`Ds`)**:

| Theme | `shell` | `touch` | `A` | `B` / `C` | `wheel` | `Kd` (Outline) | `Ds` (Wipe Glow) |
|---|---|---|---|---|---|---|---|
| `orange` | `#B91402` | `#D52004` | `#E72B06` | `#F13808` | `#17181A` | `#FFAEAB` | `#FF4916` |
| `rock` | `#050607` | `#0A0C0E` | `#101316` | `#15181B` | `#17181A` | `#858585` | `#6671AD` |
| `night` | `#141A26` | `#1A2132` | `#20283C` | `#262E44` | `#17181A` | `#999999` | `#86A0D8` |
| `white` | `#969A9C` | `#74787E` | `#51555B` | `#51555B` | `#17181A` | `#999999` | `#B9C9D8` |

- **Diagonal Skin-Wipe Transition (`1000ms` sweep + `400ms` settle)**:
  - Direction `normalize(0.62, 0.72, 0.31)`, quintic ease-in-out sweep from `1.18` to `-0.18`, energy `sin(πu)^0.75`, subtle organic wobble `(sin(13y+7x)+sin(11z+5y))*0.014`, dual Gaussian glow bands + core white flash, and `1 + 0.016 * sin(πu)` scale pop.

### 4.4 9-DOF Camera/Pose Presets & Physics Animation
Device rotation order is **`YXZ`** with `Os = -0.05`, `R = π + 0.72`:

| Preset | `rx` | `ry` | `rz` | `cx` | `cy` | `cz` | `lx` | `ly` | `dx` | `dy` |
|---|---|---|---|---|---|---|---|---|---|---|
| Default `G` | `Os + 10°` | `R - 8°` | `0` | `-1.75` | `2.55` | `7.35` | `0` | `0` | `0` | `0` |
| `K.A` | `Os` | `R` | `0` | `-1.75` | `2.25` | `6.55` | `0` | `0` | `0` | `-0.46` |
| `K.B` | `Os` | `R - 8°` | `0` | `-1.50` | `2.52` | `6.35` | `0` | `0.08` | `0` | `-0.48` |
| `K.C` | `0.16` | `π - 1.15` | `0` | `-1.75` | `2.25` | `6.55` | `0` | `0` | `-0.30` | `-0.42` |
| `K.Wheel` | `0.02` | `π - 1.32` | `0` | `-1.75` | `2.25` | `6.45` | `0` | `0` | `-0.30` | `-0.34` |
| `K.Touch` | `-0.03` | `π - 0.18` | `0` | `-1.75` | `2.25` | `7.35` | `0` | `0` | `0` | `-0.08` |

- **Idle Levitation**: Vertical-only sine hover `y = dy + sin(t * 0.0012) * 0.055` (no distracting yaw sway). Ground shadow inversely breathes with height (`scale = 1 - 0.14*n`, `opacity = 0.30 - 0.08*n`, `blur = 12 + 4*n`).
- **Frame-Rate Independent Exponential Spring**: `alpha(k, dt60) = 1 - (1 - k)^dt60` (`dt60 = clamp(dtMs / 16.667, 0, 3)`), with `k = 0.09` (rotation), `0.075` (camera pos/look), `0.08` (`cz`), `0.085` (offset `dx/dy`), `0.16` (lift), `0.24` (press).
- **Normal-Axis Button Lift & Warm Inner Glow**: Focused/hovered key floats outward along its normal (`0.20` for keys A/B/C, `0.072` for Wheel), depresses by `-0.46 * liftDelta` on press preview or live HID button press, and emits warm orange `#FF4F20` seam glow.
