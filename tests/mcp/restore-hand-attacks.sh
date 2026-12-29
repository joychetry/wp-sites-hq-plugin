#!/usr/bin/env bash
# The restore file a person puts there, as a door: who it answers, when it goes, what happens beside another restore, and what a
# backup from a site that was broken into could make it do: with the values in the file, with paths, folders, links and logins.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh restore-hand-attacks
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
. "$(dirname "$0")/restore-hand-lib.sh"
hand_backup
say() { curl -s -o "$WORK/said" -w '%{http_code}' "$@"; echo " $(wc -c <"$WORK/said")"; } # status and length of the answer
begin() { rm -rf "${SITE_ROOT:?}"/wpshq-restore-*.php "${CONTENT:?}"/wpshq-restore-*; sql 'SHOW TABLES' | grep ^wpshq | while read -r t; do sql "DROP TABLE $t"; done; RS_HAND=${1:-'{}'} rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; }
opened() { begin "$@"; ask '{"do":"open"}' >/dev/null; rs use site "$WORK/b" >/dev/null; }
line() { jq -cn --arg k "$1" --arg p "$2" --arg r "${3-wordpress}" '{k: $k, r: $r, p: $p, s: 4, m: 1000000000, o: 420}'; }
Q='{"do":"state"}'
secret() { echo "X-WPSHQ-Restore: $(door secret)"; }

