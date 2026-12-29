# Quickstart

Get from a fresh install to your first cross-agent handoff in about five minutes.

## 1. Install

Download the latest signed DMG from [Releases](https://github.com/HuaWorks/ContextWeave/releases/latest), drag **ContextWeave.app** into **Applications**, and open it.

Requirements:

- macOS 13 or later
- Apple silicon for the prebuilt DMG (build from source for other Macs)

The app is a normal macOS application. Capture and MCP handoff do not require a ContextWeave account, a Node runtime, or a hosted service.

## 2. Connect your agents

1. Open **Agents** in the sidebar and select an installed agent.
2. Check its MCP status. Turn **Show** on to register ContextWeave. If the switch is already on but the registration is missing, turn it off and back on.
3. Restart the agent or reload MCP and start a new session.

For supported agents, turning Show off stops capture, hides existing sessions and removes the managed registration. Stored conversations remain on disk. Provider settings are separate. Saving a provider can write credentials into the agent’s own configuration. Keep these files and their backups private.

Supported agents: Codex, Claude Code, Cursor, DeepSeek Harness, and Antigravity.

## 3. Capture a session

Open ContextWeave. It scans the local session folders on launch, when source files change (with watch mode enabled), and on a configurable interval.

- Pick a project in the left column.
- Select a conversation.
- Use **Scan now** in Settings or the scan button in the app rail if a just-finished session is missing.

Only the latest page of messages is loaded first. Scroll up or use **Load earlier messages** to page through history. Archived or deleted conversations are moved out of the active list; restored ones come back automatically.

## 4. Hand off to another agent

Start a new session in the receiving agent and ask it to pull context:

```text
Call memory_list_projects to find the project ID, then call
memory_get_context with that project ID and target_agent="dsh".
Review the handoff, check git status, and continue from the next step.
```

Replace `dsh` with `codex`, `claude`, or `cursor` depending on the receiving agent. Supported targets are the agents configured in Agents.

The receiving agent will get project-scoped progress notes and bounded recent context. It will not resume the other agent's native execution state; this is a context transfer, not a session replay.

## 5. Record progress before switching back

Ask the current agent to write a short handoff note:

```json
{
  "name": "memory_log_progress",
  "arguments": {
    "project": "PROJECT-ID",
    "agent": "codex",
    "done": "Implemented the parser and added regression tests",
    "next": "Wire the parser into the session list",
    "issues": "None"
  }
}
```

Then switch agents and call `memory_get_context` again. The next note and the previous context remain attached to the same project.

## Useful MCP tools

| Tool | Purpose |
|---|---|
| `memory_scan` | Refresh capture and return counts/diagnostics |
| `memory_list_projects` | List project names and stable project IDs |
| `memory_get_context` | Default handoff: progress plus bounded recent context |
| `memory_log_progress` | Save a short done/next/issues note |
| `memory_read_agent` | Read one agent's stored conversation |
| `memory_get_session` | Page stored messages |
| `memory_get_evidence` | Read a cited source message |
| `memory_bind_workspace` | Attach another local path to a project |

The full reference, privacy model, and limits are in [handoff.md](handoff.md).

## Archived sessions and notifications

- Conversations archived or deleted in the original agent are hidden from **Sessions** and appear in the separate **Archive** tab. Restoring them in the agent brings them back.
- Completion and approval notifications can be turned off in **Settings → Notifications**. Turning them off also clears pending and delivered ContextWeave notifications.
- Notifications use macOS Notification Center; system-level permission is managed in System Settings.

## Build from source

```sh
./scripts/swift-local.sh build
./scripts/swift-local.sh test
./scripts/swift-local.sh run ContextWeave
```

For a local app bundle:

```sh
./scripts/build-app.sh
open dist/ContextWeave.app
```

Source builds are unsigned and intended for local development. Distribution requires signing and notarization. The handoff helper is bundled inside the app at `Contents/MacOS/contextweave-mcp`.

## Troubleshooting

**The agent cannot see the tools.** Restart the agent after connecting, then start a new session. Make sure its MCP configuration contains the `contextweave` entry and that the helper path still exists.

**A conversation is missing.** Run **Scan now**. If it was archived in the source agent, check the Archive tab. Newer logs may use a format the installed adapter does not understand yet; check the capture errors in Settings → Capture.

**The handoff contains `[PROJECT]`.** That is intentional. The workspace path is redacted; the relative suffix remains. Resolve `[PROJECT]` to the local workspace in the receiving agent.

**Two app versions are running.** Quit the old app before installing a new build. The installed app and a development `dist/ContextWeave.app` share the same settings and database, and two copies can both send notifications.

**Notifications do not stop.** Confirm the installed app is the new build, quit any older copy, then toggle **Settings → Notifications → Show notifications** off.

## Next

- [Handoff and MCP reference](handoff.md)
- [Architecture](architecture.md)
- [Contributing](../CONTRIBUTING.md)
- [English README](../README.md)
- [简体中文](README.zh-CN.md)
