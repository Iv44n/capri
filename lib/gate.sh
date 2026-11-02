#!/usr/bin/env bash
# Decides whether a task should run and prepares the working tree.
# Writes $CAPRI_OUT/gate.json and the step outputs `skip`, `issue`, `pr`.
#
# Env: CAPRI_TASK, CAPRI_NUMBER, CAPRI_DEFAULT_BRANCH, GITHUB_REPOSITORY,
#      GH_TOKEN (read-only is enough)
source "$(dirname "$0")/common.sh"

task="${CAPRI_TASK:?}"
number="${CAPRI_NUMBER:?}"
repo="${GITHUB_REPOSITORY:?}"
default_branch="${CAPRI_DEFAULT_BRANCH:-}"
[[ -z "$default_branch" ]] && default_branch="$(gh repo view "$repo" --json defaultBranchRef --jq .defaultBranchRef.name)"

skip() { # reason silent
  jq -n --arg reason "$1" --argjson silent "$2" --arg task "$task" --arg number "$number" \
    '{skip: true, reason: $reason, silent: $silent, task: $task, number: $number}' >"$CAPRI_OUT/gate.json"
  set_output skip true
  log "omitido: $1"
  exit 0
}

[[ "$number" =~ ^[0-9]+$ ]] || die "número inválido: $number"
[[ "$(jq -r --arg t "$task" '.[$t].enabled' "$CAPRI_CONFIG_JSON")" == "false" ]] && skip "disabled" true

issue="" pr="" branch="" head_sha="" verify_base=""

case "$task" in
  fix)
    # The number can be the issue, or a capri PR when someone comments /capri on it.
    if head_ref="$(gh pr view "$number" --repo "$repo" --json headRefName --jq .headRefName 2>/dev/null)"; then
      [[ "$head_ref" =~ ^capri/issue-([0-9]+)$ ]] || skip "not_capri_pr" true
      issue="${BASH_REMATCH[1]}"
      pr="$number"
    else
      issue="$number"
      pr="$(gh pr list --repo "$repo" --head "capri/issue-$issue" --state open --json number --jq '.[0].number // empty' 2>/dev/null || true)"
    fi
    [[ "$(gh issue view "$issue" --repo "$repo" --json state --jq .state)" == "OPEN" ]] || skip "issue_closed" false

    if [[ -z "$pr" ]]; then
      open="$(gh pr list --repo "$repo" --label capri:pr --state open --limit 200 --json number --jq length 2>/dev/null || echo 0)"
      max="$(jq -r '.limits.max_open_prs' "$CAPRI_CONFIG_JSON")"
      ((open >= max)) && skip "queue_full" false
    fi

    branch="capri/issue-$issue"
    if [[ -n "$pr" ]]; then
      # Keep working on top of the existing branch, like a person would.
      git rev-parse --verify -q "origin/$branch" >/dev/null || die "no encontré origin/$branch (el checkout necesita fetch-depth: 0)"
      git checkout -q --detach "origin/$branch"
    fi
    head_sha="$(git rev-parse HEAD)"
    verify_base="$(git merge-base HEAD "origin/$default_branch")"
    ;;
  review)
    state="$(gh pr view "$number" --repo "$repo" --json state --jq .state)"
    [[ "$state" == "OPEN" ]] || skip "pr_not_open" true
    pr="$number"
    head_sha="$(git rev-parse HEAD)"
    ;;
  triage)
    issue="$number"
    ;;
  *) die "tarea desconocida: $task" ;;
esac

# Context and reports live here; never part of a diff.
mkdir -p "$CAPRI_AGENT_DIR"
grep -qxF "$CAPRI_AGENT_DIR/" .git/info/exclude 2>/dev/null || echo "$CAPRI_AGENT_DIR/" >>.git/info/exclude

jq -n --arg task "$task" --arg number "$number" --arg issue "$issue" --arg pr "$pr" \
  --arg branch "$branch" --arg head_sha "$head_sha" --arg verify_base "$verify_base" \
  --arg default_branch "$default_branch" \
  '{skip: false, task: $task, number: $number, issue: $issue, pr: $pr, branch: $branch,
    head_sha: $head_sha, verify_base: $verify_base, default_branch: $default_branch}' >"$CAPRI_OUT/gate.json"

set_output skip false
set_output issue "$issue"
set_output pr "$pr"
log "tarea $task #$number lista (issue=${issue:-–} pr=${pr:-–} head=${head_sha:0:7})"
