# shellcheck shell=bash
# Shared helpers for capri scripts. Source it, don't execute it.
set -euo pipefail

CAPRI_ROOT="${CAPRI_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CAPRI_OUT="${CAPRI_OUT:-${RUNNER_TEMP:-/tmp}/capri}"
CAPRI_CONFIG_JSON="${CAPRI_CONFIG_JSON:-$CAPRI_OUT/config.json}"
# Directory inside the working tree where the agent reads context and writes its
# report. It is excluded from git so it never ends up in a diff.
CAPRI_AGENT_DIR="${CAPRI_AGENT_DIR:-.capri/out}"
mkdir -p "$CAPRI_OUT" "$CAPRI_OUT/logs"

# Paths the bot may never change, whatever the project config says.
CAPRI_ALWAYS_FORBIDDEN=(".github/workflows/**" ".capri/**")

CAPRI_LABELS=(
  "capri:fix|5319e7|Pide a capri que resuelva este issue"
  "capri:working|fbca04|capri está trabajando en esto"
  "capri:pr|0e8a16|PR abierto por capri"
  "capri:sensitive|d93f0b|Toca rutas sensibles: revisar con cuidado"
  "capri:needs-human|b60205|capri no pudo resolverlo: necesita a una persona"
  "capri:needs-info|c5def5|capri necesita más información"
  "capri:candidate|bfdadc|El triage cree que capri puede resolverlo"
)

log() { printf '[capri] %s\n' "$*" >&2; }
warn() { printf '::warning::capri: %s\n' "$*" >&2; }
die() { printf '::error::capri: %s\n' "$*" >&2; exit 1; }
group() { printf '::group::%s\n' "$*" >&2; }
endgroup() { printf '::endgroup::\n' >&2; }

# cfg '.fix.model' -> value or empty string
cfg() { jq -r "$1 // empty" "$CAPRI_CONFIG_JSON"; }
cfg_json() { jq -c "$1" "$CAPRI_CONFIG_JSON"; }

set_output() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"; fi
}
set_env() {
  if [[ -n "${GITHUB_ENV:-}" ]]; then printf '%s=%s\n' "$1" "$2" >>"$GITHUB_ENV"; fi
  export "$1=$2"
}
summary() {
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then cat >>"$GITHUB_STEP_SUMMARY"; else cat >/dev/null; fi
}

run_url() {
  printf '%s/%s/actions/runs/%s' "${GITHUB_SERVER_URL:-https://github.com}" "${GITHUB_REPOSITORY:-}" "${GITHUB_RUN_ID:-0}"
}

language_name() {
  case "${1:-es}" in
    es) echo "Spanish" ;;
    en) echo "English" ;;
    pt) echo "Portuguese" ;;
    *) echo "$1" ;;
  esac
}

yaml_to_json() {
  if command -v yq >/dev/null 2>&1 && yq --version 2>&1 | grep -qi mikefarah; then
    yq -o=json '.' "$1"
  elif python3 -c 'import yaml' >/dev/null 2>&1; then
    python3 -c 'import json,sys,yaml; json.dump(yaml.safe_load(open(sys.argv[1])), sys.stdout)' "$1"
  else
    die "se necesita yq (mikefarah) o python3 con PyYAML para leer $1"
  fi
}

# Environments as JSON lines: {"name":..,"path":..,...}
envs_jsonl() { jq -c '.environments[]' "$CAPRI_CONFIG_JSON"; }

# Print the names of the environments affected by the files given on stdin.
# A file belongs to the environment whose path is its longest matching prefix;
# files outside every environment mark all environments as affected.
affected_envs() {
  jq -R -s -r --slurpfile cfg "$CAPRI_CONFIG_JSON" '
    ($cfg[0].environments) as $envs
    | split("\n") | map(select(length > 0)) as $files
    | if ($files | length) == 0 then [] else
        [ $files[] as $f
          | ([ $envs[] | . as $e | select($e.path == "." or ($f | startswith($e.path + "/"))) ]
             | sort_by(.path | length) | last) as $match
          | if $match == null then ($envs[] | .name) else $match.name end ]
      end
    | unique | .[]'
}

