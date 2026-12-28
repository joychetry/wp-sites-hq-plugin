#!/usr/bin/env bash
# A restore and its undo on a real site: files, folders, links and tables come back exactly, connections of apps neither end
# nor gain anything, the object cache of the other database is cleared, and what is left when it is over. Then parts of a
# backup, what the site gained, and everything that stops a restore before it touches the site.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh restore   (also on a small host: CM_PHP_INI="-d memory_limit=64M -d max_execution_time=30")
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
snap() { rs snapshot "$SITE_ROOT" "$WORK/$1" >/dev/null; }
differs() { rs differs "$WORK/$1" "$WORK/$2" | jq -r 'join(" ")'; }
family() { jq -r .family <<<"$1"; }
token() { jq -r .access_token <<<"$1"; }
works() { brpc "$1" tools/list | jq -r 'if .result then "works" else "refused" end' 2>/dev/null || echo refused; }
LOG='wp_cm_ai_log wp_options structure: wp_cm_ai_log' # the tools write in the log and count; the restore file doesn't
leftover() { find "$SITE_ROOT" -name 'wpshq-restore-*' -o -name .maintenance; sql 'SHOW TABLES' | grep wpshq; }

# An object cache that outlives requests, as Redis does.
{
    sed 's/new WP_Object_Cache()/new CM_Kept_Cache()/' "$SITE_ROOT/wp-includes/cache.php"
    cat <<PHP
class CM_Kept_Cache extends WP_Object_Cache {
	public function __construct() {
		parent::__construct();
		\$this->cache = unserialize( (string) @file_get_contents( '$WORK/cache' ) ) ?: array();
		register_shutdown_function( function () { file_put_contents( '$WORK/cache', serialize( \$this->cache ), LOCK_EX ); } );
	}
}
PHP
} >"$CONTENT/object-cache.php"
rs_site; fixtures
wpe 'wp_insert_user(["user_login" => "cm_was_admin", "user_pass" => "cm-pass", "user_email" => "a@example.com", "role" => "administrator"]); wp_insert_user(["user_login" => "cm_gone", "user_pass" => "cm-pass", "user_email" => "b@example.com", "role" => "administrator"]);' >/dev/null

# --- Connections on the day of the backup
KEPT=$(connect admin admin 'Kept agent' -d scope=read -d 'toolsets[]=site')
REVOKED=$(connect admin admin 'Revoked later' -d scope=full -d 'toolsets[]=site')
DEMOTED=$(connect cm_was_admin cm-pass 'Of an editor' -d scope=full -d 'toolsets[]=site')
read -r _ OLD_UUID OLD_PASS <<<"$(mint 285c2739-211b-4f6f-98fb-121e7d24d97b)"
read -r _ OTHER_UUID OTHER_PASS <<<"$(mint '')"
wpe "update_user_meta(1, 'cm_mcp_scopes', ['$OLD_UUID' => 'full'] + get_user_meta(1, 'cm_mcp_scopes', true)); update_option('cm_ai_similar_x', 5); global \$wpdb; \$wpdb->insert(\$wpdb->prefix . 'cm_ai_log', ['ability' => 'classic-monks/x', 'status' => 'approved', 'created_at' => '2026-01-01 00:00:00']);" >/dev/null
APPROVED="SELECT status FROM wp_cm_ai_log WHERE ability = 'classic-monks/x'"
curl -s "$SITE/" >/dev/null
rs backup "$WORK/b" >/dev/null; snap original

