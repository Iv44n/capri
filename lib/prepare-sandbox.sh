#!/usr/bin/env bash
# Makes the Claude Code sandbox (bubblewrap + socat) work on the runner.
source "$(dirname "$0")/common.sh"

[[ "$(jq -r '.fix.sandbox.enabled' "$CAPRI_CONFIG_JSON")" == "false" ]] && { warn "sandbox desactivado por config"; exit 0; }

if ! command -v bwrap >/dev/null 2>&1 || ! command -v socat >/dev/null 2>&1; then
  sudo apt-get update -qq >&2
  sudo apt-get install -y -qq bubblewrap socat >&2
fi
# Ubuntu 24.04 restricts unprivileged user namespaces through AppArmor, and
# bubblewrap needs them.
if [[ -f /proc/sys/kernel/apparmor_restrict_unprivileged_userns ]]; then
  sudo sysctl -q -w kernel.apparmor_restrict_unprivileged_userns=0
fi
bwrap --ro-bind / / --dev /dev --proc /proc --unshare-net true ||
  die "bubblewrap no funciona en este runner: no puedo aislar al agente"
log "sandbox listo ($(bwrap --version))"
