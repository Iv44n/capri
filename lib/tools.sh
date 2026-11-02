# shellcheck shell=bash
# Tool permissions for each task. Sourced by run-claude.sh and render-prompt.sh.
#
# review and triage run with `--restricted` and only Read/Glob/Grep: no shell,
# no writes, and the repository's own Claude settings (hooks, MCP) are ignored.
#
# fix needs a shell to run tests, and running tests means running code, so the
# allowlist below shapes behaviour but isn't the boundary. The boundary is the
# Claude Code sandbox (bubblewrap): no network, writes only inside the working
# tree, and credentials removed from the commands' environment.

# Command prefixes without options that can run other programs.
CAPRI_FIX_BASH=(cd ls pwd cat head tail wc grep mkdir touch cp mv rm
  "git status" "git diff" "git log" "git show" "git blame" "git ls-files")

# Paths the agent may never edit with its file tools.
CAPRI_DENY_EDIT=(".claude/**" ".git/**" ".capri/**" ".github/**" ".mcp.json")

# Prints the shell command prefixes the agent may run for a task.
capri_bash_prefixes() {
  [[ "$1" == "fix" ]] || return 0
  printf '%s\n' "${CAPRI_FIX_BASH[@]}"
  jq -r '.environments[] | (.allowed_bash[]?), (.lint // empty), .test' "$CAPRI_CONFIG_JSON"
}

# Prints the --allowedTools rules for a task, one per line.
capri_allowed_tools() {
  local task="$1" p
  printf '%s\n' Read Glob Grep
  [[ "$task" == "fix" ]] || return 0
  printf '%s\n' Edit Write
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    printf 'Bash(%s)\nBash(%s *)\n' "$p" "$p"
  done < <(capri_bash_prefixes "$task" | awk '!seen[$0]++')
  jq -r '.fix.extra_allowed_tools[]?' "$CAPRI_CONFIG_JSON"
}

# Prints the --disallowedTools rules for a task, one per line.
capri_denied_tools() {
  printf '%s\n' WebFetch WebSearch
  local p
  for p in "${CAPRI_DENY_EDIT[@]}"; do printf 'Edit(%s)\n' "$p"; done
}

# Prints the --settings JSON for the fix sandbox.
capri_sandbox_settings() {
  jq -c '{
    sandbox: {
      enabled: true,
      failIfUnavailable: true,
      allowUnsandboxedCommands: false,
      network: {allowedDomains: (.fix.sandbox.allowed_domains // [])},
      credentials: {envVars: [
        "ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN", "GH_TOKEN", "GITHUB_TOKEN",
        "ACTIONS_RUNTIME_TOKEN", "ACTIONS_ID_TOKEN_REQUEST_TOKEN"
      ] | map({name: ., mode: "deny"})}
    }
  }' "$CAPRI_CONFIG_JSON"
}
