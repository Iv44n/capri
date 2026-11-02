#!/usr/bin/env bash
# Checks the agent's work on its own, without trusting the report:
#   - the change is not empty, stays out of forbidden paths and under the size limit
#   - for bugs: the reproduction test fails without the fix and passes with it
#   - lint and tests pass in every affected environment
# Writes $CAPRI_OUT/verify.json and $CAPRI_OUT/changes.patch. Always exits 0.
source "$(dirname "$0")/common.sh"

gate="$CAPRI_OUT/gate.json"
report="$CAPRI_OUT/report.json"
head_sha="$(jq -r .head_sha "$gate")"
patch_base="$(jq -r '.patch_base // .head_sha' "$gate")"
verify_base="$(jq -r .verify_base "$gate")"
timeout_min="$(cfg '.verify.timeout_minutes')"
checks="$CAPRI_OUT/checks.jsonl"
: >"$checks"

check() { # name ok detail [logfile]
  local tail_text=""
  [[ -n "${4:-}" && -f "${4:-}" ]] && tail_text="$(tail -n 40 "$4")"
  jq -nc --arg name "$1" --argjson ok "$2" --arg detail "$3" --arg log "$tail_text" \
    '{name: $name, ok: $ok, detail: $detail, log: $log}' >>"$checks"
  if [[ "$2" == true ]]; then log "✔ $1: $3"; else printf '::warning::capri check %s: %s\n' "$1" "$3" >&2; fi
}

# Runs a command with a timeout from a directory; prints the exit code.
run_cmd() { # logname dir command
  local logf="$CAPRI_OUT/logs/$1.log" code
  set +e
  (cd "$2" && timeout --kill-after=30 "${timeout_min:-20}m" bash -eo pipefail -c "$3") >"$logf" 2>&1
  code=$?
  set -e
  echo "$code"
}

changed_files=() sensitive_files=() forbidden_files=() affected=() lines=0
status="$(jq -r '.status // empty' "$report" 2>/dev/null || true)"

finish() {
  jq -s \
    --arg status "$status" \
    --argjson lines "$lines" \
    --argjson changed "$(printf '%s\n' "${changed_files[@]}" | jq -R . | jq -sc 'map(select(length > 0))')" \
    --argjson sensitive "$(printf '%s\n' "${sensitive_files[@]}" | jq -R . | jq -sc 'map(select(length > 0))')" \
    --argjson forbidden "$(printf '%s\n' "${forbidden_files[@]}" | jq -R . | jq -sc 'map(select(length > 0))')" \
    --argjson affected "$(printf '%s\n' "${affected[@]}" | jq -R . | jq -sc 'map(select(length > 0))')" \
    '{ok: ($status == "fixed" and length > 0 and all(.[]; .ok)), status: $status, checks: .,
      lines_changed: $lines, changed_files: $changed, sensitive_files: $sensitive,
      forbidden_files: $forbidden, affected_envs: $affected}' "$checks" >"$CAPRI_OUT/verify.json"
  {
    echo "### capri · verificación"
    echo
    jq -r '"**\(if .ok then "✅ OK" else "❌ no pasó" end)** · \(.lines_changed) líneas · entornos: \(.affected_envs | join(", "))\n",
           (.checks[] | "- \(if .ok then "✅" else "❌" end) `\(.name)`: \(.detail)")' "$CAPRI_OUT/verify.json"
  } | summary
  exit 0
}

# Snapshot everything the agent did: edits, new files, even commits of its own.
git add -A
git diff --cached --binary "$patch_base" >"$CAPRI_OUT/changes.patch"

# The PR as a whole = previous commits on the branch + this patch.
mapfile -t changed_files < <({
  git diff --name-only "$verify_base" "$head_sha"
  git diff --cached --name-only "$patch_base"
} | awk 'NF && !seen[$0]++')
lines="$({
  git diff --numstat "$verify_base" "$head_sha"
  git diff --cached --numstat "$patch_base"
} | awk '{ a += ($1 == "-" ? 0 : $1); d += ($2 == "-" ? 0 : $2) } END { print a + d + 0 }')"

if [[ -z "$status" ]]; then
  check report false "el agente no dejó un reporte válido"
  finish
fi
if [[ "$status" != "fixed" ]]; then
  log "el agente terminó con status=$status; no hay nada que verificar"
  finish
fi

# --- scope -----------------------------------------------------------------------
if [[ -s "$CAPRI_OUT/changes.patch" ]]; then
  check diff true "${#changed_files[@]} archivos, $lines líneas"
else
  check diff false "el agente reportó fixed pero no cambió nada"
fi

