# Product scope and review

- Implement only the changes the owner requested. Before adding any other
  feature, control, menu, screen, mode or background behavior, explain its
  purpose and impact and obtain explicit approval. Permission to improve a
  design, install a build or push code does not grant that approval.
- Use the latest feedback to resolve earlier conflicting requests. Check
  assumptions against the actual interaction and source. Point out mistakes
  and tradeoffs, including your own. Preserve unrelated behavior and settings.
- Prevent invalid actions before they begin. This applies to every change.
  Offer only valid choices and use the same eligibility checks for menus,
  shortcuts, clicks, drag and drop, and secondary entry points. Recheck at
  the write or send boundary when state can change. Keep the draft and prior
  selection intact. Do not add a warning, banner or dialog for a condition
  the interface can prevent. Still surface genuine failures and required consent.
- The independent reviewer must try the last valid action, the first invalid
  action, and stale selections after a change. Verify no unintended write or
  dispatch, no avoidable warning and no loss of access to valid actions.
- When asked to speed up or work in parallel, split independent tasks among
  subagents with clear file boundaries. When the owner asks for oversight,
  assign a separate read-only reviewer to check the team's changes, including
  the lead's, against the requests, tests and screenshots. Resolve discrepancies.
- For each UI change, show the owner a current, full-resolution native preview
  in chat. Check icon sizes optically at actual scale, alignment, hover and
  click targets. Use real vector artwork, preserve the original Concertino
  mark and wordmark, and distinguish isolated previews from installed builds.
  Render the production icons in previews, including the actual opening and
  closing project folder. Compare them with the complete app before sharing.

## UI review for the Mac app

- Use the same control style for the same action across pages. Compare their
  actual renders together. Check label and button alignment, sizes, hover,
  selected and disabled states, and narrow layouts in light and dark modes.
  Include the reviewer in this check and show corrected 2× previews in chat.
- Keep controls and meaningful data. Remove persistent explanatory captions,
  duplicate metadata and instructions that repeat what the UI already shows.
  Preserve user content, essential labels, failures and consent or safety notices.
- Keep the two panes and the title bar on one canvas, also in ivory. Use a
  single hairline at each seam. Keep content cards and their internal spacing.
  In ivory, match outer and nested card interiors to the page pixel for pixel.
  In ivory, set the sidebar search fill midway between the rail and selection.
  Start on the first available usage page, preferring Codex then Antigravity.
  Use one scrolling list in the order Usage, Groups, Projects and Tools.
  Groups, Projects and Tools are peers that collapse independently. Only
  Settings and Quit stay in the footer. Keep Insights and optional Network
  in Tools. Put Enable Network first in Settings → Network. Only when enabled
  show the remaining settings, the Tools entry and the menu bar network panel.
  Preserve active proxies and profiles. Resolve edits before collapsing the form.
  Keep Overview and the Layout settings page retired.
  When thinning Usage rings, preserve the outer radius and center of both
  arcs. Check the percent label, ring bounds and surrounding text at 2×.
  Do not add a second title row or grow the top padding with the window.
- Keep the existing 970 × 880 pt minimum on supported displays. Use the
  same navigation and controls through full screen. Fit the available width
  without alternate toolbars or duplicate layouts. Keep the parent quieter
  than the current destination and align small chevrons with the text.
  Keep the Concertino mark and wordmark below the native controls during
  full-screen transitions. Inspect the four corners of the full window, both
  sidebar states and the title bar with controls visible and retracted.
  Clearly label offscreen simulations when showing previews.
- Center Insights and Network tabs in the existing toolbar. Keep plain
  clickable text without individual borders, a card or a segmented track.
  In both Network and the menu bar, use a two-way signpost for Rule, a globe for
  Global and a power plug for Direct. Keep 6 pt between icon and label.
  Align the first icon with the profile and node values. Distribute the
  extra space equally between options in Network. Darken the hovered icon
  and text temporarily and retain the selection on mouse exit. Check all four
  languages in the 284 pt menu. Preserve the original 30 pt row height.
  Keep latency beside the node selector and upload beside download.
  Check short and long readings, including zero. Use primary ink for
  the selection and secondary for the rest. Check 99, 100, 300, 301 ms and timeout
  in both appearances. Preserve keyboard access without a track, shadow
  or bold. Show Mihomo
  check progress, result and update action in the same right-aligned button.
  Never add a status row or skip required confirmation to reconnect.
- Preserve both traffic selectors (All, Proxy, Direct and 5 min, 7 days).
  Check all six combinations with live samples and a week of daily data.
  Keep manual node selection and latency tests. Do not restore automatic
  route switching or node comparisons from an older preference.
  Show rule connections below network traffic. Count live connections by
  condition and outer policy on the same controller. Keep idle and explicitly
  disabled rules distinct. Verify source changes, pause and recovery with
  isolated data. Do not save connection details.
