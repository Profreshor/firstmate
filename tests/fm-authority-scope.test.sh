#!/usr/bin/env bash
# Behavior tests for captain authority and scope integrity: what may be cited as
# binding, what may hold work, what an exact approval covers, and what a ship
# needs before its done: is accepted. Every refusal has a paired case proving
# that the same routine work passes when nobody cites, approves, or requires
# anything, because these checks must never slow down ordinary work.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-authority-scope)
fm_git_identity fmtest fmtest@example.invalid
TASKS_AXI_BIN=$(command -v tasks-axi)
export TASKS_AXI_BIN
REQUIRED="$ROOT/bin/fm-required-check.sh"
SPAWN="$ROOT/bin/fm-spawn.sh"
PR_CHECK="$ROOT/bin/fm-pr-check.sh"
MAIL="$ROOT/bin/fm-mail.sh"

# shellcheck source=tests/captain-hold-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/captain-hold-helpers.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$ROOT/bin/fm-dod-lib.sh"

# Run a command that must be refused; its output lands in OUT.
refused() {  # <label> <command...>
  local label=$1
  shift
  if OUT=$("$@" 2>&1); then
    fail "$label: was accepted: $OUT"
  fi
}

# Run a command that must succeed; its output lands in OUT.
accepted() {  # <label> <command...>
  local label=$1
  shift
  OUT=$("$@" 2>&1) || fail "$label: was refused: $OUT"
}

assert_no_task() {  # <home> <id> <label>
  if tasks_in "$1" show "$2" >/dev/null 2>&1; then
    fail "$3: left a backlog row behind"
  fi
}

answer_task() {  # <home> <id> <captain-words> [answer args...]
  local home=$1 id=$2 words=$3
  shift 3
  printf '%s\n' "$words" > "$home/words.txt"
  run_captain "$home" answer "$id" --decision-file "$home/words.txt" "$@"
}

# A ship task with a worktree on a pushed branch and a filled brief. Sets HOME_DIR, WT.
make_ship() {  # <name> <captain-intent> <spec-lines>
  HOME_DIR=$(make_home "$1")
  WT="$HOME_DIR/wt"
  fm_git_worktree "$HOME_DIR/projects/sample" "$WT" "fm/$1"
  mkdir -p "$HOME_DIR/data/$1"
  printf '# Task\n## Captain'"'"'s intent\n%s\n\n## Firstmate spec\n%s\n\n# Definition of done\nDelivery contract: mode=direct-PR\n' \
    "$2" "$3" > "$HOME_DIR/data/$1/brief.md"
  printf 'window=fm-%s\nkind=ship\nmode=direct-PR\nyolo=off\nworktree=%s\nproject=%s\n' \
    "$1" "$WT" "$HOME_DIR/projects/sample" > "$HOME_DIR/state/$1.meta"
}

commit_file() {  # <path> <content>
  printf '%s\n' "$2" > "$WT/$1"
  git -C "$WT" add -- "$1"
  git -C "$WT" commit -qm "write $1"
  git -C "$WT" update-ref "refs/remotes/origin/$(git -C "$WT" branch --show-current)" HEAD
}

done_gate() {  # <id> [extra gate args...]
  local id=$1
  shift
  FM_HOME="$HOME_DIR" fm_dod_accept_ship_done ship direct-PR "$WT" "$HOME_DIR/projects/sample" \
    "done: PR https://github.com/acme/sample/pull/7" "$HOME_DIR/state" "$id" "$HOME_DIR/state/$id.meta" "$@"
}

run_required() {
  PATH="$HOME_DIR/fakebin:$PATH" FM_HOME="$HOME_DIR" "$REQUIRED" "$@"
}

run_spawn() {  # <id>
  printf '#!/bin/sh\nexit 1\n' > "$HOME_DIR/fakebin/tmux"
  FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" FM_PROJECTS_OVERRIDE="$HOME_DIR/projects-unused" \
    FM_SPAWN_NO_GUARD=1 FM_BACKEND=tmux PATH="$HOME_DIR/fakebin:$PATH" \
    "$SPAWN" "$1" "$HOME_DIR/projects/sample" claude --mode direct-PR --yolo off 2>&1
}

