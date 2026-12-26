#!/usr/bin/env bash
# Safe updates: update-plugin and update-theme check listed pages and the REST API before and after, and put the
# previous version back in the same request. Free plugin only, items that are not on WordPress.org.
# Run: bash tests/mcp/rollback.sh
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/oauth-lib.sh"
. "$(dirname "$0")/rollback-lib.sh"
reset_fixtures
check 'fixture pages answer' "$(code "$SITE/shop/") $(code "$SITE/broken/")" '200 500'

# --- A plugin whose new version fatals only on /shop/
state "$(offer_php plugins $PF plugin-shop) update_site_option('auto_update_plugins', ['$PF', 'other/other.php']);"
R=$(plugin_up '')
check 'plugin: put back in the same request' "$(sc "$R" '[.updated, .checked, .rolled_back, .status, .failed_path, .kept, .version, .active, .unchecked_paths]')" '[false,true,true,500,"/shop/",false,"1.0",true,[]]'
check 'plugin: the reason names page and fatal' "$(sc "$R" .reason)" '~/shop/ answered 500 after the update: PHP Fatal error: Uncaught Error: Call to undefined function cm_rb_shop_fatal() in ABSPATH/wp-content/plugins/cm-rb-plugin/cm-rb-plugin.php'
check 'plugin: automatic updates are off, and it says so' "$(sc "$R" .message) $(wpe 'echo wp_json_encode(get_site_option("auto_update_plugins"));')" '~Automatic updates for it were turned off." ["other\/other.php"]'
check 'plugin: 1.0 is on disk, complete' "$(ver plugins/$PF) $(ls "$PLUGINS/cm-rb-plugin" | tr '\n' ' ')" '1.0 assets cm-rb-plugin.php '
check 'plugin: the shop works' "$(code "$SITE/shop/")" 200
no_maintenance plugin
check 'plugin: nothing left in the temporary backup' "$(leftovers)" 0
check 'the checks only asked this site' "$(grep -cv "^$SITE/" "$UP/requests.log") $(LC_ALL=C sort -u "$UP/requests.log" | tr '\n' ' ')" "0 $SITE/ $SITE/?rest_route=%2F $SITE/shop/ "

# --- 404 on a page that worked is a break; pages broken or missing before are not
offer plugins $PF plugin-gone
R=$(plugin_up '')
check '404 on a page that worked is a break' "$(sc "$R" '[.rolled_back, .status, .failed_path, .reason]')" '[true,404,"/shop/","/shop/ answered 404 after the update."]'
offer plugins $PF plugin-good
R=$(op update-plugin "{\"plugin_file\":\"$PF\",\"safe\":true,\"check_paths\":[\"/broken/\",\"/not-there/\",\"/shop/\",\"/shop/\",\"/\"]}")
check 'pages broken before are left out and named' "$(sc "$R" '[.updated, .checked, .rolled_back, .status, .failed_path, .unchecked_paths, .kept, .version]')" '[true,true,false,200,null,["/broken/","/not-there/"],true,"1.1"]'

# --- The REST API alone breaks
reset_fixtures; offer plugins $PF plugin-rest
R=$(plugin_up '')
check 'a broken REST API alone is a break' "$(sc "$R" '[.rolled_back, .status, .failed_path, .version]')" '[true,500,"/?rest_route=/","1.0"]'
check 'and is named' "$(sc "$R" .reason)" '~The REST API answered 500 after the update: PHP Fatal error: Uncaught Error: Call to undefined function cm_rb_rest_fatal()'

# --- A plugin that is one file, outside a folder
offer plugins $SINGLE single-shop
R=$(plugin_up '' $SINGLE)
check 'single file: put back' "$(sc "$R" '[.rolled_back, .plugin_file, .version, .active]')" "[true,\"$SINGLE\",\"1.0\",true]"
check 'single file: only the old one on disk' "$(ver plugins/$SINGLE) $(ls -d "$PLUGINS/cm-rb-single" 2>/dev/null)" '1.0 '
check 'single file: the other plugins are there' "$(ver plugins/$PF)" 1.0
# WordPress itself would "restore" the folder "." here and empty wp-content/plugins.
state "update_option('cm_rb_fail', 1);"
check 'single file: a failed update fails' "$(plugin_up '' $SINGLE)" '~cm rb failed install'
check 'single file: and takes nothing along' "$(ver plugins/$SINGLE) $(ver plugins/$PF) $(ls "$PLUGINS" | grep -c wp-sites-hq)" '1.0 1.0 1'
check 'single file: still active, nothing left' "$(wpe "echo is_plugin_active('$SINGLE') ? 'on' : 'off';") $(leftovers)" 'on 0'
no_maintenance 'failed update'

# --- Themes: the child in use, then its parent
reset_fixtures
state "$(offer_php themes cm-rb-child cm-rb-child-shop) $(offer_php themes cm-rb-parent cm-rb-parent-shop) update_site_option('auto_update_themes', ['cm-rb-parent']);"
for t in cm-rb-child cm-rb-parent; do
    R=$(theme_up $t)
    check "$t: put back in the same request" "$(sc "$R" '[.stylesheet, .updated, .checked, .rolled_back, .status, .failed_path, .version]')" "[\"$t\",false,true,true,500,\"/shop/\",\"1.0\"]"
    check "$t: 1.0 on disk, still the child in use" "$(ver themes/$t/style.css) $(wpe 'echo get_stylesheet(), " ", get_template();')" '1.0 cm-rb-child cm-rb-parent'
    no_maintenance $t
done
check 'parent: automatic updates are off' "$(sc "$R" .message) $(wpe 'echo count(get_site_option("auto_update_themes"));')" '~Automatic updates for it were turned off." 0'
offer themes cm-rb-child cm-rb-child-good
R=$(theme_up cm-rb-child)
check 'a good theme update is checked and kept' "$(sc "$R" '[.updated, .checked, .rolled_back, .status, .kept, .version]')" '[true,true,false,200,true,"1.1"]'
no_maintenance 'good theme'
state "switch_theme('$OLD_THEME');"
R=$(theme_up cm-rb-parent)
check 'a theme not in use updates without checks' "$(sc "$R" '[.updated, .checked, .rolled_back, .kept, .version]')" '[true,false,false,true,"1.1"]'
reset_fixtures
R=$(op update-theme '{"stylesheet":"cm-rb-child"}')
check 'theme, old call: as before' "$(sc "$R" '[.updated, .version, .message, has("checked"), has("rolled_back")]')" '[true,"1.1","Theme updated.",false,false]'

done_checks
