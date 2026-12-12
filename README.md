# Concertino

Concertino is a macOS menu bar app for tracking Codex and Google Antigravity usage, organizing project chats, and coordinating reviews between the two agents.

This branch contains the **ConcertinoCore** Swift library and its tomlc17 dependency. The desktop app is distributed separately.

## App features

### Overview

See both agents’ combined token usage for today and the last seven days. Switch between daily, weekly, and cumulative views. Hover over a day or week to see its token count.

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

Check your public IP and website response times. With Clash Verge, the VPS diagram shows one branch per app using the server and excludes direct connections.

Measure packet loss and compare upload and download speeds across routes. **History** keeps up to five tests per server.

### Appearance and language

Choose light or dark mode, or follow macOS. Set chart colors for each agent and their combined activity. Concertino supports English, Simplified Chinese, Traditional Chinese, and Japanese.

## License

[ConcertinoCore](NOTICE) is licensed under the [GNU General Public License, version 3 only](LICENSE). You may use it commercially, modify it, and redistribute it under the GPL. The bundled [tomlc17](Sources/CTOML/LICENSE) dependency uses the MIT License.

The Concertino macOS app, its interface, and its original artwork and logo are covered separately by Starry License 1.0. The app permits personal, noncommercial use, study, and private modifications. Commercial use and redistribution of the app require prior written permission.
