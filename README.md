# Concertino

Concertino is a macOS menu bar app for tracking Codex and Google Antigravity usage, organizing project chats, and coordinating reviews between the two agents.

## Features

### Overview

Choose what appears in the sidebar and on Overview separately in **Settings → Layout**. Concertino detects local Codex and Antigravity records. You can use either agent on its own, show just the network tools, or turn off individual scans in **Data sources**.

See token usage for today and the last seven days. Switch between daily, weekly, and cumulative views. Expand Projects or Handoffs to see the full list.

Select the dollar amount to see what that usage would cost at API rates, broken down by agent and model. The estimate covers today and the previous six local calendar days, excludes unpriced records, and is separate from your subscription bill.

### Usage

Check five-hour and weekly quotas in the menu bar. Early in each window, Concertino suggests an hourly or daily budget. Later, it estimates when you might run out or how much will remain at reset.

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

### App activity

If you have Muse or Gemini for Mac, you can enable each app in **Settings → Data sources**. While running, Concertino saves daily foreground time and switch counts on this Mac for seven days. Both are off by default. No chat content is collected, and these counts stay separate from token totals.

### Appearance and language

Choose light or dark mode, or follow macOS. Set chart colors for each agent and their combined activity. Concertino supports English, Simplified Chinese, Traditional Chinese, and Japanese.

## License

The **macOS app**, including its interface, artwork, and logo, is covered by [Starry License 1.0](LICENSE). Personal use, study, and private modifications are allowed. Commercial use and redistribution require prior written permission.

**ConcertinoCore** is available separately under [GNU GPLv3](Sources/ConcertinoCore/LICENSE) (version 3 only). You can use it commercially, modify it, and redistribute it under the GPL.
