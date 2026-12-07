# Sample Scripts

Example scripts, using these few tools.

## The Scripts

I'm starting to move some old stuff over for reference. It's slow but more is coming.

### project-catalog.sh

Generates a catalog of all Git repositories under `~/code` with their remote URLs.

- Searches recursively for all `.git/config` files
- Extracts the remote origin URL from each repository
- Outputs a sorted list showing project paths and their corresponding Git URLs
- Creates `project_catalog.txt` with timestamped results

Example output

```shell
# Project Catalog - 2025-10-27
client/project-alpha            git@github.com:user/project-alpha.git
internal/tools/helper           https://github.com/user/helper.git
web/my-app                      git@github.com:user/my-app.git
```

*NOTE: ignores repositories without a configured remote origin URL.*

### find-diskhog.sh

Finds where space is going under a home directory, either as single large files (ISOs, disk images) or as directories full of many small files (caches).

- **No arguments:** ranks directories by the size of the files *directly inside them*, so parent directories don't drown out the real culprit.
- **Backup-aware:** if `~/.config/rsync/excludes` exists, it asks `rsync` (dry run) for the exact list of files the backup would copy and counts only those. `-a` ignores the excludes and measures raw disk usage (`du`).
- **`DIR` argument:** lists every file in that directory, largest first. Any directory works, backed up or not. Files the backup would skip are flagged.

```shell
scripts/find-diskhog.sh                      # top directories under $HOME (backed-up data)
scripts/find-diskhog.sh -n 50                # show more rows
scripts/find-diskhog.sh -a                   # raw disk usage, ignore backup excludes
scripts/find-diskhog.sh ~/Downloads          # files in one directory, largest first
scripts/find-diskhog.sh -r /Users/other      # scan another home (may need sudo)
scripts/find-diskhog.sh -e path/to/excludes  # use a different rsync exclude file
```

Example output

```shell
note: /Users/me/Downloads is excluded from the backup
  111.3MB /Users/me/Downloads/some-installer.dmg
  324.0KB /Users/me/Downloads/screenshot.png
```

*NOTE: requires GNU `du`, `find` and `numfmt` (`brew install coreutils findutils`) and `rsync` for backup mode.*

For a guided cleanup with Claude Code, see the `disk-cruft-review` skill in [`../.claude/skills/disk-cruft-review/`](../.claude/skills/disk-cruft-review/SKILL.md). It uses this script, reviews one class of disk hog at a time, and reads your private keep/remove decisions from `~/.config/admin/disk-cruft-policy.md`, which never goes in this repo. To use it from any directory:

```shell
ln -s "$PWD/.claude/skills/disk-cruft-review" ~/.claude/skills/disk-cruft-review
```

### input-state.swift

For when the keyboard still drives macOS but mouse or trackpad clicks do nothing. Runbook, what has been ruled out, and incident log: [`input-state.md`](input-state.md). Runs with the Swift that ships with the Xcode Command Line Tools. The snapshot and `-k` need no extra permissions; `-p` needs Input Monitoring for your terminal app (see below).

- **No arguments (snapshot):** whether the system thinks a mouse button is held down (one stuck trackpad blocks clicks from every pointing device), which processes have event taps that could swallow clicks, and the top on-screen windows (an invisible overlay can eat clicks).
- **`-p [SECS]` (probe):** logs every mouse event that reaches the login session for SECS seconds (default 15) while you move and click. No events means the problem is at the driver level, moves without down/up means clicks are lost in the trackpad or driver, and down/up arriving means clicks reach WindowServer but apps never get them. **Requires Input Monitoring** for your terminal app (System Settings > Privacy & Security > Input Monitoring). Without it macOS leaves the probe's tap disabled, so the script exits 3 with instructions instead of reporting a misleading "no events". Grant it ahead of time: it's hard to toggle with the keyboard alone once clicks are broken.
- **`-k` (keyboard listeners):** every process listening to the keyboard right now (event taps), plus every app granted Input Monitoring or Accessibility in Privacy & Security. **GREEN** means the program is signed by Apple itself (checked by code signature, not by name); **RED** means anything else. Exits 1 if anything is RED, so you can use it in scripts.
- **`-m` (mouse settings):** every mouse and trackpad setting from three places: the saved preferences, the per-Mac preferences, and the live copy inside the driver of each connected device. Then a right-click check per device: GREEN if right-click is on and saved and live agree, RED otherwise (exits 1). The output is sorted and stable, so save one run as a baseline and `diff` against it later; lines starting with `#` (battery, timestamps) are volatile and skipped by `diff -I '^#'`.

```shell
scripts/input-state.swift        # snapshot
scripts/input-state.swift -p 20  # probe for 20 seconds; click while it runs
scripts/input-state.swift -k     # keyboard listeners, GREEN (Apple) / RED (other)
scripts/input-state.swift -m     # mouse/trackpad settings + right-click check
diff -I '^#' BASELINE <(scripts/input-state.swift -m)   # what changed since a saved run
```

### ???
