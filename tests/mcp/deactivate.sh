#!/usr/bin/env bash
# R-11: while the plugin is deactivated its MCP passwords work nowhere (parked); reactivating brings every
# connection back, settings and OAuth tokens included. Other app passwords are left alone. Not given back: the
# passwords of a user whose login password changed meanwhile (their OAuth grants end too), or any parked over 30 days.
# WARNING: briefly deactivates wp-sites-hq.
cd "$(dirname "$0")/../.." && . tests/mcp/lib.sh

ME="$SITE/wp-json/wp/v2/users/me"
PLUGIN=wp-sites-hq
# Multisite: the plugin is network-active (ci.sh CM_MULTISITE=1); passwords are restored only while it is.
NET=$(wpe 'echo is_multisite() ? "--network" : "";')
reactivate() { (cd "$SITE_ROOT" && $WP_CMD plugin activate "$PLUGIN" $NET >/dev/null 2>&1); }
TABLE=$(wpe 'global $wpdb; echo $wpdb->prefix . "cm_mcp_oauth_tokens";')
# A second user, whose login password changes while the plugin is off: "id uuid".
read -r BOB BOB_UUID <<<"$(wpe '$id = wp_insert_user(["user_login" => "cm-bob-" . wp_generate_password(6, false), "user_pass" => wp_generate_password(), "role" => "editor"]); if (is_multisite()) { add_user_to_blog(get_current_blog_id(), $id, "editor"); } $r = WP_Application_Passwords::create_new_application_password($id, ["name" => "cm-test", "app_id" => "285c2739-211b-4f6f-98fb-121e7d24d97b"]); echo $id, " ", $r[1]["uuid"];')"
# A second plugin that bundles its own copy of the connector, as Classic Monks Pro does.
HOST2=wpshq-host-fixture
HOST2_DIR="$SITE_ROOT/wp-content/plugins/$HOST2"
trap 'reactivate; rm -rf "$HOST2_DIR"; revoke "$MCP_UUID"; revoke "$PLAIN_UUID"; wpe "global \$wpdb; \$wpdb->delete(\"$TABLE\", [\"user_id\" => $BOB]); require_once ABSPATH . \"wp-admin/includes/user.php\"; is_multisite() ? (require_once ABSPATH . \"wp-admin/includes/ms.php\") && wpmu_delete_user($BOB) : wp_delete_user($BOB);" >/dev/null' EXIT
# bearer USER_ID: a live access token for the MCP route, printed in plain.
bearer() { wpe 'global $wpdb; $t = "cmat_" . bin2hex(random_bytes(32)); $wpdb->insert("'"$TABLE"'", ["token_hash" => hash("sha256", $t), "type" => "access", "family" => md5(uniqid("", true)), "user_id" => '"$1"', "client_key" => str_repeat("0", 64), "resource" => WPSHQ_MCP_OAuth::resource(), "created_at" => time(), "expires_at" => time() + 3600]); echo $t;'; }
bping() { code -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"ping"}' "$MCP"; }
ADMIN_TOKEN=$(bearer 1)
BOB_TOKEN=$(bearer "$BOB")
check "active: both OAuth tokens work" "$(bping "$ADMIN_TOKEN") $(bping "$BOB_TOKEN")" "200 200"
wpe 'global $wpdb; $t = "'"$TABLE"'"; if ($wpdb->get_var($wpdb->prepare("SHOW TABLES LIKE %s", $t))) { $wpdb->insert($t, ["token_hash" => hash("sha256", wp_generate_password(20, false)), "type" => "access", "family" => md5(uniqid()), "user_id" => 1, "client_key" => str_repeat("0", 64), "created_at" => time(), "expires_at" => time() + 3600]); }' >/dev/null
wpe 'update_user_meta(1, "cm_mcp_trusted", ["'"$MCP_UUID"'" => ["x" => 1]]);' >/dev/null
TOKENS=$(wpe 'global $wpdb; echo (int) $wpdb->get_var("SELECT COUNT(*) FROM '"$TABLE"'");')

