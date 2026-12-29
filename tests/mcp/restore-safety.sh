#!/usr/bin/env bash
# What a restore must not bring back, break or promise: ended sign-ins, other programs' tables, triggers, files that rule PHP,
# an undo beside an update, a restore that ends by itself, and the folder whose name nobody may learn.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh restore-safety
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
names() { jq -r '[.[].login | select(IN("admin", "cm_thief", "cm_lower", "cm_boss"))] | sort | join(" ")'; } # other suites leave users behind
door() { jq -r ".$1" "$RS_STATE"; }
file() { echo "$SITE_ROOT/$(basename "$(door url)")"; }
work() { echo "$CONTENT/wpshq-restore-$(door work)"; }
there() { [[ -e $1 ]] && echo there || echo gone; }
end() { rs undo >/dev/null; rs discard >/dev/null; curl -s "$SITE/" >/dev/null; }
password() { mint ''; } # "login uuid password" of an Application Password that is no app's connection
signs_in() { code -u "$1" "$SITE/wp-json/wp/v2/users/me"; }
session() { login "$WORK/$1" "$2" "$3"; }
inside() { [[ $(curl -s -o /dev/null -w '%{http_code}' -b "$WORK/$1" "$SITE/wp-admin/profile.php") == 200 ]] && echo in || echo out; }
person() { wpe "wp_insert_user(['user_login' => '$1', 'user_pass' => 'cm-pass', 'user_email' => '$1@example.com', 'role' => '$2']);" >/dev/null; }
rs_site
person cm_thief administrator; person cm_lower administrator; person cm_reader subscriber

