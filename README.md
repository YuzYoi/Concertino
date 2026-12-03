# Concertino

In Settings, choose light, dark or system appearance, change the language and set each agent’s profile color.

### Menu bar quotas

- The menu and profile show the percentage of quota left, rounded to a whole number. Codex shows its weekly window and any reported five-hour window. Antigravity shows the Gemini five-hour and weekly windows.
- Codex reports limits in its session logs. Concertino checks Gemini quota with `agy -p /usage` at launch and then about every five minutes. Select **Refresh** to check sooner. The quota process can use the CLI’s existing login, and macOS blocks it from opening a browser. If sign-in is needed or a check fails, Concertino keeps the last reading and its timestamp. Automatic updates resume after you sign in through Antigravity. An expired reading shows a dash in the menu and is labeled as a previous window in the profile.

### Token profiles

- See tokens used today and over the last seven days. The activity grid shows more weeks when the sidebar is collapsed. Hover over a day to see its token count.
- Concertino sums timestamped usage from Codex JSONL logs and Antigravity conversation databases. The grid groups these counts by local date.

### Project sessions

- Browse both agents’ chats in one project. Active hides archived chats and Codex side chats. Use Filter to include subagents or Antigravity CLI sessions. Global search and session links can also open CLI conversations.
- Concertino uses the project assigned by Codex. For sessions without an assignment it matches the working directory to the nearest registered parent folder. The parent-thread field identifies side chats.
- Use global search to find conversations across projects and chats.

### Chats

- Open Chats at the end of Projects to browse conversations outside a project, search by title or ID, and filter by agent or archive status.
- For Codex, Concertino checks the generated chat directory against the workspace recorded in the session header. Project assignments take precedence and voice branches are excluded. Antigravity provides an explicit `outside-of-project` marker.

### Linked sessions

- The MCP server ships inside Concertino. In **Settings → Concertino MCP**, choose **Set up** for each client you use. **Configured** means the user configuration enables this installation. A disabled registration stays **Disabled** until you choose **Enable** or change it in the client. Each chat has its own tool permissions.
- **Connected** means the client has completed an MCP handshake and the connection is still open. A green dot means all its connections use the current build. An orange dot means at least one uses another build. Click ⓘ for details. Clients load updates on their next connection. If you move the app, choose **Repair** to update the configured path. The project’s **Connect** button separately enables the Antigravity Desktop workflow for that project.
- To verify an MCP update during development, run the stdio workflow checks against the packaged binary in a temporary home. Leave running desktop clients under user control. Never schedule a client restart or reconnection with `launchd`.

- Pair active main conversations from Codex and Antigravity in the same project. Either agent can look up the other conversation.
- With hooks configured, each agent receives the linked title and `concertino://session/…` address. The local MCP tool `read_session` retrieves the transcript on request.
- From an Antigravity Desktop chat in a connected project, ask it to create a Codex chat in the same folder. The Concertino hook supplies its caller identity. `create_codex_session` uses the Codex app server to create a native project thread, sends the prompt and pairs both chats. Ask Antigravity to continue that link with `continue_codex_session`. Either call accepts a Codex model and reasoning effort for that turn. Retry with the same request ID to collect the result after a disconnect. Use the returned reply offset and length with `read_session`. Requests requiring your input are reported to the caller. You can open the linked Codex chat to handle them.
- Codex can start an Antigravity conversation in the same project with `create_antigravity_session`. With Antigravity Desktop running, Concertino uses its project sidecar to create a chat in **Projects → your project**, pairs it with the calling Codex chat, and returns the session link. `continue_antigravity_session` sends another turn to that link. Long turns keep running after the call returns. Poll `running` or `syncing` with the same request ID and prompt. On completion, pass `uri` and `reply_offset` to `read_session` (as `uri` and `offset`). Read up to `reply_length` characters, paging at 16,000 characters per call for longer replies. Older saved receipts still return the session link. If Desktop goes offline, reopen it and retry the same request to recover its reply.

