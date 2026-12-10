#!/usr/bin/env bash
# Folder password (HTTP Basic Auth in front of WordPress, issue #38): Authorization carries the folder password,
# X-CM-Authorization the app's credential. router.php plays the host's folder password while .cm-folder-password exists.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/oauth-lib.sh"

FLAG="$SITE_ROOT/.cm-folder-password"
# Like many security plugins, resolve the user before core reports Application Password errors (90). Without this,
# core's REST server resolves it later (cookie check, 100) and a refused password only looks signed out.
EARLY="$SITE_ROOT/wp-content/mu-plugins/cm-ci-early-auth.php"
mkdir -p "${EARLY%/*}"
echo '<?php add_filter( "rest_authentication_errors", function ( $r ) { is_user_logged_in(); return $r; }, 0 );' >"$EARLY"
trap 'rm -f "$FLAG" "$EARLY" "${OAUTH_JARS[@]}"; [[ -n ${FAM:-} ]] && revoke_grant "$FAM"; revoke "$MCP_UUID"; revoke "$PLAIN_UUID"' EXIT

ME="$SITE/wp-json/wp/v2/users/me"
PING='{"jsonrpc":"2.0","id":1,"method":"ping"}'
B64=$(printf %s "$AUTH" | base64 -w0)
PB64=$(printf %s "$PLAIN" | base64 -w0)
WB64=$(printf %s "$LOGIN:wrongwrongwrongwrongwrong" | base64 -w0)

# No folder password: existing behaviour. The grant is made here, the consent form can't take a folder password.
check 'no folder: Authorization app pass on /wp/v2'   "$(code -u "$PLAIN" "$ME")" 200
check 'no folder: X-CM fallback on MCP'               "$(curl -sk -H "X-CM-Authorization: Basic $B64" -H 'Content-Type: application/json' -d "$PING" "$MCP")" '~"result"'
check 'no folder: anonymous /wp/v2/users/me'          "$(code "$ME")" 401
TOK=$(connect "${CM_ADMIN_USER:-admin}" "${CM_ADMIN_PASS:-admin}" 'Folder password test')
AT=$(jq -r .access_token <<<"$TOK"); FAM=$(jq -r .family <<<"$TOK")
check 'no folder: Bearer on MCP'                      "$(brpc "$AT" ping)" '~"result"'

touch "$FLAG"
F=(-u staging:staging)
check 'folder: refused without the folder password'   "$(code -u "$PLAIN" "$ME")" 401
check 'folder: challenge is the folder realm'         "$(curl -sk -o /dev/null -D - "$ME" | tr -d '\r' | grep -i '^WWW-Authenticate')" 'WWW-Authenticate: Basic realm="staging"'
# Without X-CM-Authorization core takes the folder credentials as an Application Password (today, unchanged).
check 'folder only: folder creds not an app password' "$(curl -sk "${F[@]}" "$ME")" '~"code":"invalid_username"'
check 'folder only: status 401'                       "$(code "${F[@]}" "$ME")" 401
# Calls the app makes signed out carry only the folder password: core refuses them the same way (unchanged, see report).
printf 'INFO folder only: REST index %s, OAuth register %s\n' "$(code "${F[@]}" "$SITE/wp-json/")" "$(code "${F[@]}" -H 'Content-Type: application/json' -d '{"client_name":"x","redirect_uris":["http://127.0.0.1/cb"]}' "$OA/register")"

# OAuth bearer in X-CM-Authorization: MCP route only.
check 'X-CM Bearer works on MCP'                      "$(curl -sk "${F[@]}" -H "X-CM-Authorization: Bearer $AT" -H 'Content-Type: application/json' -d "$PING" "$MCP")" '~"result"'
check 'X-CM Bearer refused on /wp/v2'                 "$(code "${F[@]}" -H "X-CM-Authorization: Bearer $AT" "$ME")" 401
check 'X-CM Bearer refused via query smuggling'       "$(code "${F[@]}" -H "X-CM-Authorization: Bearer $AT" "$ME?x=/classic-monks/v1/mcp")" 401
check 'X-CM Bearer expired/wrong: 401 invalid_token'  "$(curl -sk -o /dev/null -D - "${F[@]}" -H "X-CM-Authorization: Bearer cmat_$(openssl rand -hex 32)" -H 'Content-Type: application/json' -d "$PING" "$MCP")" '~error="invalid_token"'

# Application Passwords in X-CM-Authorization: any REST route; MCP passwords stay confined.
check 'X-CM MCP pass works on MCP'                    "$(curl -sk "${F[@]}" -H "X-CM-Authorization: Basic $B64" -H 'Content-Type: application/json' -d "$PING" "$MCP")" '~"result"'
check 'X-CM MCP pass 403 on /wp/v2'                   "$(code "${F[@]}" -H "X-CM-Authorization: Basic $B64" "$ME")" 403
check 'X-CM plain pass works on /wp/v2/users/me'      "$(curl -sk "${F[@]}" -H "X-CM-Authorization: Basic $PB64" "$ME")" "~\"slug\":\"$LOGIN\""
check 'X-CM plain pass via ?rest_route='              "$(code "${F[@]}" -H "X-CM-Authorization: Basic $PB64" "$SITE/?rest_route=/wp/v2/users/me")" 200
check 'X-CM plain pass cannot use MCP'                "$(code "${F[@]}" -H "X-CM-Authorization: Basic $PB64" -H 'Content-Type: application/json' -d "$PING" "$MCP")" 401

# Wrong X-CM-Authorization fails like a wrong Authorization, and never falls back to the folder credentials.
check 'X-CM wrong pass: incorrect_password'           "$(curl -sk "${F[@]}" -H "X-CM-Authorization: Basic $WB64" "$ME")" '~"code":"incorrect_password"'
check 'X-CM wrong pass: 401'                          "$(code "${F[@]}" -H "X-CM-Authorization: Basic $WB64" "$ME")" 401
check 'X-CM wrong pass on MCP: 401'                   "$(code "${F[@]}" -H "X-CM-Authorization: Basic $WB64" -H 'Content-Type: application/json' -d "$PING" "$MCP")" 401
check 'X-CM malformed: anonymous, no folder fallback' "$(curl -sk "${F[@]}" -H 'X-CM-Authorization: Basic !!!' "$ME")" '~"code":"rest_not_logged_in"'
check 'X-CM unknown scheme: anonymous'                "$(curl -sk "${F[@]}" -H 'X-CM-Authorization: Token abc' "$ME")" '~"code":"rest_not_logged_in"'

# Outside REST the header signs no one in.
check 'X-CM does not open wp-admin'                   "$(code "${F[@]}" -H "X-CM-Authorization: Basic $PB64" "$SITE/wp-admin/")" 302
check 'X-CM sets no auth cookie'                      "$(curl -sk -o /dev/null -D - "${F[@]}" -H "X-CM-Authorization: Basic $PB64" "$ME" | grep -ci '^set-cookie: wordpress_logged_in')" 0

rm -f "$FLAG"
check 'folder off: Authorization app pass on /wp/v2'  "$(code -u "$PLAIN" "$ME")" 200
check 'no folder: X-CM wins over a valid Authorization' "$(code -u "$PLAIN" -H "X-CM-Authorization: Basic $WB64" "$ME")" 401
done_checks
