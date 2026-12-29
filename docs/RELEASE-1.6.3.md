## OpenScepter v1.6.3

- **Keep pending requests in sight.** OpenScepter mirrors approval prompts after the agent asks. Approvals and questions stay pinned while they need an answer. The agent’s own permission policy still decides when to ask. You can jump back to the original session to review the request.
- **WhisPrompt wheel.** Repeated steps in the same direction are debounced for 180 ms. Focus stops at the first or last of the three actions, so an extra turn won’t wrap to the opposite end.
- **Antigravity switching.** OpenScepter uses the sidebar item’s Accessibility URL (`AXURL`) to identify the target session even when titles look alike. Relative `app_data_dir` paths now resolve from the original database location.
- **Version badge.** The interface shows `v1.6.3` without the internal build number.

## 中文说明

- **待处理请求会置顶。** 智能体发出审批请求后，OpenScepter 才同步显示。需要你确认或补充输入的提醒会保留在屏幕上，可随时跳回原会话查看。是否需要审批，仍由智能体自身的权限策略决定。
- **WhisPrompt 滚轮更好控制。** 同向滚动采用 180 毫秒防抖。焦点在三个操作按钮之间移动，到两端即停，多滚一格也不会绕回另一端。
- **Antigravity 会话定位更准。** 通过侧边栏条目的辅助功能网址（`AXURL`）区分标题相似的会话。修复了相对路径 `app_data_dir` 的解析问题，现在以原始数据库所在目录为基准。
- **版本标识更简洁。** 界面显示 `v1.6.3`，省去内部构建号。

**macOS 14+ · Apple silicon** · Developer ID signed with Hardened Runtime and notarized by Apple. 已启用强化运行时，使用 Developer ID 签名并通过 Apple 公证。

Install or upgrade with Homebrew / 通过 Homebrew 安装或升级

```sh
brew install --cask devilsparta/tap/open-scepter
brew upgrade --cask open-scepter
```

Download the DMG, ZIP and [SHA256SUMS.txt](https://github.com/Devilsparta/OpenScepter/releases/download/v1.6.3/SHA256SUMS.txt) into one folder to verify the release. 将这三个文件放在同一目录下，运行 `shasum -a 256 -c SHA256SUMS.txt` 校验。
