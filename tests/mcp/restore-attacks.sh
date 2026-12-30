#!/usr/bin/env bash
# The restore file as a door into the site: who it answers, how it closes, paths and SQL that lead elsewhere, links swapped
# in while it writes, and everything that stops a restore with the site as it was.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh restore-attacks
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
F=$CONTENT/uploads/cmbk; SECRET=$(mktemp -d); echo 'SECRET-OUTSIDE' >"$SECRET/secret.txt"
UP=$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], os.path.realpath(sys.argv[2])))' "$SECRET/secret.txt" "$SITE_ROOT")
door() { jq -r ".$1" "$RS_STATE"; }
file() { echo "$SITE_ROOT/$(basename "$(door url)")"; }
work() { echo "$CONTENT/wpshq-restore-$(door work)"; }
say() { curl -s -o "$WORK/said" -w '%{http_code}' "$@"; echo " $(wc -c <"$WORK/said")"; } # status and length of the answer
there() { [[ -e $1 ]] && echo there || echo gone; }
error() { jq -r '.error // "none"' <<<"$1"; }
again() { rs undo >/dev/null; rs discard >/dev/null; rm -rf "${CONTENT:?}"/wpshq-restore-* "${SITE_ROOT:?}"/wpshq-restore-*.php; rs begin >/dev/null; }
rs_site
mkdir -p "$F" "$CONTENT/mu-plugins"; attack_links; echo two >"$F/a.txt"
snap() { rs snapshot "$SITE_ROOT" "$WORK/$1" >/dev/null; }
# but for what WordPress and the tools note themselves
changed() { snap now; rs differs "$WORK/before" "$WORK/now" | jq -r '.[]' | grep -vxE 'wp_cm_ai_log|wp_cm_mcp_oauth_tokens|wp_options|structure: wp_cm_ai_log'; }
rs begin >/dev/null; curl -s "$SITE/" >/dev/null; snap before

# --- Who it answers
S="X-WPSHQ-Restore: $(door secret)" U=$(door url) Q='{"do":"state"}'
check 'the secret opens it' "$(ask "$Q" | jq -r .phase)" 0
check 'the plugin holds no open one' "$(say -H "$S" -d "$Q" "$SITE/wp-content/plugins/wp-sites-hq/connector/backup/restore.php")" '404 0'
head_of() { curl -s -D - -o /dev/null "$@" | tr -d '\r' | grep -v '^Date'; }
check 'its 404 is the one of a restore file' "$(head_of -d "$Q" "$SITE/wp-content/plugins/wp-sites-hq/connector/backup/restore.php")" "$(head_of -d "$Q" "$U")"
check 'GET, HEAD and PUT: nobody there' "$(say -H "$S" "$U") $(curl -s -I -H "$S" "$U" | head -1 | grep -o 404) $(say -X PUT -H "$S" -d "$Q" "$U")" '404 0 404 404 0'
check 'no secret, an empty one, in the address, as a form or a cookie' "$(say -d "$Q" "$U") $(say -H 'X-WPSHQ-Restore;' -d "$Q" "$U") $(say -d "$Q" "$U?X-WPSHQ-Restore=$(door secret)") $(say -d "X-WPSHQ-Restore=$(door secret)" "$U") $(say -b "X-WPSHQ-Restore=$(door secret)" -d "$Q" "$U")" '404 0 404 0 404 0 404 0 404 0'
check 'the hash of the secret is not the secret' "$(say -H "X-WPSHQ-Restore: $(printf %s "$(door secret)" | sha256sum | cut -d' ' -f1)" -d "$Q" "$U")" '404 0'
HEADERS=$(curl -s -D - -o /dev/null -H 'X-WPSHQ-Restore: x' -d "$Q" "$U"); check 'and nothing says what it is' "$HEADERS" '!~WPSHQ'
check 'what is no question' "$(say -H "$S" -d 'nothing' "$U"; cat "$WORK/said"; ask '{"do":"eval"}'; ask '{"do":["look"]}'; ask '{}')" $'200 23\n{"error":"bad_request"}{"error": "unknown"}\n{"error": "unknown"}\n{"error": "unknown"}'
head -c 9000000 /dev/zero | tr '\0' ' ' >"$WORK/big"; check 'more than it takes' "$(say -H "$S" --data-binary @"$WORK/big" "$U"; cat "$WORK/said")" '~{"error":"bad_request"}'
check 'the working folder shows nothing' "$(for f in '' site.php journal tries lock index.php 000001.part; do curl -s "$SITE/wp-content/wpshq-restore-$(door work)/$f"; done | grep -c 'DB_\|"roots"\|wpshq')" 0
flock "$(work)/lock" sleep 1 & sleep 0.2; check 'one step at a time' "$(error "$(ask "$Q")")" busy; wait