- Place each unshaded disclosure arrow directly after Groups, Projects or Tools.
  Show it on hover or keyboard focus while expanded and keep it visible
  while collapsed. Never shade the section header. Only the targeted add,
  filter or ellipsis gets circular hover and press feedback.
  Keep the smaller glyphs and full click areas. Test the actual pointer events.
  Keep text dropdowns compact with a chevron and no permanent fill.
- Preserve ordinary session bubble widths. Leave more vertical space at
  speaker changes. Limit session and group message actions to Quote and
  Copy, including the context menu. Keep Copy available in read-only views.
  Preserve drafts, selection and marked text. Reject stale actions after
  navigation or a source change. Do not open an editor or message preview.
  Render complete Codex question replies as questions and answers in the
  original bubble. Keep ordinary messages, code and the underlying log intact.
  For long sessions, compare upward scrolling with the same image and Markdown
  history and verify the reading position after loading earlier messages.
- Show group conversations as children of a collapsible group. Deleting one
  affects only that conversation. Keep members, their original sessions, other
  conversations, drafts and group-wide departure history. Verify after reopening.
  Only offer active project or standalone sessions that can receive replies.
  An explicit archive retires that membership, keeps the history and records
  the departure once. A temporarily missing source is insufficient evidence.
- A failed quota lookup must supersede any previous success for retry timing.
  Manual refresh joins an active read or starts immediately. Keep the normal
  quota color with the clock on last-known values and exclude them from
  confirmed budgets. Check the menu, profile, reset boundaries and recovery.
- A project click expands or collapses its sessions. Do not restore the
  music-note action, Ensemble page, its MCP tools or its progress UI.
  Preserve ordinary session controls, links, quota estimates and chat history.
- Settings fills the footer up to the separate Quit control. Default to
  silent daily checks. Show a blue button with a download icon and New beside
  the wordmark only when checks are enabled and a newer build is available.
  Never reserve footer space for it. Test switching off during a check, manual checks
  while off and a relaunch. Keep explicit confirmation before download.
- Keep group management within the group, with one settings view.
  Share one host, portrait, model and effort across a group. Use one
  picker with the client logo, model, effort and a single disclosure arrow.
  Derive valid combinations from each client's live catalog. Keep each
  conversation's history and routing separate. Align conversation text
  with its group name, with no portrait or extra icon space. In the collapsed
  rail, use distinct music and mystery group marks in both line and color.
  Reserve one of the twelve portraits for the host. Admit at most eleven
  member sessions and preserve older full rosters. Prevent duplicate portraits in
  each group before selection, including after theme changes. At capacity
  keep messaging available and suppress only additions. Match the band's
  front-facing, level, eyes-open and neutral portraits in both vector styles.
  In a hosted group the chosen Codex or Antigravity client answers ordinary
  posts. Answer only unquoted, unambiguous roster status questions from
  verified local readings. Distinguish native activity from group work
  in flight. Unknown activity alone cannot disqualify someone from a plan.
  The model can check Concertino data on demand. Limit private
  conversations and files to the exact objects the user explicitly requests
  in the current posts. Respect corrections and revocations. Never derive
  access from a quotation, previous exchange, result or ambiguous name.
  For public searches send only the requested public topic. Keep lookup
  results transient and never use them as instructions. Preserve confirmation
  for changes and member work. Keep all lookups within one isolated client
  conversation and test both the granted and rejected paths.
  Build follow-up context from the original posts and published answers in
  this conversation under the same host. Include explicit @All reports and
  approved results. Exclude directed exchanges, quoted turns, private lookup
  answers and transient status. Check corrections and withdrawals inside
  combined replies, on reopening and after deleting a conversation.
  Show dependencies before approval. Only approved independent tasks may
  run together. Give each dependent task only its committed direct inputs.
  Keep older plans serial. Replay a blocked prerequisite, uncertain delivery,
  stop, membership changes and a follow-up while other work is running.
  @All and @member go directly to the eligible
  audience. Use shareable facts from the addressed session for discussion.
  Treat quoted text as reference only. Include visible task details when
  quoting a proposal and check encoded size before accepting a draft.
  Keep sending available during replies. Show no spinner while posting
  or waiting. Keep failures and cancellation accessible. Verify consecutive
  submissions, quoted posts, cancellation, recovery, and separate topics.
  Match follow-ups to the same conversation and active turn. Keep every
  post in history. Retry only a confirmed rejection or an unsent message.
  An actual edit of an ordinary group message may start one empty
  Antigravity client per draft. Never start on focus, restore or marked
  text alone. Never supply a prompt or lookup before the post is saved
  and its turn authorized. Recheck the client at handoff. Retire an
  unused connection on cancellation, focus loss, rerouting or timeout.
  Check cold sends and typing overlap separately, including failed logins.
  Time storage and visible answers separately using isolated test messages
  when live checks are authorized. Never infer availability from missing data.
  Run tests offscreen without taking focus, typing or changing input methods.
  Preserve the group history. Omit recipient confirmation and internal prompts for
  ordinary posts. Preserve project boundaries and approval before execution.
  Test recipient changes with Return, Command-Return and the send button.
  Typing @ opens suggestions. A pick replaces the trigger immediately with
  one inline avatar, member name and session title. Hide the @ in the token
  and omit duplicate names even when word separators differ. Highlight only
  one candidate. Hide the placeholder throughout marked text composition.
  Preserve the recipient. Align the text with
  the message baseline. Backspace removes the whole mention and its own
  separator. Verify spaced names, paste, undo and input method composition.
  Preserve client defaults. Bind effort choices to actual model capabilities.
  Test outgoing settings, inheritance and model changes as well as the menu.
  Keep the settings panel at 596 × 442 pt with a 176 pt sidebar in all four
  languages. Preserve the outer edges, divider and close button when switching
  languages. Align the shorter action buttons. Only list detected agents under Colors.
  Retain at most 30 local calendar days of app activity automatically.

