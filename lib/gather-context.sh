#!/usr/bin/env bash
# Fetches what the agent needs to read (issue, PR, feedback, diff) into the
# agent directory, so the agent never needs GitHub credentials.
#
# Env: CAPRI_TASK, GITHUB_REPOSITORY, GH_TOKEN (read-only)
source "$(dirname "$0")/common.sh"

task="${CAPRI_TASK:?}"
repo="${GITHUB_REPOSITORY:?}"
gate="$CAPRI_OUT/gate.json"
issue="$(jq -r .issue "$gate")"
pr="$(jq -r .pr "$gate")"
dir="$CAPRI_AGENT_DIR"
mkdir -p "$dir"

render_issue() { # number -> markdown
  gh issue view "$1" --repo "$repo" --json number,title,body,author,labels,comments,state,url |
    jq -r '
      "# #\(.number): \(.title)\n",
      "Author: @\(.author.login) · State: \(.state) · Labels: \([.labels[].name] | join(", ") | if . == "" then "none" else . end)\n",
      (.body // "" | if . == "" then "(no description)" else . end),
      (.comments[] | "\n---\nComment by @\(.author.login) (\(.createdAt)):\n\n\(.body)")'
}

render_pr_feedback() { # pr number -> markdown with reviews and comments on that PR
  gh pr view "$1" --repo "$repo" --json number,url,reviews,comments |
    jq -r '
      "# Feedback on the existing PR #\(.number) (\(.url))\n",
      (.reviews[] | select((.body // "") != "") | "\n---\nReview by @\(.author.login) (\(.state)):\n\n\(.body)"),
      (.comments[] | "\n---\nComment by @\(.author.login):\n\n\(.body)")'
  gh api "repos/$repo/pulls/$1/comments" --paginate \
    --jq '.[] | "\n---\nInline comment by @\(.user.login) on \(.path):\(.line // .original_line):\n\n\(.body)"'
}

case "$task" in
  fix)
    render_issue "$issue" >"$dir/issue.md"
    if [[ -n "$pr" ]]; then
      render_pr_feedback "$pr" >"$dir/feedback.md"
      git log --oneline "$(jq -r .verify_base "$gate")..HEAD" >"$dir/previous-commits.txt"
    fi
    ;;
  review)
    gh pr view "$pr" --repo "$repo" \
      --json number,title,body,author,baseRefName,headRefName,baseRefOid,headRefOid,url,closingIssuesReferences \
      >"$CAPRI_OUT/pr.json"
    base_ref="$(jq -r .baseRefName "$CAPRI_OUT/pr.json")"
    head_sha="$(jq -r .headRefOid "$CAPRI_OUT/pr.json")"
    base_sha="$(git merge-base "origin/$base_ref" HEAD)"
    jq --arg base "$base_sha" '. + {mergeBase: $base}' "$CAPRI_OUT/pr.json" >"$CAPRI_OUT/pr.tmp" && mv "$CAPRI_OUT/pr.tmp" "$CAPRI_OUT/pr.json"
    [[ "$(git rev-parse HEAD)" == "$head_sha" ]] || warn "el checkout ($(git rev-parse --short HEAD)) no coincide con el head del PR (${head_sha:0:7})"

    git diff "$base_sha" HEAD >"$dir/pr.diff"
    git log --format='%h %an: %s' "$base_sha..HEAD" >"$dir/pr-commits.txt"
    {
      jq -r '
        "# PR #\(.number): \(.title)\n",
        "Author: @\(.author.login) · \(.headRefName) → \(.baseRefName)\n",
        (.body // "" | if . == "" then "(no description)" else . end)' "$CAPRI_OUT/pr.json"
      while IFS= read -r n; do
        printf '\n\n## Linked issue\n\n'
        render_issue "$n"
      done < <(jq -r '.closingIssuesReferences[]?.number' "$CAPRI_OUT/pr.json")
    } >"$dir/pr.md"
    ;;
  triage)
    render_issue "$issue" >"$dir/issue.md"
    gh issue list --repo "$repo" --state all --limit 500 --json number,title,state,labels \
      --jq ".[] | select(.number != $issue) | \"#\(.number) [\(.state)] \(.title) {\([.labels[].name] | join(\", \"))}\"" \
      >"$dir/issues-index.md"
    ;;
esac

log "contexto listo en $dir: $(cd "$dir" && ls | tr '\n' ' ')"
