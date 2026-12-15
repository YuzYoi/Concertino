# Private release workflow

Keep this repository private until the owner explicitly decides to go public.
The default branch does not hide other branches, old pull requests or history.
Check what would become visible before changing repository visibility.

- Develop the full app on a branch from `main`. Commit, open a PR explicitly
  targeting `main`, review and test it, then merge and sync local `main`.
- Keep the app and library together on the default branch `main`. Use the
  root Swift package for both products. All original project materials
  use GPL-3.0-only. Preserve third-party licenses and notices.
- While private, keep version `0.1.0`. For each new binary, increment
  `CFBundleVersion` and set `ConcertinoReleaseDate` to the release day at
  midnight UTC in the same commit. About displays this day in all time zones.
- Update the local app first. Verify the running menu bar app's build and
  its bundled release date before updating GitHub. Build the DMG from merged
  `main` and refresh the existing release with the `0.1.0` tag on that same
  `main` commit. Upload only the DMG. Verify its digest, bundled licenses and
  GitHub's generated source archives against the exact source used to build it.
- Keep the GitHub release title `v0.1.0`. Describe the current features only.
  Omit changelogs and build numbers. Keep the DMG and source in sync with
  `main`. Track development builds locally and in the Git history.
