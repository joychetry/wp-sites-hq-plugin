#!/usr/bin/env bash
# R-11: while the plugin is deactivated its MCP passwords work nowhere (parked); reactivating brings every
# connection back, settings and OAuth tokens included. Other app passwords are left alone.
# WARNING: briefly deactivates wp-sites-hq.
cd "$(dirname "$0")/../.." && . tests/mcp/lib.sh

ME="$SITE/wp-json/wp/v2/users/me"
PLUGIN=wp-sites-hq
# Multisite: the plugin is network-active (ci.sh CM_MULTISITE=1); passwords are restored only while it is.
NET=$(wpe 'echo is_multisite() ? "--network" : "";')
reactivate() { (cd "$SITE_ROOT" && $WP_CMD plugin activate "$PLUGIN" $NET >/dev/null 2>&1); }
trap 'reactivate; revoke "$MCP_UUID"; revoke "$PLAIN_UUID"' EXIT

TABLE=$(wpe 'global $wpdb; echo $wpdb->prefix . "cm_mcp_oauth_tokens";')
wpe 'global $wpdb; $t = "'"$TABLE"'"; if ($wpdb->get_var($wpdb->prepare("SHOW TABLES LIKE %s", $t))) { $wpdb->insert($t, ["token_hash" => hash("sha256", wp_generate_password(20, false)), "type" => "access", "family" => md5(uniqid()), "user_id" => 1, "client_key" => str_repeat("0", 64), "created_at" => time(), "expires_at" => time() + 3600]); }' >/dev/null
wpe 'update_user_meta(1, "cm_mcp_trusted", ["'"$MCP_UUID"'" => ["x" => 1]]);' >/dev/null
TOKENS=$(wpe 'global $wpdb; echo (int) $wpdb->get_var("SELECT COUNT(*) FROM '"$TABLE"'");')

check "active: MCP password confined" "$(code -u "$AUTH" "$ME")" 403
check "no notice on plugins.php" "$(wpe 'echo function_exists("wpshq_mcp_deactivation_notice") ? "notice" : "none";')" none

(cd "$SITE_ROOT" && $WP_CMD plugin deactivate "$PLUGIN" $NET >/dev/null 2>&1)
INACTIVE=$(code -u "$AUTH" "$ME")
INACTIVE_PLAIN=$(code -u "$PLAIN" "$ME")
# Parked as hashes, never autoloaded (single site; sitemeta never is).
PARKED=$(wpe 'global $wpdb; $o = get_site_option("wpshq_mcp_parked"); $a = is_multisite() ? "off" : $wpdb->get_var("SELECT autoload FROM $wpdb->options WHERE option_name = \"wpshq_mcp_parked\""); echo in_array("'"$MCP_UUID"'", array_column($o[1] ?? [], "uuid"), true) ? "parked" : "missing", " ", in_array($a, ["off", "no"], true) ? "noautoload" : "autoload:$a", " ", false === strpos(serialize($o), "'"$MCP_PASS"'") ? "hashed" : "plaintext";')
# A request that loaded the plugin list before the deactivation was saved still boots the guard: it must not restore.
STALE=$(wpe 'include WP_PLUGIN_DIR . "/'"$PLUGIN"'/'"$PLUGIN"'.php"; wpshq_connector_boot(); echo defined("WPSHQ_CONNECTOR_VERSION") ? "booted" : "off", " ", count(array_filter(WP_Application_Passwords::get_user_application_passwords(1), fn($i) => $i["uuid"] === "'"$MCP_UUID"'")), " ", get_site_option("wpshq_mcp_parked") ? "parked" : "clear";')
reactivate

