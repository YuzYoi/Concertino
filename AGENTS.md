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