mapfile -t forbidden_specs < <({ printf '%s\n' "${CAPRI_ALWAYS_FORBIDDEN[@]}"; jq -r '.paths.forbidden[]' "$CAPRI_CONFIG_JSON"; } | jq -R . | jq -s . | glob_pathspecs)
mapfile -t forbidden_files < <({
  git diff --name-only "$verify_base" "$head_sha" -- "${forbidden_specs[@]}"
  git diff --cached --name-only "$patch_base" -- "${forbidden_specs[@]}"
} | awk 'NF && !seen[$0]++')
if ((${#forbidden_files[@]} == 0)); then
  check forbidden_paths true "no toca rutas prohibidas"
else
  check forbidden_paths false "toca rutas prohibidas: ${forbidden_files[*]}"
fi

mapfile -t sensitive_specs < <(jq '.paths.sensitive' "$CAPRI_CONFIG_JSON" | glob_pathspecs)
if ((${#sensitive_specs[@]} > 0)); then
  mapfile -t sensitive_files < <({
    git diff --name-only "$verify_base" "$head_sha" -- "${sensitive_specs[@]}"
    git diff --cached --name-only "$patch_base" -- "${sensitive_specs[@]}"
  } | awk 'NF && !seen[$0]++')
fi

max_lines="$(cfg '.limits.max_changed_lines')"
if ((lines <= max_lines)); then
  check size true "$lines ≤ $max_lines líneas"
else
  check size false "$lines líneas supera el límite de $max_lines"
fi

# --- red / green -------------------------------------------------------------------
kind="$(jq -r '.kind // empty' "$report")"
if [[ "$(jq -r '.verify.require_repro' "$CAPRI_CONFIG_JSON")" == "true" && "$kind" == "bug" ]]; then
  repro="$(jq -r '.repro_command // empty' "$report")"
  mapfile -t test_files < <(jq -r '.test_files[]? | sub("^\\./"; "")' "$report")
  missing=()
  for f in "${test_files[@]}"; do
    printf '%s\n' "${changed_files[@]}" | grep -qxF "$f" || missing+=("$f")
  done

  if [[ -z "$repro" || ${#test_files[@]} -eq 0 ]]; then
    check repro false "es un bug, pero el reporte no trae repro_command y test_files"
  elif ((${#missing[@]} > 0)); then
    check repro false "test_files que no están en el cambio: ${missing[*]}"
  else
    excludes=()
    for f in "${test_files[@]}"; do excludes+=(":(exclude,literal)$f"); done
    git diff --cached --binary "$verify_base" -- . "${excludes[@]}" >"$CAPRI_OUT/fix-only.patch"
    if [[ ! -s "$CAPRI_OUT/fix-only.patch" ]]; then
      check repro false "no hay cambios fuera de los tests: nada que revertir"
    elif ! git apply -R "$CAPRI_OUT/fix-only.patch" 2>"$CAPRI_OUT/logs/apply-r.log"; then
      check repro false "no pude revertir el arreglo para la prueba en rojo" "$CAPRI_OUT/logs/apply-r.log"
    else
      red="$(run_cmd repro-red . "$repro")"
      if ! git apply "$CAPRI_OUT/fix-only.patch" 2>"$CAPRI_OUT/logs/apply.log" || ! git diff --quiet; then
        check repro false "el árbol no quedó igual después de la prueba en rojo (¿el test modifica archivos versionados?)" "$CAPRI_OUT/logs/apply.log"
        finish
      fi
      green="$(run_cmd repro-green . "$repro")"
      if [[ "$red" == 0 ]]; then
        check repro_red false "el test pasa incluso sin el arreglo: no reproduce el bug" "$CAPRI_OUT/logs/repro-red.log"
      else
        check repro_red true "sin el arreglo, el test falla (código $red)"
      fi
      if [[ "$green" == 0 ]]; then
        check repro_green true "con el arreglo, el test pasa"
      else
        check repro_green false "con el arreglo, el test sigue fallando (código $green)" "$CAPRI_OUT/logs/repro-green.log"
      fi
    fi
  fi
else
  check repro true "no requerido (kind=${kind:-?})"
fi

# --- lint and tests of every affected environment ----------------------------------
mapfile -t affected < <(printf '%s\n' "${changed_files[@]}" | affected_envs)
for name in "${affected[@]}"; do
  env="$(jq -c --arg n "$name" '.environments[] | select(.name == $n)' "$CAPRI_CONFIG_JSON")"
  path="$(jq -r .path <<<"$env")"
  lint="$(jq -r '.lint // empty' <<<"$env")"
  test_cmd="$(jq -r .test <<<"$env")"
  if [[ -n "$lint" ]]; then
    code="$(run_cmd "lint-$name" "$path" "$lint")"
    if [[ "$code" == 0 ]]; then check "lint:$name" true "\`$lint\`"; else check "lint:$name" false "\`$lint\` falló (código $code)" "$CAPRI_OUT/logs/lint-$name.log"; fi
  fi
  code="$(run_cmd "test-$name" "$path" "$test_cmd")"
  if [[ "$code" == 0 ]]; then check "test:$name" true "\`$test_cmd\`"; else check "test:$name" false "\`$test_cmd\` falló (código $code)" "$CAPRI_OUT/logs/test-$name.log"; fi
done

finish