check "active: MCP password confined" "$(code -u "$AUTH" "$ME")" 403
check "no notice on plugins.php" "$(wpe 'echo function_exists("wpshq_mcp_deactivation_notice") ? "notice" : "none";')" none

(cd "$SITE_ROOT" && $WP_CMD plugin deactivate "$PLUGIN" $NET >/dev/null 2>&1)
INACTIVE=$(code -u "$AUTH" "$ME")
INACTIVE_PLAIN=$(code -u "$PLAIN" "$ME")
# Parked as hashes, never autoloaded (single site; sitemeta never is).
PARKED=$(wpe 'global $wpdb; $o = get_site_option("wpshq_mcp_parked"); $a = is_multisite() ? "off" : $wpdb->get_var("SELECT autoload FROM $wpdb->options WHERE option_name = \"wpshq_mcp_parked\""); echo in_array("'"$MCP_UUID"'", array_column($o[1]["passwords"] ?? [], "uuid"), true) ? "parked" : "missing", " ", in_array($a, ["off", "no"], true) ? "noautoload" : "autoload:$a", " ", false === strpos(serialize($o), "'"$MCP_PASS"'") ? "hashed" : "plaintext";')
# A request that loaded the plugin list before the deactivation was saved still boots the guard: it must not restore.
STALE=$(wpe 'include WP_PLUGIN_DIR . "/'"$PLUGIN"'/'"$PLUGIN"'.php"; wpshq_connector_boot(); echo defined("WPSHQ_CONNECTOR_VERSION") ? "booted" : "off", " ", count(array_filter(WP_Application_Passwords::get_user_application_passwords(1), fn($i) => $i["uuid"] === "'"$MCP_UUID"'")), " ", get_site_option("wpshq_mcp_parked") ? "parked" : "clear";')
# Bob's login password changes while the plugin is off: the connector's sign-out hooks don't run.
wpe 'wp_set_password(wp_generate_password(), '"$BOB"');' >/dev/null
reactivate

check "deactivated: MCP password works nowhere" "$INACTIVE" 401
check "deactivated: plain app password untouched" "$INACTIVE_PLAIN" 200
check "parked: hashes only, not autoloaded" "$PARKED" "parked noautoload hashed"
check "deactivated: a stale plugin list does not restore" "$STALE" "booted 0 parked"
# The first request after reactivating is the agent's own: it must find its password again.
check "reactivated: MCP password back and confined" "$(code -u "$AUTH" "$ME")" 403
check "reactivated: MCP endpoint answers" "$(rpc ping)" '~"result"'
check "restored once, nothing left parked" "$(wpe 'echo count(array_filter(WP_Application_Passwords::get_user_application_passwords(1), fn($i) => $i["uuid"] === "'"$MCP_UUID"'")), get_site_option("wpshq_mcp_parked") ? "parked" : "clear";')" 1clear
check "OAuth tokens kept" "$(wpe 'global $wpdb; echo (int) $wpdb->get_var("SELECT COUNT(*) FROM '"$TABLE"' WHERE user_id <> '"$BOB"'");')" "$((TOKENS - 1))"
check "password changed: that user's MCP password not restored" "$(wpe 'echo count(array_filter(WP_Application_Passwords::get_user_application_passwords('"$BOB"'), fn($i) => $i["uuid"] === "'"$BOB_UUID"'"));')" 0
check "password changed: that user's OAuth token rejected" "$(bping "$BOB_TOKEN")" 401
check "password changed: other users' OAuth tokens work" "$(bping "$ADMIN_TOKEN")" 200
check "per-connection meta kept" "$(wpe 'echo get_user_meta(1, "cm_mcp_trusted", true) ? "kept" : "gone";')" kept

