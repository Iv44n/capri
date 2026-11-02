# shellcheck shell=bash
# Resolves who a fix is for from a trusted number (issue, or a capri PR).
# Sets TARGET_ISSUE, TARGET_PR and TARGET_BRANCH. Returns 1 when the number is a
# PR that capri didn't open. Uses GH_TOKEN.
resolve_fix_target() { # number repo
  local number="$1" repo="$2" head_ref
  TARGET_ISSUE="" TARGET_PR="" TARGET_BRANCH=""
  [[ "$number" =~ ^[0-9]+$ ]] || return 1
  if head_ref="$(gh pr view "$number" --repo "$repo" --json headRefName --jq .headRefName 2>/dev/null)"; then
    [[ "$head_ref" =~ ^capri/issue-([0-9]+)$ ]] || return 1
    TARGET_ISSUE="${BASH_REMATCH[1]}"
    TARGET_PR="$number"
  else
    TARGET_ISSUE="$number"
    TARGET_PR="$(gh pr list --repo "$repo" --head "capri/issue-$number" --state open --json number --jq '.[0].number // empty' 2>/dev/null || true)"
  fi
  TARGET_BRANCH="capri/issue-$TARGET_ISSUE"
}
