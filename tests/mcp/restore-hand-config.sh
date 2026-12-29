#!/usr/bin/env bash
# Which database and which wp-config.php a restore by hand takes: a server without the backup's database, a fresh WordPress
# with the same prefix and with another one, a login somebody types in (and where its password may be), a wp-config.php that is
# damaged, hidden or one folder up, and wp-content outside the WordPress folder.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh restore-hand-config
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
. "$(dirname "$0")/restore-hand-lib.sh"
hand_backup
open() { rs hand "${1:-$WORK/b}" "$SITE_ROOT" >/dev/null; ask '{"do":"open"}' >/dev/null; }
end() { rs undo >/dev/null; rs discard >/dev/null; }
config() { (cd "$SITE_ROOT" && $WP_CMD config set "$1" "$2" --type="${3:-constant}" --quiet) 2>/dev/null; }

# --- The server has no such database
revive; mariadb_sql -e 'DROP DATABASE wp'; open
check 'no such database: it is said with the number of the server' "$(rs use backup "$WORK/b" | jq -c '[.site.opens, .site.number, .backup.opens, .backup.number, .use.error, .use.number]')" '[false,1049,false,1049,"no_database",1049]'
check 'no such database: discard needs none' "$(rs discard)" '{"done": true, "file_left": false}'
mariadb_sql -e 'CREATE DATABASE wp CHARACTER SET utf8mb4'

# --- A fresh WordPress in its place, with the same prefix and then with another
revive; mariadb_sql -e 'DROP DATABASE wp; CREATE DATABASE wp CHARACTER SET utf8mb4'; rm -rf "${CONTENT:?}/plugins" "${CONTENT:?}/uploads"
(cd "$SITE_ROOT" && $WP_CMD core install --url="$SITE" --title=Fresh --admin_user=fresh --admin_password=fresh --admin_email=fresh@example.com --skip-email --quiet) 2>/dev/null; snap before
open; check 'fresh, same prefix: its tables are the ones that go' "$(rs use site "$WORK/b" | jq -c '[.site.tables, .use.config]') $(ask '{"do":"tables"}' | jq -c '[(.tables | length), .left_out]')" '[12,"keep"] [12,[]]'
rs send "$WORK/b" >/dev/null; check 'fresh, same prefix: switched' "$(rs switch)" '{"done": true}'; whole 'fresh, same prefix: every table'
end; snap after; check 'fresh, same prefix: undone' "$(rs differs "$WORK/before" "$WORK/after" | jq -r '.[]' | grep -v '^wp_usermeta$')" ''
mariadb_sql -e 'DROP DATABASE wp; CREATE DATABASE wp CHARACTER SET utf8mb4'; config table_prefix new_ variable
(cd "$SITE_ROOT" && $WP_CMD core install --url="$SITE" --title=Fresh --admin_user=fresh --admin_password=fresh --admin_email=fresh@example.com --skip-email --quiet) 2>/dev/null; snap before
fresh() { sql "SHOW TABLES LIKE 'new\\_%'" | while read -r t; do sql "CHECKSUM TABLE $t EXTENDED"; done | md5sum; }; FRESH=$(fresh)
open; check 'fresh, another prefix: its wp-config.php does not do' "$(rs use site "$WORK/b" | jq -c '[.site.prefix, .site.tables, .use.config]')" '["new_",0,"backup"]'
check 'fresh, another prefix: its tables are left out' "$(ask '{"do":"tables"}' | jq -c '[.tables, (.left_out | length), (.left_out | map(.why) | unique)]')" '[[],12,["other_prefix"]]'
rs send "$WORK/b" >/dev/null; check 'fresh, another prefix: switched' "$(rs switch)" '{"done": true}'; snap restored
check 'fresh, another prefix: every file' "$(files_differ original restored | grep -v '^new_')" ''; whole 'fresh, another prefix: every table'
check 'fresh, another prefix: its own tables are somebody else'\''s and stay' "$([[ $(fresh) == "$FRESH" ]] && echo same) $(sql "SHOW TABLES LIKE 'new\\_%'" | wc -l)" 'same 12'
end; snap after; check 'fresh, another prefix: undone' "$(rs differs "$WORK/before" "$WORK/after")" '[]'