# git pathspecs for a JSON array of globs (as read from the config).
glob_pathspecs() { jq -r '.[] | ":(glob)" + .'; }

# Strings for comments the bot writes itself. Agent-written text already comes
# in the configured language.
t() {
  local lang key
  lang="$(cfg '.language')"
  key="$1"
  if [[ "$lang" == "en" ]]; then
    case "$key" in
      ack) echo "On it. Follow the progress here:" ;;
      queue_full) echo "I have too many open PRs waiting for review. Add the label again once some are merged or closed." ;;
      crashed) echo "Something failed before I could finish. Logs:" ;;
      needs_info) echo "I need more information before I can work on this:" ;;
      cannot_fix) echo "I couldn't solve this one, it needs a person:" ;;
      verify_failed) echo "I prepared a change, but it didn't pass verification, so I didn't open a PR." ;;
      pr_opened) echo "I opened a PR for this issue:" ;;
      pr_updated) echo "I updated the PR with a new commit:" ;;
      retry) echo "Answer here and add the \`capri:fix\` label again (or comment \`/capri\` on the PR) to retry." ;;
      summary) echo "Summary" ;;
      root_cause) echo "Root cause" ;;
      changes) echo "Changes" ;;
      verification) echo "Verification" ;;
      risks) echo "Risks / what to review" ;;
      sensitive) echo "This PR touches sensitive paths:" ;;
      check) echo "Check" ;;
      result) echo "Result" ;;
      cost) echo "Cost" ;;
      review_title) echo "capri review" ;;
      no_findings) echo "No findings." ;;
      triage_title) echo "capri triage" ;;
      duplicate) echo "Possible duplicate of" ;;
      missing) echo "Missing information" ;;
      fixable_yes) echo "I think I can solve this. Add the \`capri:fix\` label if you want me to." ;;
      fixable_no) echo "I don't think I can solve this one on my own." ;;
      stale) echo "Closing this PR: no activity for" ;;
      days) echo "days. Add \`capri:fix\` to the issue again to retry." ;;
      turns) echo "turns" ;;
      *) echo "$key" ;;
    esac
  else
    case "$key" in
      ack) echo "Estoy en ello. Sigue el progreso aquí:" ;;
      queue_full) echo "Tengo demasiados PRs abiertos esperando revisión. Vuelve a poner la etiqueta cuando se mergeen o cierren algunos." ;;
      crashed) echo "Algo falló antes de que pudiera terminar. Logs:" ;;
      needs_info) echo "Necesito más información antes de trabajar en esto:" ;;
      cannot_fix) echo "No pude resolver este, necesita a una persona:" ;;
      verify_failed) echo "Preparé un cambio, pero no pasó la verificación, así que no abrí PR." ;;
      pr_opened) echo "Abrí un PR para este issue:" ;;
      pr_updated) echo "Actualicé el PR con un commit nuevo:" ;;
      retry) echo "Responde aquí y vuelve a poner la etiqueta \`capri:fix\` (o comenta \`/capri\` en el PR) para reintentar." ;;
      summary) echo "Resumen" ;;
      root_cause) echo "Causa raíz" ;;
      changes) echo "Cambios" ;;
      verification) echo "Verificación" ;;
      risks) echo "Riesgos / qué revisar" ;;
      sensitive) echo "Este PR toca rutas sensibles:" ;;
      check) echo "Chequeo" ;;
      result) echo "Resultado" ;;
      cost) echo "Costo" ;;
      review_title) echo "Revisión de capri" ;;
      no_findings) echo "Sin observaciones." ;;
      triage_title) echo "Triage de capri" ;;
      duplicate) echo "Posible duplicado de" ;;
      missing) echo "Falta información" ;;
      fixable_yes) echo "Creo que puedo resolverlo. Pon la etiqueta \`capri:fix\` si quieres que lo haga." ;;
      fixable_no) echo "No creo que pueda resolverlo por mi cuenta." ;;
      stale) echo "Cierro este PR: lleva sin actividad" ;;
      days) echo "días. Vuelve a poner \`capri:fix\` en el issue para reintentar." ;;
      turns) echo "turnos" ;;
      *) echo "$key" ;;
    esac
  fi
}
