# Private release workflow

Keep this repository private until the owner explicitly decides to go public.
The default branch does not hide other branches, old pull requests or history.
Check what would become visible before changing repository visibility.

- Develop the full app on a branch from `main`. Commit, open a PR explicitly
  targeting `main`, review and test it, then merge and sync local `main`.
- The default branch `core` has independent history. Sync changed core files
  through a PR based on `core`. Never merge the app's history into it.
  Include only the core Swift sources, the MIT-licensed CTOML dependency,
  the standalone manifest, the core license and notice, and the README.
  Build the standalone package and verify the source matches the app build.
- While private, keep version `0.1.0`. Increment the app build number for
  new binaries. Build the DMG from merged `main` and refresh the existing
  release with the `0.1.0` tag on the matching `core` commit. Upload only
  the DMG. Check its digest and GitHub's generated source archives.