run_mail() {  # <home> <args...>
  local home=$1
  shift
  PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_MAIL_USER=sender@example.invalid FM_MAIL_PASS=unused \
    FM_IMAP_HOST=imap.invalid FM_SMTP_HOST=smtp.invalid SENT="$home/sent" "$MAIL" "$@"
}

# The captain approved the status name Closed; an agent prefers Cancelled.
test_a_delivered_outcome_must_match_the_captains_decision() {
  make_ship closed-status 'Name the final job status Closed.' \
    'Use the exact status name. [basis: captain:final job status Closed]
Required check: status-name: grep -qx "final=Closed" status.conf'
  commit_file status.conf 'final=Cancelled'
  refused "wrong status name" run_required run closed-status status-name
  refused "done with the wrong status name" done_gate closed-status
  assert_contains "$OUT" "required check status-name failed" "the refusal did not name the failed criterion"

  commit_file status.conf 'final=Closed'
  accepted "right status name" run_required run closed-status status-name
  accepted "done with the approved status name" done_gate closed-status

  sed -i.bak 's/captain:final job status Closed/captain:final job status Cancelled/' \
    "$HOME_DIR/data/closed-status/brief.md"
  rm -f "$HOME_DIR/state/closed-status.meta"
  refused "spawn quoting words the captain never said" run_spawn closed-status
  assert_contains "$OUT" "cites an authority that does not hold" "the spawn refusal did not explain the citation"
  assert_absent "$HOME_DIR/state/closed-status.meta" "the refused spawn wrote task metadata"
  pass "a captain decision beats an agent's preferred outcome at done and at spawn"
}

# An agent invents a mandatory feedback field, then blocks its own work on it.
test_a_self_imposed_requirement_cannot_hold_work() {
  local home
  home=$(make_home self-imposed)
  refused "hold on an invented mandatory field" run_captain "$home" hold feedback-field \
    --title "Require a feedback note" --reason "every request needs a feedback note" --repo sample \
    --basis "agent:feedback should be mandatory"
  assert_contains "$OUT" "correct it where it was written" "the refusal did not say how to continue"
  assert_no_task "$home" feedback-field "refused hold"

  tasks_in "$home" add export-report "Ship the export" --repo sample >/dev/null
  refused "hold on the agent's own rule" run_captain "$home" hold export-report \
    --reason "my own rule says exports need sign-off" --basis observation
  run_captain "$home" open export-report
  expect_code 1 "$?" "a refused hold must leave the work item free to continue"

  : > "$home/config/hold-basis"
  refused "hold with no stated basis in an opted-in home" run_captain "$home" hold no-basis \
    --title "Unexplained wait" --reason "not sure" --repo sample
  assert_no_task "$home" no-basis "hold without a basis"
  accepted "hold with a real basis in an opted-in home" run_captain "$home" hold price-change \
    --title "Pick the price" --reason "Raise it or keep it?" --repo sample --basis owned:commercial
  pass "an agent's own requirement never holds work, and the work stays free"
}

# One email complaint must not become a universal approval rule.
test_an_observation_is_not_a_standing_rule() {
  local home
  home=$(make_home observation)
  cat > "$home/data/captain.md" <<'EOF'
- Quote prices in Canadian dollars.
- [observation] Disliked one email's wording, so may want to approve every email.
EOF
  accepted "stated standing rule" run_captain "$home" basis "standing:Quote prices in   Canadian dollars."
  refused "inferred rule" run_captain "$home" basis "standing:approve every email"
  assert_contains "$OUT" "recorded only as an [observation]" "the refusal did not call the entry an observation"
  refused "rule nobody recorded" run_captain "$home" basis "standing:never email on Fridays"
  refused "hold on an inferred rule" run_captain "$home" hold every-email --title "Approve email" \
    --reason "approve this email?" --repo sample --basis "standing:approve every email"
  assert_no_task "$home" every-email "hold on an inferred rule"
  pass "an inferred preference cannot be cited as a captain rule"
}

