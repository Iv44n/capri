#!/usr/bin/env bash
# Tells the person who asked that capri picked the task up.
#
# Env: GH_TOKEN (bot), GITHUB_REPOSITORY, CAPRI_NUMBER
source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/github.sh"

number="${CAPRI_NUMBER:?}"
ensure_labels
add_labels "$number" capri:working
printf '👀 %s %s\n' "$(t ack)" "$(run_url)" >"$CAPRI_OUT/comment.md"
comment "$number" "$CAPRI_OUT/comment.md"