# --- Only with https, but for local addresses
python3 - "$(work)/site.php" <<'PY'
import sys
text = open(sys.argv[1]).read(); assert '"https":false' in text; open(sys.argv[1], "w").write(text.replace('"https":false', '"https":true'))
PY
check 'http: nobody there, whoever asks' "$(say -H "$S" -d "$Q" "$U")" '404 0'
check 'https through a proxy' "$(say -H "$S" -H 'X-Forwarded-Proto: https' -d "$Q" "$U" | cut -c1-3)" 200
check 'which addresses are local' "$(wpe 'foreach (["http://localhost:1", "http://127.0.0.1", "http://[::1]/", "http://192.168.1.2", "http://shop.local", "http://x.test", "http://shop.example.com", "http://8.8.8.8", "http://localhost.example.com", "http://10.evil.com"] as $u) echo wpshq_restore_is_local($u) ? 1 : 0;')" 1111110000
again; rs_door=$(cat "$RS_STATE")
echo "<?php add_filter( 'home_url', fn( \$url, \$path ) => '' === \$path ? 'http://shop.example.com' : \$url, 10, 2 );" >"$CONTENT/mu-plugins/cm-http.php"
check 'a site on plain http is not opened at all' "$(rs begin)" '~cm_needs_https'
rm "${CONTENT:?}/mu-plugins/cm-http.php"; echo "$rs_door" >"$RS_STATE"

# --- It closes itself
S="X-WPSHQ-Restore: $(door secret)" U=$(door url)
for _ in $(seq 19); do curl -s -H 'X-WPSHQ-Restore: wrong' -d "$Q" "$U"; done
check 'after 19 wrong tries it still answers the app' "$(ask "$Q" | jq -r .phase)" 0
check 'after the 20th it is gone' "$(say -H 'X-WPSHQ-Restore: wrong' -d "$Q" "$U") $(there "$(file)")" '404 0 gone'
check 'the app gets a new one for the same restore' "$(rs begin "$(door work)" | jq -r .work_ready) $(ask "$Q" | jq -r .phase)" 'true 0'
sed -i 's/^const WPSHQ_RESTORE_EXPIRES = .*/const WPSHQ_RESTORE_EXPIRES = 1000;/' "$(file)"; sleep 2.1 # opcache looks every two seconds
check 'after its end time it deletes itself, whoever asks' "$(say "$(door url)") $(there "$(file)")" '404 0 gone'
begin_with() { bcallt restore-begin "$(jq -cn --arg n "${1:-wpshq-restore-$(openssl rand -hex 16).php}" --arg s "${2:-$(openssl rand -hex 32)}" --argjson e "${3:-$(($(date +%s) + 3600))}" --arg w "${4:-$(openssl rand -hex 16)}" '{name: $n, secret_sha256: $s, expires_at: $e, work: $w}')" | jq -r '.code // "begun"'; }
check 'longer than a day, in the past, other names, no hash' "$(begin_with '' '' $(($(date +%s) + 90000))) $(begin_with '' '' 1000) $(begin_with evil.php) $(begin_with ../wpshq-restore-0123456789abcdef0123456789abcdef.php) $(begin_with $'wpshq-restore-0123456789abcdef0123456789abcdef.php\n') $(begin_with '' "';phpinfo();//") $(begin_with '' '' '' ../../x)" 'cm_restore_time cm_restore_time ability_invalid_input ability_invalid_input cm_restore_input ability_invalid_input ability_invalid_input'
check 'and none of that left a file' "$(find "$SITE_ROOT" "$CONTENT" -maxdepth 1 -name '*restore*' | wc -l)" 1 # the working folder
OWN=$CONTENT/plugins/wp-sites-hq/connector/backup/restore.php; cp -p "$OWN" "$WORK/own.php"
sed -i '0,/^\thttp_response_code( 404 );/s//\thttp_response_code( 410 );/' "$OWN"; CHANGED=$(begin_with '' '' '' "$(door work)")
cp -p "$WORK/own.php" "$OWN"; sed -i 's/$/\r/' "$OWN"; CRLF=$(begin_with '' '' '' "$(door work)"); cp -p "$WORK/own.php" "$OWN"
check 'a guard that can not be left out: no file that never answers' "$CHANGED $CRLF $(find "$SITE_ROOT" -maxdepth 1 -name 'wpshq-restore-*' | wc -l)" 'cm_not_writable cm_not_writable 0'
check 'a second restore waits for the first' "$(begin_with)" cm_restore_open

