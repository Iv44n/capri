#!/usr/bin/env bash
# capri init: prepares a project to work with capri.
#
#   ./init.sh [--capri-repo OWNER/capri] [--ref v0] [--force] <project-dir>
#
# Writes, inside the project:
#   .capri/config.yml            environments detected from the code (edit it)
#   .github/workflows/capri.yml  the jobs that call capri's actions
# It never touches anything else, never commits and never talks to GitHub.
set -euo pipefail

CAPRI_ROOT="$(cd "$(dirname "$0")" && pwd)"
capri_repo="${CAPRI_REPO:-}"
capri_ref="${CAPRI_REF:-v0}"
force=0
project=""

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
while (($#)); do
  case "$1" in
    --capri-repo) capri_repo="$2"; shift 2 ;;
    --ref) capri_ref="$2"; shift 2 ;;
    --force) force=1; shift ;;
    -h | --help) usage ;;
    -*) echo "opción desconocida: $1" >&2; usage 1 ;;
    *) project="$1"; shift ;;
  esac
done
[[ -n "$project" ]] || usage 1
project="$(cd "$project" && pwd)"

if [[ -z "$capri_repo" ]]; then
  url="$(git -C "$CAPRI_ROOT" remote get-url origin 2>/dev/null || true)"
  capri_repo="$(sed -E 's#^(https://[^/]+/|git@[^:]+:)##; s#\.git$##' <<<"$url")"
fi
[[ "$capri_repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
  { echo "indica el repo de capri con --capri-repo OWNER/capri" >&2; exit 1; }

default_branch="$(git -C "$project" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"
default_branch="${default_branch:-main}"

q() { jq -Rn --arg s "$1" '$s'; } # YAML-safe double-quoted string

# --- detection -----------------------------------------------------------------------
# Prints one YAML environment block for a directory, or nothing.
detect_env() { # rel-path
  local rel="$1" dir="$project/$1" name pm="" node="" bun="" setup="" lint="" test="" instructions="" allowed=()
  name="$( [[ "$rel" == "." ]] && basename "$project" || basename "$rel")"

  for f in CLAUDE.md .claude/CLAUDE.md AGENTS.md; do
    if [[ -f "$dir/$f" ]]; then
      instructions="$([[ "$rel" == "." ]] && echo "$f" || echo "$rel/$f")"
      break
    fi
  done

  if [[ -f "$dir/package.json" ]]; then
    local pkg="$dir/package.json" pm_field run
    pm_field="$(jq -r '.packageManager // empty' "$pkg")"
    if [[ -f "$dir/pnpm-lock.yaml" || "$pm_field" == pnpm@* ]]; then pm=pnpm
    elif [[ -f "$dir/bun.lock" || -f "$dir/bun.lockb" || "$pm_field" == bun@* ]]; then pm=bun
    elif [[ -f "$dir/yarn.lock" || "$pm_field" == yarn@* ]]; then pm=yarn
    else pm=npm; fi

    node="$(cat "$dir/.nvmrc" "$dir/.node-version" 2>/dev/null | head -n1 | tr -d 'v[:space:]' || true)"
    [[ -z "$node" ]] && node="$(jq -r '.engines.node // empty' "$pkg" | grep -oE '[0-9]+' | head -n1 || true)"
    [[ -z "$node" ]] && node="lts/*"

    case "$pm" in
      pnpm)
        setup="npm install -g pnpm@${pm_field#pnpm@} && pnpm install --frozen-lockfile"
        [[ "$pm_field" == pnpm@* ]] || setup="npm install -g pnpm && pnpm install --frozen-lockfile"
        allowed=(pnpm node) ;;
      bun)
        bun="${pm_field#bun@}"; [[ "$pm_field" == bun@* ]] || bun="latest"
        setup="bun install --frozen-lockfile"
        allowed=(bun bunx node) ;;
      yarn) setup="corepack enable && yarn install --immutable"; allowed=(yarn node) ;;
      npm) setup="npm ci"; allowed=(npm npx node) ;;
    esac
    run="$([[ "$pm" == npm ]] && echo "npm run" || echo "$pm run")"
    jq -e '.scripts.lint' "$pkg" >/dev/null && lint="$run lint"
    jq -e '.scripts.test' "$pkg" >/dev/null && test="$run test"
  elif [[ -f "$dir/pyproject.toml" || -f "$dir/requirements.txt" ]]; then
    if [[ -f "$dir/uv.lock" ]]; then setup="pip install uv && uv sync"; test="uv run pytest"; allowed=(uv python pytest)
    elif [[ -f "$dir/poetry.lock" ]]; then setup="pip install poetry && poetry install"; test="poetry run pytest"; allowed=(poetry python pytest)
    elif [[ -f "$dir/requirements.txt" ]]; then setup="pip install -r requirements.txt"; test="pytest"; allowed=(python pytest pip)
    else setup="pip install -e ."; test="pytest"; allowed=(python pytest pip); fi
    grep -qs ruff "$dir/pyproject.toml" && lint="ruff check ." && allowed+=(ruff)
    pm=python
  elif [[ -f "$dir/go.mod" ]]; then
    setup="go mod download"; lint="go vet ./..."; test="go test ./..."; allowed=(go); pm=go
  elif [[ -f "$dir/composer.json" ]]; then
    setup="composer install --no-interaction --prefer-dist"
    if jq -e '.scripts.test' "$dir/composer.json" >/dev/null; then test="composer test"; else test="vendor/bin/phpunit"; fi
    allowed=(php composer vendor/bin/phpunit); pm=php
  else
    return 0
  fi

  echo "  - name: $(q "$name")"
  echo "    path: $(q "$rel")"
  [[ -n "$instructions" ]] && echo "    instructions: $(q "$instructions")"
  echo "    runtime:"
  case "$pm" in
    python) echo "      python: \"3.12\"" ;;
    go) echo "      go: $(q "$(awk '/^go /{print $2; exit}' "$dir/go.mod")")" ;;
    php) echo "      php: \"8.3\"" ;;
    *)
      echo "      node: $(q "$node")"
      [[ -n "$bun" ]] && echo "      bun: $(q "$bun")"
      ;;
  esac
  echo "    setup: $(q "$setup")"
  if [[ -n "$lint" ]]; then echo "    lint: $(q "$lint")"; else echo "    # lint: \"...\"   # opcional"; fi
  if [[ -n "$test" ]]; then echo "    test: $(q "$test")"; else echo "    test: \"\"   # OBLIGATORIO: comando que corre los tests"; fi
  echo "    allowed_bash: [$(printf '%s\n' "${allowed[@]}" | jq -R . | paste -sd, - | sed 's/,/, /g')]"
  echo
}

