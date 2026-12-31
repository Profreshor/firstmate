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
Required check: status-name: grep -qx "final=Closed" status.conf | cat; echo finished'
  commit_file status.conf 'final=Cancelled'
  refused "wrong status name" run_required run closed-status status-name
  refused "done with the wrong status name" done_gate closed-status
  assert_contains "$OUT" "required check status-name failed" "the refusal did not name the failed criterion"

  commit_file status.conf 'final=Closed'
  accepted "right status name" run_required run closed-status status-name
  accepted "done with the approved status name" done_gate closed-status

  sed -i.bak 's/captain:final job status Closed/captain:final job status Cancelled/' \
    "$HOME_DIR/data/closed-status/brief.md"
  sed -i.bak 's/^window=/window=fixture:/' "$HOME_DIR/state/closed-status.meta"
  echo harness=claude >> "$HOME_DIR/state/closed-status.meta"
  cat > "$HOME_DIR/fakebin/tmux" <<'SH'
#!/bin/sh
case "$*" in
  list-windows*) echo fm-closed-status ;;
  *pane_current_command*) echo bash ;;
  *) exit 1 ;;
esac
SH
  refused "edited brief on relaunch" env PATH="$HOME_DIR/fakebin:$PATH" FM_HOME="$HOME_DIR" \
    FM_SPAWN_NO_GUARD=1 FM_PROJECTS_OVERRIDE="$HOME_DIR/projects-unused" "$SPAWN" closed-status --relaunch
  assert_contains "$OUT" "cites an authority that does not hold" "relaunch missed the citation: $OUT"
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

  refused "hold with no stated basis" run_captain "$home" hold no-basis \
    --title "Unexplained wait" --reason "not sure" --repo sample
  assert_contains "$OUT" "--basis owned:" "missing basis remedy"
  assert_no_task "$home" no-basis "hold without a basis"
  accepted "hold with a real basis" run_captain "$home" hold price-change \
    --title "Pick the price" --reason "Raise it or keep it?" --repo sample --basis owned:commercial
  pass "an agent's own requirement never holds work, and the work stays free"
}

