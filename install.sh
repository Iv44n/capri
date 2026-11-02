#!/usr/bin/env bash
# capri installer. Run it from the root of the project you want to set up:
#
#   curl -fsSL https://iv44n.github.io/capri/install.sh | bash
#   curl -fsSL https://iv44n.github.io/capri/install.sh | bash -s -- --ref v0 --yes
#
# Options:
#   --ref REF        capri version to use (default: v0)
#   --repo O/R       where capri lives (default: Iv44n/capri)
#   --yes            don't ask: only write the files (no secrets, no PR)
#   --force          overwrite existing capri files
#
# It writes .capri/config.yml and .github/workflows/capri.yml, then (if you
# agree at each step, and gh is logged in) creates the bot's GitHub App,
# stores the secrets, creates the labels and opens a PR. Nothing is sent to
# any server other than GitHub.

# Everything lives in main so a partial download never runs half a script.
main() {
  set -euo pipefail

  local capri_repo="${CAPRI_REPO:-Iv44n/capri}" ref="${CAPRI_REF:-v0}" yes=0 force=""
  while (($#)); do
    case "$1" in
      --ref) ref="$2"; shift 2 ;;
      --repo) capri_repo="$2"; shift 2 ;;
      --yes) yes=1; shift ;;
      --force) force="--force"; shift ;;
      -h | --help) sed -n '2,19p' "${BASH_SOURCE[0]:-/dev/null}" 2>/dev/null | sed 's/^# \{0,1\}//'; return 0 ;;
      *) die "opción desconocida: $1" ;;
    esac
  done

  bold "capri · instalador ($capri_repo@$ref)"

  # --- requirements ------------------------------------------------------------------
  for cmd in git curl tar jq; do
    command -v "$cmd" >/dev/null 2>&1 || die "falta '$cmd'. Instálalo (p. ej. 'brew install $cmd' o 'sudo apt install $cmd') y vuelve a correr el instalador."
  done
  local root
  root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "corre el instalador dentro del repositorio del proyecto"
  cd "$root"

  local interactive=0
  if ((yes == 0)) && : </dev/tty 2>/dev/null; then interactive=1; fi
  local has_gh=0 slug=""
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    has_gh=1
    slug="$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)"
  fi
  [[ -n "$slug" ]] || slug="$(git remote get-url origin 2>/dev/null | sed -E 's#^(https://[^/]+/|git@[^:]+:)##; s#\.git$##' || true)"
  info "proyecto: $root${slug:+ ($slug)}"

  # --- 1. files ----------------------------------------------------------------------
  step "1/5 Archivos de capri"
  local src tmp=""
  if [[ -n "${CAPRI_SRC:-}" ]]; then
    src="$CAPRI_SRC" # local checkout, for development
  else
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL "https://github.com/$capri_repo/archive/$ref.tar.gz" | tar -xz -C "$tmp" --strip-components=1 ||
      die "no pude descargar $capri_repo@$ref (¿el repo es público y el tag existe?)"
    src="$tmp"
  fi
  bash "$src/init.sh" --capri-repo "$capri_repo" --ref "$ref" $force "$root" | sed -n '/^  [+=]/p'

  echo
  info "Entornos detectados (edita .capri/config.yml si algo no cuadra):"
  sed -n '/^environments:/,/^paths:/p' .capri/config.yml | grep -E '^\s+(- name|path|setup|lint|test):' | sed 's/^/    /'

  if ((interactive == 0)); then
    finish_manual "$slug"
    return 0
  fi
  pause "Revisa .capri/config.yml (setup, lint, test, rutas prohibidas) y pulsa Enter para seguir"

  if ((has_gh == 0)) || [[ -z "$slug" ]]; then
    warn "gh no está instalado o no tiene sesión ('gh auth login'): termino aquí."
    finish_manual "$slug"
    return 0
  fi

  # --- 2. bot identity ---------------------------------------------------------------
  step "2/5 Identidad del bot (GitHub App)"
  if confirm "¿Configuro ahora la GitHub App del bot?"; then
    local owner="${slug%%/*}" owner_type app_name url
    owner_type="$(gh api "users/$owner" --jq .type 2>/dev/null || echo User)"
    app_name="capri-$(tr '[:upper:]' '[:lower:]' <<<"$owner")"
    local params="name=$app_name&description=Agente%20de%20IA%20del%20equipo%20(capri)&url=https://github.com/$capri_repo"
    params+="&public=false&webhook_active=false&contents=write&issues=write&pull_requests=write&metadata=read"
    if [[ "$owner_type" == "Organization" ]]; then
      url="https://github.com/organizations/$owner/settings/apps/new?$params"
    else
      url="https://github.com/settings/apps/new?$params"
    fi

    if confirm "¿Ya tienes una GitHub App para capri en $owner?" n; then
      :
    else
      info "Abre este enlace: el formulario ya trae nombre y permisos (Contents, Issues y Pull requests: write)."
      echo "    $url"
      open_url "$url"
      info "Pulsa 'Create GitHub App'. En la página de la app:"
      info "  · copia el Client ID"
      info "  · 'Generate a private key' (descarga un .pem)"
      info "  · 'Install App' → instálala en $slug"
      pause "Cuando la tengas creada e instalada, pulsa Enter"
    fi

    local client_id pem
    client_id="$(ask "Client ID de la app (empieza por Iv...)")"
    pem="$(ask "Ruta del archivo .pem descargado")"
    pem="${pem/#\~/$HOME}"
    [[ -f "$pem" ]] || die "no encuentro $pem"
    gh variable set CAPRI_APP_CLIENT_ID --repo "$slug" --body "$client_id" >/dev/null
    gh secret set CAPRI_APP_PRIVATE_KEY --repo "$slug" <"$pem" >/dev/null
    ok "guardados CAPRI_APP_CLIENT_ID (variable) y CAPRI_APP_PRIVATE_KEY (secret) en $slug"
    info "Ya puedes borrar el .pem de tu disco: GitHub guarda una copia cifrada."
  fi

  # --- 3. Claude ---------------------------------------------------------------------
  step "3/5 Acceso a Claude"
  if confirm "¿Guardo la API key de Anthropic como secret ANTHROPIC_API_KEY?"; then
    info "Recomendado: un workspace 'capri' en Claude Console con su propia key y límite de gasto."
    local key
    key="$(ask_secret "API key (no se mostrará)")"
    [[ "$key" == sk-ant-* ]] || warn "no parece una API key de Anthropic (sk-ant-...); la guardo igual"
    printf '%s' "$key" | gh secret set ANTHROPIC_API_KEY --repo "$slug" >/dev/null
    unset key
    ok "guardado ANTHROPIC_API_KEY en $slug"
  fi

  # --- 4. labels ---------------------------------------------------------------------
  step "4/5 Etiquetas"
  if confirm "¿Creo las etiquetas capri:* en $slug?"; then
    local entry name color desc
    while IFS='|' read -r name color desc; do
      gh label create "$name" --repo "$slug" --color "$color" --description "$desc" --force >/dev/null && ok "$name"
    done < <(bash -c 'source "$1/lib/common.sh" >/dev/null 2>&1; printf "%s\n" "${CAPRI_LABELS[@]}"' _ "$src")
  fi

  # --- 5. PR -------------------------------------------------------------------------
  step "5/5 Pull request"
  if confirm "¿Creo la rama capri/setup, commiteo los dos archivos y abro un PR?"; then
    git switch -c capri/setup 2>/dev/null || git switch capri/setup
    git add .capri/config.yml .github/workflows/capri.yml
    git commit -q -m "chore: configurar capri" -m "Agentes de IA para issues, revisiones y triage. Configuración en .capri/config.yml."
    if ! git push -q -u origin capri/setup; then
      warn "no pude hacer push. Si el error menciona 'workflow', ejecuta: gh auth refresh -s workflow"
      return 1
    fi
    local pr_url
    pr_url="$(gh pr create --repo "$slug" --head capri/setup --title "chore: configurar capri" --body "$(pr_body "$capri_repo" "$ref")")"
    ok "PR abierto: $pr_url"
    info "El job 'check' corre en ese PR: si pasa, los comandos de tu config funcionan en CI."
  fi

  echo
  bold "Listo."
  info "Después del merge: protege la rama principal (1 aprobación + check 'check')."
  info "Primera prueba: crea un issue con un bug pequeño y ponle la etiqueta capri:fix."
  info "Guía completa: https://github.com/$capri_repo/blob/main/docs/adopcion.md"
}

