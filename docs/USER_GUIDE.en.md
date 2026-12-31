# OpenScepter User Guide (Get Started in 5 Minutes)

[简体中文](USER_GUIDE.md) ｜ **English** ｜ [⬅️ Back to README](../README.en.md)

**No account or API key needed** · [1. Install](#install) → [2. Grant permissions](#permissions) → [3. Choose free Mac speech recognition](#mac) → [4. Dictate your first sentence](#practice)

<a id="overview"></a>

**Contents** · [Installation](#install) · [Permissions](#permissions) · [Speech & AI](#setup) · [Controls](#practice) · [Tips](#tips) · [FAQ](#faq)

<a id="install"></a>

## 1. Download & Install (No Xcode or Coding Needed)

Choose Apple menu → About This Mac. The installer requires **Apple silicon (M series) and macOS 14 Sonoma or later**.

**Homebrew** · Install from the official OpenScepter tap in Terminal.

```bash
brew install --cask devilsparta/tap/open-scepter
```

Open OpenScepter from Applications, then [grant permissions](#permissions).

**Manual installation (DMG)**

1. Open the [latest GitHub release](https://github.com/Devilsparta/OpenScepter/releases/latest). Expand **Assets** and download `OpenScepter-v*-macos-arm64.dmg`. The asterisk stands for the version number, as in `OpenScepter-v1.6.4-macos-arm64.dmg`.
2. Double-click the disk image, drag `OpenScepter.app` into **Applications**, then open it from there.
3. If Home ("首页") appears, [set up permissions](#permissions). To reopen the window later, click the microphone icon in the menu bar and choose **Open Main Console ("打开主控制台…")**. You may see an orange warning triangle until you grant permissions.

The sidebar lists Home ("首页"), Key Bindings ("按键绑定"), Speech Engine ("语音引擎"), AI Mouthpiece ("智能嘴替"), Skills ("场景技能"), and History & Vocabulary ("历史与词库").

**What if Gatekeeper can't verify the developer or says the app is damaged?**

The official v1.6.4 DMG and app are signed with Developer ID Application (`AK9547694P`). Both are notarized by Apple with stapled tickets. Download the DMG and `SHA256SUMS.txt` from the same [GitHub Releases](https://github.com/Devilsparta/OpenScepter/releases/latest) entry. In Terminal, type `shasum -a 256` followed by a space, drag in the DMG and press Return. Compare the result with the line for that exact filename.

If verification fails, download a fresh copy from the official release and check the checksum again. **Stop if the checksum differs or macOS reports damage or malware.**

<a id="permissions"></a>

## 2. Grant macOS Permissions in 30 Seconds

Open **Home ("首页")** and check the permission indicators at the top. In the setup panel ("原生权限快速就绪向导"), click the button for each missing permission. Accept the prompt or turn on OpenScepter in System Settings.

**For keyboard and microphone use, grant these two permissions on Home.**

1. **Microphone** lets the app hear you. Under "授权麦克风", click **Allow Now ("立即授权")**.
2. **Accessibility** lets the app respond to shortcuts and insert text. Click **Enable Accessibility ("开启辅助功能")**.

**With a WhisPrompt receiver**, plug it in and click **Enable Input Monitoring ("开启输入监控")** so the app can read button presses and battery status. If you see Restart OpenScepter ("重启 OpenScepter"), click it to apply the change.

If Home reports that the official WhisPrompt client is running, choose **Quit the official client and take over ("退出官方客户端并完整接管")** to prevent both apps from responding to the same button.

<a id="setup"></a>

## 3. Set Up Speech Recognition & AI Mouthpiece

Pick one speech engine to turn audio into text. [macOS Native Speech](#mac) works without an account. Other options include [Doubao](#doubao), [local Qwen](#qwen), and [Alibaba Cloud streaming](#dashscope). You can pair any engine with [a language model](#deepseek) for cleanup, drafting, and editing.

<a id="mac"></a>

### 3.1 Free Instant Trial with macOS Native Speech

1. Go to **Speech Engine ("语音引擎") → macOS Native Speech ("macOS 原生离线语音")**.
2. Under **Recognition Language ("识别语言区域")**, click **`en-US` for English**. The default is `zh-CN`. You can also choose `ja-JP` or enter a supported locale.
3. Skip ahead to [your first sentence](#practice). Allow **Speech Recognition** when macOS asks. If you previously declined, go to System Settings → Privacy & Security → Speech Recognition and enable OpenScepter.

Some languages or setups may use Apple's servers. See [Apple's guide to dictation on Mac](https://support.apple.com/guide/mac-help/use-dictation-mh40584/mac) and the [privacy FAQ](#privacy).

<a id="deepseek"></a>

### 3.2 AI Mouthpiece & Spoken Cleanup (DeepSeek or Any OpenAI-Compatible API)

With a model connected, holding the talk key can clean up filler words, misheard terms, and awkward phrasing. Tap the same key to draft or edit text by voice.

1. Sign in to the [DeepSeek API Keys page](https://platform.deepseek.com/api_keys) and choose **Create API key**. See the [DeepSeek Docs](https://api-docs.deepseek.com/) for help.
2. Copy the full `sk-` key before closing the dialog. Treat it like a password. Keep it out of screenshots.
3. In **AI Mouthpiece ("智能嘴替")**, select DeepSeek under **Primary ("主云端")** and paste the key into `API Key`. Leave `Base URL` at `https://api.deepseek.com` and Model Name ("模型名称") at `deepseek-flash`.
4. Click **Test Primary Connection ("测试主云端连接")**. Once connected, click **Save Settings ("保存配置")**.

**Optional backup.** Select **备用云端**, choose a provider (Bailian `qwen4-max` by default), enter its key, click **测试备用连接** and save. OpenScepter remembers keys by Base URL. Choose **停用备用** to pause failover or **恢复已存 Key** to reuse a key.

The test sends a real request and may incur charges. Check [DeepSeek pricing](https://api-docs.deepseek.com/quick_start/pricing/) and your account balance if you see a credit error.

**Using another compatible provider?** Replace `Base URL`, the model name, and the API key with the values for your service. It must support OpenAI-compatible Chat Completions. You can enter a base ending in `/v1` or the full URL ending in `/chat/completions`. The app requires a nonempty key field. If the server rejects the `thinking` parameter, turn off Fast Non-Thinking Mode ("极速非思考直出") and test again.

<a id="doubao"></a>

### 3.3 Optional: Volcengine Doubao Streaming ASR 2.0

Skip this section if you're using macOS Native Speech. If you have a Volcengine account, check the console for trial hours and expiration dates. Claim a trial ("试用") if available. Switching to paid service may end the trial and start billing. See [Volcengine's billing guide](https://docs.volcengine.com/docs/doubao-voice/billing-overview?lang=zh) (Chinese).

**Find your `AppID` and `Access Token` in four steps.**

1. Sign in to [Application Management ("应用管理")](https://console.volcengine.com/speech/app) and complete identity verification. The [illustrated setup guide](https://docs.volcengine.com/docs/doubao-voice/quick-start-old-console?lang=zh) shows the Chinese console.
2. If you see only an `API Key`, use the menu at the top left to switch to the older console ("旧版"). Reopen Application Management.
3. Click **Create Application ("创建应用")**. Enter a name such as `openscepter` and a short description. Select the hourly plan ("豆包流式语音识别模型2.0（小时版）") and finish creating the app.
4. Open the [Doubao Streaming ASR 2.0 hourly service page](https://console.volcengine.com/speech/service/10038). Select your app at the top. Scroll to **API Credentials ("服务接口认证信息")** and find `AppID`. Click the eye next to `Access Token` to reveal the full token. Keep the page open.

In OpenScepter, go to **Speech Engine ("语音引擎") → Doubao Streaming 2.0 ("火山引擎 · 豆包流式大模型 2.0")**. Copy both values into the matching fields. Leave `Resource ID` on the 2.0 hourly plan ("2.0 小时版"). Click **Test Connection ("测试语音连接")**. When the connection test shows a green success message, click **Save Settings ("保存配置")**.

<a id="qwen"></a>

### 3.4 Run Qwen3-ASR offline on Apple silicon

1. Open Speech Engine ("语音引擎") → Local Qwen3-ASR ("本地 Qwen3-ASR") → Managed MLX ("本机托管 · MLX"). Start with 0.6B for speed or compare it with 1.7B for accuracy. The 8-bit weights take about 1.01 GB and 2.46 GB respectively. Allow extra space for the runtime.
2. Choose Hugging Face or the mirror. Click Install Runtime and Download Model ("一键安装运行时并下载模型"). Setup requires internet access and tries the other model source if a download fails. The isolated Python environment and weights live in `~/Library/Application Support/OpenScepter/local-qwen-asr/`.
3. OpenScepter preloads the selected model in the background after installation, at launch and when you switch to an installed model. Click Test Local Engine ("测试本地引擎"). Try dictating on the Home page. Optional previews update roughly every 1.2 seconds for the first 30 seconds. Release the key for the full transcript. The app unloads the model when you click Free Memory ("释放内存"), switch engines or leave it idle for 30 minutes.
4. To use your own server, select Custom Endpoint ("自定义兼容端点"). Enter a URL compatible with `POST /v1/audio/transcriptions`, the model name and an optional API key. Use a trusted server because it receives the complete WAV recording.

<a id="dashscope"></a>

### 3.5 Stream to Alibaba Cloud Model Studio

In Speech Engine, select Qwen3-ASR-Flash ("阿里百炼"). Choose Beijing ("北京") or Singapore ("新加坡") and enter an API key for that region. Keep `qwen3-asr-flash-realtime` and use Auto ("自动识别") for mixed languages. Click Test Connection ("测试语音连接") and save. The test sends 200 ms of silence and may incur charges.

<a id="vad"></a>

### 3.6 Adjust the voice gate

Under the microphone picker, start with Balanced ("均衡推荐"). Try Sensitive ("高灵敏") for soft speech or Strict ("严格降噪") in a noisy room. When the gate detects speech, it sends the preceding audio from this recording (up to 30 seconds) and stays open through pauses until you release the key. If it detects no speech, the app skips recognition. Turn off "智能人声探测门控" to compare unfiltered input.

**Why is the microphone indicator still on?** After you release the key or pick up the handheld, the app keeps an authorized mic ready for 25 seconds. During standby it holds only the latest 400 ms in memory and includes that sound at the start of your next recording. Capture stops when standby expires, the handheld goes to sleep, you lock the Mac, the display or Mac sleeps, or you quit the app. On a cold start, the app cannot recover sound from before the mic delivers its first samples.

<a id="practice"></a>

## 4. Everyday Controls: Two Quick-Reference Tables

On **Home ("首页")**, scroll down to the practice box ("快速上手 · 内置演练沙盒"). Click Clear ("清空沙盒"), then click inside the empty box. This lets you try dictation without sending a chat message.

1. **Hold Right Option ⌥**, just to the right of the space bar, or **hold A** on your handheld. Say “Let's meet tomorrow at three.” Release the key. Once the text appears, try the same thing in Notes or a chat.
2. **With a language model set up**, select that sentence. Tap the same key once, say “Change three to four,” then tap again. Check that the meeting time changed.

<a id="keyboard"></a>

### Table A · No Hardware: Mac Keyboard + Any Mic

**Choose your mic** on Home, in Key Bindings ("按键绑定"), or from the menu bar under **Input Microphone ("输入麦克风 ▸")**. Choose the built-in mic, AirPods, or an external mic.

**Check the level.** Click **Live Mic Test ("实时试音")** on Home or in Key Bindings. Speak and watch the meter. It stops after 15 seconds, or you can click Stop ("停止试音").

| Task | Default control | What to do next |
| --- | --- | --- |
| Dictate | **Hold** `Right Option ⌥` | Speak, then release to insert text at the cursor. With a model configured, cleanup is on by default. |
| Use AI Mouthpiece | **Tap** `Right Option ⌥` | Describe a draft in an empty field or tell it how to edit existing text. Tap again to finish. Press `Esc` to cancel recording. |
| Pick a skill | `⌥ + C` | Press repeatedly to cycle through skills, including Work Chat, Gentle Partner, Translate to English, and Verbatim. Hold Right Option to speak while your choice is visible. |
| Switch AI sessions | `⌥ + S` | Scroll, swipe with two fingers, or press `↑` or `↓`. Press Return to switch or `Esc` to dismiss. |
| Switch windows | `⌥ + W` (opt-in) | Under Window Switcher ("应用窗口切换"), click Set to ⌥ W ("设为 ⌥ W"). Use the same controls as the session switcher. |

**To edit just one sentence, select it first.** With no selection, AI Mouthpiece may read and replace the entire draft. Start in an empty field to generate a new draft.

On Home or in Key Bindings, click Record Any Key ("录制任意键…") to change the talk key, or Record ("录制…") next to a shortcut to change the combination.

<a id="agent-alerts"></a>

**Session status and alerts in v1.6.4**

Press `⌥ + S` to see read-only status badges inferred from local Antigravity, Codex and Claude Code records. Antigravity shows Running (运行中) and Completed (已完成). Codex and Claude Code can also show Waiting for input (待输入) and Interrupted (已中断). Antigravity discovery includes changes still in SQLite’s write-ahead log (WAL) and uses a preview for untitled sessions.

Completion must stay stable for 2.5 seconds. Approval and input requests appear immediately. When an agent finishes or needs input, a porcelain-style card appears at the bottom right without taking focus. Hover to pause the timer or click to return to the session. By default, alerts stay quiet when the host app is frontmost. In **Key Bindings → Agent 完成提醒弹窗**, use the **已完成** and **待输入** test buttons to preview both cards. Clicking a test card dismisses it.

<a id="hardware"></a>

### Table B · With WhisPrompt USB Receiver: Buttons A / C / B / Scroll Wheel

Plug in the receiver to use these defaults. Unplug it to return to the keyboard. To remap a control, open **Key Bindings ("按键绑定")** and click it on the 3D model.

| Control | Everyday use | Other actions |
| --- | --- | --- |
| **A · Upper right** | Hold to dictate and release to insert. Tap once to start AI Mouthpiece and again to finish. | Double-tap to select all (`⌘ + A`). |
| **C · Lower left** | Tap for Backspace (`Delete`). Double-tap to undo (`⌘ + Z`). | Hold for about 0.25 seconds, then release when the skill picker appears. Tap C to cycle, then hold A to speak. **During AI Mouthpiece, tap C to cycle skills and freeform. Tap A to confirm or B or Esc to cancel.** |
| **B · Upper left** | Tap for Return. In many chat apps this sends the message. | Double-tap for `⌥ + Return`. This often inserts a line break, depending on the app. |
| **Side wheel** | Press briefly for windows or hold for AI sessions. | Release and scroll, then click to confirm or press C to dismiss. You can also hold and scroll, then release to switch immediately. |

**Try a silent rewrite.** Select text, tap A, choose a skill with C and tap A without speaking. You can also speak to add an instruction. A skill selected before tapping A carries over. In freeform, silent confirmation dismisses the recording.

**Adjust direction** in Key Bindings → Wheel ("滚轮") → Wheel Steps & Direction ("滚轮步进与方向"). Reverse WhisPrompt wheel ("反转 WhisPrompt 日常滚轮方向") applies only to WhisPrompt. Other mice and trackpads keep their system settings. Reverse Switcher Direction ("反转切换面板滚轮方向") controls the carousel independently.

<a id="tips"></a>

## 5. Four Everyday Power Tips

[Set up a language model](#deepseek) before trying these examples. Exact wording may vary.

### 1. Correct yourself as you speak

Hold the talk key and speak naturally. The default Global Skill ("全局技能") can fold an afterthought back into the sentence.

> **Say** “Um, the meeting at three, actually four, might be too late, I think.”
>
> **You might get** “I think four might be too late for the meeting.”

The goal is to remove stumbles and keep your tone, including a casual “right?” at the end of a question.

### 2. Add an instruction at the end

With Global Skill active, hold the talk key and say “Have a great weekend, translate this into Spanish.” Release it. You should see **¡Que tengas un buen fin de semana!** The translation request itself drops out.

### 3. Set a work default and change tone for one message

For a regular work app, open **Skills ("场景技能") → Work Chat ("职场即时消息")**. Turn it on and check for Enabled ("已启用"). Under Frequent Apps ("常用应用"), click "+ 飞书" or "+ D-Chat". For another app, open it first, then select it under Add from Running Apps ("从当前运行应用添加").

For a one-off reply, press `⌥ + C` repeatedly, or hold C on the handheld and then tap C, until **Gentle Partner ("温柔伴侣")** appears. While it's visible, hold the talk key and say “Coding, reply later.” You might get “I'm still working on some code. I'll text you as soon as I'm done.” Your usual settings return for the next message.

### 4. Save a corrected name for next time

If dictation gets a project name wrong, use AI Mouthpiece to change “Mellows” to “Melos.” The app collects corrections to names, project terms, and abbreviations for review.

Go to **History & Vocabulary ("历史与词库") → Personal Vocabulary ("个人热词库")**. In the daily review list ("✨ 嘴替改词每日总结与待确认词条"), check the spelling and click **Add to Vocabulary ("入库")**. Doubao can use the term as a recognition hint. If the word doesn't appear, enter it yourself and click Add Term ("添加热词").

<a id="faq"></a>

## 6. Troubleshooting & Privacy FAQ

### Why did my shortcut stop working after an update or reinstall?

On Home, look under Enable Accessibility for the repair link ("已打开开关仍未生效？点此一键修复缓存"). Click it and grant access again. Alternatively, open System Settings → Privacy & Security → Accessibility and turn OpenScepter off and back on.

### Why is my Mac still using its built-in mic when I'm wearing AirPods?

Click the OpenScepter menu bar icon and choose **Input Microphone ("输入麦克风 ▸")**. Check which device has the checkmark and select AirPods. In keyboard mode, use Live Mic Test ("实时试音") on Home and watch the meter while speaking.

<a id="privacy"></a>

### Where do my audio, text, and keys go?

OpenScepter runs no relay server. The services you choose receive the data they need directly.

- **Doubao** receives your audio and vocabulary hints through your Volcengine account.
- **Managed Qwen** processes audio locally. Cloud skills can still send the transcript to your language model.
- **Alibaba Cloud** receives streaming audio. A **custom endpoint** receives the entire WAV file.
- **macOS Native Speech** uses Apple's speech recognition. Processing may happen on your Mac or on Apple's servers depending on the language and installed speech resources. See [Apple's Mac user guide](https://support.apple.com/guide/mac-help/use-dictation-mh40584/mac).
- **The language model you configure** receives text for cleanup, editing, and correction summaries. This can include a selection, a full draft, or relevant vocabulary. If failover is enabled, the backup provider may receive the same text.
- **Connection prewarming** is on by default. With a model key configured, pressing the talk key can send a `HEAD` request to the model endpoint even during dictation. It carries no API key, audio, or prompt. To disable it, turn off "按键时零成本预热连接" under AI Mouthpiece.
- **API keys** authenticate requests to the corresponding services. They're stored locally in `~/Library/Application Support/OpenScepter/credentials.json`. File permissions (`0600`) limit read and write access to your account. Keep this file private.

### Can I set up keyboard shortcuts while the receiver is plugged in?

In Key Bindings, click **Keyboard Backup ("键盘备用")** above the 3D model. This temporarily enables keyboard mode so you can change shortcuts and choose a mic. Click **Switch Back to USB Hardware ("切回 USB 硬件模式")** or reconnect the receiver to return to handheld controls.

[⬅️ Back to README](../README.en.md)