# One email complaint must not become a universal approval rule.
test_an_observation_is_not_a_standing_rule() {
  local home
  home=$(make_home observation)
  cat > "$home/data/captain.md" <<'EOF'
- Quote prices in Canadian dollars.
- Never approve every email
- [observation] Disliked one email's wording.
  approve every email
- [preference] Review all messages
- Check the price
  in Canadian dollars.
EOF
  accepted "stated standing rule" run_captain "$home" basis "standing:Quote prices in   Canadian dollars."
  refused "inferred rule" run_captain "$home" basis "standing:approve every email"
  assert_contains "$OUT" "recorded only as an [observation]" "the refusal did not call the entry an observation"
  refused "negated substring" run_captain "$home" basis "standing:approve every"
  refused "preference" run_captain "$home" basis "standing:Review all messages"
  refused "partial directive" run_captain "$home" basis "standing:Check the price"
  accepted "complete directive" run_captain "$home" basis "standing:Check the price in Canadian dollars."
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

  touch "$WT/imported.txt"
  refused "check reading untracked input" run_required run skipped-check import-sample
  rm "$WT/imported.txt"
  refused "done during a merge-time re-record" done_gate skipped-check control-locked
  accepted "waiver on an outside limit" run_required waive skipped-check import-sample \
    --basis "external:the vendor sandbox is closed until March"
  accepted "done with a waived check" done_gate skipped-check
  assert_grep "vendor sandbox is closed" "$HOME_DIR/data/skipped-check/required-checks.tsv" "the waiver kept no reason"

  commit_file code.txt revision
  refused "waiver at a later commit" done_gate skipped-check
  accepted "hold for exception" run_captain "$HOME_DIR" hold exception --title Exception --reason "Skip?" --basis owned:risk
  accepted "approve exception" answer_task "$HOME_DIR" exception $'Skip it.\nCaptain hold basis: quoted decision' --release
  accepted "waive by decision" run_required waive skipped-check import-sample --basis captain:exception
  accepted "current waiver" done_gate skipped-check
  accepted "reopen exception" run_captain "$HOME_DIR" hold exception --reason Reconsider --basis owned:risk
  request_reconciles "$HOME_DIR" board exception || fail "could not request reconciliation"
  echo "Still waiting for the vendor." > "$HOME_DIR/note"
  accepted "annotate exception" run_captain "$HOME_DIR" reconcile note exception --note-file "$HOME_DIR/note"
  accepted "notes leave the decision intact" run_required status skipped-check
  accepted "read decision history" tasks_in "$HOME_DIR" show exception --full
  assert_contains "$OUT" "Captain hold basis: quoted decision" "re-hold rewrote the previous decision"
  accepted "withdraw exception" answer_task "$HOME_DIR" exception 'Run it.' --release
  refused "withdrawn waiver" done_gate skipped-check
  accepted "new waiver" run_required waive skipped-check import-sample --basis external:outage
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
  commit_file notes.txt 'replacement PR'
  sed -i.bak 's/^window=/window=fm:/' "$HOME_DIR/state/pipeline-head.meta"
  echo harness=claude >> "$HOME_DIR/state/pipeline-head.meta"
  echo 'done: PR https://github.com/acme/sample/pull/8 checks green' > "$HOME_DIR/state/pipeline-head.status"
  printf '#!/bin/sh\necho fm-pipeline-head\n' > "$HOME_DIR/fakebin/tmux"
  local gen
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$HOME_DIR/state" pipeline-head)
  "$ROOT/bin/fm-busy-event.sh" apply "$HOME_DIR/state" pipeline-head idle --gen "$gen" --source claude-hook --event stop
  accepted "read replacement status" env FM_HOME="$HOME_DIR" PATH="$HOME_DIR/fakebin:$PATH" "$ROOT/bin/fm-crew-state.sh" pipeline-head
  assert_contains "$OUT" "not at the delivered commit $(git -C "$WT" rev-parse HEAD)" "replacement inherited earlier evidence: $OUT"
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

  accepted "ordinary product decision" run_captain "$HOME_DIR" hold plain-call --basis owned:product \
    --title "Pick a colour" --reason "Blue or green?" --repo sample
  assert_grep "Captain hold basis: owned:product" "$HOME_DIR/data/backlog.md" "missing product basis"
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

  accepted "a new question on the same task" run_captain "$home" hold drop-table --basis owned:risk --reason "Delete the backup too?"
  assert_no_grep "Captain hold basis: owned:destructive" "$home/data/backlog.md" "an earlier basis still vouches for a new question"
  pass "a destructive call stays held, and unattended work cannot free it"
}

test_keyed_approval() {
  local home words
  home=$(make_home keyed-approval)
  printf 'Approved body\n' > "$home/draft"
  accepted "hold draft" run_captain "$home" hold draft-call --basis owned:voice --title Draft --reason "Send it?" --repo sample
  printf 'draft-call\tSend it.\t\trelease\n' | run_captain "$home" answers --source board >/dev/null || fail "board intake failed"
  words=$'Captain answered this call through board.\nTask: draft-call\nAnswer: Send it.'
  refused "changed answer" answer_task "$home" draft-call "$words changed" --release --approves "$home/draft"
  accepted "bind recorded answer" answer_task "$home" draft-call "$words" --release --approves "$home/draft"
  accepted "verify board approval" run_captain "$home" approved draft-call --content-file "$home/draft"
  accepted "hold revised draft" run_captain "$home" hold draft-call --basis owned:voice --reason "Send revision?"
  printf 'draft-call\tSend it.\t\trelease\n' | run_captain "$home" answers --source board >/dev/null || fail "second intake failed"
  refused "old draft after identical answer" run_captain "$home" approved draft-call --content-file "$home/draft"
  printf 'Revised body\n' > "$home/revision"
  accepted "bind revised draft" answer_task "$home" draft-call "$words" --release --approves "$home/revision"
  accepted "verify revision" run_captain "$home" approved draft-call --content-file "$home/revision"
  pass "a keyed approval can bind content without another answer"
}

