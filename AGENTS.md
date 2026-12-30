# Product scope and review

- Implement only the changes the owner requested. Before adding any other
  feature, control, menu, screen, mode or background behavior, explain its
  purpose and impact and obtain explicit approval. Permission to improve a
  design, install a build or push code does not grant that approval.
- Use the latest feedback to resolve earlier conflicting requests. Check
  assumptions against the actual interaction and source. Point out mistakes
  and tradeoffs, including your own. Preserve unrelated behavior and settings.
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
  Give the sidebar search field the same shade as a selected row in ivory.
  Show the optional Time Spent row above the client usage cards in Overview.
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
  Keep proxy modes as direct text controls.
  In the menu bar window, use a two-way signpost for Rule, a globe for
  Global and a power plug for Direct. Keep 6 pt between icon and label.
  Align the first icon with the profile and node values. Check all four
  languages at 304 pt. Use primary ink for the selection and secondary for
  the rest. Preserve keyboard access without a track, shadow or bold. Show Mihomo
  check progress, result and update action in the same right-aligned button.
  Never add a status row or skip required confirmation to reconnect.
- Show sidebar section actions on hover or keyboard focus without a shaded
  section header. Keep the note and ellipsis on individual project rows.
  Only the targeted control gets circular hover and press feedback. Keep
  the smaller glyphs and full click areas. Test the actual pointer events.
  Keep text dropdowns compact with a chevron and no permanent fill.
- Preserve ordinary session bubble widths. Leave more vertical space at
  speaker changes. Keep copying available without message editing or a
  separate editor in these sessions.
- Put Ensemble roles and models in one card directly above the composer.
  Give Ensemble its own width limit. Align the title, card, composer and
  refresh action. Keep quota rows vertical even on very wide screens.
  Align the two effort values and preserve actual client defaults. Keep group
  management in the group, with one settings view and no secondary inspector.
  Keep the settings panel compact and align the shorter action buttons.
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