# --- helpers -----------------------------------------------------------------------------
bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }
step() { printf '\n\033[1;35m▸ %s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
ok() { printf '  \033[32m✔\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*" >&2; }
die() { printf '\n\033[31mcapri: %s\033[0m\n' "$*" >&2; exit 1; }

# The script itself arrives on stdin (curl | bash), so answers come from the terminal.
confirm() { # question [default y|n]
  local d="${2:-y}" a hint="[S/n]"
  [[ "$d" == n ]] && hint="[s/N]"
  read -r -p "  $1 $hint " a </dev/tty || a=""
  a="${a:-$d}"
  [[ "$a" =~ ^[sSyY] ]]
}
ask() { local a; read -r -p "  $1: " a </dev/tty; printf '%s' "$a"; }
ask_secret() { local a; read -r -s -p "  $1: " a </dev/tty; echo >/dev/tty; printf '%s' "$a"; }
pause() { read -r -p "  $1 " _ </dev/tty || true; }
open_url() {
  if command -v xdg-open >/dev/null 2>&1; then xdg-open "$1" >/dev/null 2>&1 &
  elif command -v open >/dev/null 2>&1; then open "$1" >/dev/null 2>&1; fi
}

finish_manual() {
  echo
  bold "Archivos listos. Para terminar:"
  info "1. Crea la GitHub App del bot y guarda CAPRI_APP_CLIENT_ID (variable) y CAPRI_APP_PRIVATE_KEY (secret)."
  info "2. Guarda ANTHROPIC_API_KEY como secret del repo${1:+ $1}."
  info "3. Commitea .capri/config.yml y .github/workflows/capri.yml en una rama y abre un PR."
  info "Guía: https://github.com/${CAPRI_REPO:-Iv44n/capri}/blob/main/docs/adopcion.md"
  info "Con gh instalado y una terminal interactiva, el instalador hace todo esto por ti."
}

pr_body() {
  cat <<EOF
Configura [capri]($(printf 'https://github.com/%s' "$1")) ($2): agentes de IA que trabajan en este repo como un integrante más.

- \`.capri/config.yml\`: entornos (setup, lint, tests), rutas prohibidas y sensibles, modelos y límites.
- \`.github/workflows/capri.yml\`: CI (\`check\`), \`fix\` con la etiqueta \`capri:fix\`, \`review\` de cada PR, \`triage\` de issues nuevos y limpieza diaria.

El job \`check\` de este PR comprueba que los comandos de la config funcionan en CI.
EOF
}

main "$@"
