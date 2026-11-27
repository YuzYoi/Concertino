# Concertino

### Menu bar quotas

- See five-hour and weekly usage for Codex and each Antigravity model group. A dash marks an unavailable reading.
- Codex reports limits in its session logs. Concertino reads Antigravity’s quota summary from the running desktop app in the background. If the app is unavailable, its profile keeps the last reading and observation time.

### Token profiles

- See tokens used today and over the last seven days. Hover over a day in the 26-week activity grid for its exact count.
- Concertino sums timestamped usage from Codex JSONL logs and Antigravity conversation databases. The grid groups these counts by local date.

### Project sessions

- Browse both agents’ chats in one project. Active hides archived chats and Codex side chats. Filters can show all sessions or include subagents.
- Concertino matches registered folders by their resolved paths and indexes Codex conversations by thread ID. The parent-thread field identifies side chats.

### Linked sessions

- Pair a Codex chat with an Antigravity chat in the same project. Either agent can look up the other conversation.
- With hooks configured, each agent receives the linked title and `concertino://session/…` address. The local MCP tool `read_session` retrieves the transcript on request.

### Git tree

- Browse a project’s committed files and see the branch checked out in each worktree.
- Concertino reads the tree with `git ls-tree` and worktrees with `git worktree list`.

### Settings

- Choose English, Simplified Chinese, Traditional Chinese or Japanese. Both agents start with Blue and can use their own preset or custom color.
- The app loads localized strings for the selected language and saves these choices in macOS preferences.