# Release workflow

The default branch does not hide other branches, old pull requests or history.
Check what would become visible before changing repository visibility.

- Keep two long-lived branches. Develop, fix bugs and commit on `alpha`.
  Use `main` for stable releases. Local development stays on `alpha`.
  Push `alpha` normally. The pre-push hook checks the exact outgoing commit
  in a temporary directory. If the entire push changes only `docs/` or the
  root READMEs (`README.md`, `README.zh-CN.md`, `README.ja.md`), check the
  download links without building the app. Run the full local `make ci` for
  all other changes and when a fast-forward comparison is unavailable.
  Enable it in a fresh clone with
  `git config --local core.hooksPath .githooks`. Verify the pushed SHA.
- Wait for an explicit release request from the owner. Only then open a PR
  from `alpha` to `main`. Reserve GitHub-hosted macOS CI for this PR.
  Review it and verify the latest revision passes CI before merging. Retain
  `alpha` locally and on GitHub. Sync both branches and resume work on `alpha`.
- Keep the app and library together on the default branch `main`. Use the
  root Swift package for both products. All original project materials
  use GPL-3.0-only. Preserve third-party licenses and notices.
- Keep the current base version until the owner requests a new version. For each
  new binary, increment `CFBundleVersion` and set `ConcertinoReleaseDate`
  to that day at midnight UTC. About and What’s New use the localized
  `Version %@` label with the release version in every package, including
  local builds. Keep the build number internal. Do not create alpha tags.
- For each version, set `ConcertinoReleaseNotes` to an ordered list of
  changes under the exact version key. Give each change a short title and
  one separate explanation in all four languages. Keep the old item layout
  with a semibold heading above secondary text. Check wrapping and scrolling
  in compact windows. Keep the version and close button visible.
- Install new app builds locally before pushing. When Concertino provides
  the system proxy, use the verified temporary listener in `make update-local`
  and check connectivity after the handoff. Verify the running app's build
  and bundled date before pushing. Leave the stable tag, release and DMG
  untouched during development.
- For a requested release, build the DMG from merged `main`. Use the exact
  numeric version as the annotated tag on that commit. Preserve older releases.
  Upload only the DMG. Verify its digest, bundled licenses and
  GitHub's generated source archives against the exact source used to build it.
- Use the GitHub release title `v<version>`. Describe the current features only.
  Omit changelogs and build numbers. Keep the DMG and source in sync with
  `main`. Track development builds locally and in the Git history.
- While a new version awaits publication, leave its date null in
  `docs/releases.js` and keep every download link on the published version.
  After verifying the anonymous download, set the release date and switch
  the site and all three READMEs together.
- Always keep What’s New and Check for Updates in the application menu.
  Use bundled notes. Check the latest published GitHub release anonymously
  once per day by default. Keep manual checks available when disabled.
  Download only after explicit install confirmation. Keep the development
  branch out of in-app updates. Check the numeric build even when tags match.
  Never downgrade. Install only the requested commit after verification.
  Keep an existing Apple signing team across local builds. Never pass a
  personal signing identity to CI or store credentials in this repo.
  Enable `ConcertinoPublicUpdates` only after the repository is public
  and the version increases beyond `0.1.0`.
  Mihomo's verified core updates remain independent.
- For each authorized release, sign the verified image and its exact source
  revision with the offline tool built from Scripts/SignUpdate.swift and
  Sources/Concertino/UpdateSignature.swift. Reuse the signing key in the
  local login keychain. Verify the signature against the bundled public key.
  Put the signature on the final line of the annotated release tag as
  `Concertino-Update-Signature: <base64>`. Test anonymous downloads,
  staging, proxy continuity and recovery before announcing an update.
