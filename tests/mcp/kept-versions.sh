#!/usr/bin/env bash
# Kept versions: the store, restore-previous-version, rollback-plugin and list-plugin-versions (the fallbacks for sites
# without Classic Monks Pro), who may use them, attacks on them, the 14 days. Needs WordPress.org (Akismet's releases).
# (kept-apache.sh asks a real Apache for the kept files.)
# Run: bash tests/mcp/kept-versions.sh
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/oauth-lib.sh"
. "$(dirname "$0")/rollback-lib.sh"
wpe 'wpshq_kept_uninstall();' >/dev/null # other suites (m10) leave a copy
reset_fixtures
state "$(offer_php plugins $PF plugin-good) $(offer_php plugins $SINGLE single-good) $(offer_php themes cm-rb-child cm-rb-child-good)"

# --- Updates keep the old version, with and without checks
R=$(op update-plugin "{\"plugin_file\":\"$PF\"}")
check 'plugin: kept without checks too' "$(sc "$R" '[.updated, .kept, .version, has("checked")]')" '[true,true,"1.1",false]'
R=$(op update-plugin "{\"plugin_file\":\"$SINGLE\"}")
check 'single file: kept, active under its new name' "$(sc "$R" '[.updated, .kept, .plugin_file, .version, .active]')" "[true,true,\"$MOVED\",\"1.1\",true]"
check 'theme: kept' "$(sc "$(op update-theme '{"stylesheet":"cm-rb-child"}')" '[.updated, .kept, .version]')" '[true,true,"1.1"]'
S=$(op get-site-snapshot)
check 'the snapshot names the kept versions' "$(sc "$S" "[(.plugins[] | select(.plugin | startswith(\"cm-rb\")) | .kept_version), (.themes[] | select(.stylesheet | startswith(\"cm-rb\")) | .kept_version)]")" '["1.0","1.0","1.0",null]'
K=$(kept_dir)
check 'the store has a random name' "$([[ ${K##*/} =~ ^wpshq-kept-[0-9a-f]{32}$ ]] && echo yes)" yes
check 'and files that keep visitors out' "$(cd "$K" && LC_ALL=C ls -A | tr '\n' ' ')$(grep -c 'Require all denied' "$K/.htaccess") $(grep -c 'accessType="Deny"' "$K/web.config")" '.htaccess held index.php plugins themes web.config 1 1'
check 'nothing about it loads on every page' "$(wpe 'global $wpdb; echo $wpdb->get_var("SELECT COUNT(*) FROM $wpdb->options WHERE option_name LIKE \"wpshq\_kept%\" AND autoload NOT IN (\"off\", \"no\")");')" 0
check 'its name is hidden in log lines' "$(wpe "echo WPSHQ_AI_Activity_Log::redact('in /x/${K##*/}/plugins/a.php');")" 'in /x/wpshq-kept-[redacted]/plugins/a.php'

# --- Only the app's own sign-in may put versions back
T2=$(connect "${CM_ADMIN_USER:-admin}" "${CM_ADMIN_PASS:-admin}" 'Agent' -d scope=full -d 'toolsets[]=site' -d trusted=1); AG=$(jq -r .access_token <<<"$T2")
IN="{\"type\":\"plugin\",\"id\":\"$PF\",\"version\":\"1.0\"}"
check 'an agent does not see it'           "$(brpc "$AG" tools/list)" '!~restore-previous-version'
check 'an agent is refused'                "$(bcall "$AG" restore-previous-version "$IN")" '~Unknown tool'
check 'an MCP password is refused'         "$(call restore-previous-version "$IN")" '~Unknown tool'
RUN="$SITE/wp-json/wp-abilities/v1/abilities/classic-monks/restore-previous-version/run"
refused() { [[ $1 =~ ^40[134]$ ]] && echo refused || echo "$1"; }
check 'an application password is refused' "$(refused "$(code -u "$PLAIN" -H 'Content-Type: application/json' -d "{\"input\":$IN}" "$RUN")")" refused
JAR=$(mktemp); OAUTH_JARS+=("$JAR"); login "$JAR"
NONCE=$(curl -sk -b "$JAR" "$SITE/wp-admin/admin-ajax.php?action=rest-nonce")
check 'a browser session is refused'       "$(refused "$(code -b "$JAR" -H "X-WP-Nonce: $NONCE" -H 'Content-Type: application/json' -d "{\"input\":$IN}" "$RUN")")" refused
check 'PHP code as an administrator too'   "$(wpe "wp_set_current_user(1); \$r = wp_get_ability('classic-monks/restore-previous-version')->execute(json_decode('$IN', true)); echo is_wp_error(\$r) ? \$r->get_error_code() : 'ran';")" cm_operator_only
check 'its permission follows the type'    "$(wpe "\$a = wp_get_ability('classic-monks/restore-previous-version'); wp_set_current_user(1); add_filter('map_meta_cap', function (\$caps, \$cap) { return 'update_themes' === \$cap ? ['do_not_allow'] : \$caps; }, 10, 2); foreach (['plugin', 'theme'] as \$t) echo true === \$a->check_permissions(['type' => \$t, 'id' => 'x', 'version' => '1']) ? 'yes ' : 'no ';")" 'yes no '
revoke_grant "$(jq -r .family <<<"$T2")"
check 'still 1.1' "$(ver plugins/$PF)" 1.1

# --- Attacks on type, id and version: they only ever pick an entry of the index
for a in "plugin|../../wp-config.php|1.0" "plugin|cm-rb-plugin/../../../wp-config.php|1.0" "plugin|cm-rb-plugin/other.php|1.0" "plugin|/etc/passwd|1.0" "plugin|cm-rb-plugin|1.0" "theme|../plugins/cm-rb-plugin|1.0" "theme|cm-rb-child/../cm-rb-parent|1.0" "theme|$PF|1.0" "plugin|$PF|1.1" "plugin|$PF|1.0/../.." "plugin|$PF|01.0" "theme|cm-rb-parent|1.0"; do
    IFS='|' read -r t i v <<<"$a"
    check "restore $t $i $v is refused" "$(restore "$t" "$i" "$v")" '~cm_no_kept_version'
done
check 'the error names the item' "$(restore plugin nope/nope.php 1)" '~This site has no earlier copy of nope\/nope.php.'
check 'another property is refused' "$(op restore-previous-version "{\"type\":\"plugin\",\"id\":\"$PF\",\"version\":\"1.0\",\"path\":\"/tmp\"}")" '~"isError":true'
# Even an index somebody wrote into the database leads nowhere outside the store.
mkdir -p "$K/outside"; echo x >"$K/outside/x.php"
wpe '$i = get_site_option("wpshq_kept"); $e = ["id" => "../outside/x.php", "file" => "../outside/x.php", "name" => "x", "version" => "1", "at" => time()]; $i["plugins/../outside"] = $e; $i["plugins/cm-rb-evil"] = ["id" => "cm-rb-evil/a.php", "file" => "../../uploads/a.php"] + $e; update_site_option("wpshq_kept", $i);' >/dev/null
mkdir -p "$K/plugins/cm-rb-evil"
check 'a forged index entry is refused' "$(restore plugin ../outside/x.php 1)$(restore plugin cm-rb-evil/a.php 1)" '~cm_no_kept_version'
check 'and moved nothing' "$(ls -d "$K/outside/x.php" "$K/plugins/cm-rb-evil" | wc -l | tr -d ' ') $(ls "$CONTENT/uploads" | grep -c '^a.php')" '2 0'
wpe '$i = get_site_option("wpshq_kept"); unset($i["plugins/../outside"], $i["plugins/cm-rb-evil"]); update_site_option("wpshq_kept", $i);' >/dev/null

# --- Putting back
state "update_site_option('auto_update_plugins', ['$PF']);"
R=$(op restore-previous-version "{\"type\":\"plugin\",\"id\":\"$PF\",\"version\":\"1.0\",\"reason\":\"test\"}")
check 'plugin: put back' "$(sc "$R" '[.type, .id, .from, .to, .auto_update_turned_off, .message]')" "[\"plugin\",\"$PF\",\"1.1\",\"1.0\",true,\"CM RB Plugin 1.0 was put back. Automatic updates for it were turned off.\"]"
check 'plugin: 1.0 complete, active' "$(ver plugins/$PF) $(ls "$PLUGINS/cm-rb-plugin" | tr '\n' ' ')$(wpe "echo is_plugin_active('$PF') ? 'on' : 'off';")" '1.0 assets cm-rb-plugin.php on'
check 'plugin: only once' "$(restore plugin $PF 1.0)" '~cm_no_kept_version'
R=$(restore plugin $MOVED 1.0)
check 'single file: put back under its old name' "$(sc "$R" '[.id, .from, .to, .auto_update_turned_off]')" "[\"$SINGLE\",\"1.1\",\"1.0\",false]"
check 'single file: active, the folder is gone' "$(ver plugins/$SINGLE) $(wpe "echo is_plugin_active('$SINGLE') ? 'on' : 'off';") $(ls -d "$PLUGINS/cm-rb-single" 2>/dev/null)" '1.0 on '
R=$(restore theme cm-rb-child 1.0)
check 'theme: put back, still in use' "$(sc "$R" '[.type, .id, .from, .to]') $(wpe 'echo get_stylesheet(), " ", wp_get_theme()->get("Version");')" '["theme","cm-rb-child","1.1","1.0"] cm-rb-child 1.0'
no_maintenance restore
check 'nothing left in the temporary backup' "$(leftovers)" 0
# Files that cannot be moved: nothing changes, and it says what is installed.
op update-plugin "{\"plugin_file\":\"$PF\"}" >/dev/null
chmod 555 "$PLUGINS"
R=$(restore plugin $PF 1.0)
chmod 755 "$PLUGINS"
check 'no write access: says what is installed' "$R" '~CM RB Plugin 1.0 could not be put back: WordPress could not move the files. Version 1.1 is still installed.'
check 'no write access: 1.1 works on, the copy is still there' "$(ver plugins/$PF) $(wpe "echo is_plugin_active('$PF') ? 'on' : 'off';") $(kept_version plugin $PF)" '1.1 on "1.0"'
no_maintenance 'failed restore'

# --- The fallback tools
L=$(op list-plugin-versions "{\"plugin\":\"$PF\"}")
check 'list: the kept version of a premium plugin' "$(sc "$L" '[.plugin, .installed, .latest, .skip_updates, .source, .versions, .notice]')" "[\"$PF\",\"1.1\",\"\",false,\"saved\",[{\"version\":\"1.0\",\"source\":\"archive\",\"current\":false}],\"\"]"
check 'rollback-plugin needs approval, also for a trusted app' "$(call rollback-plugin "{\"plugin\":\"$PF\",\"version\":\"1.0\"}")" '~"cause":"approval"'
rb() { op rollback-plugin "$(jq -nc --arg p "$1" --arg v "$2" '{plugin: $p, version: $v}')"; }
check 'never upgrades'                     "$(rb $PF 1.1)$(rb $PF 9.0)" '~is not older than the installed 1.1'
for v in 0.9 '1.0.zip/../../x' '1.0?x' '0/../../evil'; do check "premium plugin: version $v is not available" "$(rb $PF "$v")" '~cm_rollback_version'; done
for p in ../../wp-config.php cm-rb-plugin/../x.php /etc/passwd cm-rb-plugin; do check "plugin $p is not installed" "$(rb $p 1.0)" '~cm_rollback_not_installed'; done
check 'the plugin that runs the connection is refused' "$(rb wp-sites-hq/wp-sites-hq.php 0.1)" '~cm_rollback_self'
state "update_option('cm_rb_bad_version', 'Plugin 1.0');"
R=$(rb $PF 1.0)
check 'an older version that breaks the site: the newer one comes back' "$R" '~Version 1.0 broke the site, so 1.1 was put back. The home page answered 500'
check 'and works' "$(ver plugins/$PF) $(wpe "echo is_plugin_active('$PF') ? 'on' : 'off';") $(leftovers)" '1.1 on 0'
no_maintenance 'broken rollback'
state "delete_option('cm_rb_bad_version');" # before 1.0 is on disk again: it would break WP-CLI too
reset_fixtures; op update-plugin "{\"plugin_file\":\"$PF\"}" >/dev/null
check 'rollback-plugin uses the kept copy' "$(sc "$(rb $PF 1.0)" '[.plugin, .from, .to, .message]')" "[\"$PF\",\"1.1\",\"1.0\",\"CM RB Plugin 1.0 was put back.\"]"
check 'a plugin without copies: says why' "$(op list-plugin-versions "{\"plugin\":\"$PF\"}")" '~This plugin is not on WordPress.org'
# A real plugin: older releases from WordPress.org.
AK=akismet/akismet.php; AKV=$(ver plugins/$AK)
L=$(op list-plugin-versions "{\"plugin\":\"$AK\"}")
check 'Akismet: at most 20 older releases, newest first' "$(sc "$L" "[.source, (.versions | length), ([.versions[].source] | unique), ([.versions[].version] | index(\"$AKV\")), (.versions[0].version != .versions[19].version)]")" '["wporg",20,["wporg"],null,true]'
OLDER=$(sc "$L" '.versions[0].version' | tr -d '"')
state "update_option('cm_rb_fail', 1); activate_plugin('$AK', '', false, true);"
ak() { echo "$(ver plugins/$AK) $(wpe "echo is_plugin_active('$AK') ? 'on' : 'off';") $(leftovers)"; }
check 'Akismet: a failed install fails' "$(rb $AK "$OLDER")" '~cm rb failed install'
check '... and changes nothing: still there, still on' "$(ak)" "$AKV on 0"
state "delete_option('cm_rb_fail');"
check 'Akismet: back to an older release' "$(sc "$(rb $AK "$OLDER")" '[.from, .to]') $(ver plugins/$AK)" "[\"$AKV\",\"$OLDER\"] $OLDER"
check '... and it is still on, nothing left' "$(ak)" "$OLDER on 0"
state "deactivate_plugins('$AK', true);"
no_maintenance 'WordPress.org rollback'

# --- 14 days
reset_fixtures; op update-plugin "{\"plugin_file\":\"$PF\"}" >/dev/null; op update-theme '{"stylesheet":"cm-rb-child"}' >/dev/null
check 'the cleanup is planned daily' "$(wpe 'echo wp_get_schedule("wpshq_kept_prune");')" daily
mkdir -p "$K/themes/unknown" "$K/held/$(($(date +%s) - 4000))-died" "$K/held/$(date +%s)-running"
wpe '$i = get_site_option("wpshq_kept"); $i["plugins/cm-rb-plugin"]["at"] = time() - 14 * DAY_IN_SECONDS - 60; $i["themes/cm-rb-child"]["at"] = time() - 14 * DAY_IN_SECONDS + 600; $i["themes/gone"] = ["id" => "gone", "file" => "gone", "name" => "Gone", "version" => "1", "at" => time() - 7200]; update_site_option("wpshq_kept", $i);' >/dev/null
check 'an expired copy is no longer offered' "$(kept_version plugin $PF) $(restore plugin $PF 1.0)" '~cm_no_kept_version'
# As cron runs it, with the connector switched off.
wpe 'update_option("cm_mcp_enabled", 0);' >/dev/null
wpe 'do_action("wpshq_kept_prune");' >/dev/null
wpe 'update_option("cm_mcp_enabled", 1);' >/dev/null
check 'cleanup: old copies, unknown folders and lost entries go; the rest stays' "$(ls "$K/plugins" "$K/themes" | tr '\n' ' ')$(wpe 'echo implode(" ", array_keys(get_site_option("wpshq_kept")));')" "$K/plugins:  $K/themes: cm-rb-child themes/cm-rb-child"
check 'cleanup: files of an update that died go, of a running one stay' "$(ls "$K/held" | sed 's/^[0-9]*-//' | tr '\n' ' ')" 'running '
rm -rf "${K:?}/held/"*-running
wpe 'delete_site_option("wpshq_kept"); do_action("wpshq_kept_prune");' >/dev/null
check 'nothing kept: nothing planned' "$(wpe 'echo wp_next_scheduled("wpshq_kept_prune") ? "planned" : "no";') $(ls "$K/themes" | wc -l | tr -d ' ')" 'no 0'

check 'no PHP notices from the new code' "$(grep -E 'PHP (Warning|Notice|Deprecated)' "$CONTENT/debug.log" | grep -cE 'kept-versions|safe-updates|rollback-plugin|restore-previous|_doing_it_wrong|already registered')" 0
done_checks
