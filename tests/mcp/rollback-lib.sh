#!/usr/bin/env bash
# Fixtures for rollback.sh and kept-versions.sh: plugins and themes that are not on WordPress.org ("premium"), offered
# updates from zips in uploads, and pages the updates break. Source after lib.sh and oauth-lib.sh.

CONTENT="${SITE_ROOT:?}/wp-content"
PLUGINS="$CONTENT/plugins"
THEMES="$CONTENT/themes"
UP="$CONTENT/uploads/cm-rb"
MU="$CONTENT/mu-plugins/cm-rb-test.php"
PF=cm-rb-plugin/cm-rb-plugin.php
SINGLE=cm-rb-single.php
MOVED=cm-rb-single/cm-rb-single.php # where WordPress puts the update of a plugin outside a folder
mkdir -p "$(dirname "$MU")" "$UP"
cat >"$MU" <<'PHP'
<?php
// Test fixture (tests/mcp/rollback-lib.sh). Offers: option cm_rb_offers, "plugins"/"themes" => id => version, package.
foreach ( array( 'plugins', 'themes' ) as $cm_rb_type ) {
    add_filter( "site_transient_update_$cm_rb_type", function ( $t ) use ( $cm_rb_type ) {
        $offers = get_option( 'cm_rb_offers' )[ $cm_rb_type ] ?? array();
        if ( ! $offers ) { return $t; }
        $t = is_object( $t ) ? $t : (object) array( 'last_checked' => time(), 'checked' => array(), 'response' => array(), 'translations' => array(), 'no_update' => array() );
        $t->response = (array) ( $t->response ?? array() );
        foreach ( $offers as $id => $o ) {
            $entry = array( 'slug' => dirname( $id ), 'plugin' => $id, 'theme' => $id, 'new_version' => $o[0], 'package' => $o[1], 'url' => '' );
            $t->response[ $id ] = 'plugins' === $cm_rb_type ? (object) $entry : $entry;
        }
        return $t;
    } );
}
// A page that never worked.
if ( 0 === strpos( $_SERVER['REQUEST_URI'] ?? '', '/broken/' ) ) {
    add_action( 'wp', function () { cm_rb_never_worked(); } );
}
add_filter( 'upgrader_source_selection', function ( $source ) {
    return get_option( 'cm_rb_fail' ) ? new WP_Error( 'cm_rb_fail', 'cm rb failed install' ) : $source;
} );
// Every request the checks send is logged; option cm_rb_http decides what happens to it: cleanup, blocked, throw, fatal, timeout.
add_filter( 'pre_http_request', function ( $pre, $args, $url ) {
    if ( false === strpos( $url, 'wp_scrape_key=' ) ) { return $pre; }
    file_put_contents( WP_CONTENT_DIR . '/uploads/cm-rb/requests.log', preg_replace( '/[?&]wp_scrape_.*/', '', $url ) . "\n", FILE_APPEND );
    $mode  = get_option( 'cm_rb_http' );
    $after = file_exists( ABSPATH . '.maintenance' );
    // WordPress' weekly cron event, in the middle of the check.
    if ( 'cleanup' === $mode && $after ) { _wp_delete_all_temp_backups(); }
    if ( 'blocked' === $mode ) { return new WP_Error( 'http_request_failed', 'cm rb loopback blocked' ); }
    if ( 'throw' === $mode ) { throw new RuntimeException( 'cm rb http hook' ); }
    if ( 'fatal' === $mode && $after ) { ini_set( 'memory_limit', (string) ( memory_get_usage( true ) + 4194304 ) ); str_repeat( 'x', 1 << 30 ); }
    if ( 'timeout' === $mode && $after ) { set_time_limit( 1 ); while ( true ) { md5( 'x' ); } }
    return $pre;
}, 10, 3 );
PHP

# zip_up NAME [PATH CONTENT]...: uploads/cm-rb/NAME.zip.
zip_up() {
    local out="$UP/$1.zip"; shift
    php -r '$z = new ZipArchive(); $z->open($argv[1], ZipArchive::CREATE | ZipArchive::OVERWRITE); for ($i = 2; $i < $argc; $i += 2) $z->addFromString($argv[$i], $argv[$i + 1]); $z->close();' "$out" "$@"
}
# The code an update brings: works, or breaks one thing. The same for plugins and themes.
on_shop="if ( 0 === strpos( \$_SERVER['REQUEST_URI'] ?? '', '/shop/' ) )"
code_good='// works'
code_shop="$on_shop { add_action( 'wp', function () { cm_rb_shop_fatal(); } ); }"
code_gone="$on_shop { add_action( 'template_redirect', function () { status_header( 404 ); exit; } ); }"
code_rest="if ( '/' === ( \$_GET['rest_route'] ?? '' ) ) { add_action( 'init', function () { cm_rb_rest_fatal(); } ); }"
plugin_php() { printf '<?php\n/**\n * Plugin Name: CM RB %s\n * Version: %s\n */\nif ( get_option( "cm_rb_bad_version" ) === "%s" ) { cm_rb_bad_version(); }\n%s\n' "$1" "$2" "$1 $2" "$3"; }
style_css() { printf '/*\nTheme Name: %s\nVersion: %s\n' "$1" "$2"; [[ -z ${3:-} ]] || printf 'Template: %s\n' "$3"; printf '*/\n'; }
for v in good shop gone rest; do
    c="code_$v"
    zip_up "plugin-$v" "$PF" "$(plugin_php Plugin 1.1 "${!c}")" cm-rb-plugin/new.txt new
    zip_up "single-$v" "$MOVED" "$(plugin_php Single 1.1 "${!c}")"
    zip_up "cm-rb-parent-$v" cm-rb-parent/style.css "$(style_css cm-rb-parent 1.1)" cm-rb-parent/index.php '<?php echo "cm rb";' cm-rb-parent/functions.php "<?php
