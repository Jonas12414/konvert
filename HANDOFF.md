# Handoff: release/keep-2026-12 (Konvert), 2026-12-19

- **Done:** merged `origin/sprint` (35 commits, no conflicts) with `--no-ff`; nothing dropped. One bug fixed (below).
- **Tests:** `Scripts/test.sh`: 392/392 after the merge, 393/393 with the fix (one new test, fails without the fix). No test changed.
- **Installed app (build 38):** contains the code of 95a6b38, although its `GitCommit` stamp says 9bb473d (38 commits).
  The binary has `OutputLocation` and the `resizeSubviews` override that 95a6b38 added; it was built just before that commit.
  App not touched. It lacks only the fix below.
- **Fixed:** `SafeExtraction.swift`: an archive with a modification time of 2^63 - 1 crashed the app on Extract.
- **Diff skim (pattern search plus reading the risky files, not every line):** no overwriting of originals, no shell strings
  (arguments go as arrays), no network code, no secrets. Undo and the opt-in "move original to Trash" use the real Trash.
- **Not checked:** whether HTML to PDF loads remote images (WebKit importer, already on `main`); the UI was not launched.
- **Minor:** 3 actor-isolation warnings in `Sources/Konvert/UISnapshot.swift:795-798` (snapshot code).
- **Release build:** was still running at handoff, result unknown; log in the session scratchpad `rel.log`.
- **Next step:** `Scripts/swift.sh build -c release --product Konvert`, then on Jonas's "ship" merge to `main` and run
  `Scripts/install.sh` (it quits and replaces the installed app). No migrations, no env vars.
- Delete this file before merging to `main`.
