# Orca Dashboard

适用于 [Orca](https://github.com/stablyai/orca) 的 macOS 原生桌面悬浮仪表盘。默认只显示进行中的 Bot，完成时自动展示结果；支持贴边隐藏、动态把手、结果清理和可视化统计。

**当前版本：1.7.3。** 这是独立 SwiftUI / AppKit 应用，不是 Orca 官方产品，也不是已经发布的 Orca 插件。

## 功能

- **紧凑监控**：无任务时显示 320 × 56 pt 状态条；执行或等待输入时显示最近提问与回复。
- **完成提醒**：观察到任务完成后自动展开结果，不抢输入焦点；10 秒后再次隐藏，新结果重置倒计时。
- **悬停保护**：鼠标位于整个仪表盘窗口内时暂停自动隐藏；移开后重新计时 10 秒。输入/选择期间也保持显示，直到保护条件全部解除。主动点击关闭仍立即隐藏。
- **贴边隐藏**：拖动标题区，松开时距离屏幕可用区域任意一边不超过 20 pt，自动隐藏，只保留边缘把手。
- **动态把手**：执行中显示绿色呼吸与流光；等待输入显示橙色呼吸；空闲或未同步时保持静态。遵循系统“减少动态效果”。
- **把手尺寸**：小 8 × 40 pt、标准 12 × 56 pt、大 18 × 80 pt。右键把手、Control+点击、窗口菜单或菜单栏均可调整，并保存选择。
- **结果清理**：多选、全选、一键清空；可选保留 30 分钟、1 小时或 24 小时后自动清理，默认关闭。只清理仪表盘卡片，不删除 Orca 对话或工作区。
- **统计仪表**：额度环形仪表、Bot 实时状态、工作项分类条；有效数据可用时展示 Token 总量、趋势及模型分布。
- **真实数据优先**：未采集、不支持、不可读取的数据完全隐藏，不显示占位卡或虚假的零值。
- **需要你（1.7.3）**：直接读取 Orca 的 `bot item list --status needs-you` 当前事项，展示事项编号、标题、完整问题上下文与实际选项。已回复、已关闭、稍后处理或过期事项不进入当前列表。取消 1.7.2 根据历史聊天文字推测“可能待回复”的做法。
- **隐私保护**：不展示 SOUL 职责描述；显示最近对话时对疑似凭据进行打码。

## 直接确认与输入（1.7）

- 展开后进入“待处理”，或点击 Bot / 工作区的“确认 / 回复”；新出现的等待请求会自动弹出，不抢焦点。
- 原生 Chat 的权限确认显示 Orca 实际提供的选项、操作详情和相关范围，先选择、再点“提交选择”，不会自动批准。
- 问题表单支持原有单选、多选和允许的自由文本；不会推测或新增选项。
- **Bot 事项答复边界**：事项与普通聊天不是同一条输入通道。Orca `bots.items.owner.*` 主人接口拒绝当前接入身份，Dashboard 不伪装主人、不用聊天消息绕过。当前可按原选项生成草稿、复制回答、打开 Orca 对应事项处理；界面明确标注“未提交”，不会自动改变事项状态。后续需要 Orca 官方授权的主人集成通道才可直接提交事项答复。
- Bot 用普通回复询问下一步时，可从结果卡片点击“回复此会话”，或在“所有 Bot”中展开对应卡片回复。若对应会话有当前“需要你”事项，自动显示事项原问题，不提供会话发送来冒充事项答复。其他消息绑定所选原始会话，不会发到 Bot 的其他会话。
- 输入/选择期间暂停 10 秒自动隐藏；提交成功或结束编辑后恢复。新完成结果不会覆盖正在编辑的表单。
- 提交前重新核验会话、运行期、请求版本和选项；离线、过期、已被其他客户端处理的请求不能继续答复。
- 同一操作保留唯一标识；回执不确定时不能新建重复提交，可显式核对原提交。输入与回执只保留在进程内存，退出后请到 Orca 核对未确认操作。
- 终端/TUI、明确要求在 Orca 中由本人处理的权限请求，以及无法取得完整请求信息的情况，仅提供 Orca 处理入口，不发送猜测按键，也不使用聊天文字绕过权限请求。
- 当前仅支持原生 Chat；旧版远端不支持完整结构化请求接口时，使用官方 `agent.send` 接收文本回复，并绑定当前助手回复摘要哈希及唯一回执标识。仅在本轮结束、没有 pending 权限/问题且会话仍打开时可用；正式权限/问题不走文本兼容通道。其他不兼容情况需在 Orca 中处理。真实权限执行链路仍需用户后续实际请求验收；测试没有批准真实操作。

**安全边界变化**：1.7 不再是完全只读应用。自动刷新仍只读，只有用户点击提交才会调用 `agentSession.send`、`agentSession.respondToApproval` 或 `agentSession.respondToQuestion` 或兼容 `agent.send`。不会自动启动任务、切换权限模式或自动确认。

## 要求

- Apple Silicon Mac，macOS 13 及以上。
- 已安装并运行 Orca；CLI 能从 `/usr/local/bin/orca`、`/opt/homebrew/bin/orca` 或 `~/.local/bin/orca` 找到。
- 编译需要 Xcode 或相应的 Swift 工具链和 macOS SDK。
- 用量统计桥目前假设 Orca 安装在 `/Applications/Orca.app`。

本项目只使用系统框架，无 npm 或第三方 Swift 包依赖。

## 构建与运行

```sh
chmod +x build.sh Tests/fake-orca.py
./build.sh
open "build/release-1.7/Orca Dashboard.app"
```

构建脚本编译应用、执行核心与行为测试，并使用本机 ad-hoc 签名。应用未经 Apple 公证，也不会自动安装到 Applications 或添加登录项。

每次升级先退出旧仪表盘再打开新版本。结果卡片仅保存在当前进程内存，退出会清空卡片，**不会删除 Orca 原始对话**。

## 使用

- 拖动顶部 ORCA 标题区移动窗口；箭头展开/收起。
- 贴边隐藏后点击把手唤回；右键把手选择尺寸。
- 菜单栏图标提供显示/隐藏、查看全部、尺寸设置、刷新和退出。
- 完成结果保留到已读或清理；隐藏本身不会清理结果。
- 从把手唤回的贴边窗口同样显示 10 秒后隐藏。开始拖动会取消此次倒计时；拖离边缘恢复普通悬浮状态。

## 数据来源与口径

状态和最近对话通过 Orca 只读 CLI 获取，本机及已保存远程环境均按各自主机查询：

- `status`
- `environment list`
- `bot list`
- `bot chats`
- `worktree ps --limit 200`
- 完成时 `agent read --limit 100`
- 统计时 `bot work list`

统计桥使用已安装 Orca 的 RuntimeClient，调用只读 `usage.call` / `getSnapshot` 和 `accounts.list`，不自动开启 Token 采集、不强制刷新第三方额度、不读取或复制凭据。

- Token 范围为 Orca 归属记录，可选择近 7/30/90 天或全部时间。
- Claude 的输入、输出与独立缓存列相加；Codex/OpenCode/Muse 使用上游 `totalTokens`，缓存与推理子集不重复累计。
- 额度是**账户/提供商共享窗口**，不是单模型专属额度；显示快照与重置时间。
- Bot 工作项统计是 Orca 保留的全部工作项，不受 Token 日期选择影响，也不等于全部聊天轮次。
- 状态默认每 5 秒轮询，统计页按需查询、最多每 60 秒更新。查询超时可能延长实际周期。
- 离线保留运行期间的上次快照，不将上次执行状态冒充实时执行。
- 不读取完整终端输出；普通对话摘要可能被上游截断。

## 诊断

```sh
"build/release-1.7/Orca Dashboard.app/Contents/MacOS/OrcaDashboard" --check
"build/release-1.7/Orca Dashboard.app/Contents/MacOS/OrcaDashboard" --check-stats
"build/release-1.7/Orca Dashboard.app/Contents/MacOS/OrcaDashboard" --test-behavior
```

诊断入口打印数据覆盖，不输出凭据或完整聊天正文。`--test-behavior` 使用隔离设置验证界面逻辑，不启动 Bot。

## 代码结构

- `Sources/DashboardCore.swift`：模型、只读 CLI、并发采集、离线快照和完成状态机。
- `Sources/EdgeDock.swift`：四边定位、尺寸、任务状态和 10 秒隐藏计时。
- `Sources/DashboardApp.swift`：原生悬浮窗、把手动效、菜单、设置、结果管理。
- `Sources/DashboardNeedsYou.swift`、`Sources/NeedsYouView.swift`：Orca 当前需要你事项的过滤、问题上下文、原始选项与未提交草稿。
- `Sources/DashboardInteraction.swift`、`Sources/InteractionView.swift`：待处理请求、表单和显式提交模型。
- `Sources/orca-interaction.cjs`：使用 stdin 接收输入的窄接口桥，校验当前请求和提交回执。
- `Tests/InteractionTests.cjs`：隔离 RPC 测试，不连接真实 Orca，也不批准任何权限。
- `Sources/DashboardStats.swift`：Token、额度和任务统计解析与采集。
- `Sources/StatsView.swift`：可视化统计页。
- `Sources/orca-stats.cjs`：只读统计 RPC 桥。
- `Tests/CoreTests.swift`、`Tests/fake-orca.py`：隔离回归测试。
- `Assets/IconArtwork.png`：原创青绿色虎鲸应用图标素材。
- `tools/make-icon.swift`：使用系统 AppKit 生成多分辨率圆角图标，构建时由 iconutil 打包为 ICNS。
- `build.sh`：可复现编译与测试，自动嵌入应用图标。
- `tools/secret_gate.py`：独立凭据检查，可运行 `python3 tools/secret_gate.py --staged`；兼容 Git pre-push 输入，检查新增提交历史。错误信息仅显示位置和规则，不输出凭据值。

## 已知限制

- Orca 插件和内部 RuntimeClient 接口可能随版本变化；统计桥对安装版本存在兼容性依赖，失败项会隐藏。
- 某些运行提供商没有 Orca Token 采集支持，不能从上下文长度推算累计用量。
- 完成提醒依赖应用运行期间的可观测状态或回复变化，可能遗漏极短任务或未运行期间的任务。
- 当前贴边状态不跨应用重启保存；可见位置和把手尺寸会保存。
- 多显示器、全屏与休眠组合仍需更多端到端测试。
- 疑似凭据打码是防护措施，不保证识别所有敏感文本；请避免在桌面共享时展开敏感对话。
