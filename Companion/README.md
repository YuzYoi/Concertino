# Concertino Companion for iPhone

**Remote access is paused in Concertino 0.3.0-alpha.2.** The Mac keeps existing pairings but does not accept connections or offer pairing in Settings. The instructions below apply only to builds with remote access enabled.

Browse your Mac’s Codex and Antigravity conversations and group topics. Each paired iPhone has ongoing read access. The Mac can also allow task submission and appearance changes.

## Install from source

1. Use an iPhone with iOS 17 or later, an A12 or newer chip and a camera. Keep the repository together. Both apps share Swift files and should use the same revision.
2. Open [ConcertinoCompanion.xcodeproj](ConcertinoCompanion.xcodeproj) in Xcode with Swift 6 support. Sign in with your Apple Account. In **ConcertinoCompanion → Signing & Capabilities**, enable automatic signing, choose your team and set a unique bundle identifier. Keep signing changes local.
3. Connect and trust your iPhone. Select it as the destination and choose **Product → Run**. If prompted, enable **Settings → Privacy & Security → Developer Mode** on iPhone, restart, confirm and run again.

## Pair on the same Wi-Fi

1. Use a trusted private IPv4 network that allows devices to reach each other. Allow Local Network access on both devices if prompted.
2. On the Mac, open **Concertino → Settings → Remote access → Add iPhone**. To connect from other networks, [configure a fallback](#connect-from-other-networks) before scanning.
3. In Companion, tap **Scan Mac’s QR code**, allow camera access and scan within 90 seconds. Keep the code private.
4. Compare all six digits. Cancel if they differ. If they match, leave **Allow tasks and appearance changes** off for read-only access or enable it for this iPhone. Click **Codes match — pair** on the Mac. Sending tasks can use quota, run commands and change files on your Mac.

After restarting, log in and launch Concertino. Keep the Mac awake and reachable. The menu bar app is enough. Unlock your iPhone and reopen Companion to reconnect automatically. Use **Paired Macs** to switch or **Reconnect** to retry.

## Read and send

- Conversations waiting for your decision appear first. Use the folder to browse a project, or **…** to filter conversations or switch paired Macs.
- **… → Design** shares appearance, group theme, icon styles, activity chart and three accent colors with the active Mac. Changes from either device apply automatically. Read-only iPhones follow the Mac. **Follow System** uses each device’s own light or dark appearance.
- On supported Macs, choose **Original** or **Ivory** for **Page color**, **Line art** or **Multicolor** for **Group avatars** (including members), and **Monochrome** or **Multicolor** for **Agent logo**. The three choices are independent. Navigation controls keep their monochrome outlines.
- **Group theme** switches between **Bocchi the Rock! + GBC** and **Detective Conan**. On supported Macs with editing enabled, tap a group icon in the chat header or a member’s avatar in the member list to pick a different design. Both devices use built-in artwork.
- Tap **Earlier messages** for history. Mac data sources, filters and library size can limit the listing.
- Send up to 32 KiB of plain text in writable chats. For **New chat**, choose an eligible project and client. Companion opens the verified session when ready. Mac client availability, approvals and quota still apply.
- In groups, use `@name` to choose recipients. Review each task before **Confirm and run**. Use **Review plan** for proposed follow-ups. Only confirmed exchanges with eligible members appear. **Stop next steps** requests a stop after the current group step. Ordinary replies have no stop control.
- Reconnecting checks pending receipts without resending. If delivery is uncertain, tap **Check status** and check the Mac before retrying. **Stop checking** ends receipt tracking only.

## Connect from other networks

During local pairing, open **Connection options**, enter one **Remote address (optional)** and choose **Save and regenerate QR code**. Scan the new code. Changing the address requires pairing again.

- For a private network such as Tailscale, enter the Mac’s tunnel IPv4 address. Connect both devices to that network when away.
- For a [self-hosted relay](Relay/README.md), enter `wss://relay.example.com/relay` with your hostname. After pairing, choose **Copy relay registration code** in the iPhone’s access menu on the Mac and register it on your relay. The relay sees connection metadata. The apps encrypt conversation traffic between devices.

## Privacy and revocation

Pairing credentials live in Keychain. Companion saves drafts and pending requests, including submitted text, in protected storage excluded from backups. The Mac’s receipt journal stores identifiers and outcomes.

In **Remote access**, switch between **Read only** and **Can send tasks**. To revoke access, click the trash button and confirm **Remove** on the Mac. On iPhone, **Paired Macs → … → Forget this Mac** removes the local pairing and drafts. Remove relay registrations separately. Submitted work may continue.
