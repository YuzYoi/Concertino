# Concertino

Concertino is a menu bar app for macOS 14 and later. It shows Codex and Google Antigravity usage, groups their chats by project and lets either agent start or continue a chat in the other. Its Network pages show your public IP address and which apps use your VPS.

## Quota and token usage

The menu shows the percentage of quota left. Concertino reads Codex’s weekly and five-hour windows from local session logs. Choosing **Refresh** in Codex usage, Overview or the menu bar also asks the signed-in Codex client for current limits. If the query fails, the last available reading keeps its original timestamp. Concertino reads Gemini’s five-hour and weekly limits from `agy -p /usage`.

Gemini quota refreshes at launch, about every five minutes, or when you refresh Antigravity usage, Overview or the menu bar. Refreshing a project or chat only rereads local records. If a check fails, Concertino keeps the last reading and its timestamp. A clock marks a saved reading after a failed check or when it’s more than 15 minutes old for a five-hour window or one hour old for a weekly window. Expired windows show a dash. If a check needs a login, sign in through Antigravity.

Select an agent to see its token counts and quota forecast. Each forecast uses the average share of the quota consumed since that window began. If the quota may run out before reset, Concertino shows when and suggests an hourly or daily pace. Otherwise it estimates the amount left at reset. During the first 5% of a window (15 minutes or 8 hours 24 minutes), Concertino shows a suggested budget and when forecasting can start. It needs a fresh reading at or after that time. Stale readings show a refresh prompt.

**Overview** combines local Codex and Antigravity activity. On Overview and each agent’s usage page, switch between daily activity, weekly totals and a running total from the first visible day. Weeks start on Monday. In the weekly view, the busiest week fills seven squares. The cumulative view fills them as usage approaches the visible total. Hover for dates and counts. If records are incomplete, the chart shows the recorded amount. Use the arrows to browse earlier weeks.

**Last 7 Days** covers today and the previous six local calendar days. The chart, totals and API equivalent use the same dates. Hover over a bar to see that day’s usage. Quotas follow each provider’s own reset schedule.

Click the seven-day API equivalent to see estimates in USD by agent and model. Unknown prices and incomplete token details stay in the totals and are marked as unpriced.

