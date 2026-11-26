# Concertino

Concertino is a native macOS menu bar app for Codex and Antigravity. Click the white score to see each agent’s five-hour and weekly quota percentages. Open the main window for local token totals since midnight and over the last seven days, quota reset times, activity and project sessions. Closing the window leaves Concertino in the menu bar.

## Build

Concertino runs on macOS 14 or later. Build with Apple’s Command Line Tools for Xcode 27.2 or Xcode 27.2 to get the current native window controls.

```sh
make app
open build/Concertino.app
make test
```

You can move the built app to Applications. Open **Settings** at the foot of the sidebar and choose English, 简体中文, 繁體中文 or 日本語 under **Language**. The selection applies immediately and is saved for the next launch. Choose **Concertino → About Concertino** for the app icon, name, “Powered by Starry” and version. The status menu uses the system’s native material. The main window uses AppKit Liquid Glass on macOS 26 or later, with a visual-effect material on earlier systems.

Under **Settings → Profile colors**, choose a preset, enter a hex color, or click the color dot to pick a shade. **Default** restores Codex blue or Antigravity green. The 26-week activity grid uses deeper shades for days with more recorded tokens. Hover over a square to see its local date and exact token count. Older logs are indexed in the background when you open a profile, and Concertino caches their usage metadata for later visits.

## Usage and projects

- The menu displays service-reported allowance percentages or explicitly recorded observations. A single dash marks a window without a current reading. Token totals belong to the main window.
- Codex uses the local thread index and JSONL rollout files under `~/.codex` or `CODEX_HOME`. Usage is calculated from timestamped counter increments, including subagents. Internal approval reviews are excluded. Reading compressed rollouts requires `zstd`.
- Antigravity 2.x uses its local conversation databases under `~/.gemini/antigravity` to count model input, output and recorded cache usage. For live quotas, Concertino runs the official `agy -p /usage` command at launch, every five minutes and on manual refresh. It displays each model group's five-hour and weekly percentages as **used**, with reset times in the main window. The latest readings are cached locally. Install the CLI in its default `~/.local/bin` location, on the system PATH or in a Homebrew bin directory. Concertino also reads CodexBar history and previously saved manual readings. [Google’s CLI installation guide](https://antigravity.google/docs/getting-started?tab=cli) · [Model quotas](https://antigravity.google/docs/cli/commands/usage)
- The sidebar includes existing local folders currently registered by either agent. Shared folders are grouped by canonical path. Removing a project from both clients removes it from the sidebar on refresh. Historical token usage remains attributable to the original dates. Projects open on active main sessions. Use **Filter** to choose an agent, show archived sessions, or include subagents.
- **Link a session…** creates a two-way shortcut between a Codex and an Antigravity conversation with a shared project folder. Select the same conversation again to unlink it. **Copy session link** copies the address of the current session. Opening the address on this Mac shows its transcript in Concertino.
- Git-backed projects expose their committed file tree, branches and worktrees. Agent records are read locally. Concertino stores its session links and profile colors in application preferences.

## Use linked sessions in your agents

Choose **Link a session…** in either conversation. With the integrations connected, the next message in that Codex or Antigravity chat gives its agent the linked title and address. You can ask “What did we decide in the linked conversation?” The agent can call `read_session` to load the actual messages. Other conversations in the same project get no notice. Removing a link updates each agent when it next runs.

To connect a local build, run these commands from the repository. Set `app` to the installed location if you moved it.

```sh
app="$PWD/build/Concertino.app"
codex mcp add concertino -- "$app/Contents/MacOS/Concertino" --mcp
agy mcp add concertino -- "$app/Contents/MacOS/Concertino" --mcp
python3 Scripts/ConfigureSessionHooks.py "$app"
```

Open `/hooks` in Codex and trust **Check Concertino session links** if it is marked for review. The script adds a user-level `UserPromptSubmit` hook for Codex and a `PreInvocation` hook for Antigravity. They identify the active chat by its client-supplied UUID. Antigravity receives a fresh notice when its link list changes. Both agents can query `linked_sessions` for the complete current list. [Codex hooks](https://developers.openai.com/codex/hooks) · [Antigravity hooks](https://antigravity.google/docs/hooks)

You can also paste the link from **Copy session link** into either connected agent without pairing the chats. Long transcripts return in pages with `next_offset`. To disconnect, run `python3 Scripts/ConfigureSessionHooks.py --remove "$app"`, `codex mcp remove concertino`, and `agy mcp remove concertino`.

The black-on-white app icon and white menu bar glyph use the same angled staff and treble clef. The engraving proportions follow Bravura’s staff-space measurements, with a small optical weight adjustment for menu bar sizes. [Bravura engraving metadata](https://github.com/steinbergmedia/bravura/blob/master/redist/Bravura.json)

The Codex icon uses the monochrome vector mark from the ChatGPT Mac client. The Antigravity icon uses its Mac client’s template image. Their trademarks belong to their respective owners. [OpenAI brand](https://openai.com/brand/) · [Antigravity press assets](https://antigravity.google/press)
