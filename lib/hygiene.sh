#!/usr/bin/env bash
# Closes capri PRs nobody touched in `limits.stale_days`, so the review queue
# reflects real work.
#
# Env: GH_TOKEN (bot), GITHUB_REPOSITORY
source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/github.sh"

repo="${GITHUB_REPOSITORY:?}"
days="$(cfg '.limits.stale_days')"
cutoff="$(date -u -d "$days days ago" +%Y-%m-%dT%H:%M:%SZ)"

mapfile -t stale < <(gh pr list --repo "$repo" --label capri:pr --state open --limit 200 \
  --json number,updatedAt --jq ".[] | select(.updatedAt < \"$cutoff\") | .number")

for pr in "${stale[@]}"; do
  printf '%s %s %s\n' "$(t stale)" "$days" "$(t days)" >"$CAPRI_OUT/comment.md"
  comment "$pr" "$CAPRI_OUT/comment.md"
  gh pr close "$pr" --repo "$repo" --delete-branch >/dev/null
  log "cerrado #$pr"
done
log "higiene: ${#stale[@]} PRs cerrados (sin actividad desde $cutoff)"
