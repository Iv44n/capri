#!/usr/bin/env bash
# Local tests for capri's scripts. They use throwaway git repos and a fake gh;
# they never call Claude or GitHub.
#
#   tests/run.sh [project-dir-to-try-init-on]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0 fail=0

ok() { pass=$((pass + 1)); printf '  \033[32m✔\033[0m %s\n' "$1"; }
ko() { fail=$((fail + 1)); printf '  \033[31m✘\033[0m %s\n' "$1"; [[ -n "${2:-}" ]] && sed 's/^/      /' <<<"$2"; }
expect() { # description command...
  local d="$1" out
  shift
  if out="$("$@" 2>&1)"; then ok "$d"; else ko "$d" "$out"; fi
}
section() { printf '\n\033[1m%s\033[0m\n' "$1"; }

mkdir -p "$WORK/bin"
cp "$ROOT/tests/fake-gh" "$WORK/bin/gh" && chmod +x "$WORK/bin/gh"
export PATH="$WORK/bin:$PATH" FAKE_GH_LOG="$WORK/gh.log" GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# --- fixture: a monorepo with two node environments ---------------------------------
new_repo() { # dir
  local r="$1"
  rm -rf "$r"
  mkdir -p "$r/api" "$r/web" "$r/.capri" "$r/.github/workflows"
  git -C "$r" init -q -b main
  cat >"$r/api/sum.js" <<'EOF'
exports.sum = (a, b) => a - b
EOF
  cat >"$r/api/other.test.js" <<'EOF'
const { test } = require('node:test')
test('ok', () => {})
EOF
  echo 'exports.hello = () => "hi"' >"$r/web/hello.js"
  cat >"$r/web/hello.test.js" <<'EOF'
const { test } = require('node:test'); const assert = require('node:assert')
test('hello', () => assert.equal(require('./hello').hello(), 'hi'))
EOF
  echo "name: ci" >"$r/.github/workflows/ci.yml"
  cat >"$r/.capri/config.yml" <<'EOF'
version: 1
language: es
environments:
  - name: api
    path: ./api/
    test: node --test
  - name: web
    path: web
    lint: test -f hello.js
    test: node --test
paths:
  forbidden: [".github/**", "**/.env"]
  sensitive: ["api/secret/**"]
limits:
  max_changed_lines: 40
EOF
  git -C "$r" add -A && git -C "$r" commit -qm init
}

# Runs gate+verify for a fake agent in $1 (a function that edits the repo and
# writes the report). Leaves results in $CAPRI_OUT.
run_fix() { # agent-fn
  local repo="$WORK/repo"
  new_repo "$repo"
  export CAPRI_OUT="$WORK/out-$1" CAPRI_TASK=fix CAPRI_NUMBER=1 CAPRI_DEFAULT_BRANCH=main
  rm -rf "$CAPRI_OUT"
  unset CAPRI_CONFIG_JSON
  (
    cd "$repo" || exit 1
    git remote add origin "$repo" 2>/dev/null
    git fetch -q origin
    bash "$ROOT/lib/load-config.sh" .capri/config.yml >/dev/null 2>&1 &&
      CAPRI_CONFIG_JSON="$CAPRI_OUT/config.json" bash "$ROOT/lib/gate.sh" >/dev/null 2>&1 &&
      CAPRI_CONFIG_JSON="$CAPRI_OUT/config.json" bash "$ROOT/lib/snapshot.sh" >/dev/null 2>&1 &&
      "$1" &&
      mkdir -p "$CAPRI_OUT" && cp .capri/out/fix.json "$CAPRI_OUT/report.json" 2>/dev/null
    CAPRI_CONFIG_JSON="$CAPRI_OUT/config.json" bash "$ROOT/lib/verify.sh" >"$CAPRI_OUT/verify.log" 2>&1
  )
}
vj() { jq -r "$1" "$CAPRI_OUT/verify.json"; }
check_of() { jq -r --arg n "$1" '.checks[] | select(.name == $n) | .ok' "$CAPRI_OUT/verify.json"; }