Concertino calculates estimates locally using standard text rates from [OpenAI](https://developers.openai.com/api/docs/pricing/), [Google](https://ai.google.dev/gemini-api/docs/pricing) and [Anthropic](https://platform.claude.com/docs/en/about-claude/pricing), checked on December 12, 2026. It prices input, cache reads and output separately, applies long-context rates per request where applicable and uses short-retention rates for identified cache writes. The estimates exclude tools, storage, service-tier adjustments and taxes. They do not reflect actual charges.

## Projects and chats

Open a project for chats in that folder, or **Chats** for conversations outside projects. Projects appear once a chat belongs to the registered folder, even if the chat is archived. For unassigned Codex chats, Concertino uses the nearest registered parent folder.

Lists start with active main chats. Overview counts the chats visible in each project. Hover over **Filter** to check how many are hidden, or open it to include archived chats, subagents or Antigravity CLI sessions. **Show all sessions** and **Reset filters** both keep your search.

Search a list by title or ID, or press **⌘F** to search the whole library. Open a chat to read its local transcript, copy its link or pair active main chats from both agents in the same project. With hooks configured, either agent can look up its partner and read its transcript on request. Press **⌘L** to open a `concertino://session/…` link.

Use the toolbar arrows to switch between linked chats without scrolling to the top. **Back** returns to the previous chat. Concertino remembers the reading position and expanded history for the last 12 chats in memory. The linked row shows whether two-way handoff is configured, whether only Codex can continue a CLI chat, or what needs checking. Click a warning for details. Opening a link never sends a prompt.

## Using Codex and Antigravity together

1. In **Settings → Concertino MCP**, choose **Set up** for each client. **Configured** means the registration is in place. Green **Connected** means the client has a live connection using the current Concertino MCP protocol. For Codex, Concertino also checks that its prompt hook is enabled and trusted. Click the status for details, including the folder checked. **Other build** means a client connection using another protocol version is still active at this installation.
2. Open the shared project and click **Connect** beside the agent names to let Antigravity Desktop create and continue paired Codex chats. Reading links uses the client's own tool approval settings. Updating an existing connection removes earlier automatic read grants added by Concertino and preserves grants you configured. The project turns green when its worker and permissions are ready, both clients are configured, Antigravity is connected with the current protocol, and Codex trusts the hook for this folder. Codex can start its connection on demand. An active connection using a different protocol version shows **Other build**. Click a warning for the next step. You can disconnect from the same control.

If the hook is missing, enable hooks in Codex and install Concertino’s session hooks from this repository with `python3 Scripts/ConfigureSessionHooks.py /path/to/Concertino.app` (use the copy you run). In **Codex Settings → Hooks → UserPromptSubmit**, open **Check Concertino session links** and choose **Trust**. Then send a new prompt in the project chat. The Codex CLI also offers this review under `/hooks`.

With Antigravity Desktop running, ask Codex to start or continue an Antigravity chat in the project. From the same project in Antigravity Desktop, ask it to start or continue a Codex chat. [Antigravity project permissions](https://antigravity.google/docs/permissions) · [Desktop sidecars](https://antigravity.google/docs/sidecars/)

For a second opinion, ask for an independent review or multi-agent testing in your project chat. The other agent reviews the work in a separate desktop chat. The first agent reads the reply and compares findings in your original chat. **Handoffs** shows progress and links to both chats.

**Auto** is off by default for each connected project. Turn it on to let either agent suggest a review when a second opinion would help. The agent in your current chat asks first. Choose **Approve once** to send the proposed scope and use the other agent’s quota. If the client cannot show a form, the agent should ask in chat and wait for your reply. Switching Auto on does not start a review or change either app’s permissions.

When Antigravity asks to read a reply, choose **Yes, allow this time** on the tool approval card. If a read is denied and no card appears, you can open the linked chat in its original app.

<details>
<summary>MCP tools, model choice and retries</summary>

- Both creation tools accept `independent_review: true` for a single review in a new desktop chat. A request uses the other agent's quota. This option adds review instructions without changing the client's approval settings.
- On clients that support MCP forms, `propose_review` uses the request ID from the current project hook. Only an approved proposal starts a review. Poll with the same tool, ID and scope. A declined, cancelled or expired proposal cannot be sent by retrying it. Reviewers are instructed to avoid edits and further delegation.
- Antigravity uses `create_codex_session` and `continue_codex_session`. Both accept a Codex model and reasoning effort for that turn.
- Codex uses `create_antigravity_session` and `continue_antigravity_session`. New desktop chats use the desktop default or a variant from `agy models`. Change an existing chat’s model in Antigravity Desktop. A variant supplied on a follow-up checks which model replied. For per-turn overrides, create a CLI chat with `surface` set to `cli`.
- For `running`, `syncing` or a dropped connection, repeat the call with the same `request_id` and arguments. To read a completed reply, pass its `uri` and `reply_ref` to `read_session`. Start at offset 0 and use `next_offset` with the same reference for subsequent pages. The reference identifies the reply even if earlier messages sync later. Some older receipts only identify the conversation. If Codex needs input, open its linked chat.
- If the CLI returns `delivery_unconfirmed`, use the original `request_id` to check again. A `reply_ref` in this status points to text already in the native chat. The CLI's final result is still unconfirmed.
- Antigravity Desktop can return `ended_without_reply` when the chat records a cancellation, interruption or failure before a reply. Polling stops here. Retrying the same ID returns the same outcome. Use a new ID only to send a new turn.

</details>

## Network

### IP

See your public IPv4 address, location, provider and ASN. Switch between exits if Ping0 and IP.SB (or its fallback, ipify) report different addresses. Open the info button for registration, routing, RPKI and risk-list evidence. While the page is open, Concertino checks website response times about every five minutes. It reports the median of three HTTPS requests after a warm-up.

### VPS

Add a server by hostname, IP address or SSH alias. While the page is open, the diagram shows protocols and ports on the left. On the right, each app Concertino can identify on that VPS through Clash Verge gets its own branch. Concertino filters out `DIRECT` traffic, system services and the proxy engine.

Click an app for its live rates in B/s or KB/s. Red notes move toward the VPS on upload. Blue notes move toward the app on download. Idle branches stay still. After the initial sample, Concertino can count the first bytes of a connection seen just once if its start time falls within the sampling window. Connections entirely between samples can be missed.

Choose **Test** on a VPS card to check one server. **Test all** (⌘R) checks saved servers in sequence. Live monitoring pauses during tests. Cloudflare appears in the diagram only during the test. Concertino sends 25 pings per server and tests matching AnyTLS and VLESS routes separately, using trusted SSH when no route matches. It attempts four 4 MiB transfers per direction on each route. The page shows the median successful speeds in Mbps and the time of the last test. Open **History** to compare the last five tests for that server, including ping loss and per-route download and upload speeds. Both the VPS page and **Overview** count a route if at least one direction was measured. A server can block ping and still transfer data.

## Settings

Choose light, dark or system appearance. The menu bar and sidebar icons stay still. Under **Colors**, choose separate colors for the combined activity grid, Codex and Antigravity. The interface supports English, Simplified Chinese, Traditional Chinese and Japanese.

## Build and checks

```sh
make app            # Build Concertino.app in build/
make test           # Run core and probe tests
make test-workflow  # Check both agent workflows with the packaged app
make dmg            # Create a disk image in build/
```
