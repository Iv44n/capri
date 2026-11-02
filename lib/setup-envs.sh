#!/usr/bin/env bash
# Runs the `setup` command of each environment (install dependencies...).
#
# Usage: setup-envs.sh [env-name...]   (no names: all environments)
source "$(dirname "$0")/common.sh"

wanted=("$@")
failed=0

while IFS= read -r env; do
  name="$(jq -r .name <<<"$env")"
  if ((${#wanted[@]} > 0)) && [[ ! " ${wanted[*]} " == *" $name "* ]]; then continue; fi
  path="$(jq -r .path <<<"$env")"
  setup="$(jq -r '.setup // empty' <<<"$env")"
  [[ -z "$setup" ]] && continue

  group "setup: $name"
  if (cd "$path" && bash -eo pipefail -c "$setup") 2>&1 | tee "$CAPRI_OUT/logs/setup-$name.log" >&2; then
    endgroup
  else
    endgroup
    printf '::error::capri: falló el setup de %s\n' "$name" >&2
    failed=1
  fi
done < <(envs_jsonl)

exit "$failed"
