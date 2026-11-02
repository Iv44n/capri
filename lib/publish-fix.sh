#!/usr/bin/env bash
# Turns the agent job's artifact into GitHub actions with the bot's identity:
# a branch + PR when the fix passed verification, or a clear comment when not.
#
# The artifact comes from a job where an AI agent ran code, so it is untrusted
# input. Where to push (issue, PR, branch, base) is resolved here from the
# workflow's number and the GitHub API, and the scope rules (forbidden paths,
# size) are enforced again on the patch with the default branch's config.
#
# Env: GH_TOKEN (bot), GITHUB_REPOSITORY, CAPRI_NUMBER, CAPRI_ARTIFACT_DIR,
#      CAPRI_BOT_LOGIN, CAPRI_BOT_ID
source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/github.sh"
source "$(dirname "$0")/target.sh"

A="${CAPRI_ARTIFACT_DIR:?}"
repo="${GITHUB_REPOSITORY:?}"
number="${CAPRI_NUMBER:?}"
gate="$A/gate.json" report="$A/report.json" verify="$A/verify.json"
model="$(cfg '.fix.model')"
msg="$CAPRI_OUT/comment.md"

ensure_labels

# --- who is this for (trusted) ---------------------------------------------------------
if ! resolve_fix_target "$number" "$repo"; then
  remove_labels "$number" capri:working
  exit 0
fi
issue="$TARGET_ISSUE" pr="$TARGET_PR" branch="$TARGET_BRANCH"
[[ "$branch" =~ ^capri/issue-[0-9]+$ ]] || die "rama inválida: $branch"
default_branch="$(gh repo view "$repo" --json defaultBranchRef --jq .defaultBranchRef.name)"
target="${pr:-$issue}" # where the person who asked is looking

refuse() { # message -> comment, flag for a human, stop
  { echo "$1"; footer "$model"; } >"$msg"
  comment "$target" "$msg"
  add_labels "$issue" capri:needs-human
  exit 0
}

if [[ ! -f "$gate" ]]; then
  remove_labels "$number" capri:working capri:fix
  refuse "$(t crashed) $(run_url)"
fi

if [[ "$(jq -r .skip "$gate")" == "true" ]]; then
  remove_labels "$number" capri:working capri:fix
  [[ "$(jq -r .silent "$gate")" == "true" ]] && exit 0
  if [[ "$(jq -r .reason "$gate")" == "queue_full" ]]; then
    t queue_full >"$msg"
    comment "$number" "$msg"
  fi
  exit 0
fi

remove_labels "$issue" capri:working capri:fix capri:needs-info capri:needs-human
[[ "$number" != "$issue" ]] && remove_labels "$number" capri:working

[[ -f "$report" ]] || refuse "$(t crashed) $(run_url)"

status="$(jq -r .status "$report")"
r() { jq -r "$1 // empty" "$report"; }
bullets() { jq -r "($1 // [])[] | \"- \" + ." "$report"; }

verification_table() {
  echo "| $(t check) | $(t result) |"
  echo "|---|---|"
  jq -r '.checks[] | "| `\(.name)` | \(if .ok then "✅" else "❌" end) \(.detail | gsub("\\|"; "\\|")) |"' "$verify"
}

failed_logs() {
  jq -r '.checks[] | select(.ok | not) | select(.log != "") |
    "\n<details><summary><code>\(.name)</code></summary>\n\n```\n\(.log)\n```\n</details>"' "$verify"
}

case "$status" in
  needs_info)
    {
      echo "$(t needs_info)"
      echo
      r .summary
      echo
      bullets .questions
      echo
      t retry
      footer "$model"
    } >"$msg"
    comment "$target" "$msg"
    add_labels "$issue" capri:needs-info
    exit 0
    ;;
  cannot_fix)
    {
      echo "$(t cannot_fix)"
      echo
      r .summary
      [[ -n "$(r .root_cause)" ]] && printf '\n**%s:** %s\n' "$(t root_cause)" "$(r .root_cause)"
      [[ -n "$(r .verification)" ]] && printf '\n**%s:** %s\n' "$(t verification)" "$(r .verification)"
      footer "$model"
    } >"$msg"
    comment "$target" "$msg"
    add_labels "$issue" capri:needs-human
    exit 0
    ;;
  fixed) ;;
  *) refuse "$(t crashed) $(run_url) (status=$status)" ;;
esac

if [[ ! -f "$verify" || "$(jq -r .ok "$verify")" != "true" ]]; then
  {
    echo "$(t verify_failed)"
    echo
    r .summary
    echo
    [[ -f "$verify" ]] && verification_table && failed_logs
    echo
    t retry
    footer "$model"
  } >"$msg"
  comment "$target" "$msg"
  add_labels "$issue" capri:needs-human
  exit 0
fi

# --- the commit we build on must be the one we expect ----------------------------------
head="$(git rev-parse HEAD)"
if [[ -n "$pr" ]]; then
  [[ "$head" == "$(git rev-parse "origin/$branch" 2>/dev/null)" ]] ||
    refuse "La rama \`$branch\` cambió mientras trabajaba; no publico encima. $(run_url)"
else
  git merge-base --is-ancestor "$head" "origin/$default_branch" ||
    refuse "El commit base ($head) no pertenece a \`$default_branch\`; no publico. $(run_url)"
