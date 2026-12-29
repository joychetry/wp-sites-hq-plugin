#!/usr/bin/env bash
# A network of sites, restored and undone as a whole: a site made since the backup and one deleted since, the connections of
# apps on each site, who may manage the network, what all sites gained, and that no site of it changes meanwhile. Then the same
# network dead, with the restore file put there by hand.
# Run: CM_DB=mariadb CM_MULTISITE=1 bash tests/mcp/ci.sh restore-network   (without CM_MULTISITE it makes the site a network, so it goes last)
. "$(dirname "$0")/lib.sh"
if [[ -z $(wpe 'echo is_multisite() ? 1 : "";') ]]; then
    (cd "$SITE_ROOT" && $WP_CMD core multisite-convert --quiet && $WP_CMD plugin activate wp-sites-hq --network --quiet) >/dev/null 2>&1
fi
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
. "$(dirname "$0")/restore-hand-lib.sh"
differs() { rs differs "$WORK/$1" "$WORK/$2" | jq -r 'join(" ")'; }
sub() { (cd "$SITE_ROOT" && $WP_CMD --url="$SITE/$1" eval "$2" 2>/dev/null); } # SITE PHP
new_site() { (cd "$SITE_ROOT" && $WP_CMD site create --slug="$1" --porcelain 2>/dev/null); sub "$1" 'update_option("cm_mcp_enabled", 1); update_option("permalink_structure", "/%postname%/"); flush_rewrite_rules(); WPSHQ_MCP_OAuth::install(); WPSHQ_AI_Activity_Log::init();' >/dev/null; }
# sign_in SITE USER_ID [operator]: a connection on one site of the network, as "token family".
sign_in() {
    sub "$1" "global \$wpdb; \$t = 'cmat_' . bin2hex(random_bytes(32)); \$f = bin2hex(random_bytes(16)); \$wpdb->insert(\$wpdb->prefix . 'cm_mcp_oauth_tokens', ['token_hash' => hash('sha256', \$t), 'type' => 'access', 'family' => \$f, 'user_id' => $2, 'client_key' => 'x', 'client_name' => 'x', 'resource' => WPSHQ_MCP_Server::endpoint_url(), 'created_at' => time(), 'expires_at' => time() + 86400]); WPSHQ_MCP_Server::save_connection_settings($2, 'oauth:' . \$f, 'full', array_keys(WPSHQ_MCP_Server::toolsets())); if ('${3:-}') WPSHQ_MCP_Approvals::make_operator($2, 'oauth:' . \$f); echo \$t, ' ', \$f;"
}
ask_on() { local with=${4:-'{}'}; curl -s -H "Authorization: Bearer ${2%% *}" -H 'Content-Type: application/json' -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$3\",\"params\":$with}" "$SITE/${1:+$1/}wp-json/classic-monks/v1/mcp"; }
works() { ask_on "$1" "$2" tools/list | jq -r 'if .result then "works" else "refused" end' 2>/dev/null || echo refused; }
person() { wpe "echo wp_insert_user(['user_login' => '$1', 'user_pass' => 'cm-pass', 'user_email' => '$1@example.com', 'role' => 'subscriber']);"; }
names() { jq -r '[.[].login | select(IN("admin", "cm_super", "cm_two", "cm_new"))] | sort | join(" ")'; }

