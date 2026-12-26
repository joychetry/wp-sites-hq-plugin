#!/usr/bin/env bash
# F-24 / T-5: uninstalling revokes MCP app passwords and drops the OAuth table, its version option and the
# cm_mcp_oauth_* transients on every site, whatever the data-removal setting.
# WARNING: deactivates and uninstalls wp-sites-hq (files kept). CI runs it last on a throwaway site.
cd "$(dirname "$0")/../.." && . tests/mcp/lib.sh

SITES=$(wpe 'echo implode(" ", is_multisite() ? get_sites(["fields" => "ids", "number" => 0]) : [0]);')
[[ -n $SITES ]] || { echo "FAIL no sites found"; exit 1; }
# PHP run once per site (switch_to_blog on multisite); prints "<site>:<output>" per site.
each() { wpe "foreach ([${SITES// /,}] as \$id) { if (\$id) switch_to_blog(\$id); echo \$id, ':'; $1; echo ' '; if (\$id) restore_current_blog(); }"; }

each 'WPSHQ_MCP_OAuth::install(); set_transient("cm_mcp_oauth_zz_uninstall", "x", 600); global $wpdb; echo $wpdb->get_var("SHOW TABLES LIKE \"{$wpdb->prefix}cm_mcp_oauth_tokens\"") ? "table" : "none"' >/dev/null
check 'setup: OAuth table on every site' "$(each 'global $wpdb; echo $wpdb->get_var("SHOW TABLES LIKE \"{$wpdb->prefix}cm_mcp_oauth_tokens\"") ? "t" : "-"')" "$(for s in $SITES; do printf '%s:t ' "$s"; done)"

# Plugin and theme versions kept after updates: folder, both options and the daily event.
KEPT_DIR=$(wpe '$k = untrailingslashit(wpshq_kept_make_root(wpshq_kept_fs())); wp_mkdir_p("$k/plugins/zz-kept"); file_put_contents("$k/plugins/zz-kept/a.php", "<?php"); update_site_option("wpshq_kept", ["plugins/zz-kept" => ["id" => "x", "name" => "ZZ", "version" => "1.0", "at" => time()]]); if (!wp_next_scheduled("wpshq_kept_prune")) wp_schedule_event(time() + 3600, "daily", "wpshq_kept_prune"); echo $k;')
check 'setup: a kept version on disk' "$([[ $KEPT_DIR == */wp-content/wpshq-kept-* && -f $KEPT_DIR/plugins/zz-kept/a.php ]] && echo yes)" yes

for s in $SITES; do
    url=$(wpe "echo $s ? get_home_url($s) : home_url();")
    (cd "$SITE_ROOT" && $WP_CMD plugin deactivate wp-sites-hq --url="$url" >/dev/null 2>&1)
done
# Network-active (ci.sh CM_MULTISITE=1): the per-site deactivations above leave it running.
[[ $SITES == 0 ]] || (cd "$SITE_ROOT" && $WP_CMD plugin deactivate wp-sites-hq --network >/dev/null 2>&1)
check 'deactivated: MCP password parked' "$(wpe 'echo get_site_option("wpshq_mcp_parked") ? "parked" : "clear";')" parked
(cd "$SITE_ROOT" && $WP_CMD plugin uninstall wp-sites-hq --skip-delete >/dev/null 2>&1)
check 'parked MCP passwords deleted' "$(wpe 'echo get_site_option("wpshq_mcp_parked") ? "parked" : "clear";')" clear

want=$(for s in $SITES; do printf '%s:--- ' "$s"; done)
check 'OAuth table, option and transients gone on every site' \
    "$(each 'global $wpdb; echo $wpdb->get_var("SHOW TABLES LIKE \"{$wpdb->prefix}cm_mcp_oauth_tokens\"") ? "t" : "-", get_option("cm_mcp_oauth_db_version") ? "o" : "-", get_transient("cm_mcp_oauth_zz_uninstall") ? "x" : "-"')" "$want"
check 'kept versions gone: folder, options and event' "$(ls -d "${KEPT_DIR%/*}"/wpshq-kept-* 2>/dev/null | wc -l | tr -d ' ') $(wpe 'echo false === get_site_option("wpshq_kept") ? "-" : "index", false === get_site_option("wpshq_kept_dir") ? "-" : "dir";') $(each 'echo wp_next_scheduled("wpshq_kept_prune") ? "e" : "-", "--"')" "0 -- $want"
check 'MCP app password revoked' "$(code -u "$AUTH" "$SITE/wp-json/wp/v2/users/me")" 401
check 'plain app password untouched' "$(code -u "$PLAIN" "$SITE/wp-json/wp/v2/users/me")" 200
done_checks