# Races: prints "<uuid in user meta> <option parked|clear>".
STATE='echo count(array_filter(WP_Application_Passwords::get_user_application_passwords(1), fn($i) => $i["uuid"] === "'"$MCP_UUID"'")), " ", get_site_option("wpshq_mcp_parked") ? "parked" : "clear", ";";'
# A concurrent request restores between deactivate_{plugin} and core saving the plugin list: the second park catches it.
check "race: restore before the plugin list is saved is parked again" "$(wpe 'add_action("deactivated_plugin", function () { $p = get_site_option("wpshq_mcp_parked"); delete_site_option("wpshq_mcp_parked"); foreach ($p as $u => $e) { update_user_meta($u, "_application_passwords", array_merge(WP_Application_Passwords::get_user_application_passwords($u), $e["passwords"])); } }); deactivate_plugins("'"$PLUGIN"'/'"$PLUGIN"'.php"); '"$STATE")" "0 parked;"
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
# Two hosts deactivated in one request: each deactivation hook still sees the other copy registered.
mkdir -p "$HOST2_DIR" && cp -r "$SITE_ROOT/wp-content/plugins/$PLUGIN/connector" "$HOST2_DIR/"
cat >"$HOST2_DIR/$HOST2.php" <<'PHP'
<?php
/* Plugin Name: WPSHQ host fixture */
require_once __DIR__ . '/connector/load.php';
wpshq_connector_register( array( 'dir' => __DIR__ . '/connector', 'file' => __FILE__, 'name' => 'Fixture', 'version' => '1', 'ui' => WPSitesHQ\Connector\Ui::class ) );
PHP
mcp_code() { code -u "$AUTH" -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"ping"}' "$MCP"; }
(cd "$SITE_ROOT" && $WP_CMD plugin activate "$HOST2" $NET >/dev/null 2>&1)
check "two hosts: both active, MCP password confined" "$(code -u "$AUTH" "$ME") $(wpe 'echo count(wpshq_connector_copies());')" "403 2"
(cd "$SITE_ROOT" && $WP_CMD plugin deactivate "$PLUGIN" "$HOST2" $NET >/dev/null 2>&1)
# The MCP route is gone while no host runs (404 with any password), so users/me shows whether it is parked.
check "two hosts, WP-CLI bulk deactivate: MCP password parked" "$(code -u "$AUTH" "$ME")" 401
reactivate
check "two hosts: back after reactivating one" "$(code -u "$AUTH" "$ME") $(mcp_code)" "403 200"
# The Plugins screen's bulk action, as an admin would.
(cd "$SITE_ROOT" && $WP_CMD plugin activate "$HOST2" $NET >/dev/null 2>&1)
JAR=$(mktemp) && login "$JAR"
PLUGINS_URL="$SITE/wp-admin/${NET:+network/}plugins.php"
NONCE=$(curl -sk -b "$JAR" "$PLUGINS_URL" | grep -o 'name="_wpnonce" value="[^"]*"' | head -1 | cut -d'"' -f4)
curl -sk -b "$JAR" -o /dev/null --data-urlencode "_wpnonce=$NONCE" -d action=deactivate-selected \
    --data-urlencode "checked[]=$PLUGIN/$PLUGIN.php" --data-urlencode "checked[]=$HOST2/$HOST2.php" "$PLUGINS_URL"
rm -f "$JAR"
check "two hosts, Plugins screen bulk deactivate: both off" "$(cd "$SITE_ROOT" && { $WP_CMD plugin is-active "$PLUGIN" $NET || $WP_CMD plugin is-active "$HOST2" $NET; } 2>/dev/null && echo on || echo off)" off
check "two hosts, Plugins screen bulk deactivate: MCP password parked" "$(code -u "$AUTH" "$ME")" 401
reactivate
check "two hosts: back after the Plugins screen bulk deactivate" "$(code -u "$AUTH" "$ME") $(mcp_code)" "403 200"
# Parked for over 30 days: not given back. Last, since it drops the suite's MCP password.
check "expired: parked over 30 days ago, not restored" "$(wpe 'wpshq_mcp_park_passwords(); $p = get_site_option("wpshq_mcp_parked"); $p[1]["at"] = time() - 31 * DAY_IN_SECONDS; update_site_option("wpshq_mcp_parked", $p); wpshq_mcp_restore_passwords(); '"$STATE")" "0 clear;"
check "expired: MCP password works nowhere" "$(code -u "$AUTH" "$ME")" 401
check "plugin active again" "$(cd "$SITE_ROOT" && $WP_CMD plugin is-active "$PLUGIN" $NET 2>/dev/null && echo yes)" yes
done_checks
