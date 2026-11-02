#!/usr/bin/env bash
# Copies what the publish job needs into $RUNNER_TEMP/capri-artifact.
source "$(dirname "$0")/common.sh"

dest="${CAPRI_ARTIFACT_DIR:-${RUNNER_TEMP:-/tmp}/capri-artifact}"
mkdir -p "$dest/logs"
for f in gate.json report.json verify.json metrics.json changes.patch pr.json prompt.md claude-exit; do
  if [[ -f "$CAPRI_OUT/$f" ]]; then cp "$CAPRI_OUT/$f" "$dest/"; fi
done
cp "$CAPRI_OUT"/logs/*.log "$dest/logs/" 2>/dev/null || true
log "artefacto: $(cd "$dest" && find . -type f | sort | tr '\n' ' ')"