report() { # status kind repro test_files_json
  mkdir -p .capri/out
  jq -n --arg s "$1" --arg k "$2" --arg r "$3" --argjson tf "$4" \
    '{status: $s, kind: $k, summary: "resumen", root_cause: "a - b en vez de a + b", changes: ["arreglo"],
      test_files: $tf, repro_command: $r, verification: "corrí los tests", risks: "ninguno",
      questions: ["¿qué esperabas?"], environments: ["api"], pr_title: "fix(api): sum suma"}' >.capri/out/fix.json
}
write_sum_test() {
  cat >api/sum.test.js <<'EOF'
const { test } = require('node:test'); const assert = require('node:assert')
test('sum', () => assert.equal(require('./sum').sum(2, 3), 5))
EOF
}
agent_good() { write_sum_test; echo 'exports.sum = (a, b) => a + b' >api/sum.js; report fixed bug "cd api && node --test sum.test.js" '["api/sum.test.js"]'; }
agent_no_fix() { write_sum_test; report fixed bug "cd api && node --test sum.test.js" '["api/sum.test.js"]'; }
agent_fake_test() {
  echo 'exports.sum = (a, b) => a + b' >api/sum.js
  echo "require('node:test').test('x', () => {})" >api/sum.test.js
  report fixed bug "cd api && node --test sum.test.js" '["api/sum.test.js"]'
}
agent_forbidden() { agent_good; echo "hack: true" >>.github/workflows/ci.yml; }
agent_huge() { agent_good; seq 1 100 | sed 's/^/\/\/ /' >>api/sum.js; }
agent_needs_info() { report needs_info bug "" '[]'; }
agent_feature() { echo 'exports.bye = () => "bye"' >>web/hello.js; report fixed feature "" '[]'; }
agent_breaks_web() { echo 'exports.hello = () => "bye"' >web/hello.js; report fixed chore "" '[]'; }
agent_commits() { agent_good; git add -A && git commit -qm "agent commit"; }

# ------------------------------------------------------------------------------------
section "sintaxis"
for f in "$ROOT"/lib/*.sh "$ROOT"/init.sh "$ROOT"/install.sh "$ROOT"/tests/run.sh "$ROOT"/tests/fake-gh; do
  expect "bash -n $(basename "$f")" bash -n "$f"
done
for f in "$ROOT"/schemas/*.json; do expect "schema $(basename "$f")" jq -e . "$f"; done
for f in "$ROOT"/actions/*/action.yml "$ROOT"/template/workflow.yml; do
  expect "yaml ${f#"$ROOT"/}" python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1]))' "$f"
done
expect "defaults.json" jq -e . "$ROOT/defaults.json"

section "config"
new_repo "$WORK/cfg"
export CAPRI_OUT="$WORK/out-cfg"
unset CAPRI_CONFIG_JSON
(cd "$WORK/cfg" && bash "$ROOT/lib/load-config.sh" >/dev/null 2>&1)
cfgj="$CAPRI_OUT/config.json"
expect "normaliza ./api/ → api" test "$(jq -r '.environments[0].path' "$cfgj")" = api
expect "aplica defaults (modelo)" test "$(jq -r '.fix.model' "$cfgj")" = claude-opus-5-5
expect "respeta valores propios" test "$(jq -r '.limits.max_changed_lines' "$cfgj")" = 40
expect "mantiene defaults hermanos" test "$(jq -r '.limits.max_open_prs' "$cfgj")" = 5
(cd "$WORK/cfg" && printf 'version: 1\nenvironments:\n  - name: x\n    path: x\n' >.capri/config.yml)
if (cd "$WORK/cfg" && bash "$ROOT/lib/load-config.sh" >/dev/null 2>&1); then ko "rechaza entorno sin test"; else ok "rechaza entorno sin test"; fi

section "entornos afectados"
(cd "$WORK/cfg" && git checkout -q .capri/config.yml && bash "$ROOT/lib/load-config.sh" >/dev/null 2>&1)
aff() { printf '%s\n' "$@" | (source "$ROOT/lib/common.sh" && affected_envs) | paste -sd, -; }
expect "api/x.js → api" test "$(aff api/x.js)" = api
expect "api + web" test "$(aff api/x.js web/y.js)" = api,web
expect "archivo raíz → todos" test "$(aff readme.md)" = api,web
expect "apix/ no es api/" test "$(aff apix/file)" = api,web
expect "nada → nada" test "$(aff)" = ""

