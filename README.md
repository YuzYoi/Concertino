# Concertino

<img src="docs/screenshots/overview.webp" width="670" alt="Concertino’s main window with the glass sidebar, Codex quota, token activity and recent sessions">

The screenshots use sample conversations, addresses and readings.

<details>
<summary>Appearance, language and profile colors</summary>

<img src="docs/screenshots/settings.webp" width="440" alt="Settings for light, dark or system appearance, language and each agent’s profile color">

</details>

### Menu bar quotas

- The menu and profile show the percentage of quota left, rounded to a whole number. Codex shows its weekly window and any reported five-hour window. Antigravity shows the Gemini five-hour and weekly windows.
- Codex reports limits in its session logs. Concertino runs the installed Antigravity CLI’s `agy -p /usage` on refresh, with automatic checks spaced at least five minutes apart. If a check fails, the last Gemini reading keeps its original timestamp. An expired reading shows a dash in the menu and is labeled as a previous window in the profile.

<img src="docs/screenshots/menu-bar.webp" width="300" alt="The menu bar shows remaining Codex and Gemini quota">

### Token profiles

- See tokens used today and over the last seven days. The activity grid shows more weeks when the sidebar is collapsed. Hover over a day to see its token count.
- Concertino sums timestamped usage from Codex JSONL logs and Antigravity conversation databases. The grid groups these counts by local date.

<img src="docs/screenshots/antigravity.webp" width="580" alt="Antigravity in dark mode with both Gemini quota windows and a daily token activity grid">

<details>
<summary>Daily token count with the sidebar collapsed</summary>

<img src="docs/screenshots/token-activity.webp" width="580" alt="A wider calendar with a daily token count visible on hover">

</details>

### Project sessions

- Browse both agents’ chats in one project. Active hides archived chats and Codex side chats. Filters can show all sessions or include subagents.
- Concertino uses the project assigned by Codex. For sessions without an assignment it matches the working directory to the nearest registered parent folder. The parent-thread field identifies side chats.

<img src="docs/screenshots/projects.webp" width="580" alt="Codex and Antigravity conversations listed together in the Fieldnotes project">

<details>
<summary>Filter sessions by agent</summary>

<img src="docs/screenshots/project-filter.webp" width="580" alt="Fieldnotes filtered to Antigravity conversations">

</details>

<details>
<summary>Search across projects and chats</summary>

<img src="docs/screenshots/global-search.webp" width="580" alt="Global search showing chats whose titles contain search">

</details>

### Chats

- Open Chats at the end of Projects to browse conversations outside a project, search by title or ID, and filter by agent or archive status.
- For Codex, Concertino checks the generated chat directory against the workspace recorded in the session header. Project assignments take precedence and voice branches are excluded. Antigravity provides an explicit `outside-of-project` marker.

<img src="docs/screenshots/chats.webp" width="580" alt="Chats lists conversations outside projects and identifies the agent for each one">

### Linked sessions

- Pair active main conversations from Codex and Antigravity in the same project. Either agent can look up the other conversation.
- With hooks configured, each agent receives the linked title and `concertino://session/…` address. The local MCP tool `read_session` retrieves the transcript on request.
- Codex can start an Antigravity conversation in the same project with `create_antigravity_session`. With Antigravity Desktop running, Concertino uses its project sidecar to create a chat in **Projects → your project**, pairs it with the calling Codex chat, and returns the session link. `continue_antigravity_session` sends another turn to that link. Long turns keep running after the call returns. Poll `running` or `syncing` with the same request ID and prompt. `syncing` means the CLI has finished and its new reply is still being written. If Desktop goes offline, reopen it and retry the same request to recover its reply.