check "deactivated: MCP password works nowhere" "$INACTIVE" 401
check "deactivated: plain app password untouched" "$INACTIVE_PLAIN" 200
check "parked: hashes only, not autoloaded" "$PARKED" "parked noautoload hashed"
check "deactivated: a stale plugin list does not restore" "$STALE" "booted 0 parked"
# The first request after reactivating is the agent's own: it must find its password again.
check "reactivated: MCP password back and confined" "$(code -u "$AUTH" "$ME")" 403
check "reactivated: MCP endpoint answers" "$(rpc ping)" '~"result"'
check "restored once, nothing left parked" "$(wpe 'echo count(array_filter(WP_Application_Passwords::get_user_application_passwords(1), fn($i) => $i["uuid"] === "'"$MCP_UUID"'")), get_site_option("wpshq_mcp_parked") ? "parked" : "clear";')" 1clear
check "OAuth tokens kept" "$(wpe 'global $wpdb; echo (int) $wpdb->get_var("SELECT COUNT(*) FROM '"$TABLE"'");')" "$TOKENS"
check "per-connection meta kept" "$(wpe 'echo get_user_meta(1, "cm_mcp_trusted", true) ? "kept" : "gone";')" kept

# Races: prints "<uuid in user meta> <option parked|clear>".
STATE='echo count(array_filter(WP_Application_Passwords::get_user_application_passwords(1), fn($i) => $i["uuid"] === "'"$MCP_UUID"'")), " ", get_site_option("wpshq_mcp_parked") ? "parked" : "clear", ";";'
# A concurrent request restores between deactivate_{plugin} and core saving the plugin list: the second park catches it.
check "race: restore before the plugin list is saved is parked again" "$(wpe 'add_action("deactivated_plugin", function () { $p = get_site_option("wpshq_mcp_parked"); delete_site_option("wpshq_mcp_parked"); foreach ($p as $u => $items) { update_user_meta($u, "_application_passwords", array_merge(WP_Application_Passwords::get_user_application_passwords($u), $items)); } }); deactivate_plugins("'"$PLUGIN"'/'"$PLUGIN"'.php"); '"$STATE")" "0 parked;"
reactivate
check "race: back after reactivating" "$(code -u "$AUTH" "$ME")" 403
# The last host is deactivated while a restore runs: the restore parks them again.
# set_active(bool) edits the saved plugin list directly, as the request that deactivates would.
SET_ACTIVE='function set_active($on) { $f = "'"$PLUGIN"'/'"$PLUGIN"'.php"; if (is_multisite()) { $a = get_site_option("active_sitewide_plugins"); if ($on) { $a[$f] = time(); } else { unset($a[$f]); } update_site_option("active_sitewide_plugins", $a); } else { $a = array_diff(get_option("active_plugins"), [$f]); update_option("active_plugins", array_values($on ? array_merge($a, [$f]) : $a)); } }'
check "race: deactivation during a restore parks again" "$(wpe "$SET_ACTIVE"' wpshq_mcp_park_passwords(); add_action("delete_site_option_wpshq_mcp_parked", function () { set_active(false); }); wpshq_mcp_restore_passwords(); '"$STATE"' remove_all_actions("delete_site_option_wpshq_mcp_parked"); set_active(true); wpshq_mcp_restore_passwords(); '"$STATE")" "0 parked;1 clear;"
check "race: no duplicate entries" "$(wpe 'echo count(WP_Application_Passwords::get_user_application_passwords(1)) === count(array_unique(array_column(WP_Application_Passwords::get_user_application_passwords(1), "uuid"))) ? "unique" : "dupes";')" unique
if [[ -n $NET ]]; then
    # Active on one site only: the guard runs there alone, but passwords are network-wide, so they stay parked.
    (cd "$SITE_ROOT" && $WP_CMD plugin deactivate "$PLUGIN" --network >/dev/null 2>&1 && $WP_CMD plugin activate "$PLUGIN" >/dev/null 2>&1)
    check "multisite: active on one site only, MCP password stays parked" "$(code -u "$AUTH" "$ME")" 401
    check "multisite: nothing restored on that site" "$(wpe "$STATE")" "0 parked;"
    (cd "$SITE_ROOT" && $WP_CMD plugin deactivate "$PLUGIN" >/dev/null 2>&1)
    reactivate
    check "multisite: network-active again, MCP password back" "$(code -u "$AUTH" "$ME")" 403
fi
check "plugin active again" "$(cd "$SITE_ROOT" && $WP_CMD plugin is-active "$PLUGIN" $NET 2>/dev/null && echo yes)" yes
done_checks