# --- 1. Sign-ins: the day of the backup has a stolen session, a stolen password, and administrators who are none today
session stolen cm_thief cm-pass; session mine admin admin
read -r _ ENDED_ID ENDED_PASS <<<"$(password)"; read -r _ KEPT_ID KEPT_PASS <<<"$(password)"; read -r _ LATER_ID LATER_PASS <<<"$(password)"
check 'before: the sessions and passwords work' "$(inside stolen) $(inside mine) $(signs_in "admin:$ENDED_PASS") $(signs_in "admin:$KEPT_PASS")" 'in in 200 200'
# West of Greenwich, where the local date of a draft made now looks older than the backup.
wpe 'update_option("timezone_string", "America/New_York"); update_option("cm_old_photo", wp_insert_attachment(["post_title" => "Old photo", "post_mime_type" => "image/png", "guid" => "z"], "2026/old.png")); update_option("cm_old_page", wp_insert_post(["post_type" => "page", "post_title" => "Old page", "post_status" => "publish"]));' >/dev/null
rs backup "$WORK/b" >/dev/null; PEOPLE=$(jq -c .start.people "$WORK/b/backup.json")
check 'a backup notes who was an administrator then' "$(jq .admins <<<"$PEOPLE" | names)" 'admin cm_lower cm_thief'
sleep 1.1; SINCE=$(date +%s); sleep 1.1
revoke "$ENDED_ID"
wpe 'require_once ABSPATH . "wp-admin/includes/user.php"; wp_delete_user(get_user_by("login", "cm_thief")->ID, 1); (new WP_User(0, "cm_lower"))->set_role("editor");' >/dev/null
person cm_boss administrator; person cm_guest subscriber
wpe 'wp_insert_attachment(["post_title" => "New photo", "post_mime_type" => "image/png", "guid" => "x"], "2026/new.png"); wp_insert_attachment(["post_title" => "Another", "post_mime_type" => "image/png", "guid" => "y"], "2026/new2.png");' >/dev/null
read -r _ NEW_ID NEW_PASS <<<"$(password)"
GAINED=$(bcallt backup-start "{\"since\":$SINCE,\"last_user\":$(jq .last <<<"$PEOPLE")}")
check 'new media count, and who has an account now and none afterwards is named' "$(jq -c '[.gained.media, .gained.posts, .gained.users, .gained.admins]' <<<"$GAINED")" '[2,0,2,["cm_boss"]]'
counted() { wpe "$1" >/dev/null; bcallt backup-start "{\"since\":$SINCE}" | jq -c '.gained | [.posts, .media, .changed]'; }
check 'a new post counts as new' "$(counted 'wp_insert_post(["post_title" => "New", "post_status" => "publish"]);')" '[1,2,0]'
check 'a new draft too, which has no date in UTC' "$(counted 'update_option("cm_draft", wp_insert_post(["post_title" => "New draft", "post_status" => "draft"]));')" '[2,2,0]'
check 'and is still one new post when it is saved again' "$(counted 'wp_update_post(["ID" => get_option("cm_draft"), "post_content" => "more"]);')" '[2,2,0]'
check 'and a post of a type a plugin made' "$(counted 'wp_insert_post(["post_type" => "cm_event", "post_title" => "Fair", "post_status" => "publish"]);')" '[3,2,0]'
check 'a page that was there counts as changed' "$(counted 'wp_update_post(["ID" => get_option("cm_old_page"), "post_content" => "changed"]);')" '[3,2,1]'
check 'and so does a media file' "$(counted 'wp_update_post(["ID" => get_option("cm_old_photo"), "post_title" => "Renamed"]);')" '[3,2,2]'
check 'what WordPress makes itself counts as neither' "$(counted 'foreach (get_post_types(["_builtin" => true]) as $t) { if (!in_array($t, ["post", "page", "attachment"], true)) { wp_insert_post(["post_type" => $t, "post_title" => $t, "post_status" => "publish"]); } }') $(sql "SELECT COUNT(*) FROM wp_posts WHERE post_type = 'wp_global_styles' AND post_title = 'wp_global_styles'")" '[3,2,2] 1'
check 'the administrators of today are told too' "$(jq .people.admins <<<"$GAINED" | names)" 'admin cm_boss'
rs_damage
rs begin >/dev/null; rs send "$WORK/b" >/dev/null; rs switch >/dev/null; curl -s "$SITE/" >/dev/null
check 'after a restore nobody is signed in any more, the thief least of all' "$(inside stolen) $(inside mine) $(sql "SELECT COUNT(*) FROM wp_usermeta WHERE meta_key = 'session_tokens'")" 'out out 0'
check 'a password ended since the backup stays ended, one still in use goes on, one made since is not there' "$(signs_in "admin:$ENDED_PASS") $(signs_in "admin:$KEPT_PASS") $(signs_in "admin:$NEW_PASS")" '401 200 401'
session after admin admin; check 'signing in works again' "$(inside after)" in
revoke "$LATER_ID"
rs undo >/dev/null; curl -s "$SITE/" >/dev/null
check 'an undo signs everybody out too' "$(inside after) $(inside mine)" 'out out'
check 'it brings back the password the restore took, but not the one ended after the restore' "$(signs_in "admin:$NEW_PASS") $(signs_in "admin:$KEPT_PASS") $(signs_in "admin:$LATER_PASS") $(signs_in "admin:$ENDED_PASS")" '200 200 401 401'
rs discard >/dev/null
session files admin admin; rs begin >/dev/null; rs send "$WORK/b" files >/dev/null; rs switch >/dev/null
check 'only files: everybody stays signed in' "$(inside files) $(signs_in "admin:$NEW_PASS")" 'in 200'; end

