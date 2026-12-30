<p align="center">
  <img src="docs/assets/icon.png" width="88" alt="ContextWeave app icon">
</p>

<h1 align="center">ContextWeave</h1>

<p align="center">
  <strong>Stop re-explaining your project to every AI agent.</strong>
</p>

<p align="center">
  ContextWeave is a local-first macOS app that captures sessions from Codex, Claude Code, Cursor, DeepSeek Harness, and Antigravity — then hands the right project context to whichever agent you use next.
</p>

<p align="center">
  <a href="https://github.com/HuaWorks/ContextWeave/releases/latest"><img src="https://img.shields.io/github/v/release/HuaWorks/ContextWeave?display_name=tag&sort=semver&style=flat-square" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/HuaWorks/ContextWeave?style=flat-square" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://github.com/HuaWorks/ContextWeave/releases/latest"><img src="https://img.shields.io/badge/Download%20for%20macOS-DMG-2ea44f?style=for-the-badge&logo=apple&logoColor=white" alt="Download ContextWeave for macOS"></a>
  <a href="docs/quickstart.md"><img src="https://img.shields.io/badge/Quickstart-5%20minutes-0b7285?style=for-the-badge" alt="Read the quickstart"></a>
</p>

<p align="center">
  <img src="docs/assets/hero-en.png" alt="ContextWeave showing a unified project transcript with tool activity and a context handoff" width="100%">
</p>

<p align="center"><sub>Synthetic demo data. No real conversations are included.</sub></p>

---

## The problem

Every coding agent has its own memory.

Codex remembers one session. Claude Code remembers another. Cursor has its own local history. DeepSeek Harness and Antigravity each keep their own logs. Switching agents usually means copying fragments into a new chat, losing decisions, and hoping the next model sees the right files.

ContextWeave gives your agents a **shared, local project memory** — without uploading your repository or creating another cloud account.

## What ContextWeave gives you

| Feature | What it does |
|---|---|
| **One library for every agent** | Browse sessions from Codex, Claude Code, Cursor, DeepSeek Harness, and Antigravity in one native macOS app. Tool calls, results, and archived sessions are grouped instead of dumped as raw logs. |
| **Context that actually transfers** | A local MCP server exposes `memory_get_context`, `memory_log_progress`, and related tools. Ask the next agent to pull the project context instead of pasting a wall of chat. |
| **Project-scoped, not chat-scoped** | Sessions are tied to stable project identities. Progress notes and retrieved history stay with the project, even when sessions come from different agents. |
| **Local by design** | Source logs are read-only. Sessions live in a local SQLite database, and workspace paths are redacted from generated handoffs. There is no ContextWeave account or hosted service. |
| **Built for real transcripts** | Incremental capture, compressed Codex and Harness logs, concurrent source scanning, paginated history, live run status, and archived conversations. |

## Works with your agents

| Agent | What ContextWeave reads | Notes |
|---|---|---|
| **Codex** | Local rollout logs under `~/.codex/sessions`, including compressed history | Active and archived conversations |
| **Claude Code** | Local project transcripts under `~/.claude/projects` | CLI and local Desktop Code; remote/cloud chats are out of scope |
| **Cursor** | Local composer database under the Cursor user data directory | Local composer chats; background-agent chats are remote |
| **DeepSeek Harness** | Local sessions under `~/.dsh/sessions` | Handles Zstandard-compressed generations and DSH archive state |
| **Antigravity** | Local transcript logs and conversation summaries | Read-only local capture |
| **OpenCode, MiMo Code, ZCode** | Local SQLite sessions, messages and text parts | Read-only incremental capture by session |
| **Grok CLI** | Local ACP updates and usage records | Skips internal thoughts and nested sessions |

Choose **Continue conversation** to send an exact-session MCP request or pass the same automatically selected context to a target CLI directly. Review the preview before starting. Terminal arguments can be visible to local processes. An agent may take actions or incur charges.

**Token usage** groups recorded counts by project, agent, date and model. Expand a model to inspect conversations. Missing usage fields are never estimated from character counts. Manual archive and restore affect the local list only. A missing log preserves its local history.

Each integration is isolated behind its own adapter. New agents are welcome — see [contributing](CONTRIBUTING.md).

## How it works

