#!/usr/bin/env bash
# Turns the agent job's artifact into GitHub actions with the bot's identity:
# a branch + PR when the fix passed verification, or a clear comment when not.
#
# Env: GH_TOKEN (bot), GITHUB_REPOSITORY, CAPRI_NUMBER, CAPRI_ARTIFACT_DIR,
#      CAPRI_BOT_LOGIN, CAPRI_BOT_ID
source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/github.sh"

A="${CAPRI_ARTIFACT_DIR:?}"
repo="${GITHUB_REPOSITORY:?}"
number="${CAPRI_NUMBER:?}"
gate="$A/gate.json" report="$A/report.json" verify="$A/verify.json"
model="$(cfg '.fix.model')"
msg="$CAPRI_OUT/comment.md"

ensure_labels

if [[ ! -f "$gate" ]]; then
  printf '%s %s\n' "$(t crashed)" "$(run_url)" >"$msg"
  comment "$number" "$msg"
  remove_labels "$number" capri:working capri:fix
  add_labels "$number" capri:needs-human
  exit 0
fi

if [[ "$(jq -r .skip "$gate")" == "true" ]]; then
  reason="$(jq -r .reason "$gate")"
  remove_labels "$number" capri:working capri:fix
  [[ "$(jq -r .silent "$gate")" == "true" ]] && exit 0
  if [[ "$reason" == "queue_full" ]]; then
    t queue_full >"$msg"
    comment "$number" "$msg"
  fi
  exit 0
fi

issue="$(jq -r .issue "$gate")"
pr="$(jq -r .pr "$gate")"
branch="$(jq -r .branch "$gate")"
default_branch="$(jq -r .default_branch "$gate")"
target="${pr:-$issue}" # where the person who asked is looking
remove_labels "$issue" capri:working capri:fix capri:needs-info capri:needs-human
[[ "$number" != "$issue" ]] && remove_labels "$number" capri:working

if [[ ! -f "$report" ]]; then
  printf '%s %s\n' "$(t crashed)" "$(run_url)" >"$msg"
  comment "$target" "$msg"
  add_labels "$issue" capri:needs-human
  exit 0
fi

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
  *)
    printf '%s %s (status=%s)\n' "$(t crashed)" "$(run_url)" "$status" >"$msg"
    comment "$target" "$msg"
    add_labels "$issue" capri:needs-human
    exit 0
    ;;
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

# --- publish ------------------------------------------------------------------------
[[ -s "$A/changes.patch" ]] || die "verify.ok pero el parche está vacío"
git apply --index "$A/changes.patch" || die "el parche no aplica sobre $(git rev-parse --short HEAD)"

title="$(r .pr_title)"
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
  if [[ "$(jq '.sensitive_files | length' "$verify")" -gt 0 ]]; then
    echo
    echo "> [!WARNING]"
    echo "> $(t sensitive) $(jq -r '.sensitive_files | map("`" + . + "`") | join(", ")' "$verify")"
  fi
  footer "$model"
} >"$body"

sensitive="$(jq '.sensitive_files | length' "$verify")"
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
((sensitive > 0)) && add_labels "$pr" capri:sensitive

echo "### capri · PR: $pr_url" | summary
log "PR listo: $pr_url"