# --- The day of the backup: the main site and two more
rs_site
TWO=$(new_site two) THREE=$(new_site three)
SUPER=$(person cm_super) LOCAL=$(person cm_two) KEPT=$(person cm_kept) OWNER=$(person cm_owner)
wpe "grant_super_admin($SUPER);" >/dev/null
sub two "add_user_to_blog($TWO, $OWNER, 'administrator'); add_user_to_blog($TWO, $LOCAL, 'administrator'); add_user_to_blog($TWO, $KEPT, 'administrator'); update_option('cm_rs', 'before'); \$p = wp_insert_post(['post_title' => 'Two, before', 'post_status' => 'publish']); update_option('cm_rs_post', \$p); global \$wpdb; \$wpdb->insert(\$wpdb->prefix . 'cm_ai_log', ['ability' => 'classic-monks/x', 'status' => 'approved', 'created_at' => '2026-01-01 00:00:00']); update_option('cm_ai_similar_x', 5);" >/dev/null
sub three "add_user_to_blog($THREE, $OWNER, 'administrator'); update_option('cm_rs', 'before');" >/dev/null
OF_KEPT=$(sign_in two "$KEPT") OF_LOCAL=$(sign_in two "$LOCAL") OF_SUPER=$(sign_in '' "$SUPER") OF_ENDED=$(sign_in two "$KEPT") ON_THREE=$(sign_in three "$OWNER") OF_OWNER=$(sign_in two "$OWNER")
check 'before: every connection works on its site' "$(works two "$OF_KEPT") $(works two "$OF_LOCAL") $(works '' "$OF_SUPER") $(works two "$OF_ENDED") $(works three "$ON_THREE") $(works two "$OF_OWNER")" 'works works works works works works'
curl -s "$SITE/" >/dev/null; curl -s "$SITE/two/" >/dev/null
# WordPress leaves the tables of plugins behind when a site is deleted.
sql "CREATE TABLE wp_77_cm_ai_log LIKE wp_${TWO}_cm_ai_log; INSERT INTO wp_77_cm_ai_log SELECT * FROM wp_${TWO}_cm_ai_log WHERE ability = 'classic-monks/x'"
rs backup "$WORK/b" >/dev/null; snap original
check 'the backup is of the whole network' "$(jq -c '[.start.multisite, ([.tables[].name | select(test("^wp_('"$TWO|$THREE"')_options$"))] | length)]' "$WORK/b/backup.json")" '[true,2]'
check 'and names those who manage it and each of its sites' "$(jq .start.people.admins "$WORK/b/backup.json" | names)" 'admin cm_super cm_two'

# --- A week later: a site more, one less, others may do less
sleep 1.1; SINCE=$(date +%s); sleep 1.1
rs_damage
wpe "revoke_super_admin($SUPER); require_once ABSPATH . 'wp-admin/includes/ms.php'; wp_delete_site($THREE);" >/dev/null
sub two "(new WP_User($LOCAL, '', $TWO))->set_role('editor'); update_option('cm_rs', 'after'); wp_insert_post(['post_title' => 'Two, after', 'post_status' => 'publish']); wp_update_post(['ID' => get_option('cm_rs_post'), 'post_content' => 'hacked']); WPSHQ_MCP_OAuth::revoke_family('${OF_ENDED#* }'); global \$wpdb; \$wpdb->query(\"UPDATE {\$wpdb->prefix}cm_ai_log SET status = 'used'\");" >/dev/null
FOUR=$(new_site four); NEW=$(person cm_new)
sub four "add_user_to_blog($FOUR, $NEW, 'administrator'); wp_insert_post(['post_title' => 'Four', 'post_status' => 'publish']); wp_insert_comment(['comment_post_ID' => 1, 'comment_content' => 'four']);" >/dev/null
OF_FOUR=$(sign_in four 1) OF_NEW=$(sign_in four "$NEW") OPERATOR=$(sign_in two 1 operator)
bcallt backup-start >/dev/null; curl -s "$SITE/" >/dev/null; curl -s "$SITE/two/" >/dev/null; curl -s "$SITE/four/" >/dev/null; snap damaged
G=$(bcallt backup-start "{\"since\":$SINCE}")
check 'what all sites gained: the main one 1, the second 1, the new one its own two and 1' "$(jq -c '.gained | [.posts, .changed, .users]' <<<"$G")" '[5,2,2]'
check 'and who is an administrator now and not then' "$(jq -c '.gained.admins' <<<"$G")" '["cm_new"]'

