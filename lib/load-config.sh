#!/usr/bin/env bash
# Reads the project's capri config, merges it over the defaults, validates it
# and writes $CAPRI_CONFIG_JSON. Prints runtime versions as step outputs.
#
# Usage: load-config.sh [config-path]
# Env:   CAPRI_CONFIG_REF  read the config from this git ref instead of the
#                          working tree (used when the checkout is untrusted,
#                          e.g. a PR head).
source "$(dirname "$0")/common.sh"

src="${1:-.capri/config.yml}"
user_yaml="$CAPRI_OUT/config.user.yml"

if [[ -n "${CAPRI_CONFIG_REF:-}" ]] && git show "${CAPRI_CONFIG_REF}:${src}" >"$user_yaml" 2>/dev/null; then
  log "config leída de $CAPRI_CONFIG_REF"
else
  [[ -n "${CAPRI_CONFIG_REF:-}" ]] && warn "no pude leer $src de $CAPRI_CONFIG_REF; uso la del checkout"
  [[ -f "$src" ]] || die "no encontré $src (¿falta correr capri init?)"
  cp "$src" "$user_yaml"
fi

yaml_to_json "$user_yaml" | jq 'if . == null then {} else . end' >"$CAPRI_OUT/config.user.json" ||
  die "$src no es YAML válido"

jq -s '
  (.[0] * .[1])
  | .environments |= map(
      .path = ((.path // ".") | tostring | sub("^\\./"; "") | sub("/+$"; "") | if . == "" then "." else . end)
      | .runtime = (.runtime // {})
      | .allowed_bash = (.allowed_bash // [])
    )
' "$CAPRI_ROOT/defaults.json" "$CAPRI_OUT/config.user.json" >"$CAPRI_CONFIG_JSON"

errors="$(jq -r '
  def err(cond; msg): if cond then msg else empty end;
  err((.environments | length) == 0; "environments está vacío: define al menos un entorno"),
  (.environments | to_entries[] | .key as $i | .value |
    err((.name | type) != "string" or .name == ""; "environments[\($i)].name es obligatorio"),
    err((.test | type) != "string" or .test == ""; "environments[\($i)].test es obligatorio (comando de tests)")),
  err(([.environments[].name] | length) != ([.environments[].name] | unique | length); "hay nombres de entorno repetidos"),
  err((.language | type) != "string"; "language debe ser un texto (es, en...)")
' "$CAPRI_CONFIG_JSON")"
if [[ -n "$errors" ]]; then
  while IFS= read -r e; do printf '::error::capri config: %s\n' "$e" >&2; done <<<"$errors"
  exit 1
fi

# First version declared for each runtime across environments.
for rt in node bun python go php; do
  v="$(jq -r --arg rt "$rt" '[.environments[].runtime[$rt] // empty | tostring] | first // empty' "$CAPRI_CONFIG_JSON")"
  set_output "$rt" "$v"
done

set_env CAPRI_CONFIG_JSON "$CAPRI_CONFIG_JSON"
log "config cargada: $(jq -r '[.environments[] | "\(.name) (\(.path))"] | join(", ")' "$CAPRI_CONFIG_JSON")"