# --- Paths, the same list as for reading. "gone" would move a file away, "file" would write one.
again
declare -A LITERAL=(['encoded ..']=1 ['twice encoded ..']=1 ['overlong UTF-8 ..']=1 ['a null byte in JSON']=1 ['backslashes']=1 ['data:']=1 ['upper case']=1 ['a space at the end']=1 ['a link to a file outside']=1 ['a link that stays inside']=1 ['a pipe (would wait for ever)']=1)
outside() { [[ $(ls -A "$SECRET") == secret.txt && $(cat "$SECRET/secret.txt") == SECRET-OUTSIDE ]] && echo safe || echo CHANGED; }
line() { jq -cn --arg k "$1" --arg p "$2" --arg r "${3-wordpress}" '{k: $k, r: $r, p: $p, s: 4, m: 1000000000, o: 420}'; }
attack() {
    local got k
    check "attack, compare: $1" "$(ask "$(jq -cn --arg p "$2" --arg r "${3-wordpress}" --arg h "$(sha256sum <"$SECRET/secret.txt" | cut -d' ' -f1)" '{do: "compare", items: [{r: $r, p: $p, at: 0, len: 15, size: 15, sha256: $h}]}')" | jq -c .same)" '[false]'
    for k in file gone swap; do
        got=$(rs plan "$(line $k "$2" "${3-wordpress}")")
        if [[ -n ${LITERAL[$1]:-} ]]; then # a strange name, but one inside the site
            check "attack, $k: $1" "$([[ $got == '"switched"' || $got == '"not_allowed"' ]] && echo "inside or refused" || echo "$got") $(outside)" 'inside or refused safe'
            [[ $got != '"switched"' ]] || again
        else
            check "attack, $k: $1" "$got $(outside)" '"not_allowed" safe'
        fi
    done
}
path_attacks
for p in .maintenance "$(basename "$(file)")" "wp-content/$(basename "$(work)")" "wp-content/$(basename "$(work)")/site.php" wp-content/cache/x wp-content/debug.log wp-content/plugins/cm-shop/.git/config; do
    check "never touched: $(sed -E 's/[0-9a-f]{32}/x/' <<<"$p")" "$(rs plan "$(line gone "$p")") $(rs plan "$(line file "$p")")" '"not_allowed" "not_allowed"'