# --- 5 and 6. Tables of others that point into the site, and triggers
sql 'CREATE TABLE crm_cards (id INT PRIMARY KEY, user_id BIGINT UNSIGNED, CONSTRAINT crm_user FOREIGN KEY (user_id) REFERENCES wp_users (ID)) ENGINE=InnoDB'
sql 'CREATE TRIGGER wp_cm_after AFTER INSERT ON wp_cm_order FOR EACH ROW SET @x = 1'
TIES='[["crm_cards"],[{"name":"wp_cm_after","table":"wp_cm_order"}]]'
check 'they are named before anything is sent' "$(bcallt backup-start '{"since":1}' | jq -c '[.ties.tables, .ties.triggers]')" "$TIES"
rs begin >/dev/null; check 'and by the restore file' "$(ask '{"do":"look"}' | jq -c '[.ties.tables, .ties.triggers]')" "$TIES"
rs send "$WORK/b" >/dev/null; check 'it does not switch the database' "$(rs switch)" "~'error': 'tied', 'at': 'crm_cards'"
check 'nothing has happened' "$(ask '{"do":"state"}' | jq -r .phase) $(sql "SHOW CREATE TABLE crm_cards" | grep -c 'REFERENCES `wp_users`') $(sql 'SHOW TRIGGERS' | grep -c wp_cm_after)" '0 1 1'
sql 'DROP TABLE crm_cards'; check 'a trigger alone stops it too' "$(rs switch)" "~'error': 'tied', 'at': 'wp_cm_after'"
rs discard >/dev/null; rs begin >/dev/null; rs send "$WORK/b" files >/dev/null
check 'files alone can still be restored' "$(rs switch)" '{"done": true}'; end
sql 'DROP TRIGGER wp_cm_after'

# --- 2. Files that rule PHP. This server reads none of them, so what is where is what counts.
rs begin >/dev/null; rs send "$WORK/b" >/dev/null
sed "s#$SITE_ROOT#$SITE_ROOT/elsewhere#" "$SITE_ROOT/.user.ini" >"$WORK/ini"
rs switch >/dev/null
check 'the file the old .user.ini names stays until "keep"' "$(there "$SITE_ROOT/cm-new-waf.php") $(grep -c cm-waf.php "$SITE_ROOT/.user.ini")" 'there 1'
rs undo >/dev/null; check 'and what the new one names until the rest is thrown away' "$(there "$SITE_ROOT/cm-waf.php") $(grep -c cm-new-waf.php "$SITE_ROOT/.user.ini")" 'there 1'
rs discard >/dev/null; check 'then it goes' "$(there "$SITE_ROOT/cm-waf.php") $(there "$SITE_ROOT/cm-new-waf.php")" 'gone there'
line() { jq -cn --arg k "$1" --arg p "$2" --argjson s "${3:-4}" '{k: $k, r: "wordpress", p: $p, s: $s, m: 1000000000, o: 420}'; }
ini() { python3 - "$HERE/restore-client.py" "$@" <<'PY'
import importlib.util, json, sys
s = importlib.util.spec_from_file_location("rs", sys.argv[1]); rs = importlib.util.module_from_spec(s); s.loader.exec_module(rs)
data = sys.argv[2].encode()
rs.put(1, data); rs.put("files", json.dumps({"k": "file", "r": "wordpress", "p": ".user.ini", "s": len(data), "m": 1, "o": 420}).encode() + b"\n" + "".join(a + "\n" for a in sys.argv[3:]).encode())
a = rs.ask("switch"); print(a.get("error", "switched"), a.get("at", ""))
PY
}
rs begin >/dev/null; check 'a .user.ini that names a file which is not there would stop every page, and is refused' "$(ini "auto_prepend_file = '$SITE_ROOT/none.php'")" 'names_missing .user.ini'
check 'one that takes away what it names as well' "$(ini "auto_prepend_file = $SITE_ROOT/index.php" "$(line gone index.php)")" 'names_missing .user.ini'
check 'one that names nothing is fine' "$(ini 'auto_prepend_file = none')" 'switched '; end

