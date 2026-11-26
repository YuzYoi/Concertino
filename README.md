# Concertino

Concertino is a native macOS menu bar app for ChatGPT (Codex) and Antigravity. Click the white score to see each agent’s five-hour and weekly quota readings, including reset times when available. Open the main window for local token totals, activity and project sessions. Closing the window leaves Concertino in the menu bar.

## Build

Requires macOS 14 or later and the Xcode Command Line Tools.

```sh
make app
open build/Concertino.app
make test
```

You can move the built app to Applications. The interface is in English. Its language preference is under **Settings → Language**. The menu uses the system’s native material. The main window uses AppKit Liquid Glass on macOS 26 or later, with a visual-effect material on earlier systems.

## Usage and projects

- The menu displays service-reported allowance percentages or explicitly recorded observations. A single dash marks a window without a current reading. Token totals belong to the main window.
- Codex uses the local thread index and JSONL rollout files under `~/.codex` or `CODEX_HOME`. Usage is calculated from timestamped counter increments, including subagents. Internal approval reviews are excluded. Reading compressed rollouts requires `zstd`.
- Antigravity 2.x uses its conversation SQLite databases under `~/.gemini/antigravity`. It counts recorded model input, output and separately reported cache reads and writes once per request. If present, Concertino reads quota history recorded by CodexBar. You can also record a percentage and reset time from Antigravity’s **Models & Quota** screen. Readings retain their source, model group and observation time. [Google’s quota documentation](https://antigravity.google/docs/cli/commands/usage)
- The sidebar includes existing local folders currently registered by either agent. Shared folders are grouped by canonical path. Removing a project from both clients removes it from the sidebar on refresh. Historical token usage remains attributable to the original dates.
- Open a session to read its local transcript, link it to a session from the other agent or copy its `concertino://session/<agent>/<uuid>` link. Codex can reopen the original chat. Antigravity can reopen its project, or resume a specific conversation via the CLI command in the session menu. [Antigravity CLI reference](https://antigravity.google/docs/cli/reference/)
- Git-backed projects expose their committed file tree, branches and worktrees. Agent records are read locally. Concertino stores its own session links and manual readings in application preferences.

The black-on-white app icon and white menu bar glyph use the same angled staff and treble clef. The engraving proportions follow Bravura’s staff-space measurements, with a small optical weight adjustment for menu bar sizes. [Bravura engraving metadata](https://github.com/steinbergmedia/bravura/blob/master/redist/Bravura.json)
