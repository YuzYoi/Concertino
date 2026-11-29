# Concertino

### Menu bar quotas

- The menu and profile show the percentage of quota left, rounded to a whole number. Codex shows its weekly window and any reported five-hour window. Antigravity shows both windows by model group. A dash marks an unavailable menu reading.
- Codex reports limits in its session logs. Concertino reads Antigravity’s quota summary from the running desktop app in the background. If the app is unavailable, its profile keeps the last reading and observation time.

### Token profiles

- See tokens used today and over the last seven days. Hover over a day in the 26-week activity grid for its exact count.
- Concertino sums timestamped usage from Codex JSONL logs and Antigravity conversation databases. The grid groups these counts by local date.

### Project sessions

- Browse both agents’ chats in one project. Active hides archived chats and Codex side chats. Filters can show all sessions or include subagents.
- Concertino uses the project assigned by Codex. For sessions without an assignment it matches the working directory to the nearest registered parent folder. The parent-thread field identifies side chats.

### Chats

- Open Chats at the end of Projects to browse conversations outside a project, search by title or ID, and filter by agent or archive status.
- For Codex, Concertino checks the generated chat directory against the workspace recorded in the session header. Project assignments take precedence and voice branches are excluded. Antigravity provides an explicit `outside-of-project` marker.

### Linked sessions

- Pair active main conversations from Codex and Antigravity in the same project. Either agent can look up the other conversation.
- With hooks configured, each agent receives the linked title and `concertino://session/…` address. The local MCP tool `read_session` retrieves the transcript on request.

### IP

- See the IPv4 exit address, location, provider and ASN. Concertino compares Ping0 with IP.SB (ipify fallback) and lets you switch addresses when they see different exits. City and country names use the selected language, with IPWhois for localized city names.
- Open the info button beside IPv4 to see the evidence. Type uses cloud ranges and RDAP descriptions, with saved VPS matches labeled as estimates. Origin compares RIR allocation, RDAP registration, IPinfo and MaxMind. Anycast or conflicting records leave it inconclusive.
- RIPE RIS supplies the announced prefix and origin ASNs. RPKI checks each origin’s authorization. Risk shows coverage and findings from IPsum, Spamhaus DROP and SANS ISC.
- While visible, the page checks each website every five minutes through the Mac’s network settings. Ten sites use `/robots.txt`. Gemini uses `gemini.google.com/generate_204`. After one warm-up, each site shows the median of three HTTPS HEAD response times. Redirects count as responses and are not followed.

### VPS

- Add a hostname, IP address or SSH alias, then select Run test. Concertino keeps the last five runs for each server on this Mac.
- Each run sends four pings and times four TCP connections to the SSH port. With an existing trusted SSH login, it requests and posts 4 MiB four times each through the server to Cloudflare Speedtest. The results show the median of completed transfers and the completion count.