# A later explicit decision supersedes an earlier preference and approval.
test_a_later_captain_decision_supersedes_an_earlier_one() {
  local home
  home=$(make_home supersede)
  printf '%s\n' '- Sign every notice as The Parts Team.' > "$home/data/captain.md"
  accepted "current preference" run_captain "$home" basis "standing:Sign every notice as The Parts Team."
  printf 'Signed, The Parts Team\n' > "$home/first.txt"
  printf 'Signed, Service\n' > "$home/second.txt"
  run_captain "$home" hold notice --basis owned:voice --title "Send the notice" --reason "Send it?" --repo sample >/dev/null
  answer_task "$home" notice "Send it." --release --approves "$home/first.txt" >/dev/null || fail "could not record the first approval"
  accepted "first approval" run_captain "$home" approved notice --content-file "$home/first.txt"

  cat > "$home/fakebin/tasks-axi" <<'SH'
#!/bin/sh
if [ "$1" = hold ] && [ "$2" = notice ]; then
  cp "$FM_HOME/data/backlog.md" "$FM_HOME/interrupted.md"
  exit 1
fi
exec "$REAL_TASKS_AXI" "$@"
SH
  chmod +x "$home/fakebin/tasks-axi"
  refused "interrupt re-hold" run_captain "$home" hold notice --basis owned:voice --reason Reconsider
  rm "$home/fakebin/tasks-axi"
  cp "$home/interrupted.md" "$home/data/backlog.md" || fail "missing interrupted hold"
  refused "interrupted re-hold" run_captain "$home" approved notice --content-file "$home/first.txt"
  assert_contains "$OUT" "newer hold never completed" "wrong interrupted hold refusal"

  accepted "replay recorded release after interrupted re-hold" answer_task "$home" notice "Send it." --release --approves "$home/first.txt"
  accepted "replay restores the first approval" run_captain "$home" approved notice --content-file "$home/first.txt"
  run_captain "$home" hold notice --basis owned:voice --reason "Changed the signature. Send it?" >/dev/null
  refused "earlier approval while the question is open again" run_captain "$home" approved notice --content-file "$home/first.txt"
  answer_task "$home" notice "Send it." --release --approves "$home/second.txt" >/dev/null || fail "could not record the second approval"
  refused "superseded content" run_captain "$home" approved notice --content-file "$home/first.txt"
  accepted "latest content" run_captain "$home" approved notice --content-file "$home/second.txt"
  accepted "latest decision as a basis" run_captain "$home" basis captain:notice

  accepted "one notice leaves standing preference intact" run_captain "$home" basis "standing:Sign every notice as The Parts Team."
  accepted "hold for another revision" run_captain "$home" hold notice --basis owned:voice --reason Reconsider
  accepted "outside close" tasks_in "$home" "done" notice
  refused "outside close cannot restore approval" run_captain "$home" approved notice --content-file "$home/second.txt"
  assert_contains "$OUT" "newer hold never completed" "wrong outside close refusal: $OUT"
  pass "the newest captain decision is the only one that counts"
}

