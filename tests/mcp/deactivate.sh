#!/usr/bin/env bash
# R-11: while the plugin is deactivated its MCP passwords work nowhere (parked); reactivating brings every
# connection back, settings and OAuth tokens included. Other app passwords are left alone.
# WARNING: briefly deactivates wp-sites-hq.
cd "$(dirname "$0")/../.." && . tests/mcp/lib.sh

ME="$SITE/wp-json/wp/v2/users/me"
PLUGIN=wp-sites-hq
reactivate() { (cd "$SITE_ROOT" && $WP_CMD plugin activate "$PLUGIN" >/dev/null 2>&1); }
trap 'reactivate; revoke "$MCP_UUID"; revoke "$PLAIN_UUID"' EXIT

TABLE=$(wpe 'global $wpdb; echo $wpdb->prefix . "cm_mcp_oauth_tokens";')
wpe 'global $wpdb; $t = "'"$TABLE"'"; if ($wpdb->get_var($wpdb->prepare("SHOW TABLES LIKE %s", $t))) { $wpdb->insert($t, ["token_hash" => hash("sha256", wp_generate_password(20, false)), "type" => "access", "family" => md5(uniqid()), "user_id" => 1, "client_key" => str_repeat("0", 64), "created_at" => time(), "expires_at" => time() + 3600]); }' >/dev/null
wpe 'update_user_meta(1, "cm_mcp_trusted", ["'"$MCP_UUID"'" => ["x" => 1]]);' >/dev/null
TOKENS=$(wpe 'global $wpdb; echo (int) $wpdb->get_var("SELECT COUNT(*) FROM '"$TABLE"'");')

check "active: MCP password confined" "$(code -u "$AUTH" "$ME")" 403
check "no notice on plugins.php" "$(wpe 'echo function_exists("wpshq_mcp_deactivation_notice") ? "notice" : "none";')" none

(cd "$SITE_ROOT" && $WP_CMD plugin deactivate "$PLUGIN" >/dev/null 2>&1)
INACTIVE=$(code -u "$AUTH" "$ME")
INACTIVE_PLAIN=$(code -u "$PLAIN" "$ME")
reactivate

check "deactivated: MCP password works nowhere" "$INACTIVE" 401
check "deactivated: plain app password untouched" "$INACTIVE_PLAIN" 200
# The first request after reactivating is the agent's own: it must find its password again.
check "reactivated: MCP password back and confined" "$(code -u "$AUTH" "$ME")" 403
check "reactivated: MCP endpoint answers" "$(rpc ping)" '~"result"'
check "restored once, nothing left parked" "$(wpe 'echo count(array_filter(WP_Application_Passwords::get_user_application_passwords(1), fn($i) => $i["uuid"] === "'"$MCP_UUID"'")), get_site_option("wpshq_mcp_parked") ? "parked" : "clear";')" 1clear
check "OAuth tokens kept" "$(wpe 'global $wpdb; echo (int) $wpdb->get_var("SELECT COUNT(*) FROM '"$TABLE"'");')" "$TOKENS"
check "per-connection meta kept" "$(wpe 'echo get_user_meta(1, "cm_mcp_trusted", true) ? "kept" : "gone";')" kept
check "plugin active again" "$(cd "$SITE_ROOT" && $WP_CMD plugin is-active "$PLUGIN" 2>/dev/null && echo yes)" yes
done_checks
