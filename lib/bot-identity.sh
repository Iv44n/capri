#!/usr/bin/env bash
# Resolves the bot's token and git identity for the publish side.
# Prefers the GitHub App token; falls back to a machine-user token.
#
# Env: APP_TOKEN, APP_SLUG (from actions/create-github-app-token) or BOT_TOKEN
source "$(dirname "$0")/common.sh"

if [[ -n "${APP_TOKEN:-}" ]]; then
  token="$APP_TOKEN"
  login="${APP_SLUG:?}[bot]"
  id="$(GH_TOKEN="$token" gh api "users/${APP_SLUG}%5Bbot%5D" --jq .id)"
elif [[ -n "${BOT_TOKEN:-}" ]]; then
  token="$BOT_TOKEN"
  read -r login id < <(GH_TOKEN="$token" gh api user --jq '"\(.login) \(.id)"')
else
  die "falta la identidad del bot: configura la variable CAPRI_APP_CLIENT_ID y el secret CAPRI_APP_PRIVATE_KEY (o el secret CAPRI_BOT_TOKEN)"
fi

echo "::add-mask::$token"
set_env GH_TOKEN "$token"
set_env CAPRI_BOT_LOGIN "$login"
set_env CAPRI_BOT_ID "$id"
log "actuando como $login"