done
# Folders with these names are in no backup. Files are, as a plugin that was cloned may have one, and so are links.
mkdir -p "$F/node_modules/x"
check 'nor a folder no backup has, itself' "$(for k in gone file dir swap; do rs plan "$(line $k wp-content/uploads/cmbk/node_modules)"; done | sort -u)" '"not_allowed"'
rm -r "${F:?}/node_modules"; echo 'gitdir: ../x' >"$F/.git"; ln -s a.txt "$F/node_modules"
check 'but a file or a link with such a name goes' "$(rs plan "$(line gone wp-content/uploads/cmbk/.git)" "$(line gone wp-content/uploads/cmbk/node_modules)") $(there "$F/.git")" '"switched" gone'
again; check 'and comes back' "$(cat "$F/.git") $(readlink "$F/node_modules")" 'gitdir: ../x a.txt'
check 'a file with such a name comes in, a folder does not' "$(rs plan "$(line file wp-content/uploads/cmbk/.git)") $(cat "$F/.git") $(again; rs plan "$(line dir wp-content/uploads/cmbk/.git)")" '"switched" EVIL "not_allowed"'
again; rm "$F/.git" "$F/node_modules"
check 'what a restore needs can not be replaced as a whole' "$(rs plan "$(line gone wp-content)") $(rs plan "$(line swap wp-content)")" '"not_allowed" "not_allowed"'
check 'a file behind a link, unless a folder takes the place of the link' "$(rs plan "$(line file wp-content/uploads/cmbk/link-dir/new.txt)") $(rs plan "$(line gone wp-content/uploads/cmbk/link-dir)" "$(line file wp-content/uploads/cmbk/link-dir/new.txt)") $(rs plan "$(line dir wp-content/uploads/cmbk/link-dir)" "$(line file wp-content/uploads/cmbk/link-dir/new.txt)") $(outside)" '"not_allowed" "not_allowed" "switched" safe'
again
check 'a line that is none' "$(rs plan '{"k":"exec","r":"wordpress","p":"x"}') $(rs plan 'x') $(rs plan '{"k":"file","r":["wordpress"],"p":"x"}') $(rs plan '{"k":"gone","r":"wordpress","p":["x"]}')" '"not_allowed" "not_allowed" "not_allowed" "not_allowed"'
put() { ask "$(jq -cn --argjson i "$1" --argjson a "${2:-0}" --argjson s "${3:-4}" --arg h "${4:-$(printf EVIL | sha256sum | cut -d' ' -f1)}" '{do: "put", items: [{id: $i, at: $a, size: $s, data: "RVZJTA==", gz: false, sha256: $h}]}')" | jq -r '.error // "stored"'; }
check 'pieces go nowhere but into their place' "$(put '"../x"') $(put '"site"') $(put '"s1/../../x"') $(put 0) $(put -1) $(put '"files\n"') $(put '[1]') $(put null)" 'bad_request bad_request bad_request bad_request bad_request bad_request bad_request bad_request'
check 'nor over an end, before a beginning, with a gap, or broken' "$(put 1 0 3) $(put 1 -1) $(put 1 9 20) $(put 1 0 4 "$(printf 0%.0s {1..64})")" 'bad_position bad_position bad_position broken_piece'
sent() { ask "$(jq -cn --argjson i "$1" --argjson a "$2" --argjson l "$3" --arg h "$(printf %s "$4" | sha256sum | cut -d' ' -f1)" '{do: "compare", items: [{id: $i, at: $a, len: $l, size: 4, sha256: $h}]}')" | jq -c .same; }
check 'what was sent already is not sent again' "$(put 1) $(sent 1 0 4 EVIL) $(sent 1 0 2 EV) $(sent 1 0 4 GOOD) $(sent 2 0 4 EVIL) $(sent -1 0 4 EVIL) $(sent '"site"' 0 4 EVIL)" 'stored [true] [true] [false] [false] [false] [false]'
ln -s "$SECRET/secret.txt" "$(work)/000007.part"; ln "$F/a.txt" "$(work)/000008.part"
check 'nor through a link in the working folder' "$(put 7) $(put 8) $(sent 7 0 14 SECRET-OUTSIDE) $(outside) $(cat "$F/a.txt")" 'not_allowed not_allowed [false] safe two'
find "$(work)" -name '00000[78].part' -delete
check 'the site is as it was' "$(changed)" ''

