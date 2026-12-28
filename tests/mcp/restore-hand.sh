#!/usr/bin/env bash
# The restore file a person puts there, on a site that is down: empty, without its database, without its files, with a fresh
# WordPress in its place, in another database, with folders elsewhere. The connector's tools are never asked: there are none.
# Then what it says when it can't, who it answers, and when it goes.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh restore-hand
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
. "$(dirname "$0")/restore-hand-lib.sh"
hand_backup
check 'the backup knows where things are' "$(jq -c '.start.layout | [.users, .usermeta, .folders.wordpress, .folders.content, .folders.uploads]' "$WORK/b/backup.json")" '["wp_users","wp_usermeta","","wp-content","wp-content/uploads"]'

# --- Everything is gone: no file, no folder, no table
dead; snap empty
check 'nothing is there' "$(ls -A "$SITE_ROOT") $(sql 'SHOW TABLES' | wc -l)" ' 0'
check 'the file is put there by hand' "$(rs hand "$WORK/b" "$SITE_ROOT" | jq -c 'has("work")')" true
check 'before "open" it knows of nothing' "$(errors '{"do":"look"}' '{"do":"state"}' '{"do":"files","root":"wordpress"}')" 'gone gone gone'
check 'it opens' "$(ask '{"do":"open"}' | jq -c 'del(.php)')" '{"outside":[],"here":{"wordpress":false,"config":false}}'
check 'and is closed to visitors' "$(stat -c %a "$(work)" "$(work)/site.php" | xargs) $(ls -A "$(work)" | sort | xargs)" '700 600 .htaccess index.php lock site.php web.config'
check 'without a database it does nothing' "$(errors '{"do":"look"}' '{"do":"tables"}' '{"do":"gained","since":1}')" 'need_login need_login need_login'
check 'nothing is there, not even the folder it made' "$(ask '{"do":"files","root":"wordpress"}' | jq -c '[.files, .folders]')" '[[],[]]'
USE=$(rs use backup "$WORK/b")
check 'the login of the backup opens an empty database' "$(jq -c '[.site, .typed, .backup, .use]' <<<"$USE")" "[null,null,{\"name\":\"wp\",\"host\":\"127.0.0.1:$DB_PORT\",\"user\":\"wp\",\"prefix\":\"wp_\",\"opens\":true,\"number\":0,\"tables\":0},{\"config\":\"backup\"}]"
check 'there are no tables and nothing was gained' "$(ask '{"do":"tables"}' | jq -c .) $(ask '{"do":"gained","since":1}' | jq -c .)" '{"tables":[],"left_out":[]} {"gained":null,"ties":null,"people":null}'
SENT=$(rs send "$WORK/b"); echo "sent: $SENT"
check 'until the switch the site is empty' "$(find "$SITE_ROOT" -mindepth 1 -maxdepth 2 ! -name 'wpshq-restore-*' | xargs) $(sql 'SHOW TABLES' | grep -vc wpshq)" "$SITE_ROOT/wp-content 0"
check 'it is switched' "$(rs switch)" '{"done": true}'; snap restored
check 'every file, folder and link is back, with its mode and time' "$(files_differ original restored)" ''
whole 'every table is back, row by row, but for the sign-ins'
check 'the site works and nobody is signed in' "$(code "$SITE/") $(works "$AGENT") $(works "$BK_TOKEN") $(code -u "admin:$PASSWORD" "$SITE/wp-json/wp/v2/users/me") $(sql "SELECT COUNT(*) FROM wp_usermeta WHERE meta_key = 'session_tokens'")" '200 refused refused 401 0'
OWN=$(connect admin admin 'WP Sites HQ' -d scope=full -d operator=1); OWN=$(jq -r .access_token <<<"$OWN")
check 'the app can sign in again while the restore is open' "$(works "$OWN")" works
check 'but no other app changes anything' "$(agent_writes)" cm_restore_open
check 'the connector begins no restore beside it, nor this one with another file' "$(begins "$(openssl rand -hex 16)") $(begins "$(door work)")" 'cm_restore_open cm_restore_open'
check 'the daily cleanup leaves it alone' "$(wpe 'wpshq_restore_prune();'; ask '{"do":"state"}' | jq -r .phase)" S
# The folders it made held nothing before. What came into them since goes along with an undo, and is not lost.
echo mine >"$CONTENT/new.txt"
check 'a new file in a folder it made does not stay after an undo, and that is said' "$(ask '{"do":"stays","items":[{"r":"wordpress","p":"wp-content/new.txt"},{"r":"wordpress","p":"other.txt"}]}' | jq -c .stays)" '[false,true]'
check 'undone and switched again it is back' "$(rs undo) $(there "$CONTENT/new.txt") $(rs switch) $(cat "$CONTENT/new.txt")" '{"done": true} gone {"done": true} mine'
check 'it is undone' "$(rs undo)" '{"done": true}'
check 'and thrown away' "$(rs discard)" '{"done": true, "file_left": false}'; snap gone
check 'then the site is as empty as it was' "$(rs differs "$WORK/empty" "$WORK/gone") $(ls -A "$SITE_ROOT")" '[] '

