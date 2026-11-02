# shellcheck shell=bash
# Tool permissions for each task. Sourced by run-claude.sh and render-prompt.sh.
#
# These rules shape the agent's behaviour; they are not the security boundary.
# The boundary is the job itself: the agent job holds no write credentials, and
# everything that writes to GitHub runs later, in a separate job, from files.

CAPRI_READ_BASH=(cd ls pwd cat head tail wc find grep rg sort uniq
  "git status" "git diff" "git log" "git show" "git blame" "git ls-files" "git grep")
CAPRI_WRITE_BASH=(mkdir touch cp mv rm diff)

# Prints the shell command prefixes the agent may run for a task.
capri_bash_prefixes() {
  local task="$1"
  printf '%s\n' "${CAPRI_READ_BASH[@]}"
  if [[ "$task" == "fix" ]]; then
    printf '%s\n' "${CAPRI_WRITE_BASH[@]}"
    jq -r '.environments[] | (.allowed_bash[]?), (.lint // empty), .test' "$CAPRI_CONFIG_JSON"
  fi
}

# Prints the --allowedTools rules for a task, one per line.
capri_allowed_tools() {
  local task="$1" p
  printf '%s\n' Read Glob Grep Write Edit
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    printf 'Bash(%s)\nBash(%s *)\n' "$p" "$p"
  done < <(capri_bash_prefixes "$task" | awk '!seen[$0]++')
  jq -r --arg t "$task" '.[$t].extra_allowed_tools[]?' "$CAPRI_CONFIG_JSON"
}