# --- A link swapped in while files are written, on the functions themselves
flip_file
cat >"$WORK/tight.php" <<PHP
<?php
define( 'ABSPATH', '$(realpath "$SITE_ROOT")/' );
require '$SITE_ROOT/wp-content/plugins/wp-sites-hq/connector/backup/restore.php';
\$work = '$(realpath "$(work)")'; \$c = wpshq_restore_context( \$work, wpshq_restore_site( \$work ) );
PHP
cat >>"$WORK/tight.php" <<'PHP'
$target = wpshq_restore_target( $c, 'wordpress', 'wp-content/uploads/cmbk/race/evil.txt' );
$taken  = wpshq_restore_target( $c, 'wordpress', 'wp-content/uploads/cmbk/race/secret.txt' );
$n   = array( 'moved' => 0, 'refused' => 0 );
$end = microtime( true ) + 11;
while ( microtime( true ) < $end ) {
	foreach ( array( array( $target, false ), array( $target, true ), array( $taken, true ), array( $taken, false ) ) as list( $t, $out ) ) {
		$kept = "$work/" . basename( $t['full'] );
		if ( ! $out && ! file_exists( $kept ) ) {
			file_put_contents( $kept, 'inside' );
		}
		try { wpshq_restore_rename( $t, $kept, $out ); ++$n['moved']; } catch ( WPSHQ_Restore_Stop $e ) { ++$n['refused']; }
	}
	wpshq_restore_make_folder( ABSPATH . 'wp-content/uploads/cmbk/race', ABSPATH . 'wp-content/uploads/cmbk/race/new' );
}
array_map( 'unlink', glob( "$work/*.txt" ) );
echo json_encode( $n );
PHP
php "$WORK/flip.php" "$F" "$SECRET" & FLIP=$!
sleep 0.3; RACE=$(php "$WORK/tight.php" 2>&1); wait "$FLIP"; echo "race: $RACE"
check 'swapped as fast as possible: nothing outside is written, moved or made' "$(jq -c '[.moved > 500, .refused > 500]' <<<"$RACE") $(outside)" '[true,true] safe'
rm -rf "${F:?}/real" "${F:?}/fake" "${F:?}/race"