# --- A week later
sleep 1.1; SINCE=$(date +%s); sleep 1.1
rs_damage
revoke_grant "$(family "$REVOKED")"; revoke "$OLD_UUID"
wpe "(new WP_User(0, 'cm_was_admin'))->set_role('editor'); require_once ABSPATH . 'wp-admin/includes/user.php'; wp_delete_user(get_user_by('login', 'cm_gone')->ID, 1); \$t = get_user_meta(1, 'cm_mcp_toolsets', true); \$t['oauth:$(family "$KEPT")'] = ['content']; update_user_meta(1, 'cm_mcp_toolsets', \$t); update_option('cm_ai_similar_x', 9);" >/dev/null
sql "UPDATE wp_cm_ai_log SET status = 'used' WHERE ability = 'classic-monks/x'"
NEW=$(connect admin admin 'New agent' -d scope=read -d 'toolsets[]=site')
bk call backup-start '{}' >/dev/null; curl -s "$SITE/" >/dev/null; snap damaged
check 'the site is really damaged' "$(differs original damaged | wc -w)" '!0'
check 'what the site gained is counted before anything is sent' "$(bcallt backup-start "{\"since\":$SINCE}" | jq -c .gained)" '{"posts":1,"media":0,"changed":1,"comments":1,"orders":0,"users":1,"admins":[]}'
rs begin >/dev/null; LOOK=$(ask '{"do":"look"}')
check 'look says what the server is like' "$(jq -c '[.rename, .not_writable, .other_disk, .updating, .url, (.free > 1000), (.php | length > 2)]' <<<"$LOOK")" "[true,[],[],false,\"$SITE\",true,true]"
SENT=$(rs send "$WORK/b"); echo "sent: $SENT"
snap loaded; check 'nothing of the site has changed until the switch, but for the log of the tools' "$(differs damaged loaded)" "$LOG"
check 'the site is switched' "$(rs switch)" '{"done": true}'
check 'the caches are to be cleared' "$(ls "$CONTENT/wpshq-restore-done.php" | wc -l) $(ls "$SITE_ROOT/.maintenance" 2>/dev/null)" '1 '
snap restored
# Of the database only what belongs to connections differs from the day of the backup.
check 'every file, folder and row is as on the day of the backup, but for what PHP may still ask for' "$(differs original restored)" 'cm-new-waf.php wp-content/cm-waf-log wp-content/cm-waf-log/run.php wp_cm_ai_log wp_cm_mcp_oauth_tokens wp_options wp_usermeta structure: wp_cm_mcp_oauth_tokens'
HOME_PAGE=$(curl -s "$SITE/")
check 'the first visit sees the restored site, whatever the object cache kept' "$HOME_PAGE" '~<title>WP Sites HQ CI</title>'
check 'and the note about it is gone' "$(ls "$CONTENT/wpshq-restore-done.php" 2>/dev/null)" ''
check 'the daily cleanup is planned in this database too' "$(wpe 'echo wp_next_scheduled("wpshq_restore_prune") ? "yes" : "no";')" yes
check 'posts, users and options of that day' "$(wpe 'echo get_option("cm_rs"), " ", get_post(get_option("cm_rs_post"))->post_content, " ", username_exists("later") ? "later" : "-", " ", is_plugin_active("cm-shop/cm-shop.php") ? "on" : "off";')" 'before good - on'

# --- Who may do what now
check "the app's own sign-in goes on" "$(works "$BK_TOKEN")" works
check 'and can still renew itself' "$(curl -s -d grant_type=refresh_token -d "refresh_token=$(jq -r .refresh_token <<<"$NEW")" -d "client_id=$(cut -d' ' -f2 "$CODE_FILE")" "$OA/token" | jq -r .token_type)" Bearer
check 'an agent that was there then and now goes on' "$(works "$(token "$KEPT")")" works
check 'with what it may do today, not then' "$(wpe "echo json_encode(get_user_meta(1, 'cm_mcp_toolsets', true)['oauth:$(family "$KEPT")']);")" '["content"]'
check 'an agent connected since goes on' "$(wpe "echo WPSHQ_MCP_OAuth::family_exists(1, 'oauth:$(family "$NEW")') ? 'there' : 'gone';")" there
check 'one that was ended since stays ended' "$(works "$(token "$REVOKED")") $(wpe "echo isset(get_user_meta(1, 'cm_mcp_scopes', true)['oauth:$(family "$REVOKED")']) ? 'left over' : 'nothing';")" 'refused nothing'
check 'an MCP password ended since stays ended' "$(code -u "admin:$OLD_PASS" -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$MCP")" 401
check "one of an administrator who is an editor now gains nothing" "$(works "$(token "$DEMOTED")")" refused
check 'a used approval is not there again, nor an allowance' "$(sql "$APPROVED") $(sql "SELECT COUNT(*) FROM wp_options WHERE option_name LIKE 'cm\\_ai\\_similar\\_%'")" 'expired 0'
wpe "wp_insert_comment(['comment_post_ID' => get_option('cm_rs_post'), 'comment_content' => 'since the switch']);" >/dev/null
check 'rows written since the switch are named before an undo' "$(ask '{"do":"state"}' | jq -c '[.phase, .gained]')" '["S",{"posts":0,"media":0,"changed":0,"comments":1,"orders":0,"users":0,"admins":[]}]'
check 'the state is no secret but the restore can not start twice' "$(rs begin)" '~cm_restore_open'

