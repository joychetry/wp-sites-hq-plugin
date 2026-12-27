#!/usr/bin/env bash
# WP Sites HQ M5 (list-updates, update-translations) and M13 (update-core target). Signs in as admin/admin.
# Fake offers are written into WordPress's update transients, so nothing depends on WordPress.org. Run: bash tests/mcp/updates.sh
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/oauth-lib.sh"
STALE="$SITE_ROOT/wp-content/mu-plugins/zz-cm-stale-offers.php"
trap 'rm -f "$STALE" "${OAUTH_JARS[@]}"; wpe "delete_site_transient(\"update_core\"); delete_site_transient(\"update_plugins\"); delete_site_transient(\"update_themes\");" >/dev/null; revoke "$MCP_UUID"; revoke "$PLAIN_UUID"' EXIT
sc() { jq -c ".result.structuredContent$2" <<<"$1"; }

# 9.9.0 offered in en_US and de_DE, a plugin and a theme update, and one translation pack whose package can't download.
fake_updates() { wpe '
$wp = get_bloginfo("version");
$offer = function ($v, $l, $r) { return (object) ["response" => $r, "current" => $v, "version" => $v, "locale" => $l, "php_version" => "7.4", "mysql_version" => "5.5.5", "download" => "", "packages" => (object) ["full" => "", "no_content" => "", "new_bundled" => "", "partial" => "", "rollback" => ""], "partial_version" => "", "new_bundled" => ""]; };
$pack = ["type" => "core", "slug" => "default", "language" => "de_DE", "version" => $wp, "updated" => "2026-10-01 00:00:00", "package" => "http://127.0.0.1:9/cm-no-such-pack.zip", "autoupdate" => true];
set_site_transient("update_core", (object) ["updates" => [$offer("9.9.0", "en_US", "upgrade"), $offer("9.9.0", "de_DE", "upgrade"), $offer($wp, "en_US", "latest")], "last_checked" => time(), "version_checked" => $wp, "translations" => [$pack]]);
require_once ABSPATH . "wp-admin/includes/plugin.php";
$checked = array_map(function ($p) { return $p["Version"]; }, get_plugins());
set_site_transient("update_plugins", (object) ["last_checked" => time(), "checked" => $checked, "response" => ["akismet/akismet.php" => (object) ["slug" => "akismet", "plugin" => "akismet/akismet.php", "new_version" => "99.0", "requires" => "7.1", "requires_php" => "7.4", "tested" => "7.1.3", "package" => "https://downloads.wordpress.org/plugin/akismet.99.0.zip"]], "translations" => [], "no_update" => []]);
$checked = array_map(function ($t) { return $t->get("Version"); }, wp_get_themes());
set_site_transient("update_themes", (object) ["last_checked" => time(), "checked" => $checked, "response" => ["twentytwentyfour" => ["theme" => "twentytwentyfour", "new_version" => "99.0", "requires" => "7.1", "requires_php" => "7.4", "package" => ""]], "translations" => []]);
' >/dev/null; }
fake_updates
# Not the active theme: a theme with its own updater (Bricks) replaces the fake offer with its real one.
STYLE=twentytwentyfour
WPV=$(wpe 'echo get_bloginfo("version");')

# --- M5 list-updates
L=$(call list-updates)
check 'core offers listed'                 "$(sc "$L" '.core | map(.version + " " + .locale)')" '["9.9.0 en_US","9.9.0 de_DE"]'
check 'reinstall offer left out'           "$(sc "$L" .counts.core)" 2
check 'plugin update listed'               "$(sc "$L" '.plugins[] | select(.plugin == "akismet/akismet.php") | [.new_version, .requires_wp, .requires_php, .package_offered]')" '["99.0","7.1","7.4",true]'
check 'theme update listed'                "$(sc "$L" ".themes[] | select(.stylesheet == \"$STYLE\") | [.stylesheet, .new_version]")" "[\"$STYLE\",\"99.0\"]"
check 'translation listed'                 "$(sc "$L" '.translations[0] | [.type, .slug, .language]')" '["core","default","de_DE"]'
check 'last_checked reported'              "$(sc "$L" '.last_checked.core > 0')" true
check 'read only: no approval'             "$L" '!~"cause":"approval"'

# --- Stale offers (wp-sites-hq#48): premium updaters can offer the installed version, or an older one.
# A mu-plugin adds both, for a plugin and a theme each, next to the newer akismet and theme offers above.
mkdir -p "$(dirname "$STALE")"
cat >"$STALE" <<'PHP'
<?php
// Test fixture (tests/mcp/updates.sh): offers the installed version and an older one.
add_filter( 'site_transient_update_plugins', function ( $t ) {
	if ( ! is_object( $t ) ) { return $t; }
	require_once ABSPATH . 'wp-admin/includes/plugin.php';
	$others = array_diff( array_keys( get_plugins() ), array( 'akismet/akismet.php', 'wp-sites-hq/wp-sites-hq.php' ) );
	$all    = get_plugins();
	foreach ( array_combine( array_slice( array_values( $others ), 0, 2 ), array( 'same', 'older' ) ) as $file => $kind ) {
		$t->response[ $file ] = (object) array( 'slug' => dirname( $file ), 'plugin' => $file, 'new_version' => 'same' === $kind ? $all[ $file ]['Version'] : '0.0.1', 'package' => '' );
	}
	return $t;
} );
add_filter( 'site_transient_update_themes', function ( $t ) {
	if ( ! is_object( $t ) ) { return $t; }
	$themes = array_diff_key( wp_get_themes(), array( 'twentytwentyfour' => 1 ) );
	foreach ( array_combine( array_slice( array_keys( $themes ), 0, 2 ), array( 'same', 'older' ) ) as $slug => $kind ) {
		$t->response[ $slug ] = array( 'theme' => $slug, 'new_version' => 'same' === $kind ? $themes[ $slug ]->get( 'Version' ) : '0.0.1', 'package' => '' );
	}
	return $t;
} );
PHP
check 'fixture offers 3 plugins'           "$(wpe 'echo count(get_site_transient("update_plugins")->response);')" 3
check 'fixture offers 3 themes'            "$(wpe 'echo count(get_site_transient("update_themes")->response);')" 3
L=$(call list-updates)
check 'stale: only the newer plugin listed' "$(sc "$L" '.plugins | map(.plugin)')" '["akismet/akismet.php"]'
check 'stale: only the newer theme listed'  "$(sc "$L" '.themes | map(.stylesheet)')" "[\"$STYLE\"]"
check 'stale: counts match'                 "$(sc "$L" '.counts | [.plugins, .themes]')" '[1,1]'
S=$(call get-site-snapshot)
check 'stale: snapshot plugin updates'      "$(sc "$S" '| [.plugins[] | select(.update != null) | [.plugin, .update]]')" '[["akismet/akismet.php","99.0"]]'
check 'stale: snapshot theme updates'       "$(sc "$S" '| [.themes[] | select(.update != null) | [.stylesheet, .update]]')" "[[\"$STYLE\",\"99.0\"]]"
check 'stale: snapshot counts match'        "$(sc "$S" '.updates.counts | [.plugins, .themes]')" '[1,1]'
G=$(wpe 'wp_set_current_user(1); echo wp_json_encode(wp_get_ability("classic-monks/get-plugins")->execute(array()));')
check 'stale: get-plugins flags the newer one' "$(jq -c '[.plugins[] | select(.update_available) | .file]' <<<"$G")" '["akismet/akismet.php"]'
check 'stale: get-plugins counts match'     "$(jq -c '[.updates_count, .filtered_updates_count]' <<<"$G")" '[1,1]'
# Not this plugin itself: until its new version is published, the latest release is older than what is installed.
check 'stale: stale offer shows installed version' "$(jq -c '[.plugins[] | select((.update_available | not) and .file != "wp-sites-hq/wp-sites-hq.php") | .available_version == .current_version] | all' <<<"$G")" true
T=$(wpe 'wp_set_current_user(1); echo wp_json_encode(wp_get_ability("classic-monks/list-themes")->execute());')
check 'stale: list-themes update versions'  "$(jq -c '[.themes[] | select(.update_version != "") | [.stylesheet, .update_version]]' <<<"$T")" "[[\"$STYLE\",\"99.0\"]]"
# update-plugin / update-theme called directly must refuse them: no reinstall, no downgrade.
read -r P_SAME P_OLD <<<"$(wpe 'require_once ABSPATH . "wp-admin/includes/plugin.php"; $a = get_plugins(); foreach (get_site_transient("update_plugins")->response as $f => $o) { if ("0.0.1" === $o->new_version) { $old = $f; } elseif ($o->new_version === ($a[$f]["Version"] ?? "")) { $same = $f; } } echo "$same $old";')"
read -r T_SAME T_OLD <<<"$(wpe 'foreach (get_site_transient("update_themes")->response as $s => $o) { if ("0.0.1" === $o["new_version"]) { $old = $s; } elseif ($o["new_version"] === wp_get_theme($s)->get("Version")) { $same = $s; } } echo "$same $old";')"
check 'stale: fixture targets found'        "$(wc -w <<<"$P_SAME $P_OLD $T_SAME $T_OLD")" 4
ver() { wpe "require_once ABSPATH . 'wp-admin/includes/plugin.php'; echo get_plugins()['$1']['Version'] ?? wp_get_theme('$1')->get('Version');"; }
up() { wpe "wp_set_current_user(1); echo wp_json_encode(wp_get_ability('classic-monks/update-$1')->execute(array('$2' => '$3')));"; }
for pair in "plugin plugin_file $P_SAME same" "plugin plugin_file $P_OLD older" "theme stylesheet $T_SAME same" "theme stylesheet $T_OLD older"; do
	read -r kind key target which <<<"$pair"
	before=$(ver "$target")
	R=$(up "$kind" "$key" "$target")
	if [ "$which" = same ]; then want="^No newer version is offered\\. .+ is already at $before\\.\$"; else want="^The version offered \\(0\\.0\\.1\\) is older than the installed $before, so nothing was changed\\.\$"; fi
	check "stale: update-$kind $which offer not updated" "$(jq -c '[.updated, .previous_version == .version]' <<<"$R")" '[false,true]'
	check "stale: update-$kind $which offer message"     "$(jq -r '.message' <<<"$R" | grep -cE "$want")" 1
	check "stale: update-$kind $which version unchanged" "$(ver "$target")" "$before"
done
rm -f "$STALE"

# --- M5 update-translations: one pack that can't download
U=$(call update-translations)
check 'translation update runs (no approval)' "$U" '!~"cause":"approval"'
check 'failed pack reported'               "$(sc "$U" '| [.updated, .failed, .items[0].language, .items[0].updated]')" '[0,1,"de_DE",false]'
# Installing translations can clear WordPress's update cache, so the transient may be gone already.
wpe '$t = get_site_transient("update_core"); if ($t) { $t->translations = []; set_site_transient("update_core", $t); }' >/dev/null
check 'nothing to update'                  "$(sc "$(call update-translations)" .message)" '"Translations are up to date."'

# --- M13 update-core target (operator grant: always-ask tools run directly)
fake_updates # installing translations cleared WordPress's update cache
check 'app password still needs approval'  "$(call update-core '{"version":"9.9.0"}')" '~"cause":"approval"'
T=$(connect "${CM_ADMIN_USER:-admin}" "${CM_ADMIN_PASS:-admin}" 'WP Sites HQ' -d operator=1)
OP=$(jq -r .access_token <<<"$T")
check 'version not offered is refused'     "$(bcall "$OP" update-core '{"version":"9.9.9"}')" '~does not offer 9.9.9 for this site. Offered: 9.9.0 (en_US), 9.9.0 (de_DE)'
check 'locale not offered is refused'      "$(bcall "$OP" update-core '{"version":"9.9.0","locale":"fr_FR"}')" '~does not offer 9.9.0 fr_FR'
check 'locale needs a version'             "$(bcall "$OP" update-core '{"locale":"de_DE"}')" '~Name a version together with the locale'
check 'bad version is a validation error'  "$(bcall "$OP" update-core '{"version":"latest"}')" '~"cause":"validation"'
check 'current version is a no-op'         "$(sc "$(bcall "$OP" update-core "{\"version\":\"$WPV\"}")" '| [.updated, .message]')" '[false,"WordPress is already at that version."]'
check 'locale picks its own package'       "$(wpe 'echo wpshq_ai_find_core_offer("9.9.0", "de_DE")->locale;')" de_DE
check 'no locale: the site language'       "$(wpe 'echo wpshq_ai_find_core_offer("9.9.0")->locale;')" en_US
check 'no locale, site in de_DE'           "$(wpe 'add_filter("locale", function () { return "de_DE"; }); echo wpshq_ai_find_core_offer("9.9.0")->locale;')" de_DE
check 'no locale, site language not offered' "$(wpe 'add_filter("locale", function () { return "fr_FR"; }); echo wpshq_ai_find_core_offer("9.9.0")->locale;')" en_US
revoke_grant "$(jq -r .family <<<"$T")"

# Not tested here: an actual core download and install (needs WordPress.org packages).
done_checks