# --- Tables and SQL
again
SESSION=$(bcallt backup-start | jq -c .database.session)
tables() { python3 -c '
import importlib.util, sys
s = importlib.util.spec_from_file_location("rs", sys.argv[1]); rs = importlib.util.module_from_spec(s); s.loader.exec_module(rs); rs.put("tables", sys.argv[2].encode())' "$HERE/restore-client.py" "$1"; }
named() { tables "[{\"name\":$1}]"; ask "{\"do\":\"rows\",\"table\":1,\"seq\":0,\"structure\":\"CREATE TABLE x (\",\"session\":$SESSION}" | jq -r '.error + " " + (.at // "")'; }
sql 'CREATE TABLE IF NOT EXISTS other_shop (id INT)'
check "another site's table, one of the server, one of a restore, no name" "$(named '"other_shop"'); $(named '"mysql.user"'); $(named '"wpshqo_01234567_1"'); $(named '["wp_posts"]'); $(named '""')" 'not_allowed other_shop; not_allowed mysql.user; not_allowed wpshqo_01234567_1; not_allowed ; not_allowed '
sql 'DROP TABLE other_shop'
tables '[{"name":"wp_x"}]'
structure() { ask "$(jq -cn --arg s "$1" --argjson o "${2:-$SESSION}" '{do: "rows", table: 1, seq: 0, structure: $s, session: $o}')" | jq -r 'if .error then .error + " " + .at else "taken" end'; }
GOOD='CREATE TABLE `wp_x` (`a` int, `b` text)'
check 'only what a table looks like' "$(for q in "$GOOD; DROP TABLE wp_posts" "$GOOD SELECT user_pass FROM wp_users" 'CREATE TABLE `wp_x` (a int) AS TABLE wp_users' 'CREATE TABLE `wp_y` (`a` int)' "DROP TABLE wp_posts" 'CREATE TABLE `wp_x` (`a` int) /* x */' 'CREATE TABLE `wp_x` (`a` int) -- x' "CREATE TABLE \`wp_x\` (\`a\` int) DATA DIRECTORY='/tmp'" "CREATE TABLE \`wp_x\` (\`a\` int) ENGINE=FEDERATED CONNECTION='mysql://x'" "CREATE TABLE \`wp_x\` (\`a\` int) COMMENT='" 'CREATE TABLE `wp_x` (`a` int) UNION=(`wp_users`)' 'CREATE TABLE `wp_x` LIKE wp_users'; do structure "$q"; done | sort | uniq -c | tr -s ' ')" ' 12 not_allowed wp_x'
check 'another session than CONNECTOR.md names' "$(structure "$GOOD" '["SET NAMES latin1"]') $(structure "$GOOD" '[]')" 'unknown_session wp_x unknown_session wp_x'
TABLES=$(sql 'SHOW TABLES' | grep -vc wpshq)
check 'what the server does not know stops here, by name' "$(for q in "$GOOD COLLATE=utf8mb4_from_mars_ci" "$GOOD DEFAULT CHARSET=martian" "$GOOD ENGINE=Martian" "$GOOD ENGINE=InnoDB ROW_FORMAT=FIXED"; do structure "$q"; done)" $'unknown_collation wp_x\nunknown_charset wp_x\nunknown_engine wp_x\nrow_format wp_x'
rows_are() { # LINE [COUNT]: a fresh table, one line, the count
    sql "DELETE FROM wpshqn_$(door work | cut -c1-8)_0" # else it goes on with the table
    structure "$GOOD ENGINE=${3:-InnoDB}" >/dev/null
    local a; a=$(python3 -c '
import base64, hashlib, json, sys
d = sys.argv[1].encode(); print(json.dumps({"do": "rows", "table": 1, "seq": 1, "data": base64.b64encode(d).decode(), "gz": False, "sha256": hashlib.sha256(d).hexdigest()}))' "$1"); a=$(ask "$a" | jq -r '.error // "loaded"')
    echo "$a $(ask "{\"do\":\"rows\",\"table\":1,\"seq\":2,\"count\":${2:-1}}" | jq -r '.error // .done // .next')"
}
check 'rows as a backup writes them' "$(rows_are $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,\'x\'),(-2.5e3,NULL),(0,_utf8mb4 X\'4a\');\n' 3)" 'loaded true'
check 'too few or too many rows are found before the switch' "$(rows_are $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,\'x\');\n' 2) $(rows_are $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,\'x\');\n' 0)" 'loaded row_count loaded row_count'
check 'only rows' "$(for q in $'DROP TABLE wp_posts;\n' $'INSERT INTO `wp_users` VALUES (1);\n' $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,(SELECT user_pass FROM wp_users LIMIT 1));\n' $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,LOAD_FILE(\'/etc/passwd\'));\n' $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,\'x\') ON DUPLICATE KEY UPDATE a=1;\n' $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,\'x\'); DROP TABLE wp_posts;\n' $'INSERT INTO `wp_x` (`a`,`b`) SELECT 1, user_pass FROM wp_users;\n' $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,\'x\\\');\n' $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,\'x\'/**/);\n' $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,@@version);\n' $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,\'x\')' $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,X\'4\');\n'; do rows_are "$q" | cut -d' ' -f1; done | sort | uniq -c | tr -s ' ')" ' 12 not_allowed'
check 'the same in a table that takes nothing back' "$(rows_are $'INSERT INTO `wp_x` (`a`,`b`) VALUES (1,\'x\');\nDROP TABLE wp_posts;\n' 1 MyISAM)" 'not_allowed 0'
check 'and a table that is not loaded is not switched' "$(rs plan "$(line file new.txt)"; ask '{"do":"switch"}' | jq -r '.error + " " + .at')" $'"missing_part"\nmissing_part wp_x'
check 'no other table came or went' "$(sql 'SHOW TABLES' | grep -vc wpshq)" "$TABLES"
check 'and the site is as it was' "$(changed)" ''

# --- What stops a restore before the site is touched
again
printf '<?php $upgrading = %s;' "$(date +%s)" >"$SITE_ROOT/.maintenance"
check 'an update is running' "$(rs plan "$(line file new.txt)") $(grep -c wpshq "$SITE_ROOT/.maintenance")" '"updating" 0'; rm "${SITE_ROOT:?}/.maintenance"
chmod 555 "$F"; check 'a folder that can not be written to' "$(rs plan "$(line file wp-content/uploads/cmbk/new.txt)")" '"not_writable"'; chmod 755 "$F"
mkdir "$F/closed"; chmod 555 "$F/closed"; check 'nor one that would have to move, which would stop the switch in the middle' "$(for k in gone swap file; do rs plan "$(line $k wp-content/uploads/cmbk/closed)"; done | sort -u) $(there "$SITE_ROOT/.maintenance")" '"not_writable" gone'; rmdir "$F/closed"
check 'a file that did not arrive whole' "$(rs plan "$(line file new.txt | sed 's/"s":4/"s":5/')")" '"missing_part"'
check 'a plan that was sent again is checked again' "$(rs plan "$(line file new.txt)" "$(line file other.txt | sed 's/"s":4/"s":5/')") $(rs plan "$(line file .maintenance)" "$(line file new.txt)") $(rs plan "$(line file new.txt | sed 's/"s":4/"s":5/')" "$(line file other.txt)")" '"missing_part" "not_allowed" "missing_part"'
config() { python3 - "$HERE/restore-client.py" "$SITE_ROOT/wp-config.php" "$1" "$2" <<'PY'
import importlib.util, json, sys
s = importlib.util.spec_from_file_location("rs", sys.argv[1]); rs = importlib.util.module_from_spec(s); s.loader.exec_module(rs)
data = open(sys.argv[2]).read().replace(sys.argv[3], sys.argv[4]).encode()
rs.put(1, data); rs.put("files", json.dumps({"k": "file", "r": "wordpress", "p": "wp-config.php", "s": len(data), "m": 1, "o": 420}).encode() + b"\n")
print(rs.ask("switch").get("error", "switched"))
PY
}
NAME=$(cd "$SITE_ROOT" && $WP_CMD config get DB_NAME); check 'a wp-config.php of another database' "$(config "'$NAME'" "'elsewhere'")" other_config
check 'one that hides its database' "$(config "'$NAME'" "getenv( 'X' )")" other_config
check 'but one that only has other settings' "$(config '<?php' $'<?php\n// from the backup')" switched
check 'and undone, so the site has its own' "$(rs undo) $(grep -c 'from the backup' "$SITE_ROOT/wp-config.php")" '{"done": true} 0'
again; check 'after the switch nothing more is taken in' "$(rs plan "$(line file new.txt)") $(put 1) $(ask '{"do":"discard"}' | jq -r .error)" '"switched" switched switched'
again
# A database user who may not rename.
for h in localhost 127.0.0.1; do mariadb_sql -e "CREATE USER IF NOT EXISTS cm_less@'$h' IDENTIFIED BY 'x'; GRANT SELECT, INSERT, UPDATE, DELETE, CREATE ON wp.* TO cm_less@'$h'"; done
check 'with all rights it can rename' "$(ask '{"do":"look"}' | jq -r .rename)" true
login() { python3 - "$(work)/site.php" "$1" "$DB_SOCK" <<'PY'
import json, sys
head, text = open(sys.argv[1]).read().split("\n", 1); site = json.loads(text)
site["db"] = {"DB_NAME": "wp", "DB_USER": sys.argv[2], "DB_PASSWORD": "x", "DB_HOST": "localhost:" + sys.argv[3], "prefix": "wp_"}
open(sys.argv[1], "w").write(head + "\n" + json.dumps(site))
PY
}
cp "$(work)/site.php" "$WORK/site.php"
login cm_less; check 'a user without the right to rename is found at the first look' "$(ask '{"do":"look"}' | jq -r .rename)" false
login nobody; check 'a database that does not let us in' "$(ask '{"do":"look"}' | jq -r .error)" no_database
cp "$WORK/site.php" "$(work)/site.php"; again
# A disk that fills up: a web server that can write no file over 1 MB.
PORT=$(($(cut -d: -f3 <<<"$SITE") + 70))
(trap '' XFSZ; ulimit -f 1000; exec php -S "127.0.0.1:$PORT" -t "$SITE_ROOT" >/dev/null 2>&1) & FULL=$!; sleep 0.5
KEEP=$(cat "$RS_STATE"); jq -c --arg p ":$PORT/" '.url |= sub(":[0-9]+/"; $p)' <<<"$KEEP" >"$RS_STATE"
head -c 3000000 /dev/urandom >"$WORK/large"
check 'a disk that is full says so' "$(python3 - "$HERE/restore-client.py" "$WORK/large" 2>&1 <<'PY'
import importlib.util, sys
s = importlib.util.spec_from_file_location("rs", sys.argv[1]); rs = importlib.util.module_from_spec(s); s.loader.exec_module(rs)
try: rs.put(1, open(sys.argv[2], "rb").read(), 200000); print("stored")
except AssertionError as e: print(e.args[0]["error"])
PY
)" disk_full
echo "$KEEP" >"$RS_STATE"; kill "$FULL"; wait "$FULL" 2>/dev/null
check 'and is cleaned up' "$(rs discard) $(find "$SITE_ROOT" -name 'wpshq-restore-*') $(sql 'SHOW TABLES' | grep -c wpshq)" '{"done": true}  0'
curl -s "$SITE/" >/dev/null; check 'with the site as it was' "$(changed)" ''

# --- A restore nobody ends
old() { sed -i 's/^const WPSHQ_RESTORE_EXPIRES = .*/const WPSHQ_RESTORE_EXPIRES = 1000;/' "$(file)"; touch -d '2 days ago' "$(work)/site.php"; wpe 'wpshq_restore_prune();' >/dev/null; }
left() { echo "$(there "$(file)") $(there "$(work)") $(sql 'SHOW TABLES' | grep -c wpshq)"; }
rs begin >/dev/null; ask '{"do":"look"}' >/dev/null; wpe 'wpshq_restore_prune();' >/dev/null; check 'one that still has time is left alone' "$(left)" 'there there 1'
old; check 'never switched: all of it goes' "$(left)" 'gone gone 0'
rs begin >/dev/null; rs plan "$(line file new.txt)" >/dev/null; ask '{"do":"good","is":true}' >/dev/null; old; check 'switched and found well: it stays, what it replaced goes' "$(left) $(cat "$SITE_ROOT/new.txt")" 'gone gone 0 EVIL'; rm "${SITE_ROOT:?}/new.txt"
rs begin >/dev/null; rs plan "$(line file new.txt)" >/dev/null; printf F | dd of="$(work)/journal" conv=notrunc status=none; old
check 'half switched: nothing goes' "$(left | cut -d' ' -f1,2)" 'there there'
check 'the app opens a new one and puts everything back' "$(rs begin "$(door work)" | jq -r .work_ready) $(rs undo) $(there "$SITE_ROOT/new.txt")" 'true {"done": true} gone'
check 'uninstalling takes it along' "$(wpe 'wpshq_restore_prune( true );'; left)" 'gone gone 0'
check 'the maintenance page is not left behind' "$(there "$SITE_ROOT/.maintenance")" gone

rs_clean; rm -rf "${F:?}" "${SECRET:?}"; backup_done