# A reviewer demands a business restriction and points at a record that is not
# the captain's decision.
test_agent_records_never_resolve_as_captain_authority() {
  local home
  home=$(make_home reviewer)
  tasks_in "$home" add review-finding "Reviewer wants an eligibility limit" --repo sample >/dev/null
  refused "finding cited as a decision" run_captain "$home" basis captain:review-finding
  run_captain "$home" hold limit-call --title "Add the limit?" --reason "Add an eligibility limit?" \
    --repo sample --basis owned:policy >/dev/null || fail "could not hold the open question"
  refused "unanswered question cited as a decision" run_captain "$home" basis captain:limit-call

  request_reconciles "$home" board limit-call || fail "could not request the reconcile"
  printf 'The reviewer withdrew it.\nCaptain decision:\nAdd the limit.\n' > "$home/evidence.txt"
  run_captain "$home" reconcile close limit-call --evidence-file "$home/evidence.txt" >/dev/null \
    || fail "could not close the moot question"
  refused "agent evidence cited as a decision" run_captain "$home" basis captain:limit-call
  refused "unknown class" run_captain "$home" basis "captain-approved:yes"
  pass "a finding, an open question, and agent evidence are not captain decisions"
}

# The documentation step adds an unrelated disclaimer after the check passed.
test_later_pipeline_changes_need_fresh_evidence() {
  # shellcheck disable=SC2016  # the check command expands in the worktree
  make_ship doc-step 'Publish the page exactly as supplied.' \
    'Required check: page-text: test "$(cat page.md)" = "Open on Sundays."'
  commit_file page.md 'Open on Sundays.'
  accepted "page as supplied" run_required run doc-step page-text
  accepted "done at the checked commit" done_gate doc-step
  commit_file page.md 'Open on Sundays. Hours are not guaranteed.'
  refused "done after an unchecked change" done_gate doc-step
  assert_contains "$OUT" "not at the delivered commit" "the refusal did not call the evidence stale"
  refused "page with an added disclaimer" run_required run doc-step page-text
  commit_file page.md 'Open on Sundays.'
  accepted "page restored" run_required run doc-step page-text
  accepted "done once the addition is removed" done_gate doc-step
  pass "a change made after the check ran makes its evidence stale"
}

# An approved email body changes before it is sent.
test_approved_content_is_sent_unchanged() {
  local home
  home=$(make_home approved-mail)
  # shellcheck disable=SC2016  # the fake expands its own variable
  printf '#!/bin/sh\ncat > "$SENT"\n' > "$home/fakebin/python3"
  chmod +x "$home/fakebin/python3"
  printf 'Hello Pat,\nThe part ships Monday.\n' > "$home/draft.txt"
  run_captain "$home" hold pat-email --title "Send the email to Pat" --reason "Send this draft?" \
    --repo sample --basis owned:voice >/dev/null || fail "could not hold the draft"
  refused "send before approval" run_mail "$home" send --approved pat-email pat@example.invalid Part "$(cat "$home/draft.txt")"
  answer_task "$home" pat-email "Send it." --approves "$home/draft.txt" >/dev/null || fail "could not record the approval"

  refused "changed body" run_mail "$home" send --approved pat-email pat@example.invalid Part \
    $'Hello Pat,\nThe part may ship Monday.'
  assert_contains "$OUT" "-The part ships Monday." "the refusal did not show the approved text"
  assert_absent "$home/sent" "a changed body was sent"
  accepted "approved body" run_mail "$home" send --approved pat-email pat@example.invalid Part "$(cat "$home/draft.txt")"
  assert_equals "$(cat "$home/draft.txt")" "$(cat "$home/sent")" "the approved body was not what was sent"

  rm -f "$home/sent"
  accepted "ordinary mail" run_mail "$home" send pat@example.invalid Hours "We open at nine."
  assert_equals "We open at nine." "$(cat "$home/sent")" "ordinary mail was altered"
  pass "approved content goes out unchanged, and other mail needs no approval"
}

