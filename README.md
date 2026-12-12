# Concertino

Concertino is a menu bar app for macOS 14 and later. Track Codex and Google Antigravity usage, browse project chats and ask either agent to review the other’s work.

## Quick start

With the Xcode Command Line Tools installed, run the following from the repository root.

```sh
make app
open build/Concertino.app
```

## Features

- **Overview** combines both agents’ token usage. **Last 7 Days** covers today and the previous six local calendar days. Click the dollar amount for an [API cost estimate](Sources/ConcertinoCore/APIEstimate.swift) by agent and model. Unpriced records still count toward token totals.
- **Usage** shows five-hour and weekly quotas, reset times and forecasts. Concertino reads Codex limits from local logs and Gemini limits from `agy -p /usage`.
- In **Projects**, pair Codex and Antigravity chats in the same folder. Press **⌘F** to search all chats or **⌘L** to open a session link.
- **Network** shows your public IP, website response times and which apps use your VPS through Clash Verge. Compare the last five server tests in **History**.
- In **Settings**, choose a theme, chart colors and language (English, Simplified Chinese, Traditional Chinese or Japanese).

## Connect Codex and Antigravity

1. In **Settings → Concertino MCP**, choose **Set up** for both clients.
2. Enable hooks in Codex. If Concertino’s hook is missing, run `python3 Scripts/ConfigureSessionHooks.py build/Concertino.app` from the repository root. Adjust the path if you moved the app.
3. In **Codex Settings → Hooks → UserPromptSubmit**, trust **Check Concertino session links**.
4. Open the same folder in Codex and Antigravity Desktop. Click **Connect** in Concertino’s project view, then send a new prompt in either app.

Either agent can start or continue a chat in the other app. For an independent review, ask in your project chat. **Handoffs** shows progress and links to both conversations.

**Auto** is off by default. Enable it per project to let either agent suggest a review. Each suggestion needs your approval in the original chat before it uses the other agent’s quota. Client permissions still apply.

<details>
<summary>Developer notes</summary>

- Run `make test` for local checks, `make test-workflow` for both handoff directions and `make dmg` to build a disk image.
- For `running`, `syncing` or a dropped connection, retry the [same MCP tool](Sources/Concertino/SessionMCP.swift) with the original `request_id` and arguments. Pass the returned `uri` and `reply_ref` to `read_session` to read that reply.

</details>
