#!/usr/bin/env bash
# Runs Claude Code headless on $CAPRI_OUT/prompt.md and collects the report.
# Never fails the step because of the agent: the publish job decides what to do
# from the files it leaves behind.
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
allowed="$(capri_allowed_tools "$task" | paste -sd, -)"

args=(-p
  --model "$model"
  --output-format json
  --no-session-persistence
  --permission-mode acceptEdits
  --permission-prompts none
  --allowedTools "$allowed"
  --disallowedTools "WebFetch,WebSearch")
[[ -n "$effort" ]] && args+=(--effort "$effort")
[[ -n "$budget" ]] && args+=(--max-budget-usd "$budget")

log "claude: tarea=$task modelo=$model effort=${effort:-default} presupuesto=\$${budget:-∞} timeout=${minutes}m"
group "permisos del agente"
tr ',' '\n' <<<"$allowed" >&2
endgroup

export DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
set +e
timeout --kill-after=60 "${minutes:-30}m" claude "${args[@]}" <"$CAPRI_OUT/prompt.md" \
  >"$CAPRI_OUT/claude.json" 2>"$CAPRI_OUT/logs/claude.stderr.log"
code=$?
set -e
echo "$code" >"$CAPRI_OUT/claude-exit"
((code == 124)) && warn "claude superó el timeout de ${minutes}m"
((code != 0)) && warn "claude terminó con código $code" && tail -n 30 "$CAPRI_OUT/logs/claude.stderr.log" >&2

jq '{cost_usd: (.total_cost_usd // null), turns: (.num_turns // null), duration_ms: (.duration_ms // null),
     is_error: (.is_error // null), subtype: (.subtype // null), result: ((.result // "") | tostring | .[0:3000])}' \
  "$CAPRI_OUT/claude.json" >"$CAPRI_OUT/metrics.json" 2>/dev/null || echo '{}' >"$CAPRI_OUT/metrics.json"
jq --arg code "$code" '. + {exit_code: ($code | tonumber)}' "$CAPRI_OUT/metrics.json" >"$CAPRI_OUT/metrics.tmp" &&
  mv "$CAPRI_OUT/metrics.tmp" "$CAPRI_OUT/metrics.json"

report="$CAPRI_AGENT_DIR/$task.json"
if [[ -f "$report" ]] && jq -e 'type == "object"' "$report" >/dev/null 2>&1; then
  cp "$report" "$CAPRI_OUT/report.json"
  log "reporte: $(jq -c '{status, kind, verdict, bot_fixable} | with_entries(select(.value != null))' "$report")"
else
  warn "el agente no dejó un reporte válido en $report"
fi

{
  echo "### capri · $task"
  echo
  jq -r '"- Costo: $\(.cost_usd // "?") · turnos: \(.turns // "?") · \((.duration_ms // 0) / 1000 | floor)s · salida: \(.exit_code)"' "$CAPRI_OUT/metrics.json"
  if [[ -f "$CAPRI_OUT/report.json" ]]; then
    echo
    echo '```json'
    jq . "$CAPRI_OUT/report.json"
    echo '```'
  fi
} | summary
