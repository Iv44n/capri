# shellcheck shell=bash
# GitHub helpers for the publish side. They use GH_TOKEN, which there is the
# bot's token. Issue endpoints are used for PRs too: GitHub treats both alike.

gh_repo="${GITHUB_REPOSITORY:?}"

ensure_labels() {
  local entry name color desc
  for entry in "${CAPRI_LABELS[@]}"; do
    IFS='|' read -r name color desc <<<"$entry"
    gh label create "$name" --repo "$gh_repo" --color "$color" --description "$desc" --force >/dev/null 2>&1 ||
      warn "no pude crear la etiqueta $name"
  done
}

add_labels() { # number label...
  local n="$1" l
  shift
  for l in "$@"; do
    gh api --silent -X POST "repos/$gh_repo/issues/$n/labels" -f "labels[]=$l" 2>/dev/null ||
      warn "no pude añadir la etiqueta $l a #$n"
  done
}

remove_labels() { # number label...
  local n="$1" l
  shift
  for l in "$@"; do
    gh api --silent -X DELETE "repos/$gh_repo/issues/$n/labels/$(jq -rn --arg l "$l" '$l | @uri')" 2>/dev/null || true
  done
}

comment() { # number markdown-file
  gh api --silent -X POST "repos/$gh_repo/issues/$1/comments" -F "body=@$2"
}

# Markdown footer shared by everything the bot writes.
footer() { # model
  local metrics="${CAPRI_ARTIFACT_DIR:-}/metrics.json" cost="?" turns="?"
  if [[ -f "$metrics" ]]; then
    cost="$(jq -r '.cost_usd // "?" | if type == "number" then (. * 100 | round / 100 | tostring) else . end' "$metrics")"
    turns="$(jq -r '.turns // "?"' "$metrics")"
  fi
  printf '\n---\n<sub>capri · %s · $%s · %s %s · [run](%s)</sub>\n' "${1:-}" "$cost" "$turns" "$(t turns)" "$(run_url)"
}
