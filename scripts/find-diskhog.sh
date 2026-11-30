#!/usr/bin/env bash
# find-diskhog.sh - find where space is going under a home directory
#
# Usage:
#   find-diskhog.sh [-n COUNT] [-r ROOT] [-e EXCLUDES | -a]       # top directories under ROOT
#   find-diskhog.sh [-n COUNT] [-r ROOT] [-e EXCLUDES | -a] DIR   # files in DIR, largest first
#
#   -n COUNT     rows to show (default 25)
#   -r ROOT      tree to scan (default $HOME)
#   -e EXCLUDES  rsync exclude file (default ROOT/.config/rsync/excludes)
#   -a           all files: ignore the exclude file and measure raw disk usage
#
# Directory ranking (no DIR) uses backup mode when an exclude file exists: rsync
# produces the exact file list ~/.config/rsync/backups would copy, so only data
# that lands in the backup is counted. Directories are ranked by the size of the
# files *directly inside them*, so parents don't drown out the real culprit.
#
# DIR listing always shows every file in DIR (any directory, backed up or not),
# and flags files the backup would skip.
set -euo pipefail

count=25
root=$HOME
excludes=""
all=false

usage() { sed -n '2,18s/^# \{0,1\}//p' "$0"; exit "${1:-0}"; }

while getopts ':n:r:e:ah' opt; do
  case $opt in
    n) count=$OPTARG ;;
    r) root=${OPTARG%/}; root=${root:-/} ;;
    e) excludes=$OPTARG ;;
    a) all=true ;;
    h) usage 0 ;;
    *) usage 1 >&2 ;;
  esac
done
shift $((OPTIND - 1))

die() { echo "error: $*" >&2; exit 1; }
[[ $count =~ ^[0-9]+$ ]] || die "-n needs a number"
[[ -d $root && -r $root ]] || die "cannot read $root (another user's home needs: sudo $0 -r $root)"

# GNU tools required (-S, -printf, numfmt). Prefer g-prefixed names if present.
pick() { for c in "$@"; do command -v "$c" >/dev/null && "$c" --version 2>/dev/null | grep -q GNU && { echo "$c"; return; }; done; return 1; }
NUMFMT=$(pick gnumfmt numfmt) || die "GNU numfmt required (brew install coreutils)"
DU=$(pick gdu du)             || die "GNU du required (brew install coreutils)"
FIND=$(pick gfind find)       || die "GNU find required (brew install findutils)"

# number in column 1 -> human readable, right-aligned. $1 = unit of input (1 or 1024)
human() { "$NUMFMT" --from-unit="$1" --to=iec --suffix=B --format='%9.1f' --field=1 --invalid=ignore; }

if ! $all; then
  : "${excludes:=$root/.config/rsync/excludes}"
  if [[ ! -f $excludes ]]; then
    echo "note: no exclude file at $excludes; measuring all files (-a)" >&2
    all=true
  fi
fi

# What the backup would copy: <bytes>\t<path relative to ROOT>; dirs end in "/".
# Same filter semantics as the backup (-a, --exclude-from, source "ROOT/"); dry
# run to a nonexistent dest so every included file is listed. rsync exits 23 on
# unreadable files; keep what it could list.
backup_list() {
  command -v rsync >/dev/null || die "rsync not found"
  rsync -an --exclude-from="$excludes" --out-format='%l	%n' \
    "$root/" /nonexistent-find-diskhog-dest 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# DIR given: list every file in it, largest first (allocated disk usage)
# -----------------------------------------------------------------------------
if [[ $# -gt 0 ]]; then
  [[ -d $1 && -r $1 ]] || die "not a readable directory: $1"
  dir=$(cd "$1" && pwd -P)

  # Files directly in DIR (not recursive): <KiB>\t<name>
  files=$("$FIND" "$dir" -mindepth 1 -maxdepth 1 -type f -printf '%k\t%f\n' 2>/dev/null |
            sort -rn | head -n "$count" || true)
  [[ -n $files ]] || { echo "$dir: no files directly inside (check its subdirectories)" >&2; exit 0; }

  # Backup status, only meaningful when DIR is inside ROOT
  rootp=$(cd "$root" && pwd -P)
  status=""   # "", "excluded" or "partial"
  if ! $all && [[ $dir == "$rootp" || $dir == "$rootp"/* ]]; then
    rel=${dir#"$rootp"}; rel=${rel#/}
    prefix=${rel:+$rel/}
    list=$(backup_list)
    if [[ -n $rel ]] && ! grep -qF -- "	$prefix" <<<"$list"; then
      status=excluded
    else
      # names of files directly in DIR that the backup copies
      kept=$(awk -F'\t' -v p="$prefix" '
        $2 !~ /\/$/ && substr($2, 1, length(p)) == p { n = substr($2, length(p) + 1); if (n !~ /\//) print n }
      ' <<<"$list")
      status=partial
    fi
  fi

  [[ $status == excluded ]] && echo "note: $dir is excluded from the backup" >&2
  KEPT="${kept:-}" awk -F'\t' -v dir="$dir" -v mark="$status" '
    BEGIN { n = split(ENVIRON["KEPT"], k, "\n"); for (i = 1; i <= n; i++) ok[k[i]] = 1 }
    { flag = (mark == "partial" && !($2 in ok)) ? "   [not backed up]" : ""
      printf "%s\t%s/%s%s\n", $1, dir, $2, flag }
  ' <<<"$files" | human 1024
  exit 0
fi

# -----------------------------------------------------------------------------
# No DIR, backup mode: directories ranked by bytes the backup would copy
# -----------------------------------------------------------------------------
if ! $all; then
  echo "Listing what the backup would copy from $root (excludes: $excludes)..." >&2
  # files only: <bytes>\t<parent dir relative to ROOT>
  files=$(backup_list | awk -F'\t' '$2 !~ /\/$/ { d = $2; sub(/\/?[^\/]*$/, "", d); print $1 "\t" d }')
  awk -F'\t' -v root="$root" '
    { s[$2] += $1 }
    END { for (d in s) printf "%d\t%s\n", s[d], (d == "" ? root : root "/" d) }
  ' <<<"$files" | sort -rn | head -n "$count" | human 1 || true
  total=$(awk -F'\t' '{ t += $1 } END { print t + 0 }' <<<"$files")
  echo >&2
  echo "Total the backup would copy: $(human 1 <<<"$total" | tr -d ' ')" >&2
  echo "Drill in with: $0 <dir>" >&2
  exit 0
fi

# -----------------------------------------------------------------------------
# No DIR, all-files mode: raw disk usage
# -----------------------------------------------------------------------------
echo "Scanning all of $root (this can take a few minutes)..." >&2
# -x: stay on this filesystem; -S: don't add subdirectory sizes to parents.
# du exits non-zero on permission denials (protected ~/Library); keep results.
scan=$("$DU" -xkS -- "$root" 2>/dev/null || true)
sort -rn <<<"$scan" | head -n "$count" | human 1024 || true
total=$(awk -F'\t' '{s+=$1} END{print s+0}' <<<"$scan")
echo >&2
echo "Total used by $root: $(human 1024 <<<"$total" | tr -d ' ')" >&2
echo "Drill in with: $0 <dir>" >&2
