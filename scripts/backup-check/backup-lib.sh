# shellcheck shell=bash
# What the backup jobs share. Sourced, never run.
#
# Every job runs on any machine that has the files, the tools and restic's
# credentials (backup-credentials restic). The snapshot carries the machine's
# name. On a machine the file "jobs" doesn't give the job to, it asks for
# --here: that copy may be an older one.
set -uo pipefail; umask 077
LIB=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
JOBS=${BACKUP_JOBS:-$LIB/jobs}
ME=${BACKUP_HOST:-$(hostname -s)}
ENV=${RESTIC_ENV:-$HOME/services/restic/restic-env}
stop() { echo "STOP: $*"; exit 1; }

# Older ones don't know --retry-lock, as on Debian 12
RESTIC_MIN=0.16
restic_old() { [ "$(printf '%s\n' "$RESTIC_MIN" "$(restic version | awk '{print $2}')" | sort -V | head -1)" != "$RESTIC_MIN" ]; }

machines_of() { awk -v j="$1" '$1 == j {print $2}' "$JOBS"; }

# begin <job> <options>: reads the options, checks everything the job needs and
# sets MODE, PATHS (what to back up) and T (a temporary folder). OPTS names
# options of the job's own.
begin() {
  JOB=$1; shift
  MODE="" PATHS=()
  local here=0 a line m v c
  while [ $# -gt 0 ]; do
    a=$1; shift
    case $a in
      --here) here=1 ;;
      --path) [ -n "${1:-}" ] || stop "--path needs a folder"; PATHS+=("$(readlink -f "$1")"); shift ;;
      --check) MODE=$a ;;
      *) [[ " ${OPTS:-} " == *" $a "* ]] || stop "unknown option $a (--check, --here, --path <folder>${OPTS:+, $OPTS})"; MODE=$a ;;
    esac
  done
  [ "$(id -u)" != 0 ] || [ -n "${BACKUP_AS_ROOT:-}" ] || stop "run it without sudo, as the user who owns the files"
  [ -r "$JOBS" ] || stop "no $JOBS"
  m=$(machines_of "$JOB" | paste -sd' ')
  if [[ " $m " == *" $ME "* ]]; then line=$ME
  else
    [ $here = 1 ] || stop "$JOB is backed up from ${m:-no machine}, not from $ME: the copy here may be older. To back it up from here all the same: --here"
    line=${m%% *}
  fi
  if [ ${#PATHS[@]} = 0 ]; then
    read -ra PATHS <<<"$(awk -v j="$JOB" -v m="$line" '$1 == j && $2 == m {$1 = $2 = ""; print; exit}' "$JOBS")"
    PATHS=("${PATHS[@]/#\~/$HOME}")
  fi
  [ ${#PATHS[@]} -gt 0 ] || stop "$JOBS names no folder for $JOB"
  for c in restic jq flock "${NEEDS[@]}"; do command -v "$c" >/dev/null || stop "$c is not installed"; done
  ! restic_old || stop "restic $(restic version | awk '{print $2}') is too old, $RESTIC_MIN or newer is needed: https://github.com/restic/restic/releases"
  [ -r "$ENV" ] || stop "no $ENV: run backup-credentials restic (its values are in the off-site store)"
  set -a; . "$ENV"; set +a
  for v in RESTIC_REPOSITORY RESTIC_PASSWORD_FILE; do [ -n "${!v:-}" ] || stop "$v is not set in $ENV"; done
  case $RESTIC_REPOSITORY in s3:*) for v in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do [ -n "${!v:-}" ] || stop "$v is not set in $ENV"; done ;; esac
  [ -s "$RESTIC_PASSWORD_FILE" ] || stop "the restic password file is missing or empty"
  T=$(mktemp -d) || stop "no temporary folder"; trap 'rm -rf "${T:?}"' EXIT
  # One run of a job at a time: a second waits for the first, then does its own
  mkdir -p "$HOME/.cache/homelab-backup"; exec 9>"$HOME/.cache/homelab-backup/$JOB.lock"
  flock -n 9 || { echo "another run of $JOB is going: waiting for it"; flock -w "${LOCK_WAIT:-7200}" 9 || stop "the other run of $JOB is still going"; }
}

# save <restic arguments>: a snapshot of PATHS. A failure is tried three times,
# a few minutes apart: what was uploaded already is not sent again. Errors can
# name files, so only their number is shown.
save() {
  local try rc=1
  for try in 1 2 3; do
    [ "$try" = 1 ] || { echo "try $((try - 1)) of 3 failed ($rc), $(wc -l <"$T/err") error lines not shown"; sleep "${RETRY_WAIT:-180}"; }
    restic backup --quiet --retry-lock 15m --host "$ME" --tag "$JOB" "$@" "${PATHS[@]}" >/dev/null 2>"$T/err" 9>&-; rc=$?
    # 3: a file changed or went away while it was read. The proof decides.
    case $rc in 0|3) return 0 ;; esac
  done
  stop "restic backup failed 3 times ($rc), $(wc -l <"$T/err") error lines not shown"
}

# What the proof looks at, given more tests for find. A job may define its own.
files() { find "${PATHS[@]}" -type f "$@"; }
sample() { files "$@"; }

# prove <how many>: every file on disk is in the newest snapshot at its size,
# and that many random ones come back identical. Prints totals only.
prove() {
  local at missing ok=0 bad=0 got f
  id=$(restic snapshots --no-lock --json --host "$ME" --tag "$JOB" 2>/dev/null | jq -r 'max_by(.time).id // empty')
  [ -n "$id" ] || stop "no snapshot of $JOB from $ME found"
  at=$(restic snapshots --no-lock --json "$id" 2>/dev/null | jq -r '.[0].time')
  echo "snapshot under test: ${id:0:8} from $ME, ${at:0:19}"
  restic ls --no-lock --json "$id" 2>/dev/null | jq -r 'select(.type == "file") | "\(.size) \(.path)"' | LC_ALL=C sort >"$T/snap"
  # What changed after the snapshot began belongs to the next one
  files ! -newerct "$at" -printf '%s %p\n' | LC_ALL=C sort >"$T/disk"
  echo "files in the snapshot: $(wc -l <"$T/snap")"
  missing=$(LC_ALL=C comm -13 "$T/snap" "$T/disk" | wc -l)
  echo "files on disk that are not in the snapshot: $missing"
  while IFS= read -r -d '' f; do
    got=$(restic dump --no-lock "$id" "$f" </dev/null 2>/dev/null | sha256sum)
    if [ "$got" = "$(sha256sum <"$f")" ]; then ok=$((ok + 1)); else bad=$((bad + 1)); fi
  done < <(sample ! -newerct "$at" -print0 | shuf -z -n "${PROVE:-$1}")
  echo "random files fetched back: $ok intact, $bad wrong"
  if [ "$missing" = 0 ] && [ "$bad" = 0 ] && { [ "$ok" -gt 0 ] || [ -n "${EMPTY_OK:-}" ]; }; then echo "BACKUP OK: ${id:0:8}"
  else echo "BACKUP NOT PROVEN: see above"; exit 1; fi
}