# --- From the main site only
BEGIN='{"name":"wpshq-restore-0123456789abcdef0123456789abcdef.php","secret_sha256":"'$(printf 0%.0s {1..64})'","expires_at":'$(($(date +%s) + 3600))',"work":"0123456789abcdef0123456789abcdef"}'
check 'on another site of the network it says where' "$(ask_on two "$OPERATOR" tools/call "{\"name\":\"restore-begin\",\"arguments\":$BEGIN}" | jq -r .result.structuredContent.error)" "This is one site in a network. Restore it from ${SITE#*://}."
check 'and leaves nothing' "$(find "$SITE_ROOT" "$CONTENT" -maxdepth 1 -name 'wpshq-restore-*')" ''
check 'from the main site it begins' "$(rs begin | jq -c 'has("url")')" true
SENT=$(rs send "$WORK/b"); echo "sent: $SENT"
check 'automatic updates wait on every site' "$(wpe 'echo apply_filters("automatic_updater_disabled", false) ? "wait" : "run";') $(sub two 'echo apply_filters("automatic_updater_disabled", false) ? "wait" : "run";')" 'wait wait'
WRITE='{"name":"create-post","arguments":{"title":"x"}}'
check 'and apps change nothing on another site either' "$(ask_on two "$OF_KEPT" tools/call "$WRITE" | jq -r .result.structuredContent.code)" cm_restore_open
check 'it is switched' "$(rs switch)" '{"done": true}'
snap restored
# Only what belongs to connections, and the counters of the tools, differ from the day of the backup.
check 'every file and row of every site is as on the day of the backup' "$(differs original restored | tr ' ' '\n' | grep -vE '^cm-new-waf.php$|cm-waf-log|_cm_ai_log|_cm_mcp_oauth_tokens|^structure:|^wp_([0-9]+_)?options$|^wp_usermeta$')" ''
curl -s "$SITE/two/" >"$WORK/two"; sleep 1.1; curl -s "$SITE/two/" >/dev/null
check 'the second visit, to another site, plans the cleanup on the main one' "$(wpe 'echo wp_next_scheduled("wpshq_restore_prune") ? "yes" : "no";') $(sub two 'echo wp_next_scheduled("wpshq_restore_prune") ? "yes" : "no";')" 'yes no'
check 'the deleted site is back, the new one is gone' "$(sub three 'echo get_option("cm_rs");') $(sql 'SELECT GROUP_CONCAT(path ORDER BY blog_id) FROM wp_blogs') $(sql "SHOW TABLES LIKE 'wp\\_${FOUR}\\_%'")" 'before /,/two/,/three/ '
check 'the second one shows that day' "$(sub two 'echo get_option("cm_rs"), " ", get_post(get_option("cm_rs_post"))->post_content;')" 'before '

# --- Connections, on each site
check "the app's own goes on, on the main site and on another" "$(works '' "$BK_TOKEN") $(works two "$OPERATOR")" 'works works'
check 'an agent of an administrator of another site goes on there' "$(works two "$OF_KEPT")" works
check 'one that was ended since stays ended, also on the site that is back' "$(works two "$OF_ENDED") $(works three "$ON_THREE")" 'refused refused'
check 'whoever gets rights back on one site, or over the network, brings no connection along' "$(works two "$OF_LOCAL") $(works '' "$OF_SUPER")" 'refused refused'
check 'not even one on another site, where nothing changed for them' "$(works two "$OF_OWNER")" refused
check 'nor their settings' "$(sql "SELECT COUNT(*) FROM wp_usermeta WHERE user_id IN ($LOCAL, $SUPER) AND meta_key LIKE 'cm\\_mcp\\_%' AND meta_value <> 'a:0:{}'")" 0
check 'no approval and no allowance of then, on another site too' "$(sql "SELECT status FROM wp_${TWO}_cm_ai_log WHERE ability = 'classic-monks/x'") $(sql "SELECT COUNT(*) FROM wp_${TWO}_options WHERE option_name LIKE 'cm\\_ai\\_similar\\_%'")" 'expired 0'
check 'nor of a site that is deleted, whose number the next one gets' "$(sql 'SELECT status FROM wp_77_cm_ai_log')" expired
check 'nobody is signed in on any site' "$(sql "SELECT COUNT(*) FROM wp_usermeta WHERE meta_key = 'session_tokens'")" 0

# --- Undo
lets_in() { echo "$(sub "$1" 'echo get_option("cm_mcp_enabled") ? "lets in" : "off", get_option("wpshq_mcp_parked") ? " parked" : "";')"; }
sub two "wp_insert_comment(['comment_post_ID' => 1, 'comment_content' => 'since the switch']); WPSHQ_MCP_OAuth::revoke_family('${OF_KEPT#* }');" >/dev/null
check 'what another site gained since the switch is named before an undo' "$(ask '{"do":"state"}' | jq -c .gained.comments)" 1
check 'it is undone' "$(rs undo)" '{"done": true}'; snap undone
check 'every site is what it was' "$(differs damaged undone | tr ' ' '\n' | grep -vE '^cm-waf.php$|_cm_ai_log|_cm_mcp_oauth_tokens|^structure:|^wp_([0-9]+_)?options$|^wp_usermeta$')" ''
curl -s "$SITE/four/" >/dev/null
check 'the connection on the new site is back, and so is the one of the app' "$(works four "$OF_FOUR") $(works two "$OPERATOR")" 'works works'
check 'but not of somebody the backup did not know, as on a single site' "$(works four "$OF_NEW")" refused
check 'one that was ended after the switch is not' "$(works two "$OF_KEPT")" refused
# Once more, and now a site made after the switch gets the number of the one that comes back.
rs switch >/dev/null; curl -s "$SITE/" >/dev/null; FIVE=$(new_site five); OF_FIVE=$(sign_in five 1); sub five 'update_option("wpshq_mcp_parked", ["x"]);' >/dev/null
check 'a site made after the switch gets the number of another one, and lets apps in' "$FIVE $(works five "$OF_FIVE") $(lets_in five)" "$FOUR works lets in parked"
rs undo >/dev/null; curl -s "$SITE/four/" >/dev/null
check 'back again, the other one has none of its connections, and lets nobody in because of it' "$(sql "SELECT COUNT(*) FROM wp_${FOUR}_cm_mcp_oauth_tokens WHERE family = '${OF_FIVE#* }'") $(lets_in four)" '0 off'
rs discard >/dev/null; check 'and nothing is left' "$(find "$SITE_ROOT" -name 'wpshq-restore-*' ! -name wpshq-restore-done.php; sql 'SHOW TABLES' | grep wpshq)" ''

# --- A site that comes back finds its number taken by another one
wpe "require_once ABSPATH . 'wp-admin/includes/ms.php'; wp_delete_site($FOUR);" >/dev/null; sql "ALTER TABLE wp_blogs AUTO_INCREMENT = $THREE"
SIX=$(new_site six); sub six 'update_option("wpshq_mcp_parked", ["x"]);' >/dev/null
rs begin >/dev/null; rs send "$WORK/b" >/dev/null; rs switch >/dev/null; curl -s "$SITE/" >/dev/null
check 'whether apps may connect is not taken from the one that had its number' "$SIX $(sub three 'echo home_url();') $(lets_in three)" "$THREE $SITE/three off"
rs undo >/dev/null; curl -s "$SITE/" >/dev/null; check 'nor on the way back' "$(sub six 'echo home_url();') $(lets_in six)" "$SITE/six off"; rs discard >/dev/null

# --- A site that stays but only now has apps
STILL=$(sign_in two "$KEPT")
python3 - "$WORK/b/backup.json" "wp_${TWO}_cm_mcp_oauth_tokens" <<'PY'
import json, os, sys
b = json.load(open(sys.argv[1])); at = [t["name"] for t in b["tables"]].index(sys.argv[2]); d = os.path.dirname(sys.argv[1])
del b["tables"][at]; os.unlink(f"{d}/t{at + 1}.sql")
for n in range(at + 1, len(b["tables"]) + 1): os.rename(f"{d}/t{n + 1}.sql", f"{d}/t{n}.sql")
json.dump(b, open(sys.argv[1], "w"))
PY
rs begin >/dev/null; rs send "$WORK/b" >/dev/null; check 'a backup of before a site had apps can be restored' "$(rs switch)" '{"done": true}'
curl -s "$SITE/" >/dev/null; check 'and the app connected there since goes on' "$(works two "$STILL")" works
check 'keep' "$(rs keep)" '{"done": true}'

# --- The same network dead: no file and no table, and the restore file put there by hand
curl -s "$SITE/" >/dev/null; wpe "update_site_option('wpshq_mcp_parked', ['x']);" >/dev/null; sub two "update_option('cm_ai_similar_x', 5);" >/dev/null
check 'before: connections on two sites' "$(works two "$STILL") $(works '' "$BK_TOKEN")" 'works works'
rs backup "$WORK/d" >/dev/null; snap whole; dump wp >"$WORK/wp.sql"; load wp_was "$WORK/wp.sql"
mariadb_sql -N -B wp_was -e "SHOW TABLES" | sed -n 's/^\(wp_\([0-9]*_\)\?\)cm_mcp_oauth_tokens$/\1/p' >"$WORK/prefixes"
while read -r x; do echo "DELETE FROM ${x}cm_mcp_oauth_tokens; DELETE FROM ${x}options WHERE option_name IN ('wpshq_mcp_parked', 'cm_ai_similar_x');"; done <"$WORK/prefixes" | mariadb_sql --force wp_was 2>/dev/null # one of a site that was deleted has no options
mariadb_sql wp_was -e "DELETE FROM wp_usermeta WHERE meta_key IN ('session_tokens', '_application_passwords') OR meta_key LIKE 'cm\\_mcp\\_%'; DELETE FROM wp_sitemeta WHERE meta_key = 'wpshq_mcp_parked'"
dead; rs hand "$WORK/d" "$SITE_ROOT" >/dev/null; ask '{"do":"open"}' >/dev/null
check 'by hand: the wp-config.php of the backup makes it a network' "$(rs use backup "$WORK/d" | jq -c .use)" '{"config":"backup"}'
rs send "$WORK/d" >/dev/null; check 'by hand: switched' "$(rs switch)" '{"done": true}'; snap restored
check 'by hand: every file' "$(files_differ whole restored | grep -v '^wp_')" ''
check 'by hand: every table of every site, but for the sign-ins' "$(diff <(tables_of wp_was) <(tables_of wp)) $(BUT=$(sed 's/$/cm_ai_log/' "$WORK/prefixes" | xargs) compare_db wp_was | grep -v ' tables$') $(wc -l <"$WORK/prefixes")" '  4'
check 'by hand: the sites answer, and no app is let in on any' "$(code "$SITE/") $(code "$SITE/two/") $(works two "$STILL") $(works '' "$BK_TOKEN")" '200 200 refused refused'
check 'by hand: undone, nothing is there' "$(rs undo) $(rs discard) $(ls -A "$SITE_ROOT") $(sql 'SHOW TABLES' | wc -l)" '{"done": true} {"done": true, "file_left": false}  0'
rs hand "$WORK/d" "$SITE_ROOT" >/dev/null; ask '{"do":"open"}' >/dev/null; rs use backup "$WORK/d" >/dev/null; rs send "$WORK/d" >/dev/null; rs switch >/dev/null
check 'by hand: once more, and kept' "$(rs keep)" '{"done": true, "file_left": false}'; mariadb_sql -e 'DROP DATABASE wp_was'

# --- What the plugin planned goes with it, on every site
sub two 'wp_schedule_event(time() + 999, "daily", "wpshq_restore_prune");' >/dev/null
wpe 'require_once WP_PLUGIN_DIR . "/wp-sites-hq/connector/uninstall.php"; wpshq_connector_uninstall("wp-sites-hq/wp-sites-hq.php");' >/dev/null
check 'uninstalled: no cleanup is planned on any site' "$(wpe 'echo wp_next_scheduled("wpshq_restore_prune") ? "yes" : "no";') $(sub two 'echo wp_next_scheduled("wpshq_restore_prune") ? "yes" : "no";')" 'no no'
rs_clean; backup_done