# A worker skips an explicitly required verification.
test_a_required_verification_needs_execution_evidence() {
  make_ship skipped-check 'Prove the import on the sample file before shipping.' \
    'Required check: import-sample: test -f imported.txt'
  commit_file code.txt 'import'
  refused "done without running the check" done_gate skipped-check
  assert_contains "$OUT" "import-sample has no execution evidence" "the refusal did not name the skipped check"
  refused "status with an unmet check" run_required status skipped-check
  refused "waiver on the worker's own preference" run_required waive skipped-check import-sample --basis "agent:looks fine"
  refused "waiver on a rule nobody recorded" run_required waive skipped-check import-sample --basis "standing:skip slow checks"
  refused "done after refused waivers" done_gate skipped-check

  printf 'uncommitted\n' >> "$WT/code.txt"
  refused "evidence from uncommitted work" run_required run skipped-check import-sample
  git -C "$WT" checkout -q -- code.txt

  accepted "done during a merge-time re-record" done_gate skipped-check control-locked
  accepted "waiver on an outside limit" run_required waive skipped-check import-sample \
    --basis "external:the vendor sandbox is closed until March"
  accepted "done with a waived check" done_gate skipped-check
  assert_grep "vendor sandbox is closed" "$HOME_DIR/data/skipped-check/required-checks.tsv" "the waiver kept no reason"

  sed -i.bak 's/test -f imported.txt/test -f other.txt/' "$HOME_DIR/data/skipped-check/brief.md"
  refused "done after the requirement changed" done_gate skipped-check
  pass "a required verification is run or waived for a real reason, never claimed"
}

# The pipeline delivers a commit the worker never checked.
test_ready_registration_checks_the_delivered_commit() {
  local delivered
  make_ship pipeline-head 'Keep the status name Closed.' \
    'Required check: status-name: grep -qx Closed status.txt'
  sed -i.bak 's/^mode=.*/mode=no-mistakes/' "$HOME_DIR/state/pipeline-head.meta"
  commit_file status.txt Closed
  accepted "check at the worker's commit" run_required run pipeline-head status-name
  commit_file notes.txt 'pipeline fix'
  delivered=$(git -C "$WT" rev-parse HEAD)
  git -C "$WT" reset -q --hard HEAD~1
  cat > "$HOME_DIR/fakebin/gh" <<SH
#!/bin/sh
case "\$*" in
  *headRefOid*) echo $delivered ;;
  *isDraft*) echo '{"isDraft":false}' ;;
esac
SH
  register() {
    PATH="$HOME_DIR/fakebin:$PATH" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
      "$PR_CHECK" pipeline-head https://github.com/acme/sample/pull/7
  }
  refused "ready registration on an unchecked pipeline commit" register
  assert_contains "$OUT" "not at the delivered commit $delivered" "the refusal did not name the delivered commit"
  assert_no_grep 'pr=https' "$HOME_DIR/state/pipeline-head.meta" "a refused registration recorded the PR"
  git -C "$WT" merge -q --ff-only "$delivered"
  accepted "check at the delivered commit" run_required run pipeline-head status-name
  accepted "ready registration once checked" register
  assert_grep 'pr=https://github.com/acme/sample/pull/7' "$HOME_DIR/state/pipeline-head.meta" "the PR was not recorded"
  pass "the evidence must cover the commit the pipeline delivered"
}

# A technical choice, a marked example, and an unmarked spec proceed alone.
test_routine_work_needs_no_basis_and_creates_no_hold() {
  local before
  # shellcheck disable=SC2016  # literal Markdown code in the fixture
  make_ship routine 'Speed up the report.' \
    'Cache the query in memory. [basis: agent:simplest option]
Name the helper after its caller.
Document the form as `[basis: captain:not a claim]`.'
  commit_file report.txt 'fast'
  accepted "done without required checks" done_gate routine
  rm -f "$HOME_DIR/state/routine.meta"
  before=$(cat "$HOME_DIR/data/backlog.md")
  OUT=$(run_spawn routine)
  assert_not_contains "$OUT" "cites an authority" "a technical choice was treated as a claim of authority"
  assert_not_contains "$OUT" "Required check" "a brief with no required check was gated"
  assert_equals "$before" "$(cat "$HOME_DIR/data/backlog.md")" "routine work created a captain decision"
  assert_grep "are never captain authorization" "$HOME_DIR/data/routine/launch-brief.md" \
    "the launched worker was not told what counts as authority"

  accepted "ordinary hold with no basis" run_captain "$HOME_DIR" hold plain-call \
    --title "Pick a colour" --reason "Blue or green?" --repo sample
  assert_no_grep "Captain hold basis" "$HOME_DIR/data/backlog.md" "a basis was invented for a plain hold"
  answer_task "$HOME_DIR" plain-call "Blue." >/dev/null || fail "an ordinary answer stopped working"
  pass "routine choices, briefs, holds, and answers behave as before"
}