envs_yaml=""
if [[ -f "$project/package.json" || -f "$project/pyproject.toml" || -f "$project/go.mod" || -f "$project/composer.json" || -f "$project/requirements.txt" ]]; then
  envs_yaml="$(detect_env .)"
else
  while IFS= read -r d; do
    envs_yaml+="$(detect_env "$d")"$'\n'
  done < <(cd "$project" && find . -mindepth 1 -maxdepth 1 -type d ! -name '.*' ! -name node_modules ! -name vendor ! -name dist | sed 's#^\./##' | sort)
fi
[[ -n "${envs_yaml//[[:space:]]/}" ]] || { echo "no detecté ningún entorno (package.json, pyproject.toml, go.mod, composer.json)" >&2; exit 1; }

# --- write files -----------------------------------------------------------------------
write() { # path content-file
  local dest="$project/$1"
  if [[ -e "$dest" && $force -eq 0 ]]; then
    echo "  = $1 ya existe (usa --force para sobrescribir)"
    return
  fi
  mkdir -p "$(dirname "$dest")"
  cp "$2" "$dest"
  echo "  + $1"
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat >"$tmp/config.yml" <<EOF
# capri: configuración de este proyecto. Referencia completa: https://github.com/$capri_repo#configuración
version: 1

# Idioma de los PRs, comentarios y revisiones que escribe capri (es, en...).
language: es

# Un entorno por cada parte del repo con su propio stack. capri corre el setup,
# el lint y los tests del entorno que toca cada cambio.
environments:
$envs_yaml
paths:
  # capri nunca modifica estas rutas (además de .github/workflows/** y .capri/**).
  forbidden:
    - ".github/**"
    - ".capri/**"
    - "**/.env"
    - "**/.env.*"
    - "**/*.pem"
    - "**/*.key"
  # Puede tocarlas, pero el PR se marca con capri:sensitive para revisarlo con cuidado.
  sensitive: []

fix:
  model: claude-opus-5-5
  effort: high
  max_budget_usd: 5        # tope de gasto por intento
  timeout_minutes: 45
  draft: true              # los PRs de capri se abren como borrador

review:
  enabled: true
  model: claude-opus-5-5
  max_budget_usd: 2
  max_findings: 8

triage:
  enabled: true
  model: claude-opus-5-5
  effort: medium
  max_budget_usd: 1
  auto_fix: false          # true: si está seguro, se pone capri:fix él mismo
  allowed_labels: [bug, enhancement, question, documentation]

limits:
  max_open_prs: 5          # no abre más PRs de los que el equipo puede revisar
  max_changed_lines: 600
  stale_days: 21

verify:
  require_repro: true      # un bug necesita un test que falle sin el arreglo
EOF

sed -e "s#__CAPRI_REPO__#$capri_repo#g" -e "s#__CAPRI_REF__#$capri_ref#g" -e "s#__DEFAULT_BRANCH__#$default_branch#g" \
  "$CAPRI_ROOT/template/workflow.yml" >"$tmp/workflow.yml"

echo "capri init → $project (capri: $capri_repo@$capri_ref, rama: $default_branch)"
write .capri/config.yml "$tmp/config.yml"
write .github/workflows/capri.yml "$tmp/workflow.yml"

cat <<EOF

Siguiente:
  1. Revisa .capri/config.yml: comandos de setup/lint/test, rutas prohibidas y sensibles.
  2. Sigue docs/adopcion.md de capri: GitHub App del bot, secrets y protección de rama.
  3. Commitea los dos archivos en una rama y abre un PR.
EOF