# --- 7. and 8. Undo beside an update, and what it leaves as it is
rs begin >/dev/null; rs send "$WORK/b" >/dev/null; rs switch >/dev/null
UPDATE="<?php \$upgrading = $(date +%s);"; printf %s "$UPDATE" >"$SITE_ROOT/.maintenance"
check 'an undo waits for a running update' "$(rs undo) $(cat "$SITE_ROOT/.maintenance")" "~'error': 'updating'"
check 'and leaves its maintenance page' "$(cat "$SITE_ROOT/.maintenance")" "$UPDATE"
printf R | dd of="$(work)/journal" conv=notrunc status=none; check 'one that is half done goes on' "$(rs undo)" '{"done": true}'
rs switch >/dev/null
check 'what an undo leaves as it is' "$(ask '{"do":"stays","items":[{"r":"wordpress","p":"wp-content/plugins/akismet/akismet.php"},{"r":"wordpress","p":"index.php"},{"r":"wordpress","p":"wp-content/plugins/evil/sub/x.php"},{"r":"wordpress","p":"wp-content/plugins/cm-shop/new.php"},{"r":"wordpress","p":"new.php"}]}' | jq -c .stays)" '[true,false,false,false,true]'
wpe 'define("X", 1); require_once ABSPATH . "wp-admin/includes/class-wp-upgrader.php"; echo (new WP_Automatic_Updater())->is_disabled() ? 1 : 0;' >/dev/null
updater() { wpe 'echo apply_filters("automatic_updater_disabled", false) ? "wait" : "run";'; }
check 'automatic updates wait while a restore is open' "$(updater)" wait
AI=$(connect admin admin 'An agent' -d scope=full -d 'toolsets[]=site' -d 'toolsets[]=content')
agent() { brpc "$(jq -r .access_token <<<"$AI")" tools/call "{\"name\":\"$1\",\"arguments\":$2}" | jq -r '.result.structuredContent.code // (if .result.isError then "error" elif .result then "done" else .error.message end)'; }
check 'AI apps can read but change nothing until it is kept or undone' "$(agent get-site-info '{}') $(agent create-post '{"title":"x"}')" 'done cm_restore_open'
rs undo >/dev/null; rs discard >/dev/null
check 'then both go on' "$(updater) $(agent create-post '{"title":"x"}')" 'run done'

# --- 3. It never ends by itself while something may be wrong
old() { sed -i 's/^const WPSHQ_RESTORE_EXPIRES = .*/const WPSHQ_RESTORE_EXPIRES = 1000;/' "$(file)"; touch -d '2 days ago' "$(work)/site.php"; sleep 2.1; wpe 'wpshq_restore_prune();' >/dev/null; }
rs begin >/dev/null; rs send "$WORK/b" files >/dev/null; rs switch >/dev/null; old
check 'nobody said that the site is well: all of it stays, and undo works' "$(there "$(work)") $(there "$(file)") $(rs undo)" 'there there {"done": true}'
rs discard >/dev/null
again() { rs begin >/dev/null; rs send "$WORK/b" files >/dev/null; rs switch >/dev/null; }
again; ask '{"do":"good","is":true}' >/dev/null; ask '{"do":"good","is":false}' >/dev/null; old
check 'the same when that was taken back' "$(ask '{"do":"state"}' | jq -c '[.phase, .good]') $(there "$(work)")" '["S",false] there'
rs begin "$(door work)" >/dev/null; rs undo >/dev/null; rs switch >/dev/null; check 'the app says that it is' "$(ask '{"do":"good","is":true}' | jq -c .done) $(ask '{"do":"state"}' | jq .good)" 'true true'
rs undo >/dev/null; rs switch >/dev/null; check 'which counts for this switch only' "$(ask '{"do":"state"}' | jq .good)" false
ask '{"do":"good","is":true}' >/dev/null; sed -i 's/^const WPSHQ_RESTORE_EXPIRES = .*/const WPSHQ_RESTORE_EXPIRES = 1000;/' "$(file)"; touch -d '2 days ago' "$(work)/site.php"
flock "$(work)/lock" sleep 3 & sleep 0.3; wpe 'wpshq_restore_prune();' >/dev/null
check 'the daily cleanup waits for a step that is at work' "$(there "$(work)") $(there "$(file)")" 'there there'; wait
wpe 'wpshq_restore_prune();' >/dev/null; check 'then a restore that is well is kept' "$(there "$(work)") $(there "$(file)") $(there "$CONTENT/plugins/cm-shop/cm-shop.php")" 'gone gone there'
rs begin >/dev/null; rs send "$WORK/b" database >/dev/null; rs switch >/dev/null; printf F | dd of="$(work)/journal" conv=notrunc status=none; old
check 'half way the file does not go either: a new one needs a site that works' "$(there "$(file)") $(rs undo)" 'there {"done": true}'
rs discard >/dev/null

