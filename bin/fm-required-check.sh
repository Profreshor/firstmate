#!/usr/bin/env bash
# fm-required-check.sh - run a brief's required checks and keep the evidence.
#
# A ship brief makes a verification part of done by carrying one line per check:
#   Required check: <key>: <command>
# Use it for a verification the captain or the project requires, and for an
# acceptance criterion a command can decide, such as an exact status name.
# This script executes that command, so the evidence is an exit code at a commit
# instead of a worker's statement that the check was done.
#
# Usage:
#   fm-required-check.sh run <task-id> <key>
#   fm-required-check.sh waive <task-id> <key> --basis <basis>
#   fm-required-check.sh status <task-id>
#
# `run` executes the command in the task's recorded worktree and exits with the
# command's own status. Commit tracked and untracked changes before running.
# A check stops at its first failing command unless a shell conditional handles it.
# Output streams to the caller. Declare delivery checks in the active Firstmate
# spec. Use ordinary prose for investigation-only probes.
# `waive` applies to the current task and commit. Its basis must be captain,
# standing, repository, external, or technical, and must resolve
# (bin/fm-captain-hold.sh --help owns bases); an agent's own preference is
# refused. When firstmate itself wrote an unneeded check, delete its line from
# the brief instead.
# `status` prints one line per check and exits 1 when any is unmet.
#
# Evidence is appended to data/<task>/required-checks.tsv. bin/fm-dod-lib.sh owns
# the line grammar, the row format, and the ship-done gate that reads it. A brief
# without such a line is never gated. An agent with write access to data/ could
# forge a row, so the gate stops a skipped or stale check, not a deliberate lie.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"

# shellcheck source=bin/fm-dod-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-dod-lib.sh"

usage() { awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; }
fail() { printf 'fm-required-check: %s\n' "$*" >&2; exit 1; }

command_for() {  # <key>
  printf '%s\n' "$CHECKS" | awk -F '\t' -v key="$1" '$1 == key { print substr($0, length($1) + 2) }'
}

record() {  # <key> <command> <result> <commit> <basis>
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$(printf '%s' "$2" | git hash-object --stdin)" \
    "$3" "$4" "$(date +%s)" "$5" >> "$EVIDENCE" || fail "could not record evidence in $EVIDENCE"
}

clean_head() {
  local changes
  changes=$(git -C "$WT" status --porcelain --untracked-files=normal) || fail "cannot read worktree status"
  [ -z "$changes" ] \
    || fail "$WT has uncommitted changes; commit them so the evidence names a commit"
  git -C "$WT" rev-parse --verify HEAD
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  run|waive|status) ACTION=$1 ;;
  *) usage >&2; exit 2 ;;
esac
ID=${2:-}
KEY=${3:-}
case "$ID" in ''|.|..|*[!A-Za-z0-9._-]*) fail "task id must be a non-empty slug: $ID" ;; esac
BRIEF="$DATA/$ID/brief.md"
EVIDENCE="$DATA/$ID/required-checks.tsv"
[ -f "$BRIEF" ] || fail "task $ID has no brief at $BRIEF"
CHECKS=$(fm_dod_required_checks "$BRIEF" "$ACTION") || exit 1
WT=$(fm_dod_meta_value "$STATE/$ID.meta" worktree)
if [ "$ACTION" != status ]; then
  COMMAND=$(command_for "$KEY")
  [ -n "$COMMAND" ] || fail "$BRIEF has no Required check line with key ${KEY:-(empty)}"
fi

case "$ACTION" in
  run)
    [ "$#" -eq 3 ] || { usage >&2; exit 2; }
    [ -n "$WT" ] && [ -d "$WT" ] || fail "task $ID records no worktree to run in"
    HEAD_BEFORE=$(clean_head) || exit 1
    record "$KEY" "$COMMAND" running "$HEAD_BEFORE" started
    STATUS=0
    (cd "$WT" && exec bash -e -o pipefail -c "$COMMAND") < /dev/null || STATUS=$?
    if ! HEAD_AFTER=$(clean_head) || [ "$HEAD_AFTER" != "$HEAD_BEFORE" ]; then
      record "$KEY" "$COMMAND" failed "$HEAD_BEFORE" "exit $STATUS, worktree changed"
      fail "worktree changed while the check ran; restore or commit the changes and run it again"
    fi
    RESULT=passed
    [ "$STATUS" -eq 0 ] || RESULT=failed
    record "$KEY" "$COMMAND" "$RESULT" "$HEAD_AFTER" "exit $STATUS"
    printf '%s: %s at %s (exit %s)\n' "$KEY" "$RESULT" "$HEAD_AFTER" "$STATUS"
    exit "$STATUS"
    ;;
  waive)
    [ "$#" -eq 5 ] && [ "$4" = --basis ] || { usage >&2; exit 2; }
    BASIS=$5
    case "$BASIS" in
      agent|agent:*|observation|observation:*)
        fail "a required check cannot be waived on ${BASIS%%:*}: run it, or have whoever wrote the requirement remove its line" ;;
      *[$'\t\n\r']*) fail "basis must be one line without tabs" ;;
    esac
    [ -n "$WT" ] || fail "task $ID records no worktree"
    COMMIT=$(git -C "$WT" rev-parse --verify HEAD) || exit 1
    FINGERPRINT=$("$SCRIPT_DIR/fm-captain-hold.sh" basis --fingerprint "$ID" "$BASIS") || exit 1
    record "$KEY" "$COMMAND" waived "$COMMIT" "$BASIS"$'\t'"$FINGERPRINT"
    printf '%s: waived (%s)\n' "$KEY" "$BASIS"
    ;;
  status)
    [ "$#" -eq 2 ] || { usage >&2; exit 2; }
    COMMIT=$(git -C "$WT" rev-parse --verify HEAD 2>/dev/null) || COMMIT=
    UNMET=0
    while IFS=$'\t' read -r KEY COMMAND; do
      [ -n "$KEY" ] || continue
      if [ -z "$COMMAND" ]; then
        printf '%s: recommendation\n' "$KEY"
      elif REASON=$(fm_dod_required_check_met "$EVIDENCE" "$KEY" "$COMMAND" "$COMMIT"); then
        printf '%s: met\n' "$KEY"
      else
        printf '%s: unmet - %s\n' "$KEY" "$REASON"
        UNMET=1
      fi
    done <<<"$CHECKS"
    exit "$UNMET"
    ;;
esac
