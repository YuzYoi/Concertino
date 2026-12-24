<p align="center">
  <img src="docs/assets/concertino.png" width="100" height="100" alt="">
</p>

<h1 align="center">Concertino</h1>

<p align="center">A native Mac workspace for AI agents, project memory and code review.</p>

<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.ja.md">日本語</a></p>

<p align="center">
  <a href="https://yuzyoi.github.io/Concertino/?lang=en">Website</a> ·
  <a href="https://yuzyoi.github.io/Concertino/?lang=en#product">Try Concertino</a> ·
  <a href="https://github.com/YuzYoi/Concertino/releases/download/0.1.0/Concertino-0.1.0-arm64.dmg"><strong>Download for Mac</strong></a>
</p>

[![Concertino on macOS with agent quotas, handoffs and projects](docs/assets/overview.webp)](https://yuzyoi.github.io/Concertino/?lang=en#product)

## Why Concertino?

You wrote a fix with Codex. Antigravity reviewed it. A week later you remember the file, but which chat explained the decision?

Concertino groups conversations by project on your Mac. It currently supports Codex and Antigravity. Search for the file, open the original reply and hand the next task to either agent. The app is built in Swift with SwiftUI and AppKit.

## Quick start

1. [Download the DMG](https://github.com/YuzYoi/Concertino/releases/download/0.1.0/Concertino-0.1.0-arm64.dmg) for Apple silicon and macOS 14 or later. Drag **Concertino** into **Applications** and open it.
2. Click the music notes in the menu bar to see your limits. Choose **Open** to browse projects.
3. Choose either or both agents in **Settings → Data sources**. For handoffs, open the same folder in both clients and set up **Settings → General → Concertino MCP**.

## Features

- **Search across agents.** Find a phrase or file path in local questions and replies, then jump to the exact message.
- **Project memory.** Save a decision, a fix or the next step alongside a link to the discussion.
- **Handoffs.** Ask the other agent for an independent review. Choose the notes to include and read the draft first.
- **Menu bar and usage.** Check remaining quotas and reset times. Break down local token counts by project, session or model.
- **Weekly review.** Trace an outcome to the question, answer, review or Git commit behind it.
- **Optional network tools.** Inspect connections or compare routes with Mihomo. Download the core separately or hide Network in Settings.

[![An Atlas conversation and its linked review in Concertino](docs/assets/project.webp)](https://yuzyoi.github.io/Concertino/?lang=en#demo)

| To | Where to go | Shortcut |
| --- | --- | --- |
| Open Overview | Menu bar → Open | `⌘1` |
| Filter titles | Sidebar → Search titles | `⌘F` |
| Search messages | Magnifying glass → Search chat history | `⇧⌘F` |
| Choose visible sections | Settings → Layout | `⌘,` |

Conversation history and project notes are available offline. Live quota checks, approved handoffs and network checks use their respective services. App time tracking is opt-in.

## Using Concertino

<details>
<summary><strong>Connect local data sources</strong></summary>

Concertino reads the current macOS user’s local history.

- **Codex** reads `~/.codex` or the `CODEX_HOME` directory inherited when Concertino starts. Both plain and Zstandard-compressed sessions work without Homebrew.
- **Antigravity** reads Desktop and CLI records in `~/.gemini/antigravity` and `~/.gemini/antigravity-cli`. The signed-in `agy` CLI provides Gemini quotas and, when available, Claude quotas. Claude appears only in the menu bar. Hover over a Claude row to see if the quota is shared with GPT.

You can browse local history offline. For live quotas, sign in to the corresponding agent on this Mac. Project handoffs to Antigravity Desktop also require `/usr/bin/python3` from Xcode or its Command Line Tools.

</details>

<details>
<summary><strong>Customize Overview and understand cost estimates</strong></summary>

In **Settings → Layout**, each section appears once. Use the menu to the right of a section to choose where it appears. You can show the same section in both the sidebar and Overview, or hide it. Concertino detects local Codex and Antigravity records. You can use either agent on its own, show just the network tools, or turn off individual scans in **Data sources**.

See token usage for today and the last seven days. Switch between daily, weekly, and cumulative views. Expand Projects or Handoffs to see the full list.

Select the dollar amount to see the last 30 calendar days at API rates, including today, broken down by agent and model. Unpriced records are excluded. This estimate is separate from your subscription bill.

</details>

<details>
<summary><strong>Check quotas and use menu bar controls</strong></summary>

Click the menu bar note to see each quota window (such as 5h or 7d), the percentage left, time until reset and available plan names. Select an agent for usage details.

Use **Network** below the quotas to switch profiles, routing modes and nodes. The profile and node menus open in place and preserve the names in your profile. Click the displayed latency to retest the selected node, or choose **Test all** from the node menu. Timeouts and other errors appear separately. **Auto-switch** monitors the selected group. The menu beside **Auto-switch** shows the current proxy status. Check **System proxy** and **TUN** independently. Both can run together. Choose **Off** to turn off both while keeping Mihomo running. Enabling TUN and turning off both paths together require confirmation. Click the heading for the full page or click outside the panel to dismiss it. Hide this section in **Settings → Layout → Network → Menu bar**. Press **⌘,** to open Settings.

**Open** (⌘1) shows Overview. **Refresh** (⌘R) checks only the agents in the menu. **Quit** (⌘Q) exits Concertino.

If Antigravity omits the plan from its usage report, Concertino checks the signed-in CLI’s startup banner in the background. It sends no prompt and keeps only a recognized plan name in memory.

Concertino uses recent work patterns and quota readings to estimate when a quota might run out or how much will remain at reset. With little history, the weekly card shows a daily budget.

Compare projects, sessions, and models to find where your tokens went. Each agent’s breakdown separates input, cached input, and output.

</details>

<details>
<summary><strong>Search conversations and save project notes</strong></summary>

Browse both agents’ chats by folder or open **Standalone** for sessions outside a project. Filter by agent or archive status and link related conversations. Press **⌘F** to search by title or session ID, or **⌘L** to open a session link.

Type in the sidebar to filter projects and sessions by name, path, title or ID. To find text, filenames or paths in messages, click the magnifying glass on the left of either search field and choose **Search chat history**. The sidebar searches all conversations. A session list starts with the current project or **Standalone**. Both keep what you typed.

Narrow results by project, assistant, author or date. Select a result to see the original message in context. Date filters exclude messages without timestamps. Search reads enabled sources on demand and keeps a limited cache in memory.

Right-click a message in a project to save a decision, a fix or a next step. Open the project bookmark to review suggestions, edit notes or mark a decision as superseded. Saved notes stay on this Mac until you delete them. Choose which assistants can use each note in a draft, then select the notes to include when you prepare a handoff.

</details>

<details>
<summary><strong>Set up handoffs and independent reviews</strong></summary>

In a connected project, either agent can ask the other to review a change or run tests. The reviewer can start a new chat or continue a linked one. The original agent can read the reply and compare findings.

Choose **Plan a handoff** in a project conversation for a recommendation based on the task, linked conversations, recent handoffs and fresh quota readings. A dash means the quota is unknown. Review the draft, copy it and paste it into the original conversation when ready. Preparing a draft never sends a request.

Enable **Auto** for a connected project to let either agent suggest a review for regressions, conflicting tests or changes to permissions, data integrity or sync. Approve or skip each suggestion in the original chat. Approved proposals appear as **Auto** in the expanded handoff list. You can also request a review directly.

To set up handoffs, open the same folder in both desktop clients and choose **Set up** for both agents under **Settings → General → Concertino MCP**. To install or repair the two prompt hooks for a copy in Applications, run

```sh
app="/Applications/Concertino.app"
/usr/bin/python3 "$app/Contents/Resources/ConfigureSessionHooks.py" "$app"
```

Use your installation path if it differs. Trust **Check Concertino session links** under **UserPromptSubmit** in Codex Settings → Hooks. Restart each client’s Concertino MCP server after configuration, then select **Connect** in the shared project. If Settings shows **Other build**, restart the indicated server after its tasks finish.

On builds that include the Ensemble skill, run the hook command a second time with `--skill` appended to link it in `~/.agents/skills/concertino`. Existing skills are left intact. In the Codex desktop app, type `@concertino` in a project chat, select **Concertino**, then enter your task. The desktop `/` menu lists commands and omits local skills. In Codex CLI, use `$concertino`. In Antigravity, start with `/concertino`. The current conversation is the Designer. Review the plan and confirm in that same chat. To remove just the managed link, use `--skill --remove`.

</details>

<details>
<summary><strong>Track app time, revisit a day or export a weekly review</strong></summary>

**Statistics** compares foreground time for ChatGPT (including Codex), Antigravity, Muse and Gemini on this Mac. Choose 5 hours, 7 days or 30 days. Select a bar to see each app’s time, share and switches. The **Time** card on Overview opens Statistics. In **Settings → Layout → Insights**, choose **Sidebar** and **Overview (Time)** independently. The Overview option appears when you track at least one app.

Choose apps under **Settings → Data sources → Time**. Tracking is off by default and independent of **Sessions**. While Concertino runs, it keeps local totals by minute for five hours and by day for 30 calendar days. Recent patterns can suggest a short break below the chart.

For Muse and Gemini, Concertino only counts foreground time and switches. It never opens either app or reads chats, tokens or account quotas from them.

**Timeline** shows the last seven days of work. Filter by project or event type to find a conversation, handoff or network check. Each entry shows a work summary or an excerpt when available. Completed handoffs appear alongside the receiving session. Entries split at milestones, at midnight, after a gap of more than 20 minutes or when a stretch would exceed 90 minutes.

**Weekly review** groups completed work by project. Select an outcome to open its source conversation. Concertino prefers the assistant’s own summary, removes repeated results and filters out plans, progress messages and routine test receipts.

Open **Sources and changes** beside an outcome to see its question and reply when available, plus independent reviews from the same conversation. A summary links to the whole session. For a local Git project, enter a commit hash and inspect the changes before linking that commit to the outcome. Concertino checks only the selected repository on demand.

Use **Copy weekly review** to copy the filtered results as Markdown, including collapsed items. Only the project name appears in each heading. Choose **Copy with session links** from the adjacent menu to include links back to Concertino.

With Concertino MCP and its prompt hook configured, either assistant can use `record_work_summary` to save a topic and one sentence of progress or completed work for its own session. Concertino keeps these records on this Mac and trims each agent’s history to the most recent seven calendar days and 1,024 entries on its next write. It extracts other excerpts locally from enabled sources when you open Timeline or Weekly review.

</details>

<details>
<summary><strong>Configure Network, optional Mihomo and diagnostics</strong></summary>

**Network** is optional and visible by default. Use **Settings → Layout → Network → Hide Network** to remove it from the sidebar, Overview and the menu bar together. You can bring back each location separately. Hiding these controls preserves your profiles and leaves a running proxy connected. The public IP check on Overview runs only when the card is visible and the check is enabled.

Open **Network** below Insights. It opens on **Proxy**, with **IP** and **VPS** alongside it. Select **Profiles** or **Rules** in the current profile card for details.

Concertino does not bundle Mihomo or download it at first launch. To install it separately, go to **Settings → Network → Mihomo → Download**. You can also add a proxy profile and confirm the download when needed. Concertino verifies the official archive and the extracted executable before installation. A verified local copy is reused, including offline. Startup and automatic subscription refresh never prompt for a download. Installing the core alone requires no administrator access and does not turn on the system proxy or TUN.

The menu bar icon shows **S** for the system proxy alone and **T** whenever TUN is active, including when both are on. With both off, it shows the plain Concertino mark.

- The profile card shows the remaining subscription allowance and percentage when the provider reports them. **Profiles** shows usage, total allowance and expiration when available. For a subscription, **Refresh usage** reads the provider’s usage header without changing nodes, rules or the scheduled profile update. If no usable report is available, the previous figures keep their original timestamp. To refresh nodes and rules as well, use **Update subscription** in **Profiles**.
- In **Profiles**, choose **+** to add an HTTPS subscription or import a local Clash YAML file. The importer reads inline nodes and rules and skips external scripts. It rejects external providers. Addresses and credentials stay in private files under the current user’s Application Support directory. Select **Edit** to set the refresh interval while Mihomo is running or keep local rules on refresh.
- With a profile configured, Concertino starts its own [Mihomo core](https://github.com/MetaCubeX/mihomo) by default. The default listener is `127.0.0.1:17897`. Starting the core alone leaves system routing unchanged. In **Proxy**, choose Rule, Global or Direct and select a policy group and node. **Restart core** in **Settings → Network** keeps these choices. If the worker unexpectedly exits with TUN off, Concertino can retry locally once per minute while the configuration and proxy ownership still match.
- Press **⌘,** and choose **Network**. Choose whether to start the core on demand, start it when Concertino opens or resume the proxy on this network. Switching tabs or closing Settings saves changes. **Check for Updates** compares the installed Mihomo version with the latest version tested for this Concertino release. Only a newer supported version offers an update. Verified builds of the same version stay in place. A newer upstream release appears as a notice until Concertino supports it. An update checks all saved profiles and tests HTTP and SOCKS on a temporary listener before replacing the running core. Connections may pause during restart. If verification fails, Concertino attempts to restore the previous core and listener ports. Turn off TUN before restarting or updating.
- Select **Test all nodes** to measure latency for every node in the profile, or click the waveform beside one node. With Mihomo stopped, Concertino starts a temporary local core for the test and closes it afterward. Testing leaves the selected route and macOS proxy settings in place.
- Concertino saves the current service’s HTTP, HTTPS and SOCKS settings and restores the settings it still controls when you turn it off or quit.
- **TUN** is optional. Stop other tunnels first. Install **TUN service** in **Settings → Network** or approve setup on first use. macOS asks for administrator access during setup. After that, use the TUN switch in Network or the menu bar. The service stays installed across restarts. TUN always starts off.
- The service accepts requests only from the approved Concertino client in the active login session. It runs a verified temporary relay that forwards to the local core. Profiles, subscriptions and credentials stay in the unprivileged app. Turn off TUN before selecting **Remove** in **Settings → Network**. If a development build’s signature changes or the helper needs updating, choose **Repair** in the TUN alert to approve the new version.
- Under **Settings → Network**, **Open Concertino at login** and **Background proxy service** are independent macOS registrations. The service runs on demand as the signed-in user. It uses macOS network permissions to switch an unauthenticated local proxy and leaves disabled loopback addresses available for reuse. Standard accounts, managed Macs and custom proxy configurations may still require administrator approval. You can revoke access here or in **System Settings → General → Login Items & Extensions**.
- After an app update, Concertino checks that the approved background proxy service can still respond. If the previous version worked and the new signature no longer matches the registered service, Concertino can refresh the registration. It leaves disabled services off and waits for any required macOS approval.
- To reconnect after signing in, enable the background service and the system proxy, then choose **Resume proxy on this network** and close the panel. Concertino checks the network service and inactive endpoints recorded on quit. Turning off the system proxy cancels resumption. If you have a second local port configured, both addresses use the same core. To remove the extra port, stop the core and clear the additional port field.
- In **Rules**, search the active rule list or enter priority rules, one per line. Priority rules run first and survive subscription updates. Concertino tests new configurations before applying them.

The **Network** card checks your public IPv4 address while Overview is open. Turn this lookup off separately in **Settings → Layout → Network → Check exit IP on Overview**. Open **IP** to inspect your exit and website response times. Filter the list to affected sites or select a site to inspect DNS, connection, TLS and first-byte timings. Concertino distinguishes a slow first request from persistent delays, an HTTP error or a connection failure. It suggests what to check next.

Two checks within 15 minutes on the same verified exit can show a trend. Concertino compares each site’s median follow-up time with its own previous result. It needs at least five comparable sites and a consistent shift across at least two thirds of them, beyond normal variation.

**Latency under load** measures how transfers affect HTTPS response times on this Mac’s current network route. **Run test** pauses background IP checks until the test finishes or you cancel it. It compares idle latency to Cloudflare with latency during an 8 MiB download and an 8 MiB upload. It checks IPv4 and IPv6 response times separately via ipify. To compare packet loss and transfer speeds for a specific server, use **VPS**.

Network issues and verified route changes appear on the Timeline. Repeated checks of the same problem on the same verified exit appear as one incident. Turn on **Settings → Data sources → Keep network events for 7 days** to retain up to 48 events across app launches. This local history stores times, categories and counts without addresses, site names, route names or app names. Turning it off clears these records. VPS test history is separate.

**Network diagnostics** on the **Proxy** page shows which apps are using a route. Open **Connections** to search active proxy and direct connections by app, host, IP, outbound or rule. Each row shows the destination, app when known, route, transport, matched rule and duration. Pause updates to inspect the list without interrupting traffic. Concertino keeps these details in memory while the list is open and excludes them from network history.

Choose the source in **Settings → Data sources**. Automatic detection uses only Concertino’s own running core. You can also select a local Mihomo Unix socket. **System only** skips app traffic queries.

Use **Compare nodes** on the Proxy page to compare the current node and a candidate on two sites. Choose the primary site under **Settings → Network** while auto-switch is off. With automatic switching off, applying a faster route requires confirmation.

**Auto-switch to a faster route** affects all apps using the selected group. It runs a comparison when enabled and normally repeats it every five minutes. Large groups rotate through batches of up to 16 candidates, testing up to four at once.

- **Faster routes.** Each comparison pairs nine readings on the selected site with five on a reference site. Two comparisons at least 30 seconds apart must show a sustained improvement of at least 20% and 12 ms without timeouts, large spikes or a material slowdown on the reference site. Concertino verifies the gain after switching and tries to restore the previous route if the gain disappears. Manual choices and verified switches pause further speed-based changes for 15 minutes.
- **Outages.** With Concertino’s own core, a lightweight check between comparisons can trigger an earlier test. If the current node repeatedly fails on both sites and a backup works on both, Concertino tests the same pair again after five seconds. A confirmed outage can override the speed cooldown. Concertino verifies the backup after switching and waits at least a minute before another emergency switch.
- **Local history.** On a managed profile, Concertino remembers your choice to enable Auto-switch. It checks the group again after restarting or changing networks and requires fresh evidence before switching. Turning it off clears that preference. Monitoring a custom socket lasts only for the session.

Concertino keeps recent success rates, latency and aggregate transfer measurements under hashed keys specific to the profile, network, group and test site. Scores decay over time and expire after seven days. Recent traffic can help rank similar candidates. A large drop in upload or download speed in the same manual VPS test can block a speed-based switch. Auto-switch never starts a bulk transfer test. The score history excludes connection IDs, destination addresses and node names.

**VPS** shows the last measured ping loss on Overview. Open a server to compare upload and download speeds across routes. Recommendations account for timeouts and variation across samples. With an active Concertino profile, the diagram shows one branch per app using the server and excludes direct connections. **History** keeps up to five tests per server.

</details>

## Build from source

On a Mac with Xcode or its Command Line Tools, start in a fresh checkout.

```sh
git clone https://github.com/YuzYoi/Concertino.git
cd Concertino
make app
open build/Concertino.app
```

The root Swift package builds the macOS app and the `ConcertinoCore` library. Run `make ci` to test both and verify the packaged app in `.build/ci`. To enable local pre-push checks for `alpha`, run `git config --local core.hooksPath .githooks`.

<details>
<summary><strong>Branches, signing and proxy-safe local updates</strong></summary>

`main` holds the latest release. Development happens on `alpha`. The release tag points to the source used to build the DMG. **About** and **What’s New** show the release version. The notes are available offline.

Concertino checks the [latest release](https://github.com/YuzYoi/Concertino/releases/latest) once a day while it’s running. With daily checks on, the sidebar download button appears only when an update is available. It uses the **Combined activity** color. Turn off daily checks in **Settings → General** or check anytime from **Concertino → Check for Updates**.

Choose **Install and Restart** to download the update. Concertino verifies the release signature before replacing the app and can restore the previous copy if startup fails. If you see **View release**, drag the latest copy to Applications. Check Mihomo separately in **Settings → Network**.

In the signed local checkout, **Install and Restart** builds the exact commit you checked in a temporary directory. It requires the command line build tools and the installed app’s Apple Development identity. It leaves your working files and Git branches untouched. With the system proxy on, enable automatic core startup. The update preserves your proxy for this session without changing whether it resumes at login. Turn off TUN before installing. The menu uses the same verified handoff as `make update-local`. With the core stopped and no active proxy to transfer, it can restart without changing network settings.

For local builds, set the optional environment variable `CONCERTINO_SIGN_IDENTITY` to an existing Apple code signing identity to keep a consistent identity across builds. Without a certificate, development builds use ad hoc signatures and macOS may request file access again after an update.

For a running development copy in `build/Concertino.app`, use `make update-local` from this checkout. This command requires a newer local build, Concertino’s active system proxy on the current network, automatic core startup, and TUN off. A separate local process verifies a temporary loopback proxy before asking the old app to quit. It opens the new app immediately on exit and checks HTTP and SOCKS before returning the network service to the original port. If startup fails, it attempts to reopen the previous build. Existing connections and apps with a fixed proxy port may need to reconnect.

Before asking the old app to quit, the updater checks all three protocols and verifies that a fresh HTTPS request uses the temporary port through macOS. It holds the original proxy receipt during quit and restores it before launching the new app. If returning to the original port fails, the updater keeps the temporary listener available while macOS still references it and stops writing network settings. Local updates leave TUN authorization alone.

</details>

## License

Concertino is licensed under the [GNU General Public License v3.0 only](LICENSE). This covers the macOS app, interface, core library, scripts, documentation and original artwork. See [NOTICE](NOTICE) for third-party materials.
