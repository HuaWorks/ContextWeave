# Contributing to ContextWeave

Thanks for considering a contribution. ContextWeave is a small, local-first project, and focused issues, adapter work, documentation fixes, and translations are all valuable.

## Ways to contribute

- **Report a reproducible bug.** Include the agent, macOS version, what you expected, and the smallest synthetic log that shows the problem.
- **Improve an adapter.** Codex, Claude Code, Cursor, DeepSeek Harness, and Antigravity log formats change; parser fixes and tests are high-impact.
- **Write documentation.** Setup guides, troubleshooting notes, screenshots with synthetic data, and clearer architecture explanations help more people use the project.
- **Translate.** English is the primary documentation language; Simplified Chinese is maintained in `docs/README.zh-CN.md`. Other translations are welcome.
- **Propose a feature.** Open an issue first for substantial UI, storage, or MCP changes so the design can be discussed before implementation.

Please do not open a public issue containing real conversations, credentials, personal paths, or database files. Use a minimal synthetic reproduction.

## Development setup

Requirements:

- macOS 13 or later
- Swift 6 and Xcode (full Xcode is recommended for XCTest and debugging)
- No Node runtime or model API key is required for the core app and MCP server

Build, test, and run:

```sh
./scripts/swift-local.sh build
./scripts/swift-local.sh test
./scripts/swift-local.sh run ContextWeave
```

`swift-local.sh` works around stale Swift Package interfaces on some Command Line Tools installations. It is a thin wrapper around `swift`, so normal SwiftPM commands still work.

Build a local app bundle:

```sh
./scripts/build-app.sh
open dist/ContextWeave.app
```

The local bundle is unsigned and intended for development. Distribution requires signing and notarization; see [`docs/releasing.md`](docs/releasing.md).

## Repository map

| Path | Responsibility |
|---|---|
| `Sources/ContextWeaveApp` | SwiftUI app, settings, session browser, archive view, notifications |
| `Sources/ContextWeaveCore` | Parsers, capture, SQLite storage, project identity, MCP handler |
| `Sources/ContextWeaveMCP` | Standalone stdio MCP executable |
| `Sources/CSQLite` | System SQLite module |
| `Tests/ContextWeaveCoreTests` | Parser, storage, handoff, protocol, migration, and configuration tests |
| `docs/` | Setup, architecture, release, and localized documentation |
| `scripts/` | Local build, packaging, icon, and release helpers |

## Code guidelines

- Keep source adapters isolated. A change to one agent's log format should not alter another adapter's behavior.
- Store durable data in SQLite through the core store; do not treat file cursors, UI caches, or generated summaries as portable ground truth.
- Treat source logs as read-only. Never mutate an agent's session files.
- Preserve the existing privacy boundaries: path redaction on handoff output, synthetic data in tests, and opt-in model access.
- Add a regression test for every parser, migration, or behavior change. Small, deterministic fixtures are preferred over large captured logs.
- Keep UI strings in both `en.lproj` and `zh-Hans.lproj` when adding user-facing text.
- Avoid committing generated databases, build products, absolute local paths, credentials, or `.contextweave` identity files.

## Tests

Run the full suite before opening a pull request:

```sh
./scripts/swift-local.sh test
```

If you touched packaging or the MCP server, also run the relevant build and, for MCP behavior, the deterministic resilience checks:

```sh
./scripts/swift-local.sh build --product contextweave-mcp
python3 scripts/test-mcp-resilience.py
```

XCTest requires a working Xcode installation. If a test needs a specific macOS framework or notification permission, gate it appropriately or explain the limitation in the pull request.

## Pull request checklist

- [ ] The change is focused and the problem is explained.
- [ ] Behavior changes have tests, or the PR explains why a test is not practical.
- [ ] `./scripts/swift-local.sh test` passes.
- [ ] New UI text is localized in English and Simplified Chinese.
- [ ] No real conversations, credentials, personal paths, or database files are included.
- [ ] Documentation is updated when setup, behavior, or privacy properties change.
- [ ] The PR describes how the change was verified.

Open a pull request against `main`. Describe the user-visible problem first, then the implementation and verification. Draft PRs are welcome for early design feedback.

## Documentation and screenshots

- Use fenced code blocks with a language when possible.
- Keep README and quickstart claims aligned with the current release or clearly mark unreleased work.
- Use synthetic project names and messages in screenshots. Do not publish a screenshot of a real conversation.
- If you change the screenshots, keep the image dimensions stable so the README layout does not shift.

## Security and privacy

ContextWeave reads local agent history and can send redacted context to an agent over MCP. If you find a path-redaction bypass, a credential leak, or an unsafe MCP behavior, please avoid posting the sensitive payload in a public issue. Describe the class of issue and a minimal reproduction; maintainers can coordinate a private follow-up.

## License

By contributing, you agree that your contribution is licensed under the [MIT License](LICENSE).