fi

[[ -s "$A/changes.patch" ]] || refuse "$(t crashed) $(run_url) (parche vacío)"
git apply --index "$A/changes.patch" 2>"$CAPRI_OUT/apply.log" ||
  refuse "El parche no aplica sobre $(git rev-parse --short HEAD). $(run_url)"

# --- scope, enforced again with the default branch's rules ------------------------------
base="$(git merge-base HEAD "origin/$default_branch")"
mapfile -t forbidden_specs < <({ printf '%s\n' "${CAPRI_ALWAYS_FORBIDDEN[@]}"; jq -r '.paths.forbidden[]' "$CAPRI_CONFIG_JSON"; } | jq -R . | jq -s . | glob_pathspecs)
mapfile -t forbidden_hits < <(git diff --cached --name-only "$base" -- "${forbidden_specs[@]}")
((${#forbidden_hits[@]} == 0)) ||
  refuse "Rechazado al publicar: el cambio toca rutas prohibidas ($(printf '`%s` ' "${forbidden_hits[@]}"))."
lines="$(git diff --cached --numstat "$base" | awk '{ a += ($1 == "-" ? 0 : $1); d += ($2 == "-" ? 0 : $2) } END { print a + d + 0 }')"
max_lines="$(cfg '.limits.max_changed_lines')"
((lines <= max_lines)) || refuse "Rechazado al publicar: $lines líneas cambiadas, el límite es $max_lines."
sensitive_hits=()
mapfile -t sensitive_specs < <(jq '.paths.sensitive' "$CAPRI_CONFIG_JSON" | glob_pathspecs)
if ((${#sensitive_specs[@]} > 0)); then
  mapfile -t sensitive_hits < <(git diff --cached --name-only "$base" -- "${sensitive_specs[@]}")
fi

# --- publish -----------------------------------------------------------------------------
title="$(r .pr_title | head -n1 | cut -c1-120)"
[[ -z "$title" ]] && title="fix: #$issue"
{
  echo "$title"
  echo
  r .summary | fold -s -w 72
  echo
  echo "Refs #$issue"
} >"$CAPRI_OUT/commit-msg.txt"

bot_email="${CAPRI_BOT_ID:?}+${CAPRI_BOT_LOGIN:?}@users.noreply.github.com"
GIT_AUTHOR_NAME="$CAPRI_BOT_LOGIN" GIT_AUTHOR_EMAIL="$bot_email" \
  GIT_COMMITTER_NAME="$CAPRI_BOT_LOGIN" GIT_COMMITTER_EMAIL="$bot_email" \
  git commit -q --no-verify -F "$CAPRI_OUT/commit-msg.txt"

host="${GITHUB_SERVER_URL:-https://github.com}"
host="${host#https://}"
remote="${CAPRI_GIT_REMOTE:-https://x-access-token:${GH_TOKEN}@${host}/${repo}.git}"
if [[ -n "$pr" ]]; then
  git push -q "$remote" "HEAD:refs/heads/$branch"
else
  # Only ever forced inside capri's own namespace (capri/issue-N), e.g. after a closed attempt.
  git push -q --force "$remote" "HEAD:refs/heads/$branch"
fi

body="$CAPRI_OUT/pr-body.md"
{
  echo "Fixes #$issue"
  echo
  echo "## $(t summary)"
  echo
  r .summary
  if [[ -n "$(r .root_cause)" ]]; then
    echo
    echo "## $(t root_cause)"
    echo
    r .root_cause
  fi
  echo
  echo "## $(t changes)"
  echo
  bullets .changes
  echo
  echo "## $(t verification)"
  echo
  verification_table
  [[ -n "$(r .verification)" ]] && printf '\n%s\n' "$(r .verification)"
  if [[ -n "$(r .risks)" ]]; then
    echo
    echo "## $(t risks)"
    echo
    r .risks
  fi
  if ((${#sensitive_hits[@]} > 0)); then
    echo
    echo "> [!WARNING]"
    echo "> $(t sensitive) $(printf '`%s` ' "${sensitive_hits[@]}")"
  fi
  footer "$model"
} >"$body"

if [[ -n "$pr" ]]; then
  gh pr edit "$pr" --repo "$repo" --body-file "$body" >/dev/null
  { echo "$(t pr_updated) $(git rev-parse --short HEAD)"; echo; r .summary; echo; verification_table; footer "$model"; } >"$msg"
  comment "$pr" "$msg"
  pr_url="$(gh pr view "$pr" --repo "$repo" --json url --jq .url)"
else
  draft=()
  [[ "$(jq -r '.fix.draft' "$CAPRI_CONFIG_JSON")" == "true" ]] && draft=(--draft)
  pr_url="$(gh pr create --repo "$repo" --base "$default_branch" --head "$branch" \
    --title "$title" --body-file "$body" "${draft[@]}")"
  pr="${pr_url##*/}"
  printf '%s %s\n' "$(t pr_opened)" "$pr_url" >"$msg"
  comment "$issue" "$msg"
fi
add_labels "$pr" capri:pr
((${#sensitive_hits[@]} > 0)) && add_labels "$pr" capri:sensitive

echo "### capri · PR: $pr_url" | summary
log "PR listo: $pr_url"
