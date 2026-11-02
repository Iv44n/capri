#!/usr/bin/env bash
# Installs Claude Code on the runner.
source "$(dirname "$0")/common.sh"

version="$(cfg '.claude_code.version')"
npm install -g --no-audit --no-fund "@anthropic-ai/claude-code@${version:-latest}" >&2
log "claude $(claude --version)"