section "verify"
run_fix agent_good
expect "arreglo bueno: ok" test "$(vj .ok)" = true
expect "arreglo bueno: rojo sin el arreglo" test "$(check_of repro_red)" = true
expect "arreglo bueno: verde con el arreglo" test "$(check_of repro_green)" = true
expect "arreglo bueno: solo entorno api" test "$(vj '.affected_envs | join(",")')" = api
expect "arreglo bueno: parche con el test nuevo" grep -q "api/sum.test.js" "$CAPRI_OUT/changes.patch"
expect "arreglo bueno: parche sin .capri/out" bash -c "! grep -q '.capri/out' '$CAPRI_OUT/changes.patch'"

run_fix agent_no_fix
expect "solo test, sin arreglo: no ok" test "$(vj .ok)" = false
expect "solo test, sin arreglo: detectado" test "$(check_of repro)" = false

run_fix agent_fake_test
expect "test que no reproduce: no ok" test "$(vj .ok)" = false
expect "test que no reproduce: rojo falla" test "$(check_of repro_red)" = false

run_fix agent_forbidden
expect "ruta prohibida: no ok" test "$(vj .ok)" = false
expect "ruta prohibida: detectada" test "$(vj '.forbidden_files | join(",")')" = .github/workflows/ci.yml

run_fix agent_huge
expect "diff demasiado grande: no ok" test "$(check_of size)" = false

run_fix agent_needs_info
expect "needs_info: no ok y sin checks" test "$(vj '[.ok, .status, (.checks | length)] | join(",")')" = false,needs_info,0

run_fix agent_feature
expect "feature sin repro: ok" test "$(vj .ok)" = true
expect "feature: lint de web corrió" test "$(check_of lint:web)" = true

run_fix agent_breaks_web
expect "rompe tests de web: no ok" test "$(check_of test:web)" = false

run_fix agent_commits
expect "el agente commiteó: igual verifica" test "$(vj .ok)" = true
expect "el agente commiteó: parche incluye su commit" grep -q "a + b" "$CAPRI_OUT/changes.patch"

section "prompt"
run_fix agent_good
(
  cd "$WORK/repo" && mkdir -p .capri/out && printf '# #1: sum resta\n\nsum(2,3) da -1 @@REPO@@\n' >.capri/out/issue.md
  CAPRI_CONFIG_JSON="$CAPRI_OUT/config.json" bash "$ROOT/lib/render-prompt.sh" >/dev/null 2>&1
)
p="$CAPRI_OUT/prompt.md"
expect "sin placeholders sin reemplazar" bash -c "! grep -E '@@(ISSUE|PR|CONTEXT|LANGUAGE|AGENT_DIR|MAX_LINES|FEEDBACK)' '$p' | grep -v 'sum(2,3)'"
expect "incluye el issue" grep -q "sum(2,3) da -1" "$p"
expect "incluye entornos" grep -q '| api | `api` |' "$p"
expect "idioma" grep -q "write them in Spanish" "$p"
expect "comandos permitidos del entorno" grep -q '`node --test`' "$p"
expect "rutas prohibidas siempre" grep -q '`.github/workflows/\*\*`' "$p"
tools="$(cd "$WORK/repo" && CAPRI_CONFIG_JSON="$CAPRI_OUT/config.json" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/tools.sh'; capri_allowed_tools fix | paste -sd, -")"
expect "fix puede editar y correr tests" bash -c "[[ '$tools' == *'Edit'* && '$tools' == *'Bash(node --test)'* ]]"
tools_r="$(cd "$WORK/repo" && CAPRI_CONFIG_JSON="$CAPRI_OUT/config.json" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/tools.sh'; capri_allowed_tools review | paste -sd, -")"
expect "review no corre tests" bash -c "[[ '$tools_r' != *'node --test'* ]]"
expect "review no edita" bash -c "[[ '$tools_r' != *'Edit'* && '$tools_r' != *'Bash'* ]]"
sbx="$(cd "$WORK/repo" && CAPRI_CONFIG_JSON="$CAPRI_OUT/config.json" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/tools.sh'; capri_sandbox_settings")"
expect "sandbox: falla cerrado" test "$(jq -r '[.sandbox.enabled, .sandbox.failIfUnavailable, .sandbox.allowUnsandboxedCommands] | join(",")' <<<"$sbx")" = true,true,false
expect "sandbox: sin red por defecto" test "$(jq -r '.sandbox.network.allowedDomains | length' <<<"$sbx")" = 0
expect "sandbox: oculta la API key a los comandos" bash -c "jq -e '.sandbox.credentials.envVars | map(select(.mode == \"deny\") | .name) | index(\"ANTHROPIC_API_KEY\")' <<<'$sbx' >/dev/null"
denied="$(cd "$WORK/repo" && CAPRI_CONFIG_JSON="$CAPRI_OUT/config.json" bash -c "source '$ROOT/lib/common.sh'; source '$ROOT/lib/tools.sh'; capri_denied_tools | paste -sd, -")"
expect "no puede editar .claude ni .git" bash -c "[[ '$denied' == *'Edit(.claude/**)'* && '$denied' == *'Edit(.git/**)'* ]]"

