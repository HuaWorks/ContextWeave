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
| **可选的模型记忆** | 按 Agent 或按会话开启模型摘要。它记录覆盖范围，并引用原始消息，而不是把历史替换成一个无法追溯的黑盒。 |

## 支持的 Agent

| Agent | ContextWeave 读取什么 | 说明 |
|---|---|---|
| **Codex** | `~/.codex/sessions` 下的本地 rollout 日志，包括压缩历史 | 支持活跃和已归档会话 |
| **Claude Code** | `~/.claude/projects` 下的项目记录 | CLI 与本地 Desktop Code；远程/云端会话不在范围内 |
| **Cursor** | Cursor 用户数据目录下的本地 composer 数据库 | 本地 composer 会话；远程 background agent 不在范围内 |
| **DeepSeek Harness** | `~/.dsh/sessions` 下的本地会话 | 支持 Zstandard 压缩代和 DSH 归档状态 |
| **Antigravity** | 本地 transcript 日志和会话摘要 | 只读本地采集 |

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

### 接入 Agent

1. 打开 **Settings → Agent Access**。
2. 点击 **Configure detected agents**，或分别配置 Codex、Claude Code、Cursor、DeepSeek Harness 和 Antigravity。
3. 重启对应 Agent，让它加载 `contextweave` MCP server。

只有点击按钮后 ContextWeave 才会写入 MCP 配置；它会保留其他 server，并在修改前备份文件。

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
- **模型能力可选。** 只有你开启模型记忆提取时，才会把脱敏后的用户/助手文本发送到你配置的 provider，并保留本地来源引用。

脱敏是尽力而为。把上下文分享到本机之外前，请先检查内容。详见[存储与安全说明](handoff.md#storage-and-capture)。

## 项目状态

ContextWeave 仍在活跃开发中。会话采集、项目级 MCP 交接、模型记忆、已归档会话和原生设置已经实现；全文搜索和跨设备同步仍在计划中。Agent 的日志格式并不公开且可能变化，adapter 会随着上游工具演进而更新。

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
