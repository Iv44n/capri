#!/usr/bin/env bash
# Applies the triage: allowed labels only, a summary comment, and optionally
# hands the issue to capri when it is confident it can fix it.
#
# Env: GH_TOKEN (bot), GITHUB_REPOSITORY, CAPRI_NUMBER, CAPRI_ARTIFACT_DIR
source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/github.sh"

A="${CAPRI_ARTIFACT_DIR:?}"
repo="${GITHUB_REPOSITORY:?}"
issue="${CAPRI_NUMBER:?}"
report="$A/report.json"
model="$(cfg '.triage.model')"

if [[ ! -f "$A/gate.json" || "$(jq -r .skip "$A/gate.json")" == "true" || ! -f "$report" ]]; then
  log "triage omitido o sin reporte"
  exit 0
fi

ensure_labels
existing="$(gh label list --repo "$repo" --limit 500 --json name --jq '[.[].name]')"
mapfile -t labels < <(jq -r --argjson allowed "$(cfg_json '.triage.allowed_labels')" --argjson existing "$existing" \
  '(.labels // [])[] | select(. as $l | ($allowed | index($l)) and ($existing | index($l)))' "$report")
((${#labels[@]} > 0)) && add_labels "$issue" "${labels[@]}"

fixable="$(jq -r '.bot_fixable == true' "$report")"
[[ "$fixable" == "true" ]] && add_labels "$issue" capri:candidate

auto="false"
if [[ "$fixable" == "true" && "$(jq -r '.triage.auto_fix' "$CAPRI_CONFIG_JSON")" == "true" ]] &&
  jq -e '.confidence == "high" and ((.missing_info // []) | length) == 0 and .duplicate_of == null' "$report" >/dev/null; then
  auto="true"
fi

msg="$CAPRI_OUT/comment.md"
{
  echo "### $(t triage_title)"
  echo
  jq -r '(.summary // "") | .[0:1500]' "$report"
  echo
  jq -r '"`\(.kind // "?")` · \((.environments // []) | map("`" + . + "`") | join(" "))"' "$report"
  dup="$(jq -r '.duplicate_of // empty' "$report")"
  [[ -n "$dup" ]] && printf '\n%s #%s\n' "$(t duplicate)" "$dup"
  if [[ "$(jq '(.missing_info // []) | length' "$report")" -gt 0 ]]; then
    printf '\n**%s**\n\n' "$(t missing)"
    jq -r '.missing_info[] | "- " + (.[0:300])' "$report"
  fi
  echo
  if [[ "$fixable" == "true" ]]; then t fixable_yes; else t fixable_no; fi
  jq -r '"\n<details><summary>…</summary>\n\n\((.reason // "") | .[0:1500])\n</details>"' "$report"
  footer "$model"
} >"$msg"
comment "$issue" "$msg"

# With the bot's token this label triggers the fix workflow.
[[ "$auto" == "true" ]] && add_labels "$issue" capri:fix
log "triage aplicado a #$issue (labels: ${labels[*]:-–}, fixable=$fixable, auto_fix=$auto)"
