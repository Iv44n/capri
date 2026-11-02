#!/usr/bin/env bash
# CI for every PR and push: setup, lint and tests of the environments the change
# touches. Same commands capri uses to verify its own work.
#
# Env: CAPRI_BASE_SHA, CAPRI_HEAD_SHA (empty base: every environment)
source "$(dirname "$0")/common.sh"

base="${CAPRI_BASE_SHA:-}"
head="${CAPRI_HEAD_SHA:-HEAD}"
if [[ -z "$base" || "$base" =~ ^0+$ ]] || ! git cat-file -e "$base^{commit}" 2>/dev/null; then
  log "sin base para comparar: reviso todos los entornos"
  mapfile -t envs < <(jq -r '.environments[].name' "$CAPRI_CONFIG_JSON")
else
  mapfile -t envs < <(git diff --name-only "$(git merge-base "$base" "$head")" "$head" | affected_envs)
fi

if ((${#envs[@]} == 0)); then
  log "el cambio no toca ningún entorno"
  echo "### capri · check: sin entornos afectados" | summary
  exit 0
fi
log "entornos: ${envs[*]}"

results=()
failed=0
for name in "${envs[@]}"; do
  env="$(jq -c --arg n "$name" '.environments[] | select(.name == $n)' "$CAPRI_CONFIG_JSON")"
  path="$(jq -r .path <<<"$env")"
  for step in setup lint test; do
    cmd="$(jq -r --arg s "$step" '.[$s] // empty' <<<"$env")"
    [[ -z "$cmd" ]] && continue
    group "$name: $step"
    if (cd "$path" && bash -eo pipefail -c "$cmd"); then
      endgroup
      results+=("| $name | $step | ✅ |")
    else
      endgroup
      printf '::error::capri check: %s %s falló (`%s`)\n' "$name" "$step" "$cmd" >&2
      results+=("| $name | $step | ❌ |")
      failed=1
      [[ "$step" == "setup" ]] && break
    fi
  done
done

{
  echo "### capri · check"
  echo
  echo "| entorno | paso | |"
  echo "|---|---|---|"
  printf '%s\n' "${results[@]}"
} | summary
exit "$failed"
