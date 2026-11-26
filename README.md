# Concertino

Concertino is a native macOS menu bar app for Codex and Antigravity. Click the white score to see each agent’s five-hour and weekly quota percentages. Open the main window for local token totals since midnight and over the last seven days, quota reset times, activity and project sessions. Closing the window leaves Concertino in the menu bar.

## Build

Requires macOS 14 or later and the Xcode Command Line Tools.

```sh
make app
open build/Concertino.app
make test
```

You can move the built app to Applications. The interface is in English. Its language preference is under **Settings → Language**. The menu uses the system’s native material. The main window uses AppKit Liquid Glass on macOS 26 or later, with a visual-effect material on earlier systems.

Set each agent’s base color under **Settings → Profile colors**. The 26-week activity grid uses deeper shades for days with more recorded tokens. Hover over a square to see its local date and exact token count. Older logs are indexed in the background when you open a profile, and Concertino caches their usage metadata for later visits.

## Usage and projects

- The menu displays service-reported allowance percentages or explicitly recorded observations. A single dash marks a window without a current reading. Token totals belong to the main window.
- Codex uses the local thread index and JSONL rollout files under `~/.codex` or `CODEX_HOME`. Usage is calculated from timestamped counter increments, including subagents. Internal approval reviews are excluded. Reading compressed rollouts requires `zstd`.
- Antigravity 2.x uses its local conversation databases under `~/.gemini/antigravity` to count model input, output and recorded cache usage. For live quotas, Concertino runs the official `agy -p /usage` command at launch, every five minutes and on manual refresh. It displays each model group's five-hour and weekly percentages as **used**, with reset times in the main window. The latest readings are cached locally. Install the CLI in its default `~/.local/bin` location, on the system PATH or in a Homebrew bin directory. CodexBar history and manual entries are also supported. [Google’s CLI installation guide](https://antigravity.google/docs/getting-started?tab=cli) · [Model quotas](https://antigravity.google/docs/cli/commands/usage)
- The sidebar includes existing local folders currently registered by either agent. Shared folders are grouped by canonical path. Removing a project from both clients removes it from the sidebar on refresh. Historical token usage remains attributable to the original dates. Projects open on active main sessions. Use **Filter** to choose an agent, show archived sessions, or include subagents.
- Open a session to read its local transcript, link it to a session from the other agent or copy its `concertino://session/<agent>/<uuid>` link. Codex can reopen the original chat. Antigravity can reopen its project, or resume a specific conversation via the CLI command in the session menu. [Antigravity CLI reference](https://antigravity.google/docs/cli/reference/)
- Git-backed projects expose their committed file tree, branches and worktrees. Agent records are read locally. Concertino stores its own session links and manual readings in application preferences.

The black-on-white app icon and white menu bar glyph use the same angled staff and treble clef. The engraving proportions follow Bravura’s staff-space measurements, with a small optical weight adjustment for menu bar sizes. [Bravura engraving metadata](https://github.com/steinbergmedia/bravura/blob/master/redist/Bravura.json)

The Codex icon uses the monochrome vector mark from the ChatGPT Mac client. The Antigravity icon uses its Mac client’s template image. Their trademarks belong to their respective owners. [OpenAI brand](https://openai.com/brand/) · [Antigravity press assets](https://antigravity.google/press)