# --- Into another database, with a login somebody types in
mariadb_sql -e "DROP DATABASE IF EXISTS cm_other; CREATE DATABASE cm_other CHARACTER SET utf8mb4; DROP USER IF EXISTS cm_typed@'127.0.0.1'; CREATE USER cm_typed@'127.0.0.1' IDENTIFIED BY 'hush-7f3a''\\\\\$secret'; GRANT ALL ON cm_other.* TO cm_typed@'127.0.0.1'"
SAID="hush-7f3a'\\\$secret" # with what PHP's strings and patterns take for something else
TYPED=$(jq -cn --arg p "$SAID" --arg h "127.0.0.1:$DB_PORT" '{DB_NAME: "cm_other", DB_USER: "cm_typed", DB_PASSWORD: $p, DB_HOST: $h}')
holds() { grep -rlF -e hush-7f3a "$SITE_ROOT" 2>/dev/null | sed "s#$SITE_ROOT/##" | xargs; }
revive; snap before; open
check 'typed: it opens, and no answer shows a password' "$(rs use typed "$WORK/b" "$TYPED" | tee "$WORK/said" | jq -c '[.typed.name, .typed.opens, .use.config]') $(grep -c "hush-\|assword" "$WORK/said")" '["cm_other",true,"changed"] 0'
bare() { jq -c 'del(.typed)' "$RS_STATE" >"$WORK/bare"; RS_STATE=$WORK/bare rs ask "$1"; }
check 'typed: a request without it does nothing' "$(for q in look tables switch; do bare "{\"do\":\"$q\"}" | jq -r .error; done | xargs)" 'need_login need_login need_login'
check 'typed: nor does one with a wrong password' "$(jq -c '.typed.DB_PASSWORD = "x"' "$RS_STATE" >"$WORK/bare"; RS_STATE=$WORK/bare rs ask '{"do":"look"}' | jq -c '[.error, .number]')" '["no_database",1045]'
check 'typed: only the password counts of what comes later' "$(jq -c '.typed.DB_NAME = "wp"' "$RS_STATE" >"$WORK/bare"; RS_STATE=$WORK/bare rs ask '{"do":"tables"}' | jq -c .tables)" '[]'
rs send "$WORK/b" >/dev/null; check 'typed: before the switch no file on the server holds the password' "$(holds)" ''
check 'typed: switched' "$(rs switch)" '{"done": true}'
check 'typed: now only wp-config.php does, closed to others' "$(holds) $(cd "$SITE_ROOT" && $WP_CMD config get DB_PASSWORD 2>/dev/null)" "wp-config.php $SAID"
check 'typed: of the wp-config.php of the backup nothing else changed' "$(diff "$WORK/site/wp-config.php" "$SITE_ROOT/wp-config.php" | grep -c '^>')" 3
check 'typed: the site runs on the other database' "$(wpe 'global $wpdb; echo $wpdb->get_var("SELECT DATABASE()"), " ", get_option("cm_rs");') $(code "$SITE/")" 'cm_other before 200'
check 'typed: where it is can be told without the password, what it gained can not' "$(bare '{"do":"state"}' | jq -c '[.phase, .gained, .need_login]') $(ask '{"do":"state"}' | jq -c '[.phase, .gained.posts, .need_login]')" '["S",null,true] ["S",0,null]'
wrong() { jq -c '.typed.DB_PASSWORD = "x"' "$RS_STATE" >"$WORK/bare"; RS_STATE=$WORK/bare rs ask "$1"; }
phase() { ask '{"do":"state"}' | jq -r .phase; }
check 'typed: a keep without the password, or with a wrong one, does nothing' "$(bare '{"do":"keep"}' | jq -r .error) $(wrong '{"do":"keep"}' | jq -r .error) $(phase)" 'need_login no_database S'
check 'typed: so the undo is still there' "$(rs undo) $(phase)" '{"done": true} U'
check 'typed: after an undo no file holds it' "$(holds)" ''
check 'typed: nor does such a discard do anything' "$(bare '{"do":"discard"}' | jq -r .error) $(wrong '{"do":"discard"}' | jq -r .error) $(phase)" 'need_login no_database U'
check 'typed: a second switch writes it again' "$(rs switch) $(holds)" '{"done": true} wp-config.php'
end; snap after; check 'typed: thrown away, the site is what it was' "$(rs differs "$WORK/before" "$WORK/after") $(mariadb_sql -N -B cm_other -e 'SHOW TABLES')" '[] '
# Another choice after rows were sent: they go from the first database.
open; rs use typed "$WORK/b" "$TYPED" >/dev/null; rs send "$WORK/b" >/dev/null
check 'changed one'\''s mind without the password: it stops' "$(python3 - "$RS_STATE" <<<'import json,sys
d = json.load(open(sys.argv[1])); d.pop("typed"); json.dump(d, open(sys.argv[1], "w"))'; rs use site "$WORK/b" | jq -r .use.error)" other_database
check 'changed one'\''s mind: what was sent goes from the first' "$(rs use typed "$WORK/b" "$TYPED" | jq -c .use) $(ask "$(jq -cn --argjson t "$TYPED" '{do: "use", which: "site", typed: $t}')" | jq -c .) $(mariadb_sql -N -B cm_other -e 'SHOW TABLES' | wc -l)" '{"config":"changed"} {"config":"keep"} 0'
rs discard >/dev/null; mariadb_sql -e 'DROP DATABASE cm_other; DROP USER cm_typed@127.0.0.1'

