# Concertino

Concertino is a macOS menu bar app for tracking Codex and Google Antigravity usage, organizing project chats, and coordinating reviews between the two agents.

## Features

### Overview

Choose what appears in the sidebar and on Overview separately in **Settings → Layout**. Concertino detects local Codex and Antigravity records. You can use either agent on its own, show just the network tools, or turn off individual scans in **Data sources**.

See token usage for today and the last seven days. Switch between daily, weekly, and cumulative views. Expand Projects or Handoffs to see the full list.

Select the dollar amount to see the last 30 calendar days at API rates, including today, broken down by agent and model. Unpriced records are excluded. This estimate is separate from your subscription bill.

### Usage

Check five-hour and weekly quotas in the menu bar. Usage shows a budget and estimates when you might run out or how much will remain at reset. Early estimates are approximate. As fresh readings arrive, Concertino blends recent usage with the pace for the current window.

Compare projects, sessions, and models to find where your tokens went. Each agent’s breakdown separates input, cached input, and output.

### Projects

Browse both agents’ chats by folder, filter by agent or archive status, and link related conversations. Press **⌘F** to search by title or session ID, or **⌘L** to open a session link.

### Handoffs

In a connected project, either agent can ask the other to review a change or run tests. The reviewer can start a new chat or continue a linked one. The original agent can read the reply and compare findings.

Reviews start at your request by default. Enable **Auto** per project to let either agent suggest a review. You approve or skip each suggestion in the original chat before it uses the other agent’s quota.

### Network

The IPv4 card checks your public address while Overview is open, using IP.SB with ipify as a fallback. Open **IP** for IPv6, connection details, and website response times.

**VPN** shows VPN services and system proxies reported by macOS. For app traffic, use automatic Clash Verge detection or a local Mihomo Unix socket. **System only** skips app traffic queries.

**VPS** shows the last measured ping loss on Overview. Open a server to compare upload and download speeds across routes. With Clash Verge, the diagram shows one branch per app using the server and excludes direct connections. **History** keeps up to five tests per server.

### Time

Compare foreground time for ChatGPT (including Codex), Antigravity, Muse and Gemini on this Mac. Choose 5 hours, 7 days or 30 days. Select a bar to see each app’s time, share and switches.

Tracking is off by default. Choose apps under **Settings → Data sources → Time**, independently of **Sessions**. While Concertino runs, Time stores local totals by minute for the last five hours and by day for 30 calendar days. It never reads chat content or infers account quotas from time spent.

### Personal app limits

**Settings → Data sources → Account limits** links to the official Muse and Gemini sites. Muse usage stays on the Muse site.

An optional Gemini reader can show five-hour and weekly balances on Overview. It is off by default and requires macOS Accessibility permission. Open **Settings → Usage limits** in the Gemini Mac app. Concertino checks that panel only while Gemini is in front. It keeps recognized values in memory for up to 15 minutes or until reset. If the layout is unfamiliar or the data is stale, check the panel directly.

### Appearance and language

Choose light or dark mode, or follow macOS. Set chart colors for each agent and their combined activity. Concertino supports English, Simplified Chinese, Traditional Chinese, and Japanese.

### Updates

Choose **About Concertino → Check for Updates** to compare your version and build with the latest public GitHub release. Checks run only on request. If an update is available, open the release page to download the DMG.

## License

Concertino is licensed under the [GNU General Public License v3.0 only](LICENSE). This covers the macOS app, interface, core library, scripts, documentation and original artwork. See [NOTICE](NOTICE) for third-party materials.
