#!/usr/bin/env bash
# For the restore-hand*.sh suites: a site that can be killed and brought back, and what it has to be afterwards.
# Source after restore-lib.sh.
door() { jq -r ".$1" "$RS_STATE"; }
file() { echo "$SITE_ROOT/$(basename "$(door url)")"; }
work() { echo "$CONTENT/wpshq-restore-$(door work)"; }
there() { [[ -e $1 ]] && echo there || echo gone; }
snap() { rs snapshot "$SITE_ROOT" "$WORK/$1" | grep -vx '{}'; } # says what went wrong
files_differ() { local d; d=$(rs differs "$WORK/$1" "$WORK/$2"); jq -e . <<<"$d" >/dev/null 2>&1 || { echo "no comparison: $d"; return; }; jq -r '.[]' <<<"$d" | grep -v '^wp_[a-z_]*$\|^structure'; } # but for the tables
errors() { local q; for q in "$@"; do ask "$q" | jq -r '.error // "none"'; done | xargs; }
works() { mcp_rpc "$1" tools/list '{}' | jq -r 'if .result then "works" else "refused" end' 2>/dev/null || echo refused; }
mcp_rpc() { curl -s -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":$3}" "$MCP"; }
begins() { mcp_rpc "$OWN" tools/call "$(jq -cn --arg n "wpshq-restore-$(openssl rand -hex 16).php" --arg s "$(openssl rand -hex 32)" --argjson e "$(($(date +%s) + 3600))" --arg w "$1" '{name: "restore-begin", arguments: {name: $n, secret_sha256: $s, expires_at: $e, work: $w}}')" | jq -r '.result.structuredContent.code // "begun"'; }
agent_writes() { local t; t=$(connect admin admin 'An agent' -d scope=full -d 'toolsets[]=content'); mcp_rpc "$(jq -r .access_token <<<"$t")" tools/call '{"name":"create-post","arguments":{"title":"x"}}' | jq -r '.result.structuredContent.code // "done"'; }
dump() { "$DB_BASE/bin/$DB_CLIENT-dump" --no-defaults --socket="$DB_SOCK" -uroot "$1"; }

# A site with sign-ins of every kind, its backup, and a copy of it all: what a restore has to give, and to bring it back.
hand_backup() {
    # What other suites left: files no backup holds, and tables the dump of this site could not bring back in strict mode.
    drop_fixtures; rm -rf "${CONTENT:?}/cache" "${CONTENT:?}"/wpshq-kept-*
    rs_site
    AGENT=$(connect admin admin 'An agent' -d scope=full -d 'toolsets[]=site' | jq -r .access_token)
    read -r _ _ PASSWORD <<<"$(mint '')"
    wpe "update_option('cm_ai_similar_x', 5); update_option('wpshq_mcp_parked', ['x']); set_transient('cm_login_link_x', 1, 9999); global \$wpdb; \$wpdb->insert(\$wpdb->prefix . 'cm_ai_log', ['ability' => 'classic-monks/x', 'status' => 'approved', 'created_at' => '2026-01-01 00:00:00']);" >/dev/null
    check 'before: the sign-ins work' "$(works "$AGENT") $(works "$BK_TOKEN") $(code -u "admin:$PASSWORD" "$SITE/wp-json/wp/v2/users/me")" 'works works 200'
    rs backup "$WORK/b" >/dev/null || { echo 'FAIL no backup'; exit 1; }
    BACKED=$(date +%s); sleep 1.1; snap original; cp -a "$SITE_ROOT" "$WORK/site"; dump wp >"$WORK/wp.sql"
    # What has to be there after a restore by hand: the day of the backup without its sign-ins.
    load wp_was "$WORK/wp.sql"
    mariadb_sql wp_was -e "DELETE FROM wp_usermeta WHERE meta_key IN ('session_tokens', '_application_passwords', 'cm_mcp_scopes', 'cm_mcp_toolsets', 'cm_mcp_trusted', 'cm_mcp_operator', 'cm_mcp_namespaces'); DELETE FROM wp_cm_mcp_oauth_tokens;
        DELETE FROM wp_options WHERE option_name IN ('wpshq_mcp_parked', 'cm_ai_similar_x', '_transient_cm_login_link_x', '_transient_timeout_cm_login_link_x')"
}
# whole LABEL: the log of the tools grew while the backup was made, so of that table only the approvals.
tables_of() { mariadb_sql -N -B "$1" -e "SHOW TABLES LIKE 'wp\\_%'"; }
whole() { check "$1" "$(diff <(tables_of wp_was) <(tables_of wp))$(BUT=wp_cm_ai_log compare_db wp_was | grep -v ' tables$') $(sql "SELECT GROUP_CONCAT(DISTINCT status) FROM wp_cm_ai_log WHERE ability = 'classic-monks/x'")" ' expired'; }
dead() { rm -f "$WORK/cache"; chmod -R u+rwX "$SITE_ROOT"; find "$SITE_ROOT" -mindepth 1 -delete; mariadb_sql -e 'DROP DATABASE IF EXISTS wp; CREATE DATABASE wp CHARACTER SET utf8mb4'; }
revive() { dead; cp -a "$WORK/site/." "$SITE_ROOT/"; mariadb_sql wp <"$WORK/wp.sql"; }
# Somebody who came since the backup, with everything one can sign in with.
stranger() { wpe "\$u = wp_insert_user(['user_login' => 'cm_stranger', 'user_pass' => 'cm-pass', 'user_email' => 'cm_stranger@example.com', 'role' => 'administrator']); WP_Session_Tokens::get_instance(\$u)->create(time() + 9999); WP_Application_Passwords::create_new_application_password(\$u, ['name' => 'x']); global \$wpdb; \$wpdb->query(\"DELETE FROM {\$wpdb->usermeta} WHERE meta_key = 'session_tokens' AND user_id <> \$u\");" >/dev/null; }
hand_done() { revive; rs_clean; mariadb_sql -e 'DROP DATABASE IF EXISTS wp_was'; curl -s "$SITE/" >/dev/null; backup_done; }