# The line grammar, and which lines of a promoted brief still count.
test_malformed_and_promoted_required_checks() {
  make_ship promotion 'Required check: example: false' 'Required check: no-command'
  local brief="$HOME_DIR/data/promotion/brief.md"
  refused "missing command" run_required status promotion
  assert_contains "$OUT" "not one" "malformed declaration"
  sed -i.bak '/^Required check: no-command/d' "$brief"
  cat >> "$brief" <<'EOF'
Required check: outside: false
EOF
  accepted "intent and unrelated sections ignored" run_required status promotion
  assert_equals "" "$OUT" "example became a check"
  cat > "$brief" <<'EOF'
# Task
## Captain's intent
Document this example.
Required check: demo: false
## Firstmate spec
Investigation only: probe the old exporter.
~~~~
```
Required check: sample: false
~~~~
Required check: delivery: test -d . [basis: repository:delivery contract]
Required check: delivery: false
# Other
Required check: outside: false
EOF
  refused "repeated key" run_required status promotion
  assert_contains "$OUT" "not one" "duplicate declaration"
  sed -i.bak '/^Required check: delivery: false/d' "$brief"
  printf 'window=fm-promotion\nkind=scout\nworktree=%s\n' "$WT" > "$HOME_DIR/state/promotion.meta"
  sed -i.bak 's/repository:delivery contract/standing:Run the contract./' "$brief"
  echo '- Run the contract.' > "$HOME_DIR/data/captain.md"
  accepted "standing check" run_captain "$HOME_DIR" basis --brief "$brief"
  : > "$HOME_DIR/data/captain.md"
  refused "withdrawn check" env FM_HOME="$HOME_DIR" "$ROOT/bin/fm-promote.sh" promotion --mode direct-PR --yolo off
  assert_contains "$OUT" "standing:Run the contract." "wrong promotion refusal: $OUT"
  assert_absent "$HOME_DIR/data/promotion/ship-instructions.md" "published stale instructions"
  sed -i.bak 's/standing:Run the contract\./repository:delivery contract/' "$brief"
  assert_not_contains "$(fm_brief_worker_role "$HOME_DIR/state" promotion "$ROOT" scout)" "fm-required-check.sh run" "scout instructed to write delivery evidence"
  assert_contains "$(fm_brief_worker_role "$HOME_DIR/state" promotion "$ROOT" ship)" "fm-required-check.sh run promotion" "missing ship instruction"
  accepted "promote" env FM_HOME="$HOME_DIR" "$ROOT/bin/fm-promote.sh" promotion --mode direct-PR --yolo off
  assert_contains "$(cat "$HOME_DIR/data/promotion/ship-instructions.md")" "fm-required-check.sh run promotion" "missing promoted ship instruction"
  refused "delivery check survives promotion" run_required status promotion
  assert_contains "$OUT" "delivery: unmet" "promotion lost delivery check"
  sed -i.bak 's/repository:delivery contract/captain:missing-decision/' "$brief"
  refused "promoted citation still validated" run_captain "$HOME_DIR" basis --brief "$brief"
  sed -i.bak 's/captain:missing-decision/repository:delivery contract/' "$brief"
  accepted "run promoted check" run_required run promotion delivery
  sed -i.bak 's/repository:delivery contract/repository:updated reference/' "$brief"
  accepted "no scout probes required" run_required status promotion
  assert_equals "delivery: met" "$OUT" "unexpected promoted check"
  pass "only active delivery checks survive promotion"
}

test_recommendations_are_optional() {
  make_ship optional 'Offer an Other field.' 'Required check: feedback: false [basis: agent:prefer mandatory feedback]
Required check: email: false [basis: observation]'
  commit_file form.html '<input name="other">'
  accepted "recommendations do not require evidence" run_required status optional
  assert_contains "$OUT" "feedback: recommendation" "agent check was not classified"
  assert_contains "$OUT" "email: recommendation" "observation was not classified"
  accepted "optional feedback" done_gate optional
  sed -i.bak '/^## Firstmate spec/a\
Required check: feedback: test -f form.html [basis: repository:form contract]
' "$HOME_DIR/data/optional/brief.md"
  refused "real check still binds" run_required status optional
  accepted "run only the binding check" run_required run optional feedback
  accepted "recommendation does not collide with binding key" done_gate optional
  pass "agent and observation checks remain optional"
}

test_gerrit_reregistration() {
  local url=https://gerrit.example/c/group/apps/console/+/4201 other
  make_ship patch 'Publish Closed.' 'Required check: status: grep -qx Closed status.txt'
  commit_file status.txt Closed
  accepted "check first patch" run_required run patch status
  commit_file status.txt Cancelled
  other=$(git -C "$WT" rev-parse HEAD)
  git -C "$WT" reset -q --hard HEAD~1
  cat > "$HOME_DIR/fakebin/gerrit-axi" <<'SH'
#!/bin/sh
printf '{"ok":true,"changes":[{"change":4201,"revision":"%s"}]}\n' "$REVISION"
SH
  chmod +x "$HOME_DIR/fakebin/gerrit-axi"
  accepted "register verified patch" env PATH="$HOME_DIR/fakebin:$PATH" FM_HOME="$HOME_DIR" \
    REVISION="$(git -C "$WT" rev-parse HEAD)" "$PR_CHECK" patch "$url"
  sed -i.bak 's/^window=/window=fm:/' "$HOME_DIR/state/patch.meta"
  echo harness=claude >> "$HOME_DIR/state/patch.meta"
  echo "done: PR $url published for review" > "$HOME_DIR/state/patch.status"
  printf '#!/bin/sh\necho fm-patch\n' > "$HOME_DIR/fakebin/tmux"
  local gen
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$HOME_DIR/state" patch)
  "$ROOT/bin/fm-busy-event.sh" apply "$HOME_DIR/state" patch idle --gen "$gen" --source claude-hook --event stop
  accepted "read stale patch report" env FM_HOME="$HOME_DIR" PATH="$HOME_DIR/fakebin:$PATH" REVISION="$other" "$ROOT/bin/fm-crew-state.sh" patch
  assert_contains "$OUT" "not the published content" "stale Gerrit done accepted: $OUT"
  refused "same URL, different patch" env PATH="$HOME_DIR/fakebin:$PATH" FM_HOME="$HOME_DIR" \
    REVISION="$other" "$PR_CHECK" patch "$url"
  assert_contains "$OUT" "not the published content" "wrong Gerrit refusal: $OUT"
  pass "Gerrit registration verifies the latest patch set"
}

test_blocking_citation() {
  local instruction='Do not e.g. require approval for every email. Ask before sending this draft.'
  make_ship email-rule "$instruction"$'\n- Check   the price.\n* Choose the date.\nWait.' 'Write the draft.'
  accepted "add mail task" tasks_in "$HOME_DIR" add email-rule Draft --repo sample
  refused "direct captain hold" env FM_HOME="$HOME_DIR" "$ROOT/bin/fm-tasks-axi.sh" hold email-rule --kind=captain --reason Send
  assert_contains "$OUT" "fm-captain-hold.sh hold" "missing canonical command"
  refused "negation stripped" run_captain "$HOME_DIR" hold email-rule --title Draft --reason Send \
    --basis "captain:require approval for every email."
  assert_contains "$OUT" "complete instruction" "missing citation remedy"
  refused "one sentence of a longer entry" run_captain "$HOME_DIR" hold email-rule --reason Send \
    --basis "captain:Ask before sending this draft."
  accepted "complete instruction" run_captain "$HOME_DIR" hold email-rule --title Draft --reason Send \
    --basis "captain:$instruction"
  accepted "complete list item" run_captain "$HOME_DIR" hold email-rule --reason Send --basis "captain:Check the price."
  accepted "single word instruction" run_captain "$HOME_DIR" hold email-rule --reason Send --basis captain:Wait.
  accepted "cite originating intent" run_captain "$HOME_DIR" hold mail-call --title Send --origin email-rule --reason Send --basis "captain:Check the price."
  pass "blocking quotes retain the whole instruction"
}

test_local_evidence() {
  make_ship local-proof 'Check before landing.' 'Required check: ready: test ! -f ../unavailable'
  sed -i.bak 's/^mode=.*/mode=local-only/' "$HOME_DIR/state/local-proof.meta"
  commit_file feature ready
  accepted "check local head" run_required run local-proof ready
  FM_HOME="$HOME_DIR" fm_dod_accept_ship_done ship local-only "$WT" "$HOME_DIR/projects/sample" \
    "done: ready in branch fm/local-proof" "$HOME_DIR/state" local-proof "$HOME_DIR/state/local-proof.meta" \
    || fail "could not pin local head"
  touch "$HOME_DIR/unavailable"
  refused "local rerun" run_required run local-proof ready
  refused "obsolete local evidence" env FM_HOME="$HOME_DIR" "$ROOT/bin/fm-merge-local.sh" local-proof
  assert_contains "$OUT" "required check ready failed" "wrong local refusal: $OUT"
  assert_absent "$HOME_DIR/projects/sample/feature" "failed verification landed"
  pass "local landing rechecks evidence for the pinned head"
}

test_dirty_rerun() {
  make_ship rerun 'Verify the fixture.' 'Required check: fixture: echo private-output; if test -f ../dirty; then echo changed > fixture; exit 1; fi'
  commit_file fixture clean
  accepted "clean run" run_required run rerun fixture
  assert_contains "$OUT" private-output "command output was not streamed"
  assert_absent "$HOME_DIR/data/rerun/required-check-fixture.log" "command output was retained"
  touch "$HOME_DIR/dirty"
  refused "dirty failure" run_required run rerun fixture
  git -C "$WT" checkout -- fixture
  refused "earlier pass after dirty failure" run_required status rerun
  pass "failed reruns invalidate evidence and output stays transient"
}

test_forge_evidence() {
  local case_dir url head updated provider
  # shellcheck source=tests/fm-pr-merge.test.sh
  . "$(dirname "${BASH_SOURCE[0]}")/fm-pr-merge.test.sh"
  url=https://github.com/example/repo/pull/6178
  case_dir=$(make_case ordinary)
  add_gh_mocks "$case_dir" "$(git -C "$case_dir/wt" rev-parse HEAD)"
  accepted "ordinary merge" run_pr_merge "$case_dir" task-x1 "$url"
  for provider in gitlab forgejo github; do
    case "$provider" in
      gitlab) case_dir=$(make_gitlab_case required-mr); url=$MR_URL ;;
      forgejo) case_dir=$(make_forgejo_case required-fj); url=$FJ_URL ;;
      github) case_dir=$(make_case required-update); url=https://github.com/example/repo/pull/6178 ;;
    esac
    mkdir -p "$case_dir/home/data/task-x1"
    printf '# Task\n## Firstmate spec\nRequired check: verify: true\n' > "$case_dir/home/data/task-x1/brief.md"
    accepted "check worker head" env FM_HOME="$case_dir/home" FM_STATE_OVERRIDE="$case_dir/state" "$REQUIRED" run task-x1 verify
    if [ "$provider" = github ]; then
      head=$(git -C "$case_dir/wt" rev-parse HEAD)
      updated=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
      add_gh_mocks "$case_dir" "$head"
      jq --arg head "$updated" '.headRefOid = $head' "$case_dir/github-view.json" > "$case_dir/github-view-after-update.json"
      jq '.mergeStateStatus = "BEHIND"' "$case_dir/github-view.json" > "$case_dir/view.tmp"
      mv "$case_dir/view.tmp" "$case_dir/github-view.json"
      echo "$updated" > "$case_dir/github-head-after-update"
      refused "update invalidates evidence" run_pr_merge "$case_dir" task-x1 "$url" --update-branch -- --merge
      assert_present "$case_dir/github-update-done" "branch was never updated: $OUT"
      assert_absent "$case_dir/github-merge-args" "unchecked merge dispatched"
    else
      refused "$provider registration" env FM_HOME="$case_dir/home" FM_STATE_OVERRIDE="$case_dir/state" \
        FM_TEST_GLAB_LOG="$case_dir/glab.log" FM_TEST_GLAB_JSON="$case_dir/mr.json" FM_TEST_TEA_LOG="$case_dir/tea.log" \
        PATH="$case_dir/fakebin:$PATH" "$PR_CHECK" task-x1 "$url"
    fi
    assert_contains "$OUT" "not at the delivered commit" "$provider missed the stale evidence: $OUT"
  done
  pass "registration and merge require evidence for the actual forge head"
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
test_keyed_approval
test_a_later_captain_decision_supersedes_an_earlier_one
test_malformed_and_promoted_required_checks
test_recommendations_are_optional
test_gerrit_reregistration
test_blocking_citation
test_local_evidence
test_dirty_rerun
test_forge_evidence