- Open the project in Concertino and click **Connect** beside the agent names. Both apps must have the same project folder. A gray dot beside **Connect** means the project connection is not ready. A green dot beside **Connected** and on the sidebar folder means this project is connected for cross-agent chats. Connecting grants Antigravity access to the four Concertino MCP tools for that project: create a Codex chat, continue it, read a session, and look up linked sessions. Disconnect removes the grants Concertino added and keeps any grants you had already set. See [Antigravity agent permissions](https://antigravity.google/docs/permissions). Click **Connected** to disconnect this project. Existing conversations and their links stay available. Antigravity delivers follow-ups as **Message from System**. Only explicit requests send messages. See [Google’s sidecar documentation](https://antigravity.google/docs/sidecars/).
- If only the project's previous Concertino automation record remains, **Connect** can restore the folder under its original Antigravity project ID and set up the automation again. The dot turns green once the desktop worker is ready and the project has its tool permissions.
- To create a desktop chat with a specific model, pass e.g. `"model": "gemini-4-neon", "effort": "high"`, or the exact variant ID shown by `agy models`. Concertino checks the catalog before sending and verifies the model recorded for the reply. A mismatch returns an error with the conversation link. Omit both fields to use the desktop default.
- Desktop follow-ups use the conversation's current selection. To change it in the same chat, select the new variant in Desktop. Supplying a variant on a follow-up verifies the actual reply after sending. A mismatch is reported with the conversation link. CLI sessions accept per-turn `model` and `effort` overrides.
- Set `surface` to `cli` for a CLI-only chat. Continuing an existing link uses its original surface.

### IP

- See the IPv4 exit address, location, provider and ASN. Concertino compares Ping0 with IP.SB (ipify fallback) and lets you switch addresses when they see different exits. City and country names use the selected language, with IPWhois for localized city names.
- Open the info button beside IPv4 to see the evidence. Type uses cloud ranges and RDAP descriptions, with saved VPS matches labeled as estimates. Origin compares RIR allocation, RDAP registration, IPinfo and MaxMind. Anycast or conflicting records leave it inconclusive.
- RIPE RIS supplies the announced prefix and origin ASNs. RPKI checks each origin’s authorization. Risk shows coverage and findings from IPsum, Spamhaus DROP and SANS ISC.
- While visible, the page checks each website every five minutes through the Mac’s network settings. Ten sites use `/robots.txt`. Gemini uses `gemini.google.com/generate_204`. After one warm-up, each site shows the median of three HTTPS HEAD response times. Redirects count as responses and are not followed.

### VPS

- Add a server by hostname, IP address or SSH alias. Select Refresh to measure packet loss, download and upload speeds. The diagram shows each configured protocol and port on its own branch between Concertino and the VPS, followed by the shared HTTPS connection to the test target. Select a node for details. A moving note follows the active transfer direction.
- While the VPS page is visible, Concertino samples this Mac’s established TCP connections. A dot marks a connected endpoint. Red notes travel toward the VPS for uploads. Blue notes travel toward the Mac for downloads. The protocol badge pulses as a note passes through. During a manual speed test the HTTPS segment leads to Cloudflare. At other times the right-hand nodes show local apps using this VPS through Clash Verge. Upload notes move from the app toward the relay and download notes move toward the app. Click an app for its current rates. System services, the proxy engine, direct connections, and connections without a verified app are omitted.
- Concertino sends 25 pings and counts replies. It measures matching AnyTLS and VLESS routes in Clash Verge separately. Other servers use an existing trusted SSH connection. Each direction uses four 4 MiB transfers and shows the median speed. Incomplete runs also show the completion count and any timeouts. All transfers use Cloudflare Speedtest.
- The page shows the latest test for the selected server and Cloudflare until you run another. Completed results and their timestamps survive closing the window or restarting the app. The local diagnostic log keeps the last five tests per server.
