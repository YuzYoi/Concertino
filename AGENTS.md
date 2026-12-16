# Private release workflow

Keep this repository private until the owner explicitly decides to go public.
The default branch does not hide other branches, old pull requests or history.
Check what would become visible before changing repository visibility.

- Keep two long-lived branches. Develop, fix bugs and commit on `alpha`.
  Use `main` for stable releases. The local installation follows `alpha`.
  Test each update locally, push `alpha` and verify its macOS CI run.
- Wait for an explicit release request from the owner. Only then open a PR
  from `alpha` to `main`, review it and verify CI before merging. Retain
  `alpha` locally and on GitHub. Sync both branches and resume work on `alpha`.
- Keep the app and library together on the default branch `main`. Use the
  root Swift package for both products. All original project materials
  use GPL-3.0-only. Preserve third-party licenses and notices.
- While private, keep the base version and existing tag `0.1.0`. For each
  new binary, increment `CFBundleVersion` and set `ConcertinoReleaseDate`
  to that day at midnight UTC. About and What’s New use the localized
  `Version %@` label, e.g. `Version 0.1.0-alpha.54` in English, in every
  package. The last number is the build number. Do not create alpha tags.
- For each version, set `ConcertinoReleaseNotes` to an ordered list of
  changes under the exact version key. Give each change a short title and
  one separate explanation in all four languages. Keep the old item layout
  with a semibold heading above secondary text. Check wrapping and scrolling
  in compact windows. Keep the version and close button visible.
- Update the local app first. When it provides the system proxy, use the
  verified temporary listener in `make update-local` and check connectivity
  after the handoff. Verify the running app's build and bundled date before
  pushing. Leave the stable tag, release and DMG untouched during development.
- For a requested release, build the DMG from merged `main` and refresh
  the existing release with the `0.1.0` tag on that same
  `main` commit. Upload only the DMG. Verify its digest, bundled licenses and
  GitHub's generated source archives against the exact source used to build it.
- Keep the GitHub release title `v0.1.0`. Describe the current features only.
  Omit changelogs and build numbers. Keep the DMG and source in sync with
  `main`. Track development builds locally and in the Git history.
- Always keep What’s New in the application menu. It uses bundled notes.
  Leave app update checks disabled while private.
  Enable `ConcertinoPublicUpdates` only after the repository is public
  and the version increases beyond `0.1.0`.
  Mihomo's verified core updates remain independent.
