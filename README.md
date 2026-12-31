# OpenScepter

[![CI](https://github.com/Devilsparta/OpenScepter/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Devilsparta/OpenScepter/actions/workflows/ci.yml?query=branch%3Amain)
[![Latest Release](https://img.shields.io/github/v/release/Devilsparta/OpenScepter?display_name=tag&color=F36D1C)](https://github.com/Devilsparta/OpenScepter/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-18181B.svg)](LICENSE)

**简体中文** ｜ [English](README.en.md)

OpenScepter 是一款开源的 macOS 菜单栏工具，让你用语音输入、改稿，也能快速切换 AI 会话和应用窗口。

https://github.com/user-attachments/assets/7dcb8e2b-64ea-4b8c-8b9e-88bb6e227956

> [!TIP]
> **没有买手持硬件能用吗？完全能！**
>
> 没有接收器，直接用 **Mac 键盘 + 内置麦克风、AirPods 或外接麦克风**。插上 WhisPrompt 接收器，手持设备自动接管。出门拔掉接收器，又能用回键盘，不用手动切模式。

## ✨ 一分钟看懂它能帮你省多少事

- **按住说话，松手出字。** 配好 DeepSeek 等语言模型后，还能去掉多余的“嗯、啊、那个”，把边想边说的倒装句理顺。
- **点一下，用嘴改稿。** 用「智能嘴替」对着空框说要求就能起草，选中一句说“改得客气点”就能改写。
- **换个场合，换种说法。** 给同事发「职场即时消息」，给伴侣回消息用「温柔伴侣」，要发英文就选「口述直译英文」。
- **回到刚才的 AI 对话。** 用一个快捷键或手持滚轮，就能在 Antigravity、Codex、Claude Code 的会话和 Cursor 窗口之间切换。

## 📖 快速入口与新手使用说明

- **[📖 保姆级使用说明（5 分钟零基础上手指南）](docs/USER_GUIDE.md)** ｜ [English User Guide](docs/USER_GUIDE.en.md)
- **[📦 下载 macOS 安装包（GitHub Releases）](https://github.com/Devilsparta/OpenScepter/releases/latest)** · Apple M 系列芯片，macOS 14 及以上
- [🎙️ 火山引擎豆包语音开通图文教程](https://docs.volcengine.com/docs/doubao-voice/quick-start-old-console?lang=zh) ｜ [语音控制台直达](https://console.volcengine.com/speech/app) ｜ [查看 AppID 和 Access Token](https://console.volcengine.com/speech/service/10038)
- [✨ 获取 DeepSeek API Key](https://platform.deepseek.com/api_keys) ｜ [DeepSeek 中文入门指南](https://api-docs.deepseek.com/zh-cn/)

**第一次用，免注册、免密钥试说**　[下载安装](docs/USER_GUIDE.md#install) → [打开权限](docs/USER_GUIDE.md#permissions) → [选免费的 Mac 语音](docs/USER_GUIDE.md#mac) → [试说第一句](docs/USER_GUIDE.md#practice)

## 下载预编译安装包

**Homebrew 安装**　打开「终端」，运行下面一行命令即可从官方 Tap 安装。

```bash
brew install --cask devilsparta/tap/open-scepter
```

**手动安装（DMG）**

1. 打开 [GitHub Releases 最新版](https://github.com/Devilsparta/OpenScepter/releases/latest)，在 **Assets** 下下载 `OpenScepter-v*-macos-arm64.dmg`。
2. 双击打开 `.dmg`，将 `OpenScepter.app` 拖进「应用程序」，再从那里打开。遇到验证或损坏提示，先看[安装与弹窗处理](docs/USER_GUIDE.md#install)。

v1.6.3 及后续官方 DMG 和应用均已通过 Developer ID Application（`AK9547694P`）签名与 Apple 官方公证（已装订票据），可对照 [SHA256SUMS.txt](https://github.com/Devilsparta/OpenScepter/releases/latest/download/SHA256SUMS.txt) 校验安装包。

## 首次使用配置指南

1. **授权。** 点菜单栏 OpenScepter 图标 →「打开主控制台…」→「首页」，允许「麦克风」和「辅助功能」。连接 WhisPrompt 时再开「输入监控」。[查看权限步骤](docs/USER_GUIDE.md#permissions)
2. **先试说。** 在「语音引擎」选「macOS 原生离线语音」。点进「首页」底部的演练沙盒，按住 [右 Option ⌥](docs/USER_GUIDE.md#keyboard) 或 [手持按键 A](docs/USER_GUIDE.md#hardware) 说话，松手看文字。首次使用按提示允许「语音识别」。
3. **想去口癖、顺语序或改稿？** 在「智能嘴替」填入 DeepSeek 的 `API Key`，保留 `https://api.deepseek.com` 和 `deepseek-flash`，也可换用其他兼容 OpenAI 的接口。点「测试主云端连接」，成功后点「保存配置」。测试会发出真实请求，可能计费。[查看模型设置](docs/USER_GUIDE.md#deepseek)
4. **想用豆包识别？** 在「语音引擎」选「火山引擎 · 豆包流式大模型 2.0」，填入 `AppID` 和 `Access Token`，`Resource ID` 选「2.0 小时版」（`volc.seedasr.sauc.duration`）。点「测试语音连接」，成功后点「保存配置」。[查看开通步骤](docs/USER_GUIDE.md#doubao)
5. **想比较两种 Qwen 识别效果？** 在「语音引擎」选[本地 Qwen3-ASR](docs/USER_GUIDE.md#qwen) 下载模型，用 Apple Silicon 离线识别，也可以选[阿里百炼实时流式](docs/USER_GUIDE.md#dashscope)，填入对应地域的密钥。默认开启的[智能人声探测](docs/USER_GUIDE.md#vad)会过滤短促敲击，没检测到说话就不提交识别。

密钥存放在本机 `~/Library/Application Support/OpenScepter/credentials.json`（权限 `0600`），普通配置在同目录的 `config.json`。填入模型密钥后，默认开启的「按键时零成本预热连接」可能在听写时提前联网，可在「智能嘴替」关闭。[了解语音与文字发往哪里](docs/USER_GUIDE.md#privacy)

## 环境要求 & 从源码构建

安装包适用于 **macOS 14.0 Sonoma 及以上、Apple 芯片**，无需 Xcode。源码使用 SwiftPM（Swift 5.10+），运行测试需要含 Swift Testing 的工具链，建议使用 Xcode 16 或更高版本。

```bash
git clone https://github.com/Devilsparta/OpenScepter.git
cd OpenScepter
swift test

# 编译 Release、生成图标并签名，输出 dist/OpenScepter.app
./scripts/bundle-app.sh

# 可选，一键构建并安装到 /Applications/OpenScepter.app
./scripts/install-local.sh
```

若 `xcode-select` 指向 Command Line Tools，可用 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` 临时指定 Xcode。

## 工程结构

以下列出主要文件和目录。

```text
OpenScepter/
├── Package.swift
├── README.md                           # 中文项目首页
├── README.en.md                        # 英文项目首页
├── docs/
│   ├── USER_GUIDE.md                   # 中文操作指南
│   └── USER_GUIDE.en.md                # 英文操作指南
├── scripts/
│   ├── bundle-app.sh                    # 构建、生成 Info.plist 并签名
│   ├── install-local.sh                 # 本机安装
│   └── package-release.sh               # 打包 DMG、ZIP 与校验文件
├── Sources/
│   ├── OpenScepterCore/                 # 核心库（可独立单测）
│   │   ├── Config/AppConfig.swift       # 配置模型与 0600 凭证持久化
│   │   ├── Hotkey/
│   │   │   ├── KeyCodeNames.swift
│   │   │   ├── HotkeyStateMachine.swift # 长按/单击/双击 ⌘A 避让状态机
│   │   │   └── HotkeyInterceptor.swift  # CGEventTap 全局拦截与优雅降级
│   │   ├── Audio/
│   │   │   ├── VoiceActivityGate.swift
│   │   │   ├── AudioDeviceManager.swift # CoreAudio 设备枚举与热插拔监听
│   │   │   └── AudioCaptureService.swift # 16kHz Int16 Mono PCM + 预缓冲 + RMS
│   │   ├── ASR/
│   │   │   ├── GzipCodec.swift          # libz RFC 1952 Gzip 编解码
│   │   │   ├── ASRProvider.swift        # ASR 抽象协议
│   │   │   ├── DashScopeRealtimeASR.swift
│   │   │   ├── LocalQwenASR.swift
│   │   │   ├── LocalQwenRuntimeManager.swift
│   │   │   ├── QwenRuntime/
│   │   │   ├── VolcengineProtocol.swift # 火山 V3 二进制帧编解码
│   │   │   ├── VolcengineBigModelASR.swift
│   │   │   └── AppleNativeASR.swift     # SFSpeechRecognizer 免 Key 兜底
│   │   ├── Hardware/                    # 接收器、手持按键与设备状态
│   │   ├── Skills/                      # 场景技能与语音改写
│   │   ├── Switcher/                    # 会话发现、跳转与轮盘选择
│   │   ├── LLM/
│   │   │   ├── LLMConnectionPrewarmer.swift # 共享连接池与按键预热
│   │   │   └── MouthpieceService.swift  # DeepSeek-Flash 非思考流式嘴替引擎
│   │   └── Bridge/FocusTextBridge.swift # AX 选区读取、Antigravity 自动全选与无损写回
│   └── OpenScepter/                     # 菜单栏主程序
│       ├── main.swift
│       ├── AppCoordinator.swift
│       ├── MicrophoneLevelPreviewer.swift # 实时试音
│       └── UI/
│           ├── FloatingCapsulePanel.swift # 无焦点悬浮胶囊 HUD
│           ├── StatusBarController.swift  # 菜单栏图标与快捷菜单
│           ├── MainConsoleWindow.swift    # 主控制台与侧栏导航
│           ├── SwitcherPanel.swift        # 会话与窗口切换轮盘
│           └── Pages/
│               ├── HomePageView.swift           # 首页、权限向导与演练沙盒
│               ├── KeyBindingPageView.swift     # 按键绑定与硬件舞台
│               ├── KeyboardWorkbench.swift      # 首页与按键绑定共用的键盘工作台
│               ├── VoiceEnginePageView.swift    # 语音引擎
│               ├── MouthpiecePageView.swift     # 智能嘴替
│               ├── SkillsPageView.swift         # 场景技能
│               └── HistoryAndVocabPageView.swift # 历史与词库
└── Tests/OpenScepterTests/
    ├── HotkeyStateMachineTests.swift
    ├── VolcengineProtocolTests.swift
    ├── MouthpieceServiceTests.swift
    └── ConfigStoreTests.swift
```

## 版本演进与底层架构细节

<details>
<summary><strong>📜 点击展开完整版本演进与底层技术实现（v0.3 – v1.6.4）</strong></summary>

以下记录保留各版本当时的操作方式。当前操作见 [v1.6.4 使用说明](docs/USER_GUIDE.md)。

- **v1.6.4 · 双云热备、远程会话与智能嘴替技能** · [完整发布说明](docs/RELEASE-1.6.4.md#中文说明)
  - **双云热备。** 主云端超时或服务异常时，同一轮自动切到备用云端（默认百炼 `qwen4-max`）。连续失败两次后暂停主云端 5 分钟，再试探恢复。两端都失败时保留听写原文。密钥按 Base URL 保存，切换或重启后仍可用。
  - **请求详情。** 展开历史记录可查主备路径、模型、耗时与切换原因。持久化路由日志不含密钥或用户文本。
  - **完成提醒。** Antigravity 实时核对会话状态，轮询只认明确的完成转换。状态稳定 2.5 秒后才提醒，审批和待输入请求仍即时显示。
  - **远程会话。** Antigravity 按侧边栏时间排序，短暂读不到时沿用最近的列表。Codex 结合本地数据库和侧边栏历史，可直接跳回远程对话。
  - **智能嘴替。** 单击 A 开始，按 C 切换技能或自由模式，再按 A 确认。选好技能后可静默改写原文，也可补充口述指令。按 B 或 Esc 取消。悬浮条和历史记录均显示技能。
  - **配置迁移。** 热词、待确认词条、技能、提示词和设置可智能合并或完整覆盖，排除 API 密钥与听写历史。
  - **历史滚动。** 列表按需渲染，每次加载 40 条。行内交互独立处理，500 条记录也能流畅浏览。

- **v1.6.3 原生审批伴随遥控、权杖滚轮防抖与 Antigravity 精准跳转**
  - 遵循「顺流而下」原则，不改写各 Agent 的审批策略，也不遮挡原生弹窗。Agent 发出请求后，右下角置顶的伴随卡片会同步显示待处理的审批与提问。点击即可跳回原会话，在原生界面处理后卡片自动消失。
  - WhisPrompt 权杖滚轮新增 `180ms` 同向步进防抖。焦点移到三个按钮的任一端就会停下，多滚一格也不会绕回另一端。
  - Antigravity 通过侧边栏的 `AXURL` 区分同名会话，准确跳回目标会话。相对路径 `app_data_dir` 现在以原始数据库的位置为基准解析。
  - 正式版界面只显示 `v1.6.3`，省去内部构建号。官方 DMG 与应用均已通过 Developer ID 签名与 Apple 公证。

- **v1.6.2（build 34）会话状态与 Agent 提醒**
  - Antigravity 会话列表会读取 SQLite 预写日志（WAL）中的最新变更。会话没有标题时，用预览文字代替。
  - 切换面板只读本机的 Antigravity、Codex 和 Claude Code 记录，按可用信息显示「运行中 / 待输入 / 已完成 / 已中断」。
  - Agent 完成任务或等待输入时，右下角会出现瓷白色卡片。悬停暂停倒计时，点击返回会话。对应应用在前台时默认静默，可用[两个测试按钮](docs/USER_GUIDE.md#agent-alerts)预览。
  - 日常滚轮反转只对 WhisPrompt 生效，其他鼠标和触控板沿用系统设置。

- **v1.6.1（build 32）保留句首与加快本地识别启动**
  - 人声门控改用滑窗投票，确认人声后补送开头的音频。拿起手持设备或松手后麦克风待命 25 秒，[了解预录和停止条件](docs/USER_GUIDE.md#vad)。
  - 托管 Qwen3-ASR 自动预热，松手后优先处理完整录音。

- **v1.6.0（build 31）本地人声门控与四引擎切换**
  - 本地门控结合频带能量、过零率和自适应底噪，保留约 350 ms 预录与 1.8 秒停顿。豆包的断句窗口调整为 1.6 秒。
  - 本地 Qwen3-ASR 通过独立的 Python 环境和 MLX 使用 Metal 加速，支持 0.6B / 1.7B、实时预览和自定义 WAV 转写端点。SwiftPM 无需第三方包。
  - 百炼 Qwen3-ASR-Flash 支持北京和新加坡地域，实时显示草稿并保留跨句识别结果。

- **v1.5.1（build 30）手持设备待机省电**
  - 接收器连接时清除残留的主机租约，移除每 25 秒一次的续租和设备轮询。后台每分钟只检查本机官方客户端的运行状态。
  - 根据手持端休眠、启动和握持通知更新状态。仅在最近 5 秒内有活动且设备未报告离线时才允许无线查询电量，收到电量后 3 秒内跳过重复查询。
  - 锁屏、息屏、系统休眠或退出时停止录音和预录，释放语音防休眠与主机租约。解锁和唤醒不会主动查询手持端。

- **v1.5.0（build 29）接收器热插拔自动切换**
  - 连接 WhisPrompt 后，首页显示硬件遥测与固件状态，「按键绑定」直接打开 60 fps 手持硬件 3D 舞台。默认由按键 A（`F17`）和 Protocol v2 接管。点舞台顶部「键盘备用」可暂时改用键盘，重新插入接收器后自动恢复硬件模式。
  - 拔出接收器或未连接硬件时，首页直接显示键盘快捷键和输入麦克风工作台。默认按住右 `Option ⌥` 语音直输，单击使用智能嘴替。`⌥ S` 切换大模型会话，`⌥ C` 打开技能预选并前进一项，重复按可循环，`Esc` 或 `Return` 退出预选。窗口切换可一键设为 `⌥ W`。
  - 在「按键绑定」可选麦、试音、录制触发键、互换长按与单击、调整长按阈值。试音只在本机显示电平，15 秒后自动停止。换麦、离开页面或开始录音也会停止试音。菜单栏「输入麦克风」可切换设备或恢复自动优先。
  - 两种模式分别保存触发键、输入麦克风、长按阈值和长按 / 单击动作。键盘默认的 `⌥ S` 与 `⌥ C` 可清除或恢复，手动录制的全局组合键在两种模式都生效。键盘模式不反转普通鼠标滚轮。

- **v1.4.7（build 28）全局技能保口吻、顺语序，智能嘴替支持整句调整**
  - 「🌐 全局技能」默认按自然顺滑档整理口述，把句尾纠音和追补内容放回对应位置，保留“吧”等自然语气词。例如“他又给我提了一两个诉求吧，算是。” → “他算是又给我提了一两个诉求吧。”
  - 使用「智能嘴替」时，点名改词只改指定部分。说“修一下语序”或“把倒装顺一下”可整理整句或整段，同时保留代码标识符、路径、URL、数字和原有排版。
  - 首次加载旧配置时，两份提示词分别升级。旧默认模板和空白的全局模板会更新，手动改写的内容、嘴替生成模板与个人附加规则均保留。

- **v1.4.6 滚筒切换器采用固定中心指针和局部渐隐刻度**
  - 橙色箭头和序号胶囊固定在面板正中，与焦点卡片水平对齐。内圈刻度与外圈卡片按相同角速度滚动，共用入场动画和边界回弹。向左展开时，刻度弧镜像显示在右侧。
  - 每个条目对应一根主刻度，相邻两项之间有三根细分刻度。只有中心附近的刻度可见，越靠近上下边缘越淡。首项上方和末项下方不绘制额外刻度。
  - 鼠标悬停相邻卡片时，对应主刻度会点亮并略微伸长，中心指针和读数保持不动。点击卡片确认切换，点击刻度弧或空白区域关闭面板。

- **v1.4.4 日常滚轮与切换面板可分别设置方向**
  - 打开「按键绑定」→「滚轮」→「滚轮步进与方向」，可切换「反转 WhisPrompt 日常滚轮方向」。设置立即生效，3D 舞台的滚轮标注会显示开启或暂停状态。新装和升级默认开启，已明确关闭的设置会保留。
  - v1.4.4 最初会反转所有离散滚轮。当前修复版只反转 WhisPrompt 滚轮的垂直方向，其他鼠标和无法识别的设备沿用系统设置。水平滚动、触控板和 Magic Mouse 的连续滚动、手势及惯性事件保持原样。暂停 OpenScepter 或进入纯键盘模式后停止反转。
  - 切换面板打开时，滚轮只使用「反转切换面板滚轮方向」设置。两个开关互相独立，无需修改 macOS 的系统滚动设置。

- **v1.4.3 应用与 AI 会话切换器光晕修复**
  - 滚筒面板扩展至 `544 × 612 pt`，焦点卡片外侧留出约 85 pt，让橙色光晕和阴影自然淡出。每张卡片在 3D 旋转和景深模糊前都预留透明空间，避免滚动时光效被裁切。
  - 仍按原有的 468 pt 视觉宽度决定向左或向右展开。鼠标悬停和点击只作用于圆角卡片，点击卡片外的光晕或空白区域即可关闭面板。

- **v1.4.2 智能嘴替读取最新草稿，按 C 安全取消**
  - 在 Antigravity、VS Code、Cursor 等 Electron / Chromium 编辑器里连续改词或追加听写段落时，智能嘴替从编辑器实时复制文本，避免用上一次粘贴前的旧草稿覆盖新内容。快速结束录音也会等本次读取完成。
  - 智能嘴替录音时单击 C 会取消录音并提示「已取消智能嘴替」，不会向输入框发送退格键。空闲时 C 仍按原有绑定执行。
  - 默认模型改为 [DeepSeek-V4.1-Flash](https://api-docs.deepseek.com/zh-cn/quick_start/pricing/)（`deepseek-flash`）。首次升级时仅迁移 DeepSeek 官方接口的旧模型名 `deepseek-chat`，保留自定义模型及其他服务商的配置。后续手动修改模型名会被保留。

- **v1.4.1 按键预热大模型连接（0 Token）**
  - 按下 A 键或键盘语音快捷键开始预录时，OpenScepter 在后台向配置的模型接口发送无请求体的 `HEAD`。预热不携带 API Key、音频或提示词，不调用模型推理。未填写 API Key 时跳过预热。
  - 智能嘴替与技能改写共用一个持久的 `URLSession`。服务端支持 HTTP/2 且连接仍可用时，松手后可复用录音期间建立的 TLS 连接，减少握手等待。实际效果取决于网络与服务端的连接策略。
  - 同一协议、主机和端口的预热请求不会并发重复发送。收到 HTTP 响应头（包括 401、404、405）或流式请求成功后，15 秒内跳过重复预热。探测超时为 4 秒，失败不影响录音。

- **v1.4.0 独立「🌐 全局技能（所有应用默认兜底）」+ 内置第 8 个普通技能「温柔伴侣（女友专属）」**：
  - **4 级技能生效优先级**：`长按 C 临时预选 > 当前应用专属技能 > 🌐 全局技能（默认开启） > 原话直出`。平时直接按住 A 说话，未命中特定 App 技能时自动走「🌐 全局技能」执行去口癖/改口整理、同音上下文纠错、句内口头指令并叠加全局个人偏好规则；内置极短句智能免打扰阈值（纯短语如“好的/收到” 0ms 直出，含“嗯/不对/翻译”等口癖改口词的短句仍精准触发整理），并在「场景技能」页左侧置顶提供 4 张专属配置卡与实时试炼场；
  - **内置普通场景技能 #8「温柔伴侣」（`gentle_partner`）**：排在 `职场即时消息` 之后，默认加入长按 C 键快捷切换环且关闭短句跳过保护（哪怕 4 字短句如“随便你吧”也完整润色为温和耐心、自然松弛的高情商回复，拒绝油腻土味与客服腔）；老版本 `config.json` 升级时自动无损插入且 100% 保留既有自定义技能规则。
- **v1.3.0 硬件原生「长按 C 技能预选胶囊 → 单击 C 循环切技能 → 按住 A 说话松手即生效」**：
  - 针对 WhisPrompt 固件在按住按键 A 期间硬件层防误触锁死 B/C 无线发射的物理特性，全新推出零冲突原生技能预选交互：`按键 C · 长按` 默认绑定为 `.skillQuickPicker`（老用户无感自动迁移），平时未唤出胶囊时单击 C 仍保持 `0ms` 极速退格、双击 C 仍为 `⌘Z`；
  - 长按 C 约 `0.25s` 立即弹出白瓷毛玻璃「技能预选胶囊」并默认切到首个技能（如 `⚡ 职场即时消息`），单击 C 循环切换 / 双击 C 连跳两格 / 按 B 或 `Esc` 或点击外部取消（6 秒无操作自动收起）；随后按住 A 键说话即原地无缝过渡为听写胶囊并常驻显示已选技能徽标，松开 A 键 100% 按预选技能改写上屏（含短句直达），说完自动归零恢复默认。
- **v1.2.2 聆听期按住 A + 按 C 即切即生效 & 快速连按 C 1:1 计步**：
  - 按住按键 A 说话期间，按 C 键即刻切换并同步锁定当前高亮技能，**松开 A 键直接按高亮技能生效**（无需再额外按确认键），顶部胶囊徽标与底部宽幅跑马灯实时同步；按 B 键可随时收起预览条或一键直选首个技能；
  - 升级 `ChordedSkillGestureTracker` 支持快速连按 C 键（`trigger + trigger + double`、`trigger + double` 及键盘回退 `⌘Z`）严格实现 **物理按 N 下 C = 精准推进 N 个技能**，彻底消除快速多步切换时的固件双击吞步。
- **v1.2.1 按住 A 键 + C/B 实时盲切场景技能协议级修复（`0ms` 触发 + 双通道全拦截）**：
  - **`.trigger` `0ms` 即时响应 + 双击 C 快照精确还原（`ChordedSkillGestureTracker`）**：物理按下 C/B 在 `0ms` 即刻刷新 HUD 技能跑马灯并支持重按（`.longStart`）不丢包；双击 C 自动还原双击前高亮的技能再锁定，绝不错锁下一格；
  - **Pre-Roll 早按期 `0ms` 自动升格 + `CGEventTap` 板载固化键码全通道拦截**：同时按下 `A + C/B`（`0~300ms` 早按期）立刻升格为激活态听写并弹出宽幅技能跑马灯；当接收器处于板载键盘模式（`Report ID 0x01`：`F17` + `Backspace` / `⌘Z` / `Return`）时同样精准拦截转化为技能切换/锁定，空闲打字 100% 放行。
- **v1.2.0 3D 弧形滚筒切换器物理引擎 + 硬件 HID 1:1 滚轮刻度精准直连**：
  - **硬件级 `Report ID 0x02` 滚轮 1:1 步进 + 智能滚动量化器（`SwitcherScrollQuantizer`）**：直接在 IOHID 回调层解析 WhisPrompt 手持端 `0x02` 滚轮物理刻度（1 格严格切换 1 张卡片、0% 空闲开销、完全免疫 macOS 系统滚轮加速度与罗技 G HUB 干扰），支持 160ms `CGEvent` 去重、触控板惯性滑行过滤、12pt 余数保留量化以及「反转切换面板滚轮方向」开关；
  - **120Hz 零空闲功耗 3D 圆柱滚筒物理引擎与流光导轨**：彻底以真实业务 ID 渲染卡片，实现真实 3D 圆柱弧面投影、X/Y 轴双视角 3D 倾角、光学景深微模糊、连续暖橙焦点高光插值、扇形展开、触顶/触底欠阻尼弹性回弹，以及随滚轮速度流动的高光弧形导轨与精细刻度线。
- **v1.1.0 聆听期按住 A + 单击 C / B 实时盲切场景技能**：
  - 按住按键 A 说话期间（含 Pre-Roll 早按阶段），**单击按键 C** 在白瓷胶囊内呼出技能跑马灯循环预览（`原话直出` + 所有加入切换环的场景技能），**单击按键 B 或双击按键 C** 即可锁定确认，不触发退格/回车；仅按 C 未确认时松开 A 保持原样不误触；手动确认的技能自动跳过短句字数阈值，随时在任意应用按需调出 `职场即时消息`、`口述直译英文` 或切回 `原话直出`。
- **v1.0.0 免硬件友好化（纯键盘一等公民双模体验）**：
  - **纯键盘免硬件模式**仅需「麦克风 + 辅助功能」两项授权。v1.5.0 起未连接接收器时自动启用，`standaloneKeyboardMode` 仅用于手动选择键盘备用模式。
  - **MacBook 单修饰键按住直输 / 单击嘴替 + 组合键防误触护栏**：`HotkeyInterceptor` 监听 `.flagsChanged`，原生支持 `右 Option (61)`、`右 Command (54)`、`F5`、`F6` 等单键录制与触发，不阻断系统修饰态；按住期间若按下任何其他键（如 `右 Option + 方向键` 跳词或 `⌥ + S` 呼出会话切换），立即静默中止预录/会话，日常打字零冲突；
  - **纯键盘全局会话 / 窗口切换快捷键**：可自由录制 `aiSessionSwitcherShortcut` / `windowSwitcherShortcut`，呼出弧形轮盘后支持鼠标滚轮、触控板双指滑动、上下方向键直选、回车确认与 `Esc` 取消。

- **零依赖原生性能**：纯 Swift / AppKit / SwiftUI / CoreAudio / AVFoundation，直接链接系统 `libz`，无 Electron、无重型运行时。
- **硬件按键三态精确拦截（`HotkeyStateMachine`）**：
  - 默认接管 `F17`（keyCode `64`，可在「按键绑定」修改），自动忽略系统长按 `autorepeat`；
  - **按住说话 → 语音直输（Dictation）**：按下瞬间启动预录音环形缓冲（防吞开头第一个字），按住满 `240ms`（可调）进入实时语音直输，松开自动上屏；
  - **单击说话 → 智能嘴替（Mouthpiece）**：短按 `< 240ms` 松开后进入 `180ms` 双击避让窗口，**自动识别并静默避让硬件双击发出的 `⌘A` 全选**；若无 `⌘A` 则提取当前选区/草稿，开启口述修改或空框生成，再次单击 `F17` 改写上屏，`Esc` 随时取消。
- **专属 USB 麦克风锁定 + 热插拔监听**：
  - 基于 CoreAudio 同时匹配设备名称与 UID，默认以 `"WhisPrompt"` 关键字自动精准锁定真机 `"WhisPrompt Mic Stream"` USB 声卡（兼容旧配置平滑迁移）；
  - 拔出时自动无缝回退至系统默认输入设备，插入后自动切回，也可在菜单栏「输入麦克风」手动选择设备；
  - `AVAudioEngine` + `AVAudioConverter` 实时重采样输出 **`16000 Hz / 16-bit PCM Int16 / Mono`**，每 `100ms`（`3200 bytes`）一帧并计算归一化 RMS 驱动 HUD 声波。
- **v0.3 100% 只读真机硬件遥测（`DeviceTelemetryMonitor`）**：
  - **通道 A（USB CDC 串口只读查询）**：短打开 `/dev/cu.usbmodem*`（`115200 8N1`）仅发送 `STATUS`、`PAIR INFO`、`CHANNEL STATUS` 3 条只读查询后立即关闭，实时展示接收器固件版本（如 `v0.5.13`）、序列号、配对手持端 MAC 与 2.4G 信道；
  - **通道 B（Vendor HID `0xFF00` 实时电量监听）**：非独占 `IOHIDManager` 监听 Protocol v2 19 字节帧，实时同步手持端电量百分比、充电状态、电池电压与在线状态，并在首页、侧边栏底部卡片与菜单栏下拉菜单同步呈现；
  - **官方客户端进程冲突检测**：自动识别后台运行的官方 `WhisPrompt.app`，提供「退出官方客户端并完整接管」一键操作，并在退出后自动重新挂载 HID 电量通道与热键监听；全程绝不发送任何固件写入/OTA/Factory 指令。
- **火山引擎豆包流式语音大模型 2.0 + 免 Key 兜底**：
  - 严格实现火山 V3 SAUC 二进制 WebSocket 协议（标准 RFC 1952 Gzip 首包、音频分片、结束尾包、服务端带/不带 `sequence` 响应帧与错误帧解析），支持个人热词注入（`corpus.context`）与一键连接鉴权测试；
  - 内置 `AppleNativeASR`（`SFSpeechRecognizer`），无 Key 也可零门槛体验。
- **DeepSeek-Flash 非思考智能嘴替**：
  - OpenAI Chat Completions 兼容流式客户端，默认 `deepseek-flash` 并顶层注入 `"thinking": {"type": "disabled"}`（同时忽略 `reasoning_content`），极速低延迟吐字；
  - 内置 **有原文修改（Modify）** 与 **空框生成（Generate）** 两种模式，可在「智能嘴替」自定义提示词或恢复默认模板。
- **智能嘴替的选区与全文读取**
  - Electron、Chromium 和「智能嘴替」页中额外添加的应用有选区时，只发送 `⌘C`。若 280 毫秒内剪贴板没有变化，尝试从辅助功能读取选区。
  - 没有选区且开启「无选区时自动读取全文」时，发送 `⌘A`，等待 75 毫秒后发送 `⌘C`，最多等待 320 毫秒。复制到非空草稿后恢复剪贴板并用右方向键收起高亮，写回前重新全选。没有复制到文本时进入生成模式，不读取可能过期的 `AXValue`。
  - 未加入列表的原生 macOS 应用仍优先通过辅助功能读取选区和草稿。关闭自动读取全文后，Chromium 无选区时也会使用原有的辅助功能读取方式。
  - 复制前备份多种剪贴板格式。写回时先确认前台应用，再粘贴结果并等待宿主读取。若前台应用已切换，保留结果供手动粘贴。
- **v0.9.0 嘴替改词每日自动总结入库 + 改良版「场景技能（Skills）」引擎**：
  - **嘴替改词记忆与每日自动总结（`VocabularyMemoryMiner` & `VocabularyMemoryStore`）**：0ms 本地确定性词级差异提取，内置双安全护栏（禁止单字替换自动扩展上下文短语如 `你有毒吗 => 你有读吗`、ASCII 词边界与相邻专有名词对齐如 `Melos CI => Melos CLI` 并联动加入豆包热词），结合 DeepSeek 每日自动总结（无 Key 自动降级本地统计）与待确认词条一键入库；
  - **改良版按应用挂载「场景技能（Skills）」引擎（`VoiceSkill` / `OfficialSkillsImporter` / `SkillRewriteService`）**：内置 7 大预设（职场即时消息、口述直译英文、AI 提示词、AI 编程指令、汇报周报、得体邮件、结构化笔记），支持只读无损迁移原版 WhisPrompt `skills.json`（保留自定义 `tone`、`global.rule` 与应用绑定）、**短句免打扰 0ms 直出保护**（默认 `< 10` 字日常短句直接上屏，翻译类默认关闭）、零丢字网络异常保底原话上屏，以及独立白瓷双栏「场景技能」配置页与内置实时技能试炼场。
- **v0.8.0 原版体验对齐与四大核心升级（开箱即用默认配置 + 光标侧边暗色磨砂弧形滚轮卡片流 + 强前置/防误拉起切换 + 0ms 并行流式跳字）**：
  - **开箱即用默认配置 + 豆包 2.0 自动优先锁定 + 原版个人词库导入与实时同音纠错（`VocabularyCorrector`）**：出厂滚轮默认绑定 `短按 = 应用窗口切换`、`长按 = 大模型会话切换`（`v0.7.0` 旧默认自动平滑迁移）；配置火山密钥后自动锁定 `volcengine`（新增 `preferAppleNativeASR` 仅在显式选择原生识别时置 `true`）；内置 20 个高频研发热词并只读自动合并原版 `personal-voice-vocabulary.json` 已批准词条，同时注入豆包 2.0 与 Apple 原生 `contextualStrings`，支持 `"误识词=>目标词"` 规则与高频桌面/AI 同音词（如 `大模型绘画 → 大模型会话`、`anti-gravity → Antigravity`）在流式跳字与最终结果上同步实时纠错；
  - **消除 HID `0x04` 与键盘 `F17~F20` 双通道串台 + 双独立光标侧边暗色磨砂弧形滚轮卡片流**：HID `0xFF00` 在线时静默吞掉键盘通道回声绝不重复触发，纯键盘回退模式按住满 `240ms` 立即弹出 `.longStart`；彻底拆分 `.windows`（默认 MRU 选中 `index = 1` 上一应用实现双击滚轮秒速 `Alt+Tab`，过滤自身/小浮窗/空辅助窗）与 `.aiSessions`（`工作中` 置顶 + 支持「按住拨轮松手即跳」与「长按呼出单击确认」双确认手感）为两个纯粹独立模式，并重构为跟随光标侧边展开的深色磨砂 7 卡圆弧轮盘（`-3...+3` 渐进缩放/透明/发光弧线导轨与边界弹簧回弹）；
  - **macOS 14+ 强制前置激活 + 严禁 Codex 冷拉起原生客户端 + Antigravity 左侧边栏空间剪枝极速 AX 点击**：统一通过 `NSApp.yieldActivation` + `activateIgnoringOtherApps` + `kAXFrontmostAttribute` 与 `CGWindowID`/标题精准定位多窗口；补齐 Codex `session_meta` 的 `cwd`/`source`，优先激活已打开终端/IDE 窗口，严禁冷启动未运行的 `ChatGPT.app` / `WhisPrompt.app`；Antigravity 支持多窗口直跳及 `maxDepth=28, maxNodes=6000` 右侧主编辑区空间剪枝（`x > winX + 440`）极速左侧边栏点击（`< 15ms`）+ `55ms` 自动 `⌘L` 聚焦；
  - **0ms 并行零延迟流式采集 + 胶囊实时收音麦克风与引擎微标 + `AXWebArea` 精准过滤**：白瓷聆听胶囊实时显示当前收音设备（`🎙 手持端麦` / `🎧 <设备名>`）与识别引擎（`豆包2.0` / `原生识别`）；`FocusTextBridge` 排除 `AXWebArea` 及 `height > 240pt` 容器回退至屏幕底部居中黄金视线处（`visibleFrame.minY + 72pt`）；已授权麦克风时第 `0ms` 同步启动 `AudioCaptureService` 写入 FIFO `AsyncStream` 队列并与 WebSocket 握手并行，首字跳出更跟手。
- **v0.7.0 3D 按键修正 + 输入框上方流式字幕 HUD + 全按键自由改键 + 滚轮大模型会话切换（原生攻克 Antigravity！）**：
  - **3D 舞台 `按键 A / B / C` 映射修正（`ABC` 零交叉布局）**：修正 WebGL2 舞台 `PART_NAMES`（`A=按键1`、`B=按键2`、`C=按键3`）、法线与聚焦镜头预设，并采用 1:1 零交叉五组引线布局（左：`按键 B / 按键 C`；右：`按键 A / 滚轮 / 触控板`）；
  - **焦点输入框正上方实时流式字幕 HUD + 严格 FIFO 音频帧管线**：自动查询焦点输入框屏幕坐标（AX 左上角 → AppKit 左下角）并将胶囊 HUD 精准悬浮在输入框正上方 `14pt`（空间不足自动下翻、不可读时优雅回退至 Dock 上方 `54pt`），采用 `HUDTextFormatter.slidingTail` 实时跳字尾窗、明确目标宽度防 `320pt` 初次裁切、`AsyncStream` 严格 FIFO 音频帧发送及火山 ASR 低延迟参数（`end_window_size=600`、`force_to_speech_time=500`）；
  - **全按键（`A / B / C / 滚轮`）× 全手势（`单击 / 双击 / 长按`）自由改键**：支持任意绑定「语音输入 / 智能嘴替 / 大模型会话切换 / 应用窗口切换 / 自定义组合快捷键 / 无动作」，内置 `⌘/⌥/⌃/⇧` 实时录制与常用预设胶囊、纯快捷键零麦克风误唤醒及旧版 `v0.6.0` 配置无损自动迁移；
  - **滚轮全大模型会话切换 + 桌面窗口切换**：直接只读 SQLite3 查询 Antigravity `conversation_summaries.db`（识别 `Running` 运行中会话）、Codex `session_index.jsonl`、Claude Code `.jsonl`（排除 `-antigravity-bridge`）、Cursor 与桌面窗口；内置 **Antigravity 双保险原生直跳**（通道 A `<40ms` AX 侧边栏直点 + `⌘L`；通道 B `⌘K` 搜索粘贴 + `Return` + `⌘L` 并无损还原剪贴板）与物理滚轮闭环接管。
- **v0.6.0 系统性架构对齐与原厂级 WebGL2 3D 舞台重做**（详见 `docs/OFFICIAL_REVERSE_SPEC.md`）：
  - **Protocol v2 硬件手势状态机修复 + 无线麦克风防休眠 `voice_inhibit`**：`Report ID 0x04` 的 `.trigger (5)` 仅启动音频预录 `Pre-Roll`、发送 19 字节 `voice_inhibit (field=0x0A)` 唤醒无线 RF 麦并挂载 `2.0s` 孤儿超时保护，彻底解决长按不能输入与单击嘴替闪退；
  - **`AVCaptureSession` 音频采集引擎 + Stereo→Mono 混音 + `tanh` 软限幅数字增益 AGC**：通过 `AVCaptureDevice(uniqueID:)` 精确绑定 `WhisPrompt Mic Stream`，混合全部有效声道并对无线麦低电平（`~0.6% RMS`）施加 `4.8x` 平滑软限幅数字增益；
  - **辅助功能预热与剪贴板保护**。切换应用时预热 Antigravity / Electron 无障碍树。粘贴后等待编辑器处理输入，HUD 嘴替胶囊提供「完成」与「取消」按钮。
  - **100% 离线自包含 WebGL2 原厂级 3D 舞台 + 双模本地 CAD `.glb` 加载器**：运行期按需通过 macOS `Compression`（Brotli）内存直读本机官方 10 部件 CAD `.glb`（未安装时无缝回退程序化 10 部件倒角网格，Git 仓库零官方模型字节），完整复刻 3/4 阶 Toon 工业着色、黑屏/AG 玻璃冷高光 Shader、2048×2048 PCF 软阴影、ACESFilmic 色调映射、4 套原厂配色斜向流光换肤、9 自由度指数弹簧与 60fps 实时 3D 锚点投影。
- **v0.5 工业美学巅峰升级（1:1 赛博切角棱面 3D 机身 + 无边框全画布折线舞台 + 右侧滑出抽屉）**：
  - 全局通透 `#F4F5F7` 开放式画布 + 左侧 `184pt` 独立悬浮纯白大圆角胶囊侧边栏（`/OpenScepter_` 橙黑等宽字标、纯炭黑 `#1A1A1D` 选中态胶囊、底部像素机器人实时状态 Popover 与极简工具钮）；
  - 纯 Swift `NSBezierPath` + `SCNShape` 毫米级 1:1 建模 **不对称 8 顶点切角棱面机身**（正面左黑 AG 玻璃竖条 + 右亮橙大触控板 + 顶部 5 道 65° 微雕斜纹格栅 + 右上 45° 斜肩 `按键 A` + 左上斜屋脊 `按键 B` + 左侧壁 `按键 C` + 右侧微凸 2.2mm 齿纹 `滚轮` + 底部金属 Type-C）；
  - 默认三面立体透视姿态 + 底部 **4 色圆点换肤胶囊**（`活力橙 / 曜石黑 / 钛蓝灰 / 陶瓷白`）+ 满幅 5 组无边框建筑制图两段式折线键帽标注 + 点击任意按键/标注右侧优雅滑出 `310pt` 纯白编辑抽屉。
- **v0.4.1 原生 Protocol v2 `Report ID 0x04` 实体按键手势驱动 + Host Keepalive 保活**：
  - 完整直连真机 Protocol v2 实体按键流（`Report ID 0x04` 13B/19B 手势帧，支持按键 A / B / C / 滚轮的 `single` / `double` / `longStart` / `longEnd` / `trigger`），彻底解决 `app-0.5.13` 固件 `KEYMAP` 全零不发键盘事件的问题；
  - 内置 HID + CDC 双通道 25 秒定时 `KEEPALIVE` 保活（持续续期 90 秒主机模式租约）；
  - 保留原版副键习惯（按键 B 单击回车 / 双击 `Option+Return`，按键 C 单击退格 / 双击 `⌘Z`，按键 A 双击 `⌘A` 全选）；
  - 将「输入监控（Input Monitoring）」提升为核心必选授权引导，并支持一键重启进程使新授权立即生效，且 3D 机身舞台实时回显真机按键物理按压与信号胶囊！
- **v0.4 持久化本地代码签名 + 原生权限向导 + 3D SceneKit 机身舞台**：
  - `scripts/generate-icon.swift` 自动绘制橙色像素小机器人 `AppIcon.icns`；`scripts/bundle-app.sh` 自动签发 10 年期本地代码签名证书（`OpenScepter Local Signer`），Designated Requirement 固定为 `identifier "com.openscepter.app" and certificate root`，后续无限次重编升级不再导致 macOS TCC 辅助功能权限失效（同时支持无 Xcode / CLT beta SDK 自动回退编译）；
  - 提供 `scripts/install-local.sh` 一键编译、自动清理旧 `cdhash` 权限缓存、安装到 `/Applications/OpenScepter.app` 并启动；
  - 首页内置「原生权限快速就绪向导」（麦克风 / 辅助功能含一键 `tccutil reset` 自愈 / 输入监控），0.6 秒实时自动感知授权，零手动刷新；
  - **复合 HID `0xFF00` 真机电量修复**：同时匹配 `PrimaryUsagePage` 与 `DeviceUsagePairs` 数组，支持 Output → Feature 报告回退；
  - **60fps SceneKit 3D PBR 悬浮机身舞台**：支持 `橙白 / 岩灰 / 曜黑` 配色切换、鼠标拖拽阻尼旋转、点击按键自动聚焦并沿法线浮起发出暖橙点光源辉光、实时 3D 空间投影动态引线，以及真实硬件按键按压时的 3D 物理内陷回弹！
  - 温暖浅雾灰 `#F3F4F6` 窗口底 + 左侧 `210pt` 导航栏 + 右侧 `34pt` 超大圆角白瓷画布，内置纯 SwiftUI 矢量眨眼像素小机器人吉祥物；
  - v0.4 当时的五大功能页：**首页**（设备舞台、今日字数/改写次/节省时间统计卡、内置可现场按 `F17` 体验的演练沙盒）、**按键绑定**（硬件 4 锚点交互图与一键 180° 互换长按/单击动作）、**语音引擎**（双大卡切换与带小眼睛显隐的凭证表单）、**智能嘴替**（DeepSeek-Flash 非思考开关、运行中应用一键加入白名单、双模式 Prompt 定制）、**历史与词库**（可展开改写过程与胶囊标签热词库）；
  - 启动时注入标准 macOS `Edit` 菜单，确保 `LSUIElement` 菜单栏应用在任何输入框均可丝滑响应 `⌘V` / `⌘C` / `⌘A` / `⌘Z`。
- **不抢焦点的顶部白瓷毛玻璃胶囊 HUD**：
  - `NSPanel`（`.borderless`, `.nonactivatingPanel`, `.statusBar`），跨桌面与全屏应用悬浮显示，全程绝不抢夺当前输入框焦点；
  - 语音直输采用墨黑麦克风脉冲 + 7 根 `#FF791B` 真实 RMS 动态声波柱；智能嘴替切换为迷你橙黑像素小机器人 + `#3975FF → #C893F1 → #FF9B4F` 三色流光环，流式吐字或手动复制兜底时平滑向下展开为 `460pt` 白瓷结果卡。

</details>

## 免责声明与商标说明（Disclaimer）

1. **独立开源项目。** OpenScepter 由社区独立开发，与 WhisPrompt 官方团队及其关联公司没有隶属、合作、授权或背书关系。
2. **商标与设备互操作。** WhisPrompt、Antigravity、Claude Code、Codex、Cursor、火山引擎、豆包、DeepSeek 等名称仅用于说明兼容性，商标归各自权利人所有。与用户自有设备的通信包括按键监听、状态查询和连接保活，不刷写固件。
3. **资产与数据。** 本仓库不包含第三方闭源二进制、专有 3D 模型或真实密钥。凭证、历史与个人词库保存在本机。语音和文字按所选服务直接发送，OpenScepter 没有自建中转服务器。

## 开源协议

基于 [MIT License](LICENSE) 开源。