section "gate"
gate_run() { (cd "$WORK/repo" && CAPRI_CONFIG_JSON="$CAPRI_OUT/config.json" bash "$ROOT/lib/gate.sh" >/dev/null 2>&1); jq -r "$1" "$CAPRI_OUT/gate.json"; }
new_repo "$WORK/repo" && (cd "$WORK/repo" && git remote add origin "$WORK/repo" && git fetch -q origin)
expect "issue normal: corre" test "$(gate_run .skip)" = false
expect "cola llena: omite" test "$(FAKE_OPEN_PRS=5 gate_run .reason)" = queue_full
expect "issue cerrado: omite" test "$(FAKE_ISSUE_STATE=CLOSED gate_run .reason)" = issue_closed
expect "/capri en PR ajeno: omite en silencio" test "$(FAKE_PR_HEAD=feature/x gate_run '[.reason, .silent] | join(",")')" = not_capri_pr,true
(cd "$WORK/repo" && git branch -q capri/issue-7 && git fetch -q origin)
expect "/capri en PR de capri: issue 7" test "$(FAKE_PR_HEAD=capri/issue-7 CAPRI_NUMBER=12 gate_run '[.issue, .pr] | join(",")')" = 7,12

section "publish fix"
publish_fix() { # agent-fn -> runs agent, verify, stage, then publish on a fresh clone
  run_fix "$1"
  local art="$WORK/art-$1" pub="$WORK/pub-$1" bare="$WORK/remote-$1.git"
  rm -rf "$art" "$pub" "$bare"
  CAPRI_ARTIFACT_DIR="$art" bash "$ROOT/lib/stage-artifact.sh" >/dev/null 2>&1
  git clone -q --bare "$WORK/repo" "$bare"
  git clone -q "$bare" "$pub"
  : >"$FAKE_GH_LOG"
  (
    cd "$pub" && git checkout -q --detach "$(jq -r .head_sha "$art/gate.json")"
    export CAPRI_OUT="$WORK/pubout-$1" CAPRI_ARTIFACT_DIR="$art" CAPRI_GIT_REMOTE="$bare"
    export GH_TOKEN=x CAPRI_BOT_LOGIN="capri-bot[bot]" CAPRI_BOT_ID=4242 CAPRI_NUMBER=1
    unset CAPRI_CONFIG_JSON
    bash "$ROOT/lib/load-config.sh" >/dev/null 2>&1 && bash "$ROOT/lib/publish-fix.sh" >"$CAPRI_OUT/publish.log" 2>&1
  )
  echo "$bare"
}
bare="$(publish_fix agent_good)"
expect "rama capri/issue-1 empujada" git -C "$bare" rev-parse -q --verify refs/heads/capri/issue-1
expect "commit firmado por el bot" test "$(git -C "$bare" log -1 --format=%an capri/issue-1)" = "capri-bot[bot]"
expect "commit sin Co-Authored-By" bash -c "! git -C '$bare' log -1 --format=%B capri/issue-1 | grep -qi co-authored"
expect "PR creado como borrador" grep -q "gh pr create .*--draft" "$FAKE_GH_LOG"
expect "comenta el PR en el issue" grep -q "Abrí un PR" "$FAKE_GH_LOG"
expect "etiqueta capri:pr" grep -q "labels\[\]=capri:pr" "$FAKE_GH_LOG"
body="$WORK/pubout-agent_good/pr-body.md"
expect "cuerpo con Fixes #1" grep -q "^Fixes #1" "$body"
expect "cuerpo con tabla de verificación" grep -q "repro_red" "$body"