# --- Who it answers
begin; HEAD=$(secret)
check 'another address of the same server: nobody there' "$(say -H "$HEAD" -H 'Host: other.example.com' -d "$Q" "$(door url)") $(say -H "$HEAD" -H "Host: www.127.0.0.1:${SITE##*:}" -d "$Q" "$(door url)") $(say -H "$HEAD" -H 'Host: 127.0.0.1:1' -d "$Q" "$(door url)") $(say -H "$HEAD" -H 'Host: 127.0.0.1' -d "$Q" "$(door url)")" '404 0 404 0 404 0 404 0'
check 'its own' "$(say -H "$HEAD" -d "$Q" "$(door url)" | cut -c1-3)" 200
begin '{"url":"https://shop.example.com/blog","https":true}'; HEAD=$(secret); host() { say -H "$HEAD" -H "Host: $1" "${@:2}" -d "$Q" "$(door url)" | cut -c1-3; }
check 'http to a public address: nobody there' "$(host shop.example.com)" 404
check 'https through a proxy, whatever the server adds as port, but not www or a part of the name' "$(for h in shop.example.com SHOP.example.com shop.example.com:443 www.shop.example.com shop.example.com.evil.com xshop.example.com; do host $h -H 'X-Forwarded-Proto: https'; done | xargs)" '200 200 200 404 404 404'
begin '{"url":"http://shop.example.com","https":false}'; HEAD=$(secret); check 'a backup can not talk anybody into http' "$(host shop.example.com) $(host shop.example.com -H 'X-Forwarded-Proto: https')" '404 200'
begin; check 'a wrong secret before it is opened can not be counted, so the file goes' "$(say -H 'X-WPSHQ-Restore: x' -d "$Q" "$(door url)") $(there "$(file)")" '404 0 gone'
begin; ask '{"do":"open"}' >/dev/null; for _ in $(seq 19); do curl -s -H 'X-WPSHQ-Restore: x' -d "$Q" "$(door url)"; done
check 'afterwards 19 are' "$(ask "$Q" | jq -r .phase) $(wc -c <"$(work)/tries")" '0 19'
check 'another file for the same restore begins to count anew' "$(rs hand "$WORK/b" "$SITE_ROOT" "$(door work)" >/dev/null; ask '{"do":"open"}' | jq -c .here.wordpress) $(there "$(work)/tries")" 'true gone'
for _ in $(seq 20); do curl -s -H 'X-WPSHQ-Restore: x' -d "$Q" "$(door url)"; done; check 'the 20th deletes it' "$(there "$(file)")" gone
check 'the steps for a site that is down are unknown to a file of the connector' "$(begin; rm "$(file)"; rs begin >/dev/null; errors '{"do":"open"}' '{"do":"login"}' '{"do":"use","which":"site"}' '{"do":"files","root":"wordpress"}' '{"do":"tables"}' '{"do":"gained","since":1}'; rs discard)" $'unknown unknown unknown unknown unknown unknown\n{"done": true}'

# --- What the file says of the site comes from the backup
snap before
bad() { begin "$1"; local a; a=$(errors '{"do":"open"}' '{"do":"look"}' '{"do":"use","which":"site"}' '{"do":"discard"}'); [[ $a == 'bad_file bad_file bad_file bad_file' && -z $(find "$CONTENT" -name 'wpshq-restore-*') ]] || echo "$1: $a"; }
values() {
    jq -c '.[]' <<'JSON'
[{"prefix":""},{"prefix":"wp_`; DROP TABLE x"},{"prefix":"wp_'"},{"prefix":"wp_\n"},{"prefix":"wp_\u0000"},{"prefix":["wp_"]},{"prefix":null},{"prefix":"wp-"},
{"users":""},{"users":"a\u0000b"},{"users":["x"]},{"users":"wp_usermeta"},{"usermeta":"x\ny"},{"multisite":"yes"},{"multisite":1},{"https":"no"},
{"url":"ftp://x"},{"url":"javascript:x"},{"url":"http://u:p@127.0.0.1"},{"url":"http://127.0.0.1\r\nX: y"},{"url":"<?php"},{"url":""},{"url":["x"]},{"url":"//x"},
{"layout":null},{"layout":"x"},{"layout":{"folders":[]}},{"layout":{"folders":{"wordpress":"","content":["x"]}}},{"layout":{"folders":{"wordpress":"","content":null}}},{"layout":{"folders":{"wordpress":"","content":"wp-content","uploads":7}}}]
JSON
}
check 'a value that is not what it has to be: the file does nothing' "$(values | while IFS= read -r v; do bad "$v"; done)" ''
begin; sed -i "s/^const WPSHQ_RESTORE_HAND = '/&!/" "$(file)"; sleep 2.1; check 'nor when it is not whole' "$(errors '{"do":"open"}')" bad_file
begin '{"users":"<?php phpinfo();?>'\''\"\\","url":"http://127.0.0.1:'"${SITE##*:}"'/<?php"}'; check 'PHP in a value stays text' "$(ask '{"do":"open"}' | jq -c .outside) $(curl -s "$SITE/wp-content/wpshq-restore-$(door work)/site.php" | grep -c 'phpinfo\|roots') $(head -c 14 "$(work)/site.php")" '[] 0 <?php exit; ?>'
begin '{"users":"other_shop"}'; sql 'CREATE TABLE other_shop (id INT)'; ask '{"do":"open"}' >/dev/null; rs use site "$WORK/b" >/dev/null
check "a table that isn't one of users is left alone, whatever the backup calls it" "$(ask '{"do":"tables"}' | jq -c '[.tables[].name | select(test("^wp_") | not)]')" '[]'; sql 'DROP TABLE other_shop'

# --- Folders
NEAR=$(mktemp -d "$(dirname "$SITE_ROOT")/cm-XXXXXX"); mkdir -p "$NEAR/wp-content" "$NEAR/deep/in"; echo '<?php // theirs' >"$NEAR/wp-config.php"; cp -a "$NEAR" "$WORK/near"
folders() { jq -cn --arg k "$1" --arg v "$2" --argjson had "$(jq -c .start.layout "$WORK/b/backup.json")" '{layout: ($had | .folders[$k] = $v)}'; }
leads() { begin "$(folders "$1" "$2")"; ask '{"do":"open"}' | jq -r '.error // "opened"'; }
check 'a folder that can not be told, or is somebody else'\''s' "$(while IFS= read -r way; do for k in content uploads plugins; do echo "$(leads $k "$way")"; done; done <<W | sort | uniq -c | xargs
/etc
/
../
../..
../../x
x/../../..
wp-content/../../x
wp-content/..
./x
x//y
..
../${NEAR##*/}/wp-content
../${NEAR##*/}
../${NEAR##*/}/deep/in
W
)" '42 outside'
check 'nor the places of wp-config.php and WordPress' "$(leads config ../..) $(leads config wp-content) $(leads config /etc) $(leads wordpress ..) $(leads wordpress wp-content)" 'outside outside outside outside outside'
check 'a null byte in a folder' "$(begin "$(folders content x | sed 's/"content":"x"/"content":"a\\u0000b"/')"; errors '{"do":"open"}')" outside
mv "$CONTENT" "$WORK/content"; ln -s "$NEAR/wp-content" "$CONTENT"; check 'a link to a neighbour in place of wp-content' "$(rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; errors '{"do":"open"}')" outside
FAR=$(mktemp -d /var/tmp/cm-far-XXXXXX); rm "$CONTENT"; ln -s "$FAR" "$CONTENT"; check 'a link to a folder that is neither in WordPress nor beside it' "$(rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; errors '{"do":"open"}') $(ls -A "$FAR"; rmdir "$FAR")" 'outside '
rm "$CONTENT"; ln -s /nowhere "$CONTENT"; check 'a link that leads nowhere' "$(rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; errors '{"do":"open"}')" outside
rm "$CONTENT"; echo x >"$CONTENT"; check 'a file in its place' "$(rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; errors '{"do":"open"}')" outside; rm "$CONTENT"
chmod 555 "$SITE_ROOT"; check 'a folder that can not be written to, and nothing is left there' "$(chmod 755 "$SITE_ROOT"; rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; chmod 555 "$SITE_ROOT"; errors '{"do":"open"}') $(there "$CONTENT")" 'not_writable gone'
chmod 755 "$SITE_ROOT"; mv "$WORK/content" "$CONTENT"; chmod 555 "$CONTENT"; check 'nor wp-content alone' "$(rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; errors '{"do":"open"}')" not_writable; chmod 755 "$CONTENT"
check 'nothing of the neighbour changed' "$(diff -r "$WORK/near" "$NEAR" && echo same)" same; rm -rf "${NEAR:?}"

# --- Paths in a plan and in "files", the same list as for reading
F=$CONTENT/uploads/cmbk; SECRET=$(mktemp -d); echo 'SECRET-OUTSIDE' >"$SECRET/secret.txt"; mkdir -p "$F"; attack_links; echo two >"$F/a.txt"
UP=$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], os.path.realpath(sys.argv[2])))' "$SECRET/secret.txt" "$SITE_ROOT")
opened
outside() { [[ $(ls -A "$SECRET") == secret.txt && $(cat "$SECRET/secret.txt") == SECRET-OUTSIDE ]] && echo safe || echo CHANGED; }
attack() {
    local got k
    got=$(ask "$(jq -cn --arg p "$2" --arg r "${3-wordpress}" '{do: "files", root: $r, after: $p}')")
    check "attack, files: $1" "$(grep -c SECRET <<<"$got") $(jq -r 'if .error then "refused" elif (.files | type) == "array" then "a list" else "?" end' <<<"$got")" '~0 '
    check "attack, compare: $1" "$(ask "$(jq -cn --arg p "$2" --arg r "${3-wordpress}" --arg h "$(sha256sum <"$SECRET/secret.txt" | cut -d' ' -f1)" '{do: "compare", items: [{r: $r, p: $p, at: 0, len: 15, size: 15, sha256: $h}]}')" | jq -c .same)" '[false]'
    for k in file gone swap; do
        got=$(rs plan "$(line $k "$2" "${3-wordpress}")")
        check "attack, $k: $1" "$([[ $got == '"switched"' ]] && echo switched || echo refused) $(outside)" '~ safe'
        [[ $got != '"switched"' ]] || { rs undo >/dev/null; opened; }
    done
}
path_attacks
check 'files: only of a folder it knows, with numbers that are some' "$(errors '{"do":"files","root":"x"}' '{"do":"files"}' '{"do":"files","root":["wordpress"]}' '{"do":"files","root":"wordpress","limit":0}' '{"do":"files","root":"wordpress","limit":"x"}' '{"do":"files","root":"wordpress","after":["x"]}')" 'bad_request bad_request bad_request bad_request bad_request bad_request'
check 'gained: the same' "$(errors '{"do":"gained"}' '{"do":"gained","since":"1 OR 1"}' '{"do":"gained","since":1,"last_user":"0 OR 1"}' '{"do":"gained","since":-1}')" 'bad_request bad_request bad_request bad_request'
rm -rf "${F:?}" "${SECRET:?}"

# --- Logins
opened
typed() { ask "$(jq -cn --argjson t "$1" '{do: "login", typed: $t}')" | jq -c '.error // .typed.opens'; }
OK='{"DB_NAME":"wp","DB_USER":"wp","DB_PASSWORD":"wp","DB_HOST":"127.0.0.1:'$DB_PORT'"}'
check 'a login that is none' "$(typed "$OK") $(typed '"x"') $(typed '[]') $(typed '{"DB_NAME":"wp"}') $(typed "$(jq -c '.DB_HOST = ["x"]' <<<"$OK")") $(typed "$(jq -c '.DB_PASSWORD = null' <<<"$OK")") $(typed "$(jq -c '.DB_NAME = "a\u0000b"' <<<"$OK")") $(typed "$(jq -c '.DB_USER = 7' <<<"$OK")")" 'true "bad_request" "bad_request" "bad_request" "bad_request" "bad_request" "bad_request" "bad_request"'
check 'nor one of the three' "$(errors '{"do":"use"}' '{"do":"use","which":"evil"}' '{"do":"use","which":["site"]}' '{"do":"use","which":"typed"}' '{"do":"use","which":"backup"}')" 'bad_request bad_request bad_request no_database no_database'
check 'a wp-config.php that did not arrive whole' "$(errors '{"do":"login","config":{"data":"eA==","gz":false,"sha256":"0"}}' '{"do":"login","config":"x"}' '{"do":"login","config":{"data":["x"]}}')" 'broken_piece broken_piece broken_piece'
# A server of somebody else's, which asks each one who comes for a file: the login is tried, nothing of this server is given away.
python3 - "$WORK/port" "$WORK/got" <<'PY' &
import socket, sys
s = socket.create_server(("127.0.0.1", 0)); open(sys.argv[1], "w").write(str(s.getsockname()[1])); s.settimeout(30)
def packet(n, data): return len(data).to_bytes(3, "little") + bytes([n]) + data
c, _ = s.accept(); c.settimeout(8)
c.sendall(packet(0, b"\x0a5.5.5-evil\0" + b"\1\0\0\0" + b"a" * 8 + b"\0" + b"\xff\xf7\x21\2\0\x0f\x80\x15" + b"\0" * 10 + b"b" * 12 + b"\0mysql_native_password\0"))
got = c.recv(65536); c.sendall(packet(2, b"\0\0\0\2\0\0\0"))
try:
    while d := c.recv(65536):
        got += d; c.sendall(packet(1, b"\xfb/etc/passwd"))
except OSError: pass
open(sys.argv[2], "wb").write(got)
PY
EVIL=$!
# On a server whose PHP allows that.
LAX=$((${SITE##*:} + 70)); php -d mysqli.allow_local_infile=1 -S "127.0.0.1:$LAX" -t "$SITE_ROOT" >/dev/null 2>&1 & LAXLY=$!; cp "$RS_STATE" "$WORK/strict"
RS_HAND="{\"url\":\"http://127.0.0.1:$LAX\"}" BK_URL=http://127.0.0.1:$LAX/wp-json/x rs hand "$WORK/b" "$SITE_ROOT" "$(door work)" >/dev/null; until ask '{"do":"open"}' | grep -q outside; do sleep 0.1; done
until [[ -s $WORK/port ]]; do sleep 0.1; done
typed "$(jq -c --arg h "127.0.0.1:$(cat "$WORK/port")" '.DB_HOST = $h | .DB_PASSWORD = "s3cret-word"' <<<"$OK")" >"$WORK/said"; wait "$EVIL"
rm "$(file)"; kill "$LAXLY"; wait "$LAXLY" 2>/dev/null; cp "$WORK/strict" "$RS_STATE"
check 'a server that asks for a file of this one gets none, and no password in the clear' "$([[ -s $WORK/got ]] && echo asked) $(grep -ac 'root:\|s3cret' "$WORK/got")" 'asked 0'
BEGAN=$(date +%s); typed "$(jq -c '.DB_HOST = "10.255.255.1"' <<<"$OK")" >/dev/null; check 'one that never answers does not hold the app up' "$(($(date +%s) - BEGAN < 20))" 1
WROTE=$(sed 1d "$(work)/site.php" | jq -c 'del(.db)')
for q in '{"do":"login"}' '{"do":"look"}' '{"do":"state"}' '{"do":"tables"}' '{"do":"gained","since":1}' '{"do":"files","root":"wordpress"}' '{"do":"open"}'; do ask "$q"; done >"$WORK/answers"; rs use site "$WORK/b" >>"$WORK/answers"
check 'no answer shows a password or a folder of the server' "$(grep -c "PASSWORD\|$SITE_ROOT\|$(door work)" "$WORK/answers")" 0
check 'to ask changes nothing it wrote down' "$([[ $(sed 1d "$(work)/site.php" | jq -c 'del(.db)') == "$WROTE" ]] && echo same)" same

# --- When it goes, and beside another restore
ends_at() { sed -i "s/^const WPSHQ_RESTORE_EXPIRES = .*/const WPSHQ_RESTORE_EXPIRES = $1;/" "$(file)"; sleep 2.1; } # opcache looks every two seconds
opened; ends_at 1000; check 'never switched: its end is its end' "$(say -H "$(secret)" -d "$Q" "$(door url)") $(there "$(file)")" '404 0 gone'
opened; rs plan "$(line file new.txt)" >/dev/null; ends_at 1000
check 'switched: it has a day from then on' "$(ask "$Q" | jq -c '[.phase, (.expires - .since)]')" '["S",86400]'
touch -d '2 days ago' "$(work)/site.php"; wpe 'wpshq_restore_prune();' >/dev/null; check 'the daily cleanup knows that' "$(there "$(file)") $(there "$(work)")" 'there there'
since() { python3 - "$(work)/journal" "$1" <<'PY'
import sys, time
d = bytearray(open(sys.argv[1], "rb").read()); d[1:13] = b"%012d" % (time.time() - int(sys.argv[2])); open(sys.argv[1], "wb").write(d)
PY
}
since 90000; check 'after that day it stays while nobody said that the site is well' "$(ask "$Q" | jq -r .phase)" S
ask '{"do":"good","is":true}' >/dev/null; check 'then it goes, whoever asks' "$(say "$(door url)") $(there "$(file)") $(cat "$SITE_ROOT/new.txt")" '404 0 gone EVIL'
rs hand "$WORK/b" "$SITE_ROOT" "$(door work)" >/dev/null; check 'a new file for the same restore can still undo it' "$(ask '{"do":"open"}' | jq -c .here) $(rs undo) $(there "$SITE_ROOT/new.txt")" '{"wordpress":true,"config":true} {"done": true} gone'
rs discard >/dev/null
opened; rs plan "$(line file new.txt)" >/dev/null; printf F | dd of="$(work)/journal" conv=notrunc status=none; HALF=$(door work); cp "$RS_STATE" "$WORK/half"
rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; check 'beside another restore that is half done it does not open' "$(ask '{"do":"open"}' | jq -r .error) $(there "$CONTENT/wpshq-restore-$HALF/journal") $(there "$(work)")" 'other_restore there gone'
rm "$(file)"; cp "$WORK/half" "$RS_STATE"; check 'which can go on' "$(rs undo) $(rs discard | jq .done)" '{"done": true} true'
opened; OWN=$(connect admin admin 'WP Sites HQ' -d scope=full -d operator=1 | jq -r .access_token); check 'the connector takes no restore over that a person began' "$(begins "$(door work)")" cm_restore_open; rs discard >/dev/null
opened '{"prefix":"other_"}'; W=$(door work); rs hand "$WORK/b" "$SITE_ROOT" "$W" >/dev/null; check 'nor does a file for another site use its folder' "$(errors '{"do":"open"}')" other_restore
begin; ask '{"do":"open"}' >/dev/null; rs use site "$WORK/b" >/dev/null; rs plan "$(line file new.txt)" >/dev/null; chmod 555 "$SITE_ROOT"
check 'one that can not delete itself says so' "$(rs keep)" '{"done": true, "file_left": true}'
check 'again to the app, and to nobody else' "$(rs keep) $(errors "$Q") $(say -d "$Q" "$(door url)")" '{"done": true, "file_left": true} gone 404 0'
chmod 755 "$SITE_ROOT"; check 'and goes once it can' "$(rs keep) $(there "$(file)")" '{"done": true, "file_left": false} gone'; rm -f "${SITE_ROOT:?}/new.txt"
begin; snap after; check 'the site is as it was' "$(files_differ before after | grep -v 'uploads/cmbk\|^wp-content$')" ''
hand_done