# --- Undo
wpe "WPSHQ_MCP_OAuth::revoke_family('$(family "$KEPT")');" >/dev/null
check 'it is undone' "$(rs undo)" '{"done": true}'
snap undone
check 'everything is what it was before the switch, but for the connections and what PHP may still ask for' "$(differs loaded undone)" 'cm-waf.php wp_cm_mcp_oauth_tokens wp_usermeta structure: wp_cm_mcp_oauth_tokens'
curl -s "$SITE/" >"$WORK/home"; check 'the first visit sees that' "$(cat "$WORK/home")" '~<title>Hacked</title>'
check "the app's own sign-in goes on again" "$(works "$BK_TOKEN")" works
check 'and an agent ended after the switch stays ended' "$(works "$(token "$KEPT")")" refused
check 'the editor of today has the connection of before' "$(sql "SELECT COUNT(*) > 0 FROM wp_cm_mcp_oauth_tokens WHERE family = '$(family "$DEMOTED")'")" 0
check 'then it is thrown away' "$(rs discard)" '{"done": true}'
check 'and nothing is left' "$(leftover)" ''

# --- Everything again, and keep it
rs begin >/dev/null; rs send "$WORK/b" >/dev/null; rs switch >/dev/null
check 'keep' "$(rs keep)" '{"done": true}'
curl -s "$SITE/" >/dev/null; check 'the restore stays and nothing else' "$(leftover)$(wpe 'echo get_option("cm_rs");')" before
check 'asking again finds nobody' "$(ask '{"do":"keep"}' | jq -c '.status')" 404
snap kept

# --- Only files, only the database
rs_damage
rs begin >/dev/null; rs send "$WORK/b" files >/dev/null; snap loaded; rs switch >/dev/null; snap files
check 'only files: no table changes' "$(differs loaded files | tr ' ' '\n' | grep '^wp_\|^structure')" ''
check 'and all files are back' "$(differs original files | tr ' ' '\n' | grep -v '^wp_\|^structure\|,$')" $'cm-new-waf.php\nwp-content/cm-waf-log\nwp-content/cm-waf-log/run.php'
rs undo >/dev/null; rs discard >/dev/null; snap undone; check 'and undone' "$(differs loaded undone)" ''
rs begin >/dev/null; rs send "$WORK/b" database >/dev/null; snap loaded; rs switch >/dev/null; snap database
check 'only the database: no file changes' "$(differs loaded database | tr ' ' '\n' | grep '/\|\.php')" ''
check 'and the rows are back' "$(wpe 'echo get_option("cm_rs");')" before
rs undo >/dev/null; snap undone; check 'and undone too' "$(differs loaded undone | tr ' ' '\n' | grep -v 'wp_cm_mcp_oauth_tokens\|structure')" ''; rs discard >/dev/null

rm -f "$CONTENT/object-cache.php"; rs_clean
revoke "$OTHER_UUID"; for g in "$NEW" "$DEMOTED" "$REVOKED" "$KEPT"; do revoke_grant "$(family "$g")"; done
backup_done
