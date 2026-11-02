#!/usr/bin/env bash
# Runs Claude Code headless on $CAPRI_OUT/prompt.md. The report comes back as
# structured output (--json-schema), so the agent never writes capri's files.
# Never fails the step because of the agent: the publish job decides what to do
# from the files left behind.
#
# Env: CAPRI_TASK, ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN
source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/tools.sh"

task="${CAPRI_TASK:?}"
[[ -z "${ANTHROPIC_API_KEY:-}" ]] && unset ANTHROPIC_API_KEY
[[ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]] && unset CLAUDE_CODE_OAUTH_TOKEN
if [[ -z "${ANTHROPIC_API_KEY:-}" && -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]]; then
  die "falta el secret ANTHROPIC_API_KEY (o CLAUDE_CODE_OAUTH_TOKEN)"
fi

model="$(cfg ".$task.model")"
effort="$(cfg ".$task.effort")"
budget="$(cfg ".$task.max_budget_usd")"
minutes="$(cfg ".$task.timeout_minutes")"

args=(-p
  --model "$model"
  --output-format json
  --no-session-persistence
  --permission-prompts none
  --json-schema "$(jq -c . "$CAPRI_ROOT/schemas/$task.json")")
[[ -n "$effort" ]] && args+=(--effort "$effort")
[[ -n "$budget" ]] && args+=(--max-budget-usd "$budget")

if [[ "$task" == "fix" ]]; then
  args+=(--permission-mode acceptEdits
    --allowedTools "$(capri_allowed_tools fix | paste -sd, -)"
    --disallowedTools "$(capri_denied_tools | paste -sd, -)")
  if [[ "$(jq -r '.fix.sandbox.enabled' "$CAPRI_CONFIG_JSON")" != "false" ]]; then
    capri_sandbox_settings >"$CAPRI_OUT/sandbox-settings.json"
    # Invalid settings are silently ignored in -p mode: check them first and fail closed.
    probe="$(mktemp -d)"
    mkdir -p "$probe/.claude" && cp "$CAPRI_OUT/sandbox-settings.json" "$probe/.claude/settings.json"
    if (cd "$probe" && timeout 60 claude doctor 2>&1) | grep -q "Invalid settings"; then
      die "la configuración del sandbox no es válida para esta versión de Claude Code"
    fi
    rm -rf "$probe"
    args+=(--settings "$CAPRI_OUT/sandbox-settings.json")
    export CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1
    sandbox="on (red: $(jq -r '.sandbox.network.allowedDomains | if length == 0 then "ninguna" else join(", ") end' "$CAPRI_OUT/sandbox-settings.json"))"
  else
    warn "sandbox desactivado por config: los comandos del agente corren sin aislamiento"
    sandbox="OFF"
  fi
else
  # Read-only reviewer: no shell, no writes, repo-level Claude settings ignored.
  args+=(--restricted --strict-mcp-config --tools "Read,Glob,Grep")
  sandbox="n/a (sin shell)"
fi

log "claude: tarea=$task modelo=$model effort=${effort:-default} presupuesto=\$${budget:-∞} timeout=${minutes}m sandbox=$sandbox"
group "permisos del agente"
printf '%s\n' "${args[@]}" | grep -vE '^\{' >&2
endgroup

export DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
set +e
timeout --kill-after=60 "${minutes:-30}m" claude "${args[@]}" <"$CAPRI_OUT/prompt.md" \
  >"$CAPRI_OUT/claude.json" 2>"$CAPRI_OUT/logs/claude.stderr.log"
code=$?
set -e
echo "$code" >"$CAPRI_OUT/claude-exit"
if ((code == 124)); then warn "claude superó el timeout de ${minutes}m"; fi
if ((code != 0)); then
  warn "claude terminó con código $code"
  tail -n 30 "$CAPRI_OUT/logs/claude.stderr.log" >&2
fi

jq --arg code "$code" '{cost_usd: (.total_cost_usd // null), turns: (.num_turns // null), duration_ms: (.duration_ms // null),
     is_error: (.is_error // null), subtype: (.subtype // null), exit_code: ($code | tonumber),
     result: ((.result // "") | tostring | .[0:3000])}' \
  "$CAPRI_OUT/claude.json" >"$CAPRI_OUT/metrics.json" 2>/dev/null ||
  jq -n --arg code "$code" '{exit_code: ($code | tonumber)}' >"$CAPRI_OUT/metrics.json"

if jq -e '.structured_output | type == "object"' "$CAPRI_OUT/claude.json" >/dev/null 2>&1; then
  jq '.structured_output' "$CAPRI_OUT/claude.json" >"$CAPRI_OUT/report.json"
  log "reporte: $(jq -c '{status, kind, verdict, bot_fixable} | with_entries(select(.value != null))' "$CAPRI_OUT/report.json")"
else
  warn "el agente no devolvió un reporte estructurado"
fi

{
  echo "### capri · $task"
  echo
  jq -r '"- Costo: $\(.cost_usd // "?") · turnos: \(.turns // "?") · \((.duration_ms // 0) / 1000 | floor)s · salida: \(.exit_code) · sandbox: '"$sandbox"'"' "$CAPRI_OUT/metrics.json"
  if [[ -f "$CAPRI_OUT/report.json" ]]; then
    echo
    echo '```json'
    jq . "$CAPRI_OUT/report.json"
    echo '```'
  fi
} | summary
