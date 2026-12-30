<p align="center">
  <img src="assets/icon.png" width="88" alt="ContextWeave 应用图标">
</p>

<h1 align="center">ContextWeave</h1>

<p align="center">
  <strong>别再把项目上下文一遍遍讲给每个 AI Agent。</strong>
</p>

<p align="center">
  ContextWeave 是一款本地优先的 macOS 应用。它收集 Codex、Claude Code、Cursor、DeepSeek Harness 和 Antigravity 的会话，在你切换到下一个 Agent 时，把正确的项目上下文交过去。
</p>

<p align="center">
  <a href="https://github.com/HuaWorks/ContextWeave/releases/latest"><img src="https://img.shields.io/github/v/release/HuaWorks/ContextWeave?display_name=tag&sort=semver&style=flat-square" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6">
  <a href="../LICENSE"><img src="https://img.shields.io/github/license/HuaWorks/ContextWeave?style=flat-square" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://github.com/HuaWorks/ContextWeave/releases/latest"><img src="https://img.shields.io/badge/下载%20macOS%20版-DMG-2ea44f?style=for-the-badge&logo=apple&logoColor=white" alt="下载 ContextWeave"></a>
  <a href="quickstart.md"><img src="https://img.shields.io/badge/快速开始-5%20分钟-0b7285?style=for-the-badge" alt="快速开始"></a>
</p>

<p align="center">
  <img src="assets/hero.png" alt="ContextWeave 中统一的会话记录、工具调用和上下文交接" width="100%">
</p>

<p align="center"><sub>合成演示数据，不包含真实会话。</sub></p>

---

## 问题

每个编程 Agent 都有自己的记忆。

Codex 记得一个会话，Claude Code 记得另一个；Cursor 有自己的本地历史，DeepSeek Harness 和 Antigravity 也各自保留日志。切换 Agent 时，我们通常只能复制几段对话、重新解释决策，再祈祷下一个模型能看到正确的文件。

ContextWeave 给这些 Agent 一份**共享的本地项目记忆**——不上传仓库，也不需要再注册一个云端账号。

## 它能做什么

| 能力 | 说明 |
|---|---|
| **一个地方看所有 Agent** | 在原生 macOS 应用里浏览 Codex、Claude Code、Cursor、DeepSeek Harness 和 Antigravity 的会话。工具调用、结果和已归档会话会被组织起来，而不是直接堆原始日志。 |
| **真正可用的上下文交接** | 本地 MCP Server 提供 `memory_get_context`、`memory_log_progress` 等工具。让下一个 Agent 主动拉取上下文，而不是粘贴一整屏聊天记录。 |
| **按项目组织，而不是按聊天窗口** | 会话绑定稳定的项目身份。即使项目来自不同 Agent，进度记录和检索到的历史也仍然属于同一个项目。 |
| **本地优先** | 源日志只读；会话保存在本地 SQLite；生成的交接内容会隐藏工作区绝对路径。没有 ContextWeave 账号，也没有托管服务。 |
| **为真实日志设计** | 增量采集、Codex/Harness 压缩日志、并发扫描、分页历史、实时运行状态和已归档会话。 |

## 支持的 Agent

| Agent | ContextWeave 读取什么 | 说明 |
|---|---|---|
| **Codex** | `~/.codex/sessions` 下的本地 rollout 日志，包括压缩历史 | 支持活跃和已归档会话 |
| **Claude Code** | `~/.claude/projects` 下的项目记录 | CLI 与本地 Desktop Code；远程/云端会话不在范围内 |
| **Cursor** | Cursor 用户数据目录下的本地 composer 数据库 | 本地 composer 会话；远程 background agent 不在范围内 |
| **DeepSeek Harness** | `~/.dsh/sessions` 下的本地会话 | 支持 Zstandard 压缩代和 DSH 归档状态 |
| **Antigravity** | 本地 transcript 日志和会话摘要 | 只读本地采集 |
| **OpenCode、MiMo Code、ZCode** | 本地 SQLite 中的会话、消息和文本片段 | 按会话增量读取，来源数据库只读 |
| **Grok CLI** | 本地 ACP 会话日志和用量记录 | 跳过内部思考和子会话 |

在会话里点击「接续会话」，选择目标 Agent 和接续方式。MCP 接续让目标工具读取指定会话，直接接续把同一会话的自动上下文交给目标 CLI。确认前检查预览，终端启动参数可能被本机进程读取，目标工具可能执行操作并产生费用。

「Token 用量」按项目、Agent、日期和模型汇总来源记录的用量，可展开单个模型查看会话明细。没有用量字段的来源不做估算。手动归档和恢复仅改变本地列表。缺失日志会保留本地历史。

每个集成都有独立 adapter。欢迎添加新的 Agent，参见[贡献指南](../CONTRIBUTING.md)。

## 工作方式