# --- Only the database is gone
revive; mariadb_sql -e 'DROP DATABASE wp; CREATE DATABASE wp CHARACTER SET utf8mb4'; snap before
rs hand "$WORK/b" "$SITE_ROOT" >/dev/null
check 'without tables: what is here' "$(ask '{"do":"open"}' | jq -c .here)" '{"wordpress":true,"config":true}'
check 'without tables: the login on the site is as good, and wp-config.php stays' "$(rs use site "$WORK/b" | jq -c '[.site.opens, .site.tables, .use.config]')" '[true,0,"keep"]'
rs send "$WORK/b" >/dev/null; check 'without tables: switched' "$(rs switch)" '{"done": true}'; whole 'without tables: they are all back'
rs undo >/dev/null; rs discard >/dev/null; snap after; check 'without tables: undone, there are none' "$(rs differs "$WORK/before" "$WORK/after")" '[]'

# --- Only the files are gone. The tables hold sign-ins of today, and nobody can say which of them are good.
revive; ADMINS=$(sql "SELECT u.user_login FROM wp_users u JOIN wp_usermeta m ON m.user_id = u.ID WHERE m.meta_key = 'wp_capabilities' AND m.meta_value LIKE '%\"administrator\"%'" | jq -Rnc '[inputs, "cm_stranger"] | sort')
stranger; find "$SITE_ROOT" -mindepth 1 -delete; snap before
rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; ask '{"do":"open"}' >/dev/null
check 'without files: its tables are found' "$(rs use backup "$WORK/b" | jq -c '[.backup.tables > 12, .use.config]')" '[true,"backup"]'
check 'without files: who manages the site now is told' "$(ask "{\"do\":\"gained\",\"since\":$BACKED}" | jq -c '[(.people.admins | map(.login) | sort), (.gained.admins | sort), .ties.tables]')" "[$ADMINS,[\"cm_stranger\"],[]]"
rs send "$WORK/b" >/dev/null; check 'without files: switched' "$(rs switch)" '{"done": true}'; snap restored
check 'without files: they are all back' "$(files_differ original restored)" ''; whole 'without files: so are the tables, and no sign-in of today came along'
rs undo >/dev/null; rs discard >/dev/null; snap after
check 'without files: undone, the old tables are what they were, but nobody is signed in' "$(rs differs "$WORK/before" "$WORK/after") $(sql "SELECT COUNT(*) FROM wp_usermeta WHERE meta_key = 'session_tokens'") $(sql 'SELECT COUNT(*) > 0 FROM wp_cm_mcp_oauth_tokens')" '["wp_usermeta"] 0 1'

# --- Some tables are gone, one kind at a time: those a restore through the connector asks who may go on
for t in wp_users wp_usermeta wp_options wp_cm_mcp_oauth_tokens wp_cm_ai_log 'wp_users, wp_usermeta, wp_options'; do
    revive; sql "DELETE FROM wp_usermeta WHERE meta_key = 'session_tokens'"; sql "DROP TABLE $t"; snap before
    rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; ask '{"do":"open"}' >/dev/null; rs use site "$WORK/b" >/dev/null
    check "without $t: the questions are answered" "$(errors '{"do":"look"}' '{"do":"tables"}' '{"do":"gained","since":1}')" 'none none none'
    rs send "$WORK/b" database >/dev/null; check "without $t: switched, and it can say how it stands" "$(rs switch) $(errors '{"do":"state"}')" '{"done": true} none'
    whole "without $t: every table is back"
    rs undo >/dev/null; rs discard >/dev/null; snap after; check "without $t: undone" "$(rs differs "$WORK/before" "$WORK/after")" '[]'
    rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; ask '{"do":"open"}' >/dev/null; rs use site "$WORK/b" >/dev/null; rs send "$WORK/b" files >/dev/null
    check "without $t: files alone" "$(rs switch) $(errors '{"do":"state"}')" '{"done": true} none'; rs undo >/dev/null; rs discard >/dev/null
done

# --- Files alone, or the database alone, on a damaged site
revive; stranger; rs_damage; snap before
rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; ask '{"do":"open"}' >/dev/null; rs use site "$WORK/b" >/dev/null; rs send "$WORK/b" files >/dev/null; rs switch >/dev/null
check 'only files: nothing changes about sign-ins' "$(sql "SELECT COUNT(*) FROM wp_usermeta WHERE meta_key = 'session_tokens'") $(sql "SELECT option_value FROM wp_options WHERE option_name = 'cm_rs'")" '1 after'
rs undo >/dev/null; rs discard >/dev/null; snap after; check 'only files: undone' "$(rs differs "$WORK/before" "$WORK/after")" '[]'
rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; ask '{"do":"open"}' >/dev/null; rs use site "$WORK/b" >/dev/null; rs send "$WORK/b" database >/dev/null; rs switch >/dev/null; snap restored
check 'only the database: no file changes' "$(files_differ before restored)" ''; whole 'only the database: every table'
check 'keep' "$(rs keep) $(find "$SITE_ROOT" -name 'wpshq-restore-*' ! -name wpshq-restore-done.php; sql 'SHOW TABLES' | grep wpshq)" '{"done": true, "file_left": false} '
hand_done