# --- 9. What waits in the working folder can't be run, and "keep" ends in the right order
rs_damage; mkdir -p "$CONTENT/plugins/evil/a.b"; for n in s.php s.phtml .htaccess s.php.jpg a.b/s.php5; do echo '<?php echo "SHELL";' >"$CONTENT/plugins/evil/$n"; done
rs snapshot "$SITE_ROOT" "$WORK/was" >/dev/null
rs begin >/dev/null; rs send "$WORK/b" files >/dev/null; rs switch >/dev/null
runnable() { find "$(work)" -mindepth 2 ! -type d -name '*.*' | wc -l; }
check 'no file of the old site has a name a server would run' "$(runnable) $(find "$(work)" -mindepth 2 -name 's*php*' | wc -l)" '0 3'
echo '<?php echo "NEW";' >"$CONTENT/plugins/cm-shop/added.php"
rs undo >/dev/null; check 'nor of the new one after an undo' "$(runnable) $(find "$(work)" -mindepth 2 -name '*added*' | wc -l)" '0 1'
rm -f "${SITE_ROOT:?}/cm-waf.php"; rs snapshot "$SITE_ROOT" "$WORK/now" >/dev/null
check 'and every name is as it was' "$(rs differs "$WORK/was" "$WORK/now" | jq -r '.[]' | grep -v '^wp_\|^structure')" ''
rs switch >/dev/null; W=$(work); cp "$W/site.php" "$WORK/site.php"
printf K | dd of="$W/journal" conv=notrunc status=none; rm "$W/site.php"
check 'cut off near its end, "keep" is never taken for an undo' "$(ask '{"do":"undo"}' | jq -r .error) $(rs keep) $(there "$W") $(there "$(file)")" 'gone {"done": true} gone gone'
sql "DROP TABLE IF EXISTS wpshqn_${W: -32:8}_0" # really site.php goes after the tables
rm -f "${SITE_ROOT:?}/cm-new-waf.php"
ENDS=$(rs ends "$SITE_ROOT"); echo "ends: $ENDS"
check 'wherever it is cut off: "undo" says it has ended, "keep" goes on, nothing is left' "$(jq -c '[.undo - ["ended", "gone"], .left, .points > 8]' <<<"$ENDS")" '[[],[],true]'