${!c}"
    zip_up "cm-rb-child-$v" cm-rb-child/style.css "$(style_css cm-rb-child 1.1 cm-rb-parent)" cm-rb-child/functions.php "<?php
${!c}"
done

# state PHP...: options between checks, in one WP-CLI call.
state() { wpe "$* wp_clean_plugins_cache(); wp_clean_themes_cache();" >/dev/null; }
offer_php() { echo "\$o = (array) get_option('cm_rb_offers', []); \$o['$1']['$2'] = ['1.1', '$SITE/wp-content/uploads/cm-rb/$3.zip']; update_option('cm_rb_offers', \$o);"; }
offer() { state "$(offer_php "$@")"; }
remove_fixtures() {
    rm -rf "${PLUGINS:?}/cm-rb-plugin" "${PLUGINS:?}/cm-rb-single" "${THEMES:?}/cm-rb-parent" "${THEMES:?}/cm-rb-child"
    rm -f "${PLUGINS:?}/${SINGLE:?}"
}
# Version 1.0 of everything on disk; the plugins active, the child theme in use.
reset_fixtures() {
    remove_fixtures
    mkdir -p "$PLUGINS/cm-rb-plugin/assets" "$THEMES/cm-rb-parent" "$THEMES/cm-rb-child"
    plugin_php Plugin 1.0 '' >"$PLUGINS/$PF"; echo old >"$PLUGINS/cm-rb-plugin/assets/old.txt"
    plugin_php Single 1.0 '' >"$PLUGINS/$SINGLE"
    style_css cm-rb-parent 1.0 >"$THEMES/cm-rb-parent/style.css"; echo '<?php echo "cm rb";' >"$THEMES/cm-rb-parent/index.php"
    style_css cm-rb-child 1.0 cm-rb-parent >"$THEMES/cm-rb-child/style.css"
    state "delete_option('cm_rb_http'); delete_option('cm_rb_fail'); wp_clean_plugins_cache(); wp_clean_themes_cache(); \$a = array_diff((array) get_option('active_plugins'), ['$PF', '$SINGLE', '$MOVED']); \$a[] = '$PF'; \$a[] = '$SINGLE'; sort(\$a); update_option('active_plugins', \$a); switch_theme('cm-rb-child');"
}
OLD_THEME=$(wpe 'echo get_stylesheet();')
PAGES=$(wpe "foreach (['shop', 'broken'] as \$s) echo wp_insert_post(['post_type' => 'page', 'post_status' => 'publish', 'post_title' => \$s, 'post_name' => \$s]), ',';")
rollback_cleanup() {
    wpe "require_once WP_PLUGIN_DIR . '/wp-sites-hq/connector/kept-versions.php'; wpshq_kept_uninstall(); wp_clear_scheduled_hook('wpshq_kept_prune'); deactivate_plugins(['$PF', '$SINGLE', '$MOVED'], true); switch_theme('$OLD_THEME'); foreach ([$PAGES] as \$p) wp_delete_post(\$p, true); foreach (['offers', 'http', 'fail', 'bad_version'] as \$o) delete_option('cm_rb_' . \$o); delete_site_transient('update_plugins'); delete_site_transient('update_themes');" >/dev/null
    remove_fixtures
    rm -rf "${CONTENT:?}/uploads/cm-rb"
    rm -f "${MU:?}" "${SITE_ROOT:?}/.maintenance" "${OAUTH_JARS[@]}"
    revoke_grant "$FAM"; revoke "$MCP_UUID"; revoke "$PLAIN_UUID"
}
trap rollback_cleanup EXIT

T=$(connect "${CM_ADMIN_USER:-admin}" "${CM_ADMIN_PASS:-admin}" 'WP Sites HQ' -d operator=1)
OP=$(jq -r .access_token <<<"$T"); FAM=$(jq -r .family <<<"$T")
sc() { jq -c ".result.structuredContent | $2" <<<"$1"; }
op() { bcall "$OP" "$@"; }
plugin_up() { op update-plugin "{\"plugin_file\":\"${2:-$PF}\",\"force_update_check\":false,\"safe\":true,\"check_paths\":[\"/shop/\"]$1}"; }
theme_up() { op update-theme "{\"stylesheet\":\"$1\",\"safe\":true,\"check_paths\":[\"/shop/\"]}"; }
restore() { op restore-previous-version "$(jq -nc --arg t "$1" --arg i "$2" --arg v "$3" '{type: $t, id: $i, version: $v}')"; }
ver() { sed -n -E 's/^( \* )?Version: //p' "$CONTENT/$1" 2>/dev/null; }
kept_version() { sc "$(op get-site-snapshot)" ".${1}s[] | select((.plugin // .stylesheet) == \"$2\") | .kept_version"; }
kept_dir() { wpe 'echo WP_CONTENT_DIR, "/", get_site_option("wpshq_kept_dir");'; }
no_maintenance() { check "$1: no maintenance mode left" "$([[ -f $SITE_ROOT/.maintenance ]] && echo on || echo off) $(code "$SITE/")" 'off 200'; }
leftovers() { { find "$CONTENT/upgrade-temp-backup" -mindepth 2 -maxdepth 2; find "$CONTENT"/wpshq-kept-*/held -mindepth 1 -maxdepth 1; } 2>/dev/null | wc -l | tr -d ' '; }
