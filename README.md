# Concertino

Concertino is an AI workspace manager for macOS. From the menu bar, you can pick up past work, coordinate agents, track AI usage and app activity, and diagnose network issues.

## Features

### Overview

Choose what appears in the sidebar and on Overview separately in **Settings → Layout**. Concertino detects local Codex and Antigravity records. You can use either agent on its own, show just the network tools, or turn off individual scans in **Data sources**.

See token usage for today and the last seven days. Switch between daily, weekly, and cumulative views. Expand Projects or Handoffs to see the full list.

Select the dollar amount to see the last 30 calendar days at API rates, including today, broken down by agent and model. Unpriced records are excluded. This estimate is separate from your subscription bill.

### Usage

Check five-hour and weekly quotas in the menu bar. When enough local history is available, Concertino estimates when the quota might run out or how much will remain at reset. It learns each agent’s working hours and quieter days from recent activity. Quota readings determine how much has been used. With little history, the weekly card shows a daily budget.

Compare projects, sessions, and models to find where your tokens went. Each agent’s breakdown separates input, cached input, and output.

### Projects

Browse both agents’ chats by folder or open **Standalone** for sessions outside a project. Filter by agent or archive status and link related conversations. Press **⌘F** to search by title or session ID, or **⌘L** to open a session link.

### Insights

**Timeline** groups the last seven days of work by date. Filter by project or event type to find sessions, handoffs and network checks. Each stretch of work in a session shows a reply excerpt, a progress message or the recorded activity times, alongside token usage and estimated API cost in USD when available. A new entry starts after more than 20 minutes of inactivity or at midnight. Open an entry to return to its conversation.

**Weekly review** collects reported outcomes from completed replies. Concertino extracts these locally when you open Insights. They reflect what the agents reported and can be checked against the original replies.

### Handoffs

In a connected project, either agent can ask the other to review a change or run tests. The reviewer can start a new chat or continue a linked one. The original agent can read the reply and compare findings.

Reviews start at your request by default. Enable **Auto** per project to let either agent suggest a review. You approve or skip each suggestion in the original chat before it uses the other agent’s quota.

### Network

The IPv4 card checks your public address while Overview is open, using IP.SB with ipify as a fallback. Open **IP** for IPv6 and website response times. Select a site to inspect the first request, subsequent responses and time spent on DNS, connection, TLS and first byte. **Test under load** compares idle response times with transfers using an 8 MiB download and an 8 MiB upload via Cloudflare.

**VPN** shows VPN services and system proxies reported by macOS. For app traffic, use automatic Clash Verge detection or a local Mihomo Unix socket. **System only** skips app traffic queries.

Compare a candidate route with the current route on a target site and a reference site. Comparisons leave the selected route in place. A switch requires confirmation, affects the entire policy group and is verified by a second test. If verification fails, Concertino tries to restore the original route.

**VPS** shows the last measured ping loss on Overview. Open a server to compare upload and download speeds across routes. Recommendations account for timeouts and variation across samples. With Clash Verge, the diagram shows one branch per app using the server and excludes direct connections. **History** keeps up to five tests per server.

### Time

Compare foreground time for ChatGPT (including Codex), Antigravity, Muse and Gemini on this Mac. Choose 5 hours, 7 days or 30 days. Select a bar to see each app’s time, share and switches.

Choose apps under **Settings → Data sources → Time**. Tracking is off by default and independent of **Sessions**. While Concertino runs, it keeps local totals by minute for five hours and by day for 30 calendar days. Recent patterns can suggest a short break below the chart.

For Muse and Gemini, Concertino only counts foreground time and switches. It never opens either app or reads chats, tokens or account quotas from them.

### Appearance and language

Choose light or dark mode, or follow macOS. Set chart colors for each agent and their combined activity. Concertino supports English, Simplified Chinese, Traditional Chinese, and Japanese.

### Updates

Choose **Concertino → Check for Updates** to compare your version with the latest public GitHub release tag. Checks run only on request. If an update is available, open the release page to download the DMG. **What’s New** and **Open Source Licenses** work offline.

## License

Concertino is licensed under the [GNU General Public License v3.0 only](LICENSE). This covers the macOS app, interface, core library, scripts, documentation and original artwork. See [NOTICE](NOTICE) for third-party materials.
