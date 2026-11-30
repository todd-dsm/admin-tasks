---
name: disk-cruft-review
description: Review and clear disk cruft on this Mac with the user, one class of disk hog at a time, following their saved keep/remove decisions. Use when the user asks to "find the disk hog", "help me find the disk hog(s)", find disk hogs, review disk cruft, free or reclaim disk space, clean up the disk, or make room (e.g. for a macOS upgrade).
---

# Disk Cruft Review

A slow, joint review, not an automatic cleaner. Claude finds and checks; the
user decides; Claude deletes only what both agreed on, inside its scope.

## 0. Load the user's policy first

Read `~/.config/admin/disk-cruft-policy.md` before scanning. It holds:

- **Scope** (where Claude may delete) and out-of-scope rules
- **Whitelist**: items to keep. Never propose deleting them.
- **Always-OK**: categories already approved for removal; still report them before deleting
- **Periodic review**: items to report on every run without deleting them
- **Local notes** at the bottom: history and context

If the file is missing, say so, use the defaults below, and offer to create it
from the decisions made in this session.

Default scope: `$HOME` and `/Users/Shared` only. Never delete other users'
files or accounts, `/Applications`, or system paths, even if permissions allow
it. Report those instead.

## 1. Scan

The scanner is `scripts/find-diskhog.sh` in the admin-tasks repo. Find it
through this skill's real path:

```sh
repo=$(cd "$(dirname "$(readlink -f ~/.claude/skills/disk-cruft-review)")/../.." && pwd)
"$repo/scripts/find-diskhog.sh" -a -n 60     # raw usage, every file
```

`-a` is required for cruft work. Without it the script counts only what the
backup copies, and caches are excluded from the backup. Also gather:

- `df -h /` (record the starting free space), `tmutil listlocalsnapshots /`
- `du -xhd1 ~ ~/Library ~/Library/Caches "~/Library/Application Support"`
- `du -xhd1 /Users`: space outside `$HOME` is often a duplicate VM or an old account

Group the results into **classes** (e.g. VMs, an app's data dirs, Docker,
browser/app caches, dev-tool caches, archives). Rank the classes by size.

## 2. The findings file

Write the findings to `/tmp/hogs` (plain text; the user reads it with `cat`).
Keep exactly three sections, in this order:

1. **FOR YOU TO REMOVE**: only items the user must handle personally:
   out-of-scope paths, personal data (Trash, Downloads, Messages), and app
   uninstalls. Give exact commands or click paths.
2. **PENDING REVIEW**: classes not yet decided, largest first; mark the
   current one.
3. **FILES REMOVED**: every removal, with path, size, and why it was safe,
   plus what was kept.

Items the user decides to keep are dropped from the file. Put notes about
other accounts in a separate file (e.g. `/tmp/<account>-files`) for that
account to decide on; never act on them.

## 3. Review one class at a time

Never move to the next class until the current one is settled. For each class:

1. **Investigate** what it is, who creates it, whether it's in use, and when
   it was last touched. Explain in plain terms (what ShipIt is, why Firefox
   has 900M).
2. **Recommend** concrete options with sizes and risks. Say what would be
   lost; say clearly when nothing would be.
3. **Wait for the decision.** Ask again if an answer like "yes" is unclear
   between opposite options.
4. **Check, delete, measure**: confirm the app is quit, delete, then
   re-measure (`du`, `df`) and report the real result.
5. **Record**: update `/tmp/hogs`. Save any new lasting decision (whitelist,
   always-OK, periodic review) to the policy file.

## 4. Checks before deleting

- **App running?** Use `ps -axo comm | grep '/App.app/Contents/MacOS/App$'`.
  Don't use `pgrep -f name`; it matches its own command line. System
  extensions (e.g. Messages' `*Extension.appex`) always run; check for the
  main binary.
- **Duplicates:** compare content, not names. Use `shasum -a 256` across both
  trees, `tar --compare -f archive.tar.xz -C <src>`, or `cmp` for configs.
  Renamed copies (e.g. reorganized in a vault) only match by checksum.
- **Archive vs live tree:** list with `tar --full-time -tvzf`. Count files
  missing from the live tree and files newer in the archive. Classify what's
  missing (caches, snapshots, configs that live elsewhere now).
- **"Which copy is newest?"** Compare mtimes and contents. Whole-second
  mtimes on a copy mean it was extracted from a tar; the nanosecond copy is
  the original.
- **Extension dirs** (Cursor, VS Code, Antigravity): delete only folders that
  are both missing from `extensions.json` and listed in `.obsolete`.
- **Versioned tool dirs** (Claude Code, Codex, Playwright): keep the version
  that `current` or the launcher symlink points to and any running version
  (`lsof -p <pid> | awk '$4=="txt"'`).
- **Package managers:** use their own cleaners (`npm cache clean --force`,
  `pnpm store prune`, `conda clean --all` after `--dry-run`, `pip cache purge`).
  Afterwards, check that global tools still run.
- **Docker:** start it, list images, containers, and volumes, and decide by
  group. Deleting a kind cluster: `kind delete cluster --name X`. Docker.raw
  shrinks on its own; re-measure after quitting.

## 5. Gotchas on this machine

- GNU coreutils come before BSD on PATH: `stat -c`, `date -d @N`,
  `dd bs=1M` (not `1m`), `find -printf`.
- Copying or untarring sparse VM disks without `--sparse` expands them to
  full size. Archive VMs with `tar --sparse | xz -9 -T<n>`. Check with
  `xz -t` and `tar --compare` before deleting a source.
- Some caches come back by themselves (Chrome's on-device model returns
  within minutes while its feature is on). Rescan at the end to catch them.
- Large jobs (compression, checksumming 100G+): run in the background and keep
  reviewing other classes while they finish.

## 6. Finish

Rescan with `find-diskhog.sh -a`, report anything that came back or was
missed, and give the before/after free space. Leave the user's section of
`/tmp/hogs` ready to act on.