# --- 11. Nobody learns the folder's name
rs begin >/dev/null; rs send "$WORK/b" >/dev/null; NAME=$(door work)
logged() { sql 'SELECT * FROM wp_cm_ai_log' | grep -c "$1"; }
check 'the activity log says that a restore began, but not where' "$(($(logged restore-begin) > 0)) $(logged "$NAME\|$(basename "$(door url)" .php)")" '1 0'
rs switch >/dev/null; login "$WORK/reader" cm_reader cm-pass
shown() { { for p in / /missing /wp-json/ /wp-json/wp/v2/ /wp-json/wp-abilities/v1/abilities /wp-login.php /feed/ /robots.txt /wp-sitemap.xml /.maintenance /wp-content/ /wp-content/debug.log /wp-cron.php "/$(basename "$(door url)")" /wp-content/wpshq-restore-done.php; do curl -s -i "$SITE$p"; done; curl -s -i -b "$WORK/reader" "$SITE/wp-admin/"; } | grep -c "$NAME"; }
check 'no page, header or list for visitors names it' "$(shown)" 0
check 'the maintenance page does not either, though a server may show it as text' "$(php -r 'define("ABSPATH", "/"); require $argv[1]; $c = ["work" => $argv[2], "site" => ["roots" => ["wordpress" => $argv[3]]]]; wpshq_restore_maintenance($c, true); echo file_get_contents("$argv[3]/.maintenance");' "$SITE_ROOT/wp-content/plugins/wp-sites-hq/connector/backup/restore.php" "$(work)" "$WORK" | grep -c "$NAME")" 0
page() { curl -s -o "$WORK/page" -w '%{http_code}' "$SITE$1"; echo " $(sed "s#${1#/}##g" "$WORK/page" | md5sum | cut -c1-32)"; }
WRONG=$(openssl rand -hex 16); MISSING=$(page "/wp-content/wpshq-missing-$WRONG/")
check 'a wrong name looks like any missing page' "$([[ $(page "/wp-content/wpshq-restore-$WRONG/") == "$MISSING" && $(page "/wp-content/wpshq-restore-$WRONG/000001.part" | cut -d' ' -f1) == 404 && $MISSING == 404* ]] && echo same || echo other)" same
rs keep >/dev/null
check 'and nothing is left of all of them' "$(find "$SITE_ROOT" -name 'wpshq-restore-*' ! -name wpshq-restore-done.php; sql 'SHOW TABLES' | grep wpshq)" ''
# --- Users kept in another database: nobody can say here who is who, so no app goes on, but the rest is restored
elsewhere() { (cd "$SITE_ROOT" && $WP_CMD config "$@" --quiet) >/dev/null 2>&1; }
mariadb_sql -e 'DROP DATABASE IF EXISTS cm_people; CREATE DATABASE cm_people CHARACTER SET utf8mb4; CREATE TABLE cm_people.wp_users LIKE wp.wp_users; INSERT INTO cm_people.wp_users SELECT * FROM wp.wp_users; CREATE TABLE cm_people.wp_usermeta LIKE wp.wp_usermeta; INSERT INTO cm_people.wp_usermeta SELECT * FROM wp.wp_usermeta; RENAME TABLE wp.wp_users TO wp.x_users, wp.wp_usermeta TO wp.x_usermeta'
elsewhere set CUSTOM_USER_TABLE cm_people.wp_users; elsewhere set CUSTOM_USER_META_TABLE cm_people.wp_usermeta
rs backup "$WORK/p" >/dev/null; wpe 'update_option("cm_rs", "later");' >/dev/null
rs begin >/dev/null; rs send "$WORK/p" database >/dev/null
check 'users in another database: the rest is switched' "$(rs switch) $(sql "SELECT option_value FROM wp_options WHERE option_name = 'cm_rs'")" '{"done": true} before'
curl -s "$SITE/" >/dev/null; check 'users in another database: no app goes on, everybody else does' "$(bcallt backup-start | grep -c '"roots"') $(signs_in "admin:$KEPT_PASS")" '0 200'
check 'users in another database: undone' "$(rs undo) $(sql "SELECT option_value FROM wp_options WHERE option_name = 'cm_rs'")" '{"done": true} later'; rs discard >/dev/null
elsewhere delete CUSTOM_USER_TABLE; elsewhere delete CUSTOM_USER_META_TABLE
mariadb_sql -e 'RENAME TABLE wp.x_users TO wp.wp_users, wp.x_usermeta TO wp.wp_usermeta; DROP DATABASE cm_people'

rs_clean; revoke_grant "$(jq -r .family <<<"$AI")"; for u in "$KEPT_ID" "$NEW_ID"; do revoke "$u"; done
backup_done
