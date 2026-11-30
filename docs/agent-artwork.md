# Agent artwork

AgentMark loads `agent-<agent ID>.png` from the app resource bundle. For a new agent, select its logo, add the PNG to `Sources/ContextWeaveApp/Resources`, and record its source and license here. A colored marker with the agent's initial identifies agents without bundled artwork.

The current PNGs come from [LobeHub Icons](https://github.com/lobehub/lobe-icons), npm package `@lobehub/icons-static-png` version `2.12.0`, `light` directory. The light variants are shown on a white background. The app includes the MIT license in `LobeHub-Icons-LICENSE.txt`.

| Agent ID | Upstream PNG |
| --- | --- |
| antigravity | antigravity-color.png |
| claude | claudecode-color.png |
| claude-desktop | claude-color.png |
| codebuddy | codebuddy-color.png |
| codex | codex-color.png |
| copilot | copilot-color.png |
| cursor | cursor.png |
| dsh | deepseek-color.png |
| gemini | geminicli-color.png |
| grokbuild | grok.png |
| hermes | hermesagent.png |
| kimi | kimi-color.png |
| mcode | minimax-color.png |
| openclaw | openclaw-color.png |
| opencode | opencode.png |
| pi | pi.png |
| workbuddy | workbuddy-color.png |

The `omp` (Oh My Pi) and `zcode` (ZCode) agents have no bundled artwork and use the colored marker fallback.
