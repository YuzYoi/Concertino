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

- Open Network → IP to see the IPv4 and IPv6 addresses reported for this Mac, location and ISP when available, and HTTPS response times to general, AI and social websites. Each site has a bundled logo and a latency indicator.
- Every five minutes while visible, the page reads Ping0’s free location, ASN and network owner, compares the exit seen by IP.SB (ipify fallback), and times HTTPS HEAD requests through the Mac’s current network settings.
- Network type uses the most specific available RDAP registration description, then PeeringDB operator roles. The native-IP estimate compares the registration country with IPinfo geolocation (MaxMind GeoLite via RIPEstat as fallback). Concertino scores IPv4 IPsum list hits from 0 to 100 (eight hits reach 100). A Spamhaus DROP match also scores 100 on either IP family. Missing coverage shows a dash.

### VPS

- Add a hostname, IP address or SSH alias, then select Run test. Concertino keeps the last five runs for each server on this Mac.
- Each run sends four pings and times four TCP connections to the SSH port. With an existing trusted SSH login, it requests and posts 4 MiB four times each through the server to Cloudflare Speedtest. The results show the median of completed transfers and the completion count.