# --- Files of wp-config.php
revive; printf '<?php\n// half a fi' >"$SITE_ROOT/wp-config.php"; snap before; open
check 'damaged: the one on the site says nothing, the one of the backup comes in' "$(rs use backup "$WORK/b" | jq -c '[.site, .backup.opens, .use.config]')" '[null,true,"backup"]'
rs send "$WORK/b" files >/dev/null; rs switch >/dev/null; check 'damaged: it is whole again' "$(cmp "$WORK/site/wp-config.php" "$SITE_ROOT/wp-config.php" && echo same) $(code "$SITE/")" 'same 200'
end; snap after; check 'damaged: undone' "$(files_differ before after)" ''
revive; open; check 'the one on the site is good, but a person wants the one of the backup' "$(rs use site "$WORK/b" '' replace | jq -c .use.config)" '"backup"'; rs discard >/dev/null
# A copy of the backup with something else in its wp-config.php.
other() { rm -rf "$WORK/o"; cp -a "$WORK/b" "$WORK/o"; python3 - "$WORK/o" "$1" "$2" <<'PY'
import json, os, sys
d, a, b = sys.argv[1:]; p = d + "/files/wordpress/wp-config.php"; s = open(p).read(); assert a in s; s = s.replace(a, b, 1); open(p, "w").write(s)
j = json.load(open(d + "/backup.json")); next(f for f in j["lists"]["wordpress"]["files"] if f["path"] == "wp-config.php")["size"] = len(s.encode()); json.dump(j, open(d + "/backup.json", "w"))
PY
}
revive; rm "$SITE_ROOT/wp-config.php"; WP="{\"DB_NAME\":\"wp\",\"DB_USER\":\"wp\",\"DB_PASSWORD\":\"wp\",\"DB_HOST\":\"127.0.0.1:$DB_PORT\"}"
other "define( 'DB_PASSWORD', 'wp' )" "define( 'DB_PASSWORD', getenv( 'X' ) )"; open "$WORK/o"
check 'one that takes its login from elsewhere goes in as it is, and that is said' "$(rs use typed "$WORK/o" "$WP" | jq -c '[.backup, .use.config]')" '[null,"elsewhere"]'
rs send "$WORK/o" >/dev/null; check 'and only that one' "$(rs switch) $(cmp "$WORK/o/files/wordpress/wp-config.php" "$SITE_ROOT/wp-config.php" && echo same)" '{"done": true} same'; end
other "define( 'DB_NAME', 'wp' );" "if ( 1 ) { define( 'DB_NAME', 'wp' ); } define( 'DB_NAME', 'x' );"; open "$WORK/o"
check 'nor is one changed that names its database twice' "$(rs use typed "$WORK/o" "$WP" | jq -c .use)" '{"config":"elsewhere"}'; rs discard >/dev/null
other "'wp_'" "'other_'"; open "$WORK/o"
check 'one of another prefix than the backup is not taken' "$(rs use typed "$WORK/o" "$WP" | jq -c '[.use.error, .use.at]')" '["config_unreadable","wp-config.php"]'
check 'nor is there a switch without a wp-config.php' "$(ask "$(jq -cn --argjson t "$WP" '{do: "use", which: "typed", typed: $t}')" | jq -c '[.error, .at]')" '["missing_part","wp-config.php"]'; rs discard >/dev/null
# What was decided is what comes in: another file, or none.
line() { jq -cn --arg k "$1" --arg p "$2" '{k: $k, r: "wordpress", p: $p, s: 4, m: 1000000000, o: 420}'; }
open; rs use backup "$WORK/b" >/dev/null
check 'without its wp-config.php the site is not switched, nor with another one' "$(rs plan "$(line file new.txt)") $(rs plan "$(line file wp-config.php)")" '"missing_part" "other_config"'; rs discard >/dev/null
revive; open; rs use site "$WORK/b" >/dev/null; check 'one that is to stay can not go or change' "$(rs plan "$(line gone wp-config.php)") $(rs plan "$(line file wp-config.php)")" '"missing_part" "other_config"'; rs discard >/dev/null

