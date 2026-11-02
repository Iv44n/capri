#!/usr/bin/env bash
# Run after the environment setup and before the agent. If the setup changed
# tracked files (some installs rewrite lockfiles or generated code), commit
# those changes locally so they don't end up in the agent's patch.
source "$(dirname "$0")/common.sh"

gate="$CAPRI_OUT/gate.json"
patch_base="$(jq -r .head_sha "$gate")"

if [[ -n "$(git status --porcelain)" ]]; then
  warn "el setup modificó archivos del repo; los aparto del parche del agente:"
  git status --porcelain >&2
  git add -A
  git -c user.name=capri -c user.email=capri@localhost commit -q --no-verify -m "capri: setup snapshot"
  patch_base="$(git rev-parse HEAD)"
fi

jq --arg pb "$patch_base" '. + {patch_base: $pb}' "$gate" >"$gate.tmp" && mv "$gate.tmp" "$gate"