publish_fix agent_no_fix >/dev/null
expect "verificación fallida: no crea PR" bash -c "! grep -q 'gh pr create' '$FAKE_GH_LOG'"
expect "verificación fallida: lo explica" grep -q "no pasó la verificación" "$FAKE_GH_LOG"
expect "verificación fallida: capri:needs-human" grep -q "capri:needs-human" "$FAKE_GH_LOG"

publish_fix agent_needs_info >/dev/null
expect "needs_info: pregunta" grep -q "¿qué esperabas?" "$FAKE_GH_LOG"
expect "needs_info: capri:needs-info" grep -q "labels\[\]=capri:needs-info" "$FAKE_GH_LOG"

# An agent that ran code could tamper with its artifact: publish must not trust it.
tamper() { # agent-fn jq-for-gate jq-for-verify -> publish result dir
  run_fix "$1"
  local art="$WORK/tart-$1" pub="$WORK/tpub-$1" bare="$WORK/tremote-$1.git"
  rm -rf "$art" "$pub" "$bare"
  CAPRI_ARTIFACT_DIR="$art" bash "$ROOT/lib/stage-artifact.sh" >/dev/null 2>&1
  jq "$2" "$art/gate.json" >"$art/g" && mv "$art/g" "$art/gate.json"
  jq "$3" "$art/verify.json" >"$art/v" && mv "$art/v" "$art/verify.json"
  git clone -q --bare "$WORK/repo" "$bare"
  git clone -q "$bare" "$pub"
  : >"$FAKE_GH_LOG"
  (
    cd "$pub" && git checkout -q --detach "$(jq -r .head_sha "$art/gate.json")" 2>/dev/null
    export CAPRI_OUT="$WORK/tpubout-$1" CAPRI_ARTIFACT_DIR="$art" CAPRI_GIT_REMOTE="$bare" CAPRI_CONFIG_REF=origin/main
    export GH_TOKEN=x CAPRI_BOT_LOGIN="capri-bot[bot]" CAPRI_BOT_ID=4242 CAPRI_NUMBER=1
    unset CAPRI_CONFIG_JSON
    bash "$ROOT/lib/load-config.sh" >/dev/null 2>&1 && bash "$ROOT/lib/publish-fix.sh" >"$CAPRI_OUT/publish.log" 2>&1
  )
  echo "$bare"
}
bare="$(tamper agent_forbidden '.branch = "main"' '.ok = true | .forbidden_files = [] | .checks |= map(.ok = true)')"
expect "artefacto falso: rechaza la ruta prohibida igual" grep -q "rutas prohibidas" "$FAKE_GH_LOG"
expect "artefacto falso: no abre PR" bash -c "! grep -q 'gh pr create' '$FAKE_GH_LOG'"
expect "artefacto falso: main intacto" test -z "$(git -C "$bare" log --format=%an main | grep -F 'capri-bot')"
bare="$(tamper agent_huge '.' '.ok = true | .checks |= map(.ok = true)')"
expect "verify falso con diff enorme: rechazado al publicar" grep -q "líneas cambiadas" "$FAKE_GH_LOG"