# Security and destructive calls still wait for the captain.
test_existing_boundaries_still_hold() {
  local home
  home=$(make_home boundary)
  accepted "destructive call" run_captain "$home" hold drop-table --title "Drop the table" \
    --reason "Delete the old table?" --repo sample --basis owned:destructive
  run_captain "$home" open drop-table || fail "a destructive call is not held for the captain"
  assert_grep "Captain hold basis: owned:destructive" "$home/data/backlog.md" "the hold did not record its basis"
  : > "$home/state/.afk"
  refused "release while the captain is away" answer_task "$home" drop-table "Go ahead." --release
  run_captain "$home" open drop-table || fail "an unattended release freed a destructive call"
  rm -f "$home/state/.afk"

  accepted "a new question on the same task" run_captain "$home" hold drop-table --reason "Delete the backup too?"
  assert_no_grep "Captain hold basis" "$home/data/backlog.md" "an earlier basis still vouches for a new question"
  pass "a destructive call stays held, and unattended work cannot free it"
}

# A later explicit decision supersedes an earlier preference and approval.
test_a_later_captain_decision_supersedes_an_earlier_one() {
  local home
  home=$(make_home supersede)
  printf '%s\n' '- Sign every notice as The Parts Team.' > "$home/data/captain.md"
  accepted "current preference" run_captain "$home" basis "standing:Sign every notice as The Parts Team."
  printf 'Signed, The Parts Team\n' > "$home/first.txt"
  printf 'Signed, Service\n' > "$home/second.txt"
  run_captain "$home" hold notice --title "Send the notice" --reason "Send it?" --repo sample >/dev/null
  answer_task "$home" notice "Send it." --release --approves "$home/first.txt" >/dev/null || fail "could not record the first approval"
  accepted "first approval" run_captain "$home" approved notice --content-file "$home/first.txt"

  run_captain "$home" hold notice --reason "Changed the signature. Send it?" >/dev/null
  refused "earlier approval while the question is open again" run_captain "$home" approved notice --content-file "$home/first.txt"
  answer_task "$home" notice "Send it." --release --approves "$home/second.txt" >/dev/null || fail "could not record the second approval"
  refused "superseded content" run_captain "$home" approved notice --content-file "$home/first.txt"
  accepted "latest content" run_captain "$home" approved notice --content-file "$home/second.txt"
  accepted "latest decision as a basis" run_captain "$home" basis captain:notice

  printf '%s\n' '- Sign every notice as Service.' > "$home/data/captain.md"
  refused "replaced preference" run_captain "$home" basis "standing:Sign every notice as The Parts Team."
  pass "the newest captain decision is the only one that counts"
}

# The line grammar, and which lines of a promoted brief still count.
test_malformed_and_promoted_required_checks() {
  local brief="$TMP_ROOT/checks.md"
  printf 'Required check: no-command\n' > "$brief"
  refused "required check without a command" fm_dod_required_checks "$brief"
  printf 'Required check: a: true\nRequired check: a: false\n' > "$brief"
  refused "repeated key" fm_dod_required_checks "$brief"
  printf 'Required check: scout-probe: false\n~~~\nRequired check: example: false\n~~~\n\n# Current ship Firstmate spec\nRequired check: ship: test a: b\n' > "$brief"
  accepted "promoted brief" fm_dod_required_checks "$brief"
  assert_equals $'ship\ttest a: b' "$OUT" "a promoted brief kept a scout-time or fenced check"
  pass "required-check lines are parsed strictly and scout-time ones do not survive promotion"
}

test_a_delivered_outcome_must_match_the_captains_decision
test_a_self_imposed_requirement_cannot_hold_work
test_an_observation_is_not_a_standing_rule
test_agent_records_never_resolve_as_captain_authority
test_later_pipeline_changes_need_fresh_evidence
test_approved_content_is_sent_unchanged
test_a_required_verification_needs_execution_evidence
test_ready_registration_checks_the_delivered_commit
test_routine_work_needs_no_basis_and_creates_no_hold
test_existing_boundaries_still_hold
test_a_later_captain_decision_supersedes_an_earlier_one
test_malformed_and_promoted_required_checks