- Open the project in Concertino and click **Connect** beside the agent names. Both apps must have the same project folder. A gray dot beside **Connect** means the project connection is not ready. A green dot beside **Connected** and on the sidebar folder means Codex can request a new Antigravity Desktop chat in this project through Concertino. Click **Connected** to disconnect this project. Existing conversations and their links stay available. Antigravity delivers follow-ups as **Message from System**. Only explicit requests send messages. See [Google’s sidecar documentation](https://antigravity.google/docs/sidecars/).
- To create a desktop chat with a specific model, pass e.g. `"model": "gemini-4-neon", "effort": "high"`, or the exact variant ID shown by `agy models`. Concertino checks the catalog before sending and verifies the model recorded for the reply. A mismatch returns an error with the conversation link. Omit both fields to use the desktop default.
- Desktop follow-ups use the conversation's current selection. To change it in the same chat, select the new variant in Desktop. Supplying a variant on a follow-up verifies the actual reply after sending. A mismatch is reported with the conversation link. CLI sessions accept per-turn `model` and `effort` overrides.
- Set `surface` to `cli` for a CLI-only chat. Continuing an existing link uses its original surface.

<img src="docs/screenshots/linked-session.webp" width="580" alt="A Codex conversation with its transcript, copy-link action and linked Antigravity chat">

<details>
<summary>Choose a conversation to link</summary>

<img src="docs/screenshots/link-picker.webp" width="470" alt="A search field and eligible conversations from the other agent with the linked one selected">

</details>

### IP

- See the IPv4 exit address, location, provider and ASN. Concertino compares Ping0 with IP.SB (ipify fallback) and lets you switch addresses when they see different exits. City and country names use the selected language, with IPWhois for localized city names.
- Open the info button beside IPv4 to see the evidence. Type uses cloud ranges and RDAP descriptions, with saved VPS matches labeled as estimates. Origin compares RIR allocation, RDAP registration, IPinfo and MaxMind. Anycast or conflicting records leave it inconclusive.
- RIPE RIS supplies the announced prefix and origin ASNs. RPKI checks each origin’s authorization. Risk shows coverage and findings from IPsum, Spamhaus DROP and SANS ISC.
- While visible, the page checks each website every five minutes through the Mac’s network settings. Ten sites use `/robots.txt`. Gemini uses `gemini.google.com/generate_204`. After one warm-up, each site shows the median of three HTTPS HEAD response times. Redirects count as responses and are not followed.

<img src="docs/screenshots/ip.webp" width="580" alt="The IP page shows the sample exit address, network evidence summary and website response times">

<details>
<summary>Inspect the evidence for an address</summary>

<img src="docs/screenshots/ip-evidence.webp" width="430" alt="IP evidence grouped by network type, registration, routing and risk">

</details>

### VPS

- Add a server by hostname, IP address or SSH alias. Select Refresh to measure packet loss, download and upload speeds. The diagram shows each configured protocol and port on its own branch between Concertino and the VPS, followed by the shared HTTPS connection to the test target. Select a node for details. A moving note follows the active transfer direction.
- While the VPS page is visible, Concertino samples this Mac’s established TCP connections. A dot marks a connected endpoint. Red notes travel toward the VPS for uploads. Blue notes travel toward the Mac for downloads. The protocol badge pulses as a note passes through. The HTTPS segment represents the manual speed test.
- Concertino sends 25 pings and counts replies. It measures matching AnyTLS and VLESS routes in Clash Verge separately. Other servers use an existing trusted SSH connection. Each direction uses four 4 MiB transfers and shows the median speed. Incomplete runs also show the completion count and any timeouts. All transfers use Cloudflare Speedtest.
- The page shows the latest test for the selected server and Cloudflare until you run another. Completed results and their timestamps survive closing the window or restarting the app. The local diagnostic log keeps the last five tests per server.

<img src="docs/screenshots/vps.webp" width="580" alt="The VPS route diagram branches through AnyTLS and VLESS above packet loss and transfer speeds">

<details>
<summary>Add a server</summary>

<img src="docs/screenshots/add-vps.webp" width="440" alt="Add VPS form with host, name, SSH user and port">

</details>
