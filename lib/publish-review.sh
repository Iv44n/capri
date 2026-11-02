#!/usr/bin/env bash
# Posts the agent's review as a PR review (event COMMENT: the bot never
# approves or blocks; people do).
#
# Env: GH_TOKEN (bot), GITHUB_REPOSITORY, CAPRI_NUMBER, CAPRI_ARTIFACT_DIR
source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/github.sh"

A="${CAPRI_ARTIFACT_DIR:?}"
repo="${GITHUB_REPOSITORY:?}"
pr="${CAPRI_NUMBER:?}"
report="$A/report.json"
model="$(cfg '.review.model')"

if [[ ! -f "$A/gate.json" || "$(jq -r .skip "$A/gate.json")" == "true" ]]; then
  log "revisión omitida"
  exit 0
fi
if [[ ! -f "$report" ]]; then
  printf '%s %s\n' "$(t crashed)" "$(run_url)" >"$CAPRI_OUT/comment.md"
  comment "$pr" "$CAPRI_OUT/comment.md"
  exit 0
fi

# The artifact is untrusted: anchor the review on the reviewed commit only if it
# really belongs to this PR, otherwise on the PR's current head.
head_sha="$(jq -r '.headRefOid // empty' "$A/pr.json" 2>/dev/null || true)"
if ! gh api "repos/$repo/pulls/$pr/commits" --paginate --jq '.[].sha' 2>/dev/null | grep -qxF "${head_sha:-none}"; then
  head_sha="$(gh pr view "$pr" --repo "$repo" --json headRefOid --jq .headRefOid)"
fi
footer_text="$(footer "$model")"
title="$(t review_title)"
no_findings="$(t no_findings)"

# build_payload <inline: true|false>
build_payload() {
  jq --arg sha "$head_sha" --arg title "$title" --arg footer "$footer_text" --arg none "$no_findings" \
    --argjson inline "$1" '
    def icon: {"high": "🔴", "medium": "🟠", "low": "🟡"}[.] // "⚪";
    def text: "\(.severity | icon) **\(.title)**\n\n\(.body)";
    (.findings // []) as $all
    | (if $inline then [$all[] | select(.line != null and .path != null)] else [] end) as $anchored
    | ($all - $anchored) as $loose
    | {
        commit_id: $sha,
        event: "COMMENT",
        body: (
          "### \($title) · \(if .verdict == "looks_good" then "✅" else "⚠️" end)\n\n\(.summary)\n"
          + (if (.intent_check // "") != "" then "\n> \(.intent_check)\n" else "" end)
          + (if ($all | length) == 0 then "\n\($none)\n" else "" end)
          + ($loose | map("\n---\n`\(.path // "–")\(if .line then ":\(.line)" else "" end)` " + text) | join("\n"))
          + $footer),
        comments: [$anchored[] | {path, line, side: "RIGHT", body: text}]
      }' "$report"
}

build_payload true >"$CAPRI_OUT/review-payload.json"
if ! gh api --silent -X POST "repos/$repo/pulls/$pr/reviews" --input "$CAPRI_OUT/review-payload.json" 2>"$CAPRI_OUT/logs/review-post.log"; then
  warn "GitHub rechazó los comentarios en línea; los publico en el cuerpo de la revisión"
  cat "$CAPRI_OUT/logs/review-post.log" >&2
  build_payload false >"$CAPRI_OUT/review-payload.json"
  gh api --silent -X POST "repos/$repo/pulls/$pr/reviews" --input "$CAPRI_OUT/review-payload.json"
fi
log "revisión publicada en #$pr ($(jq '.findings | length' "$report") observaciones)"