# --- Folders elsewhere: a server of its own, with the WordPress folder in one that is the site's too. The backup is told so.
UP=$WORK/up PORT=$(($(cut -d: -f3 <<<"$SITE") + 80)); mkdir -p "$UP/web"
php -S "127.0.0.1:$PORT" -t "$UP/web" >/dev/null 2>&1 & ELSEWHERE=$!; sleep 0.5
revive; kept_cache; rm -f "$WORK/cache"; touch -d '2001-02-03 04:05:06' "$CONTENT/object-cache.php"; cp -p "$CONTENT/object-cache.php" "$WORK/"
rm -rf "$WORK/o"; cp -a "$WORK/b" "$WORK/o"; cp -p "$WORK/object-cache.php" "$WORK/o/files/wordpress/wp-content/"; python3 - "$WORK/o" "http://127.0.0.1:$PORT" <<'PY'
import base64, json, os, sys
name = lambda p: base64.b64decode(p[4:]) if p.startswith("b64:") else p.encode()
def out(p):
    try: return p.decode()
    except UnicodeDecodeError: return "b64:" + base64.b64encode(p).decode()
d, url = sys.argv[1:]; j = json.load(open(d + "/backup.json")); had = j["lists"]["wordpress"]
p = d + "/files/wordpress/wp-config.php"; s = os.stat(p); t = open(p).read().replace("<?php", "<?php\ndefine( 'WP_CONTENT_DIR', __DIR__ . '/app' );", 1); open(p, "w").write(t); os.utime(p, ns=(s.st_atime_ns, s.st_mtime_ns))
next(f for f in had["files"] if f["path"] == "wp-config.php")["size"] = len(t.encode())
s = os.stat(d + "/files/wordpress/wp-content/object-cache.php"); had["files"].append({"path": "wp-content/object-cache.php", "size": s.st_size, "mtime": int(s.st_mtime), "mode": s.st_mode & 0o777})
j["start"]["layout"].update(address=url, folders={k: v.replace("wp-content", "../app", 1) if v else v for k, v in j["start"]["layout"]["folders"].items()})
j["start"]["layout"]["folders"]["config"] = ".."
inside = lambda e: name(e["path"]).startswith(b"wp-content/")
of = lambda pick, change=lambda e: e: {k: [change(e) for e in had[k] if pick(e)] for k in ("files", "folders", "problems")}
j["lists"] = {"wordpress": of(lambda e: not inside(e) and e["path"] not in ("wp-config.php", "wp-content")), "content": of(inside, lambda e: {**e, "path": out(name(e["path"])[11:])}), "config": of(lambda e: e["path"] == "wp-config.php")}
os.rename(d + "/files/wordpress/wp-content", d + "/files/content"); os.mkdir(d + "/files/config"); os.rename(d + "/files/wordpress/wp-config.php", d + "/files/config/wp-config.php")
json.dump(j, open(d + "/backup.json", "w"))
PY
rm -rf "$WORK/want"; mkdir "$WORK/want"; cp -a "$SITE_ROOT" "$WORK/want/web"; mv "$WORK/want/web/wp-content" "$WORK/want/app"; rm "$WORK/want/web/wp-config.php"; cp -p "$WORK/o/files/config/wp-config.php" "$WORK/want/"; chmod 755 "$WORK/want/web" # its own mode is not in a backup
elsewhere() { BK_URL=http://127.0.0.1:$PORT/wp-json/x rs hand "$WORK/o" "$UP/web" >/dev/null; }
tree() { rs snapshot "$1" "$WORK/$2" | grep -vx '{}'; }
mariadb_sql -e 'DROP DATABASE wp; CREATE DATABASE wp CHARACTER SET utf8mb4'; tree "$UP" before; elsewhere
check 'elsewhere: the folders outside are named for a person' "$(ask '{"do":"open"}' | jq -c .outside)" "[\"$UP/app\",\"$UP\"]"
check 'elsewhere: the working folder is in wp-content' "$(find "$UP" -name "wpshq-restore-$(door work)" | sed "s#$UP##")" "/app/wpshq-restore-$(door work)"
rs use backup "$WORK/o" >/dev/null; rs send "$WORK/o" >/dev/null; check 'elsewhere: switched' "$(rs switch)" '{"done": true}'; tree "$UP" restored; tree "$WORK/want" wanted
check 'elsewhere: its object cache is found and cleared' "$(jq -r .cache "$RS_STATE")" cleared
check 'elsewhere: every file is where it was' "$(files_differ wanted restored | xargs)" ''; whole 'elsewhere: and every table'
rs undo >/dev/null; check 'elsewhere: undone and thrown away, both folders are empty' "$(rs discard)$(tree "$UP" after; rs differs "$WORK/before" "$WORK/after")" '{"done": true, "file_left": false}[]'
# So a person must not be told to put the file beside wp-config.php, which is one folder up here.
says() { (cd "$(dirname "$0")/../.." && tr -s ' *\n' ' ' <"$1" | grep -oE 'puts? it (next to|into) [^,.;]*' | xargs -d '\n'); }
check 'the papers send the file into the WordPress folder' "$(for f in docs/CONNECTOR.md CHANGELOG.md connector/backup/restore.php; do says "$f"; done)" "$(printf 'put%s it into the WordPress folder\n' s '' s)"
# A neighbour: another WordPress in the same parent folder.
mkdir "$UP/app"; echo '<?php' >"$UP/app/wp-load.php"; elsewhere; check 'elsewhere: not into the folder of another WordPress' "$(ask '{"do":"open"}' | jq -c .) $(ls "$UP/app")" "{\"error\":\"outside\",\"at\":\"$UP/app\",\"number\":0} wp-load.php"
rm "$UP/app/wp-load.php"; rmdir "$UP/app"; echo '<?php' >"$UP/wp-load.php"; elsewhere; check 'elsewhere: nor beside one' "$(ask '{"do":"open"}' | jq -r .error) $(ls "$UP" | xargs)" 'outside web wp-load.php'
kill "$ELSEWHERE"; wait "$ELSEWHERE" 2>/dev/null
hand_done