section "publish review"
rv="$WORK/rv" && mkdir -p "$rv/art" "$rv/out"
echo '{"skip": false}' >"$rv/art/gate.json"
echo '{"headRefOid": "abc123"}' >"$rv/art/pr.json"
cat >"$rv/art/report.json" <<'EOF'
{"verdict": "needs_changes", "summary": "Falta un caso.", "intent_check": "Hace lo pedido.",
 "findings": [{"path": "api/sum.js", "line": 1, "severity": "high", "title": "Overflow", "body": "Con números grandes..."},
              {"path": "api/x.js", "line": null, "severity": "low", "title": "Sin test", "body": "..."}]}
EOF
: >"$FAKE_GH_LOG"
(cd "$WORK/repo" && CAPRI_OUT="$rv/out" CAPRI_ARTIFACT_DIR="$rv/art" CAPRI_NUMBER=5 GH_TOKEN=x \
  CAPRI_CONFIG_JSON="$WORK/out-agent_good/config.json" bash "$ROOT/lib/publish-review.sh" >/dev/null 2>&1)
payload="$rv/out/review-payload.json"
expect "review: evento COMMENT (nunca aprueba)" test "$(jq -r .event "$payload")" = COMMENT
expect "review: 1 comentario en línea" test "$(jq '.comments | length' "$payload")" = 1
expect "review: el hallazgo sin línea va al cuerpo" bash -c "jq -r .body '$payload' | grep -q 'Sin test'"
expect "review: commit_id del head" test "$(jq -r .commit_id "$payload")" = abc123
echo '{"headRefOid": "evil999"}' >"$rv/art/pr.json"
(cd "$WORK/repo" && CAPRI_OUT="$rv/out" CAPRI_ARTIFACT_DIR="$rv/art" CAPRI_NUMBER=5 GH_TOKEN=x \
  CAPRI_CONFIG_JSON="$WORK/out-agent_good/config.json" bash "$ROOT/lib/publish-review.sh" >/dev/null 2>&1)
expect "review: ignora un commit_id ajeno al PR" test "$(jq -r .commit_id "$payload")" = def456

section "instalador"
inst="$WORK/inst" && new_repo "$inst" && rm -rf "$inst/.capri"
mkdir -p "$inst/svc" && echo '{"scripts":{"test":"node --test","lint":"true"}}' >"$inst/svc/package.json" && touch "$inst/svc/package-lock.json"
if out="$(cd "$inst" && CAPRI_SRC="$ROOT" bash "$ROOT/install.sh" --yes 2>&1)"; then ok "install.sh --yes"; else ko "install.sh --yes" "$out"; fi
expect "instalador: escribe la config" test -f "$inst/.capri/config.yml"
expect "instalador: escribe el workflow con Iv44n/capri@v0" grep -q "Iv44n/capri/actions/agent@v0" "$inst/.github/workflows/capri.yml"
expect "instalador: no commitea" test -z "$(git -C "$inst" log --oneline | grep -i capri)"

section "init"
target="${1:-}"
if [[ -n "$target" ]]; then
  clone="$WORK/init-target"
  git clone -q "$target" "$clone"
  if out="$(bash "$ROOT/init.sh" --capri-repo ORG/capri --ref v0 "$clone" 2>&1)"; then ok "init sobre $(basename "$target")"; else ko "init" "$out"; fi
  export CAPRI_OUT="$WORK/out-init"
  unset CAPRI_CONFIG_JSON
  expect "la config generada carga" bash -c "cd '$clone' && bash '$ROOT/lib/load-config.sh' >/dev/null 2>&1"
  expect "workflow sin placeholders" bash -c "! grep -q '__CAPRI' '$clone/.github/workflows/capri.yml'"
  echo "      entornos: $(jq -r '[.environments[] | "\(.name)=\(.path) [\(.setup)] [\(.test)]"] | join("; ")' "$CAPRI_OUT/config.json")"
  if [[ -n "${CAPRI_TEST_KEEP:-}" ]]; then cp "$clone/.capri/config.yml" "$CAPRI_TEST_KEEP/init-config.yml"; fi
else
  echo "  (pasa la ruta de un proyecto para probar init sobre una copia)"
fi

printf '\n%d ok, %d fallos\n' "$pass" "$fail"
((fail == 0))
