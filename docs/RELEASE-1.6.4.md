## OpenScepter v1.6.4

- **Dual-cloud hot standby.** If the primary fails, the backup takes over in the same turn. The default deadlines are 6 seconds for the primary and 12 for the backup or a single provider. After two consecutive failures, the circuit breaker bypasses the primary for five minutes, then allows one recovery probe. If neither cloud can clean up dictation, you get the original transcript.
  - The backup defaults to Alibaba Cloud Bailian `qwen4-max`. Choose `qwen4-35b-a3b`, `qwen3.8-max`, `qwen3.8-flash`, `deepseek-v4.1-flash`, or switch to Volcengine Ark, Zhipu, DeepSeek or Custom. Fast mode sends `enable_thinking: false` to DashScope and `thinking: {"type":"disabled"}` to DeepSeek, Ark and Zhipu.
  - One Porcelain settings card manages both clouds. Keys persist by Base URL in `llmAPIKeysByBaseURL` (file mode `0600`) across switches and restarts. Use **停用备用** to pause the backup and **恢复已存 Key** to reuse its saved key.
- **See which cloud answered.** Expand a history entry to see route, model, latency and failover reason. Older entries still open. Persistent `os.Logger` notices (`DualCloudLLM`, `.notice`) exclude keys and user text.
- **Fewer premature completion alerts.** Antigravity’s `Stop` hook checks the live database read-only and suppresses subagents, `not_fully_idle != 0`, `RUNNING` and pending `ask_question` requests. Polling requires a clear active-to-completed transition. All completion alerts wait for 2.5 seconds of stable state. Approvals and input requests appear immediately.
- **Find remote desktop sessions.** Antigravity reads relative sidebar times, estimates missing times from neighbors, skips embedded external webviews and keeps the last good list for 15 seconds. Codex combines read-only global-state SQLite records with sidebar chat-history buttons. Stable IDs let you reopen the right chat directly.
- **Choose a skill in Smart Mouthpiece.** Tap A, cycle through skills and freeform with C, then tap A to confirm. A preselected skill carries over. With a skill, stay silent to rewrite source text or speak to add instructions. In freeform, speak to draft or edit, or stay silent to dismiss. B or Esc cancels. Skill badges appear in the HUD and history.
- **Move settings without keys.** Export and import hotwords, pending vocabulary, skills, prompts and portable settings. Smart Merge combines hotwords and removes duplicates. Full Replace overwrites portable data. Both exclude API keys and dictation history.
- **Smoother history scrolling.** A `LazyVStack` loads 40 records at a time. Each row handles its own interactions, and unrelated coordinator updates no longer refresh the list, even at 500 records.

## 中文说明

- **双云热备。** 主云端失败时，备用云端在同一轮接手，无需重说。双云模式下主云端默认限时 6 秒，备用或单云限时 12 秒。主云端连续失败两次后熔断 5 分钟，再进入半开状态，放行一次请求探测恢复情况。两端都无法整理听写时，保留语音识别原文。
  - 备用默认使用阿里云百炼 `qwen4-max`，也可选 `qwen4-35b-a3b`、`qwen3.8-max`、`qwen3.8-flash`、`deepseek-v4.1-flash`，或切换到火山方舟、智谱、DeepSeek、自定义接口。极速模式向 DashScope 发送 `enable_thinking: false`，向 DeepSeek、方舟和智谱发送 `thinking: {"type":"disabled"}`。
  - 主备共用一张瓷白设置卡。密钥按 Base URL 存入 `llmAPIKeysByBaseURL`，文件权限为 `0600`，切换平台或重启后仍保留。可随时「停用备用」或「恢复已存 Key」。
- **查看请求走了哪条线路。** 展开历史记录即可查看主备路径、模型、耗时和切换原因，旧记录仍可查看。`os.Logger` 以 `DualCloudLLM` 分类、`.notice` 级别持久记录路由事件，日志不含密钥或用户文本。
- **减少过早弹出的完成提醒。** Antigravity 的 `Stop` 钩子实时只读核对数据库，排除子智能体、`not_fully_idle != 0`、`RUNNING` 和待答的 `ask_question`。轮询只认明确的活跃到完成转换。所有完成提醒都等状态稳定 2.5 秒再弹出，审批和待输入请求仍即时显示。
- **找回远程桌面会话。** Antigravity 解析侧边栏相对时间，借相邻条目补齐缺失时间，跳过内嵌外部网页，并缓存最近一次有效列表 15 秒。Codex 只读查询全局状态 SQLite 数据库，结合侧边栏聊天历史按钮，以稳定 ID 直接打开目标会话。
- **智能嘴替可选技能。** 单击 A 开始，按 C 循环切换技能与自由模式，再按 A 确认。已预选的技能会保留。有技能时，静默确认即可改写原文，开口则结合口述指令处理。自由模式下，说话可起草或改稿，静默则收起。按 B 或 Esc 取消。悬浮条和历史记录均显示技能标签。
- **迁移配置不带密钥。** 可导出、导入热词、待确认词条、技能、提示词和可迁移设置。「智能合并」将两边的热词合并去重，「完整覆盖」用导入内容替换可迁移数据。两种方式均排除 API 密钥和听写历史。
- **历史列表滚动更流畅。** `LazyVStack` 按需渲染，每次加载 40 条。每行独立处理交互，列表不再随无关的协调器状态变化刷新，积累到 500 条也能流畅浏览。

**macOS 14+ · Apple silicon** · The app and DMG are signed with Developer ID Application (`AK9547694P`) and notarized by Apple with stapled tickets. The app uses Hardened Runtime. 应用已启用强化运行时，应用和 DMG 均已签名、通过 Apple 公证并装订票据。

Install or upgrade with Homebrew / 通过 Homebrew 安装或升级

```sh
brew install --cask devilsparta/tap/open-scepter
brew upgrade --cask open-scepter
```

Save the DMG, ZIP and [SHA256SUMS.txt](https://github.com/Devilsparta/OpenScepter/releases/download/v1.6.4/SHA256SUMS.txt) in one folder and run `shasum -a 256 -c SHA256SUMS.txt`. 将三个文件放在同一目录下，运行上述命令校验。