```mermaid
flowchart LR
    subgraph Agents["Your agents"]
        A1[Codex]
        A2[Claude Code]
        A3[Cursor]
        A4[DeepSeek Harness]
        A5[Antigravity]
    end

    Agents -->|read local session logs| Core[ContextWeave capture engine]
    Core --> DB[(Local SQLite<br/>projects · sessions · messages)]
    DB --> MCP[Local MCP server]
    MCP -->|memory_get_context<br/>memory_log_progress| Next[Your next agent session]

    classDef store fill:#1f6f78,color:#fff,stroke:#1f6f78;
    class DB store;
```

The GUI and the MCP helper share the same local database. Your agents launch the MCP helper over stdio; the ContextWeave window does not need to stay open for tools to work.

## Get started

### Install the app

Download the latest **signed macOS DMG** from [Releases](https://github.com/HuaWorks/ContextWeave/releases/latest), drag ContextWeave into **Applications**, and open it.

- macOS 13 or later
- Apple silicon for the prebuilt DMG; build from source for other Macs
- No Node runtime, model API key, or remote service is required for capture and handoff

In signed releases from 0.1.4 onward, use Check for Updates or enable automatic checks in Settings. For earlier versions, install the [latest signed DMG](https://github.com/HuaWorks/ContextWeave/releases/latest) manually.

### Connect your agents

1. Open **Agents** in the sidebar and select an installed agent.
2. Check its MCP status. Turn **Show** on to register ContextWeave. If the switch is already on but the registration is missing, turn it off and back on.
3. Restart the agent or reload MCP and start a new session.

Turning Show off stops capture and hides existing sessions. Manage the helper registration in the MCP matrix. Stored conversations remain on disk. Provider settings are separate and never modify an agent’s own configuration; provider keys are stored in the macOS Keychain.

Direct questions share the question and selected context with the chosen agent and model service. Keys are scoped to each provider, protocol and endpoint. Only loopback addresses may use HTTP. Enter a key again after changing the address or protocol.

Saving and removing providers includes Keychain cleanup. On failure ContextWeave attempts to restore affected entries. If recovery is incomplete, check the keys before retrying. Keys from earlier development builds must be entered again.

### Hand off in one prompt

In the new agent session, ask it to discover the project and pull context:

```text
Call memory_list_projects, then call memory_get_context with the project ID for
"Orbit" and target_agent="dsh". Review the handoff, check git status, and
continue from the next step.
```

Before leaving the previous agent, record what happened:

```json
{
  "name": "memory_log_progress",
  "arguments": {
    "project": "PROJECT-ID",
    "agent": "codex",
    "done": "Implemented the sync cursor migration; tests pass",
    "next": "Add the conflict-resolution UI",
    "issues": "None"
  }
}
```

The complete setup, tool reference, and troubleshooting guide live in [docs/handoff.md](docs/handoff.md). If you just want the shortest path, start with the [5-minute quickstart](docs/quickstart.md).

## Privacy by design

- **No ContextWeave account.** Capture, storage, and project identity stay on your Mac.
- **Read-only source access.** ContextWeave never rewrites agent session files.
- **Local SQLite.** The database and settings live under `~/Library/Application Support/ContextWeave/`.
- **Path redaction.** Handoffs replace bound workspace paths with `[PROJECT]` and other local paths with `[LOCAL_PATH]`.

Redaction is best-effort. Review context before sharing it outside your machine. See [storage and security details](docs/handoff.md#storage-and-capture).

## Project status

ContextWeave is under active development. Session capture, project-scoped MCP handoff, archived conversations, and native settings are implemented. Full-text search and cross-device synchronization are still planned. Agent log formats are undocumented and can change, so adapters are updated as the tools evolve.

## Documentation

- [Quickstart](docs/quickstart.md)
- [Handoff and MCP reference](docs/handoff.md)
- [Architecture](docs/architecture.md)
- [Releasing](docs/releasing.md)
- [Contributing](CONTRIBUTING.md)
- [简体中文](docs/README.zh-CN.md)

## Contributing

Issues, adapter ideas, documentation fixes, and translations are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and please use synthetic session data in tests and screenshots — never commit real conversations, credentials, or database files.

If ContextWeave saves you from one more context paste, a ⭐ helps other developers find it.

## License

[MIT](LICENSE) © ContextWeave contributors.

ContextWeave is an independent project and is not affiliated with OpenAI, Anthropic, Cursor, DeepSeek, or Google.