```mermaid
flowchart LR
    subgraph Agents["你的 Agent"]
        A1[Codex]
        A2[Claude Code]
        A3[Cursor]
        A4[DeepSeek Harness]
        A5[Antigravity]
    end

    Agents -->|读取本地会话日志| Core[ContextWeave 采集引擎]
    Core --> DB[(本地 SQLite<br/>projects · sessions · messages)]
    DB --> MCP[本地 MCP Server]
    MCP -->|memory_get_context<br/>memory_log_progress| Next[下一个 Agent 会话]

    classDef store fill:#1f6f78,color:#fff,stroke:#1f6f78;
    class DB store;
```

GUI 和 MCP helper 共用同一个本地数据库。Agent 通过 stdio 启动 MCP helper；ContextWeave 窗口不需要一直开着，工具也能工作。

## 快速开始

### 安装

从 [Releases](https://github.com/HuaWorks/ContextWeave/releases/latest) 下载最新的 **已签名 macOS DMG**，把 ContextWeave 拖进「应用程序」，然后打开。

- macOS 13 或更高版本
- 预编译 DMG 面向 Apple 芯片；其他 Mac 请从源码构建
- 采集和交接不需要 Node、模型 API Key 或远程服务

从 0.1.4 正式版起，可在设置中检查更新或开启自动检查。更早版本请手动下载安装[最新版签名 DMG](https://github.com/HuaWorks/ContextWeave/releases/latest)。

### 接入 Agent

1. 在侧栏打开 **Agent**，选择已安装的工具。
2. 查看 MCP 状态，开启 **显示** 以注册 ContextWeave。如果开关已开启但尚未配置，先关闭再开启。
3. 重启对应 Agent 或重新加载 MCP，再新建会话。

关闭显示会停止采集并隐藏历史会话。可在 MCP 页面单独移除托管的注册项。已有会话保留在本机。服务商设置单独管理，不会改写 Agent 自身的配置文件；供应商密钥保存在 macOS 钥匙串中。

直接提问会把问题和所选上下文发送给选定的 Agent 和模型服务。每个供应商的不同协议和地址分别保存密钥。仅本机回环地址可使用 HTTP。更改地址或协议后请重新填写密钥。

保存或移除供应商时会清理失效的密钥。操作失败时会尝试恢复受影响的钥匙串条目，若提示恢复不完整，请核对密钥后重试。旧开发版的模型密钥需重新录入。

成功读取或保存的供应商密钥仅在应用内存中缓存 5 分钟。更换或删除密钥立即生效。锁屏、休眠、切换用户或退出时清空缓存。后台额度查询需要授权时，请手动刷新。临时签名开发包与正式版的身份不同，交替使用时系统可能再次请求授权。

### 用一句 Prompt 完成交接

在新的 Agent 会话里，让它发现项目并拉取上下文：

```text
Call memory_list_projects, then call memory_get_context with the project ID for
"Orbit" and target_agent="dsh". Review the handoff, check git status, and
continue from the next step.
```

离开上一个 Agent 前，记录发生了什么：

```json
{
  "name": "memory_log_progress",
  "arguments": {
    "project": "PROJECT-ID",
    "agent": "codex",
    "done": "已实现同步游标迁移，测试通过",
    "next": "补上冲突解决界面",
    "issues": "无"
  }
}
```

完整接入、工具参考和排查方式见 [docs/handoff.md](handoff.md)；只想快速跑通，先看[5 分钟快速开始](quickstart.md)。

## 隐私

- **没有 ContextWeave 账号。** 采集、存储和项目身份都在你的 Mac 上。
- **源文件只读。** ContextWeave 不会修改 Agent 的会话文件。
- **本地 SQLite。** 数据库和设置位于 `~/Library/Application Support/ContextWeave/`。
- **路径脱敏。** 交接内容会把绑定的工作区路径替换成 `[PROJECT]`，其他本地路径替换成 `[LOCAL_PATH]`。

脱敏是尽力而为。把上下文分享到本机之外前，请先检查内容。详见[存储与安全说明](handoff.md#storage-and-capture)。

## 项目状态

ContextWeave 仍在活跃开发中。会话采集、项目级 MCP 交接、已归档会话和原生设置已经实现；全文搜索和跨设备同步仍在计划中。Agent 的日志格式并不公开且可能变化，adapter 会随着上游工具演进而更新。

## 文档

- [English README](../README.md)
- [5 分钟快速开始](quickstart.md)
- [交接与 MCP 参考](handoff.md)
- [架构](architecture.md)
- [发布流程](releasing.md)
- [贡献指南](../CONTRIBUTING.md)

## 贡献

欢迎提交 issue、adapter 想法、文档修复和翻译。开始前请阅读[贡献指南](../CONTRIBUTING.md)。测试和截图请使用合成会话数据；不要提交真实对话、凭证或数据库文件。

如果 ContextWeave 帮你省下了一次复制粘贴，点一个 ⭐ 能让更多开发者发现它。

## License

[MIT](../LICENSE) © ContextWeave contributors.

ContextWeave 是独立项目，与 OpenAI、Anthropic、Cursor、DeepSeek、Google 没有隶属关系。
