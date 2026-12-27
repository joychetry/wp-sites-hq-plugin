#!/usr/bin/env bash
# The files of a backup: what is listed and left out, reading in parts, and attacks on paths. Needs CM_DB=mariadb or mysql.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh backup-files
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
CONTENT=$SITE_ROOT/wp-content
F=$CONTENT/uploads/cmbk
SECRET=$(mktemp -d) # outside the site
echo 'SECRET-OUTSIDE' >"$SECRET/secret.txt"
RID=0123456789abcdef0123456789abcdef
clean() (
    cd "${SITE_ROOT:?}/wp-content" || exit
    chmod -R u+rwx uploads/cmbk 2>/dev/null
    rm -rf uploads/cmbk plugins/cmbk updraft ai1wm-backups cache upgrade node_modules "wpshq-restore-$RID"
    cd .. || exit
    rm -rf shop staging error_log "wpshq-restore-$RID.php"
)
clean; mkdir -p "$F"
# read1 PATH [OFFSET] [LENGTH] [ROOT] -> "<ok or error> <length> <size> <text>"
read1() {
    bcallt backup-read-files "$(jq -cn --arg p "$1" --argjson o "${2:-0}" --argjson l "${3:-1000}" --arg r "${4-wordpress}" '{items: [{root: $r, path: $p, offset: $o, length: $l}]}')" | python3 -c '
import base64, gzip, json, sys
a = sys.stdin.read()
try: p = json.loads(a)["parts"][0]
except Exception: print(a); sys.exit()
d = base64.b64decode(p["data"]); d = gzip.decompress(d) if p["gz"] else d
print(p["error"] or "ok", p["length"], p["size"], d.decode("utf-8", "replace")[:200])'
}
B() { printf "$1" | base64 -w0; }

# --- What is listed
mkdir -p "$F/a/b" "$F/a.d" "$F/empty"
echo one >"$F/a/b/1.txt"; echo two >"$F/a.txt"; echo x >"$F/a.d/x"; : >"$F/zero"; echo d >"$F/ sp ace '\"&%2e.txt"; printf nl >"$F/line"$'\n'"break.txt"; echo u >"$F/ünï-日本-🎉.txt"
printf bad >"$F/"$'bad\xff\xfe.txt'; echo b64 >"$F/b64:eA=="; echo back >"$F/back\\slash.txt"
ln -s "$SECRET" "$F/link-dir"; ln -s "$SECRET/secret.txt" "$F/link-file"; ln -s /etc "$F/etc"; ln -s a.txt "$F/link-inside"; ln -s nowhere "$F/dangling"; mkfifo "$F/pipe"
echo no >"$F/unreadable"; chmod 000 "$F/unreadable"; mkdir "$F/closed"; echo no >"$F/closed/x"; chmod 000 "$F/closed"
mkdir "$F/shut"; echo no >"$F/shut/x"; chmod 644 "$F/shut"; chmod 750 "$F/empty"
LISTED=$(bk list wordpress)
check 'plain names, in a fixed order' "$(jq -c '[.files[].path | select(startswith("wp-content/uploads/cmbk/")) | .[24:]]' <<<"$LISTED")" "[\" sp ace '\\\"&%2e.txt\",\"a/b/1.txt\",\"a.d/x\",\"a.txt\",\"b64:eA==\",\"back\\\\slash.txt\",\"line\\nbreak.txt\",\"zero\",\"ünï-日本-🎉.txt\"]"
check 'a name that is not UTF-8 goes as b64' "$(jq -r '.files[].path | select(startswith("b64:")) | .[4:]' <<<"$LISTED" | base64 -d | od -An -c | tr -d ' \n')" 'wp-content/uploads/cmbk/bad377376.txt'
check 'links, pipes and closed files are named, not read' "$(jq -c '[.problems[] | select(.path | startswith("wp-content/uploads/cmbk/")) | .path[24:] + " " + .why]' <<<"$LISTED")" '["closed unreadable","dangling link","etc link","link-dir link","link-file link","link-inside link","pipe not_a_file","shut unreadable","unreadable unreadable"]'
check 'folders with their mode, empty ones too, each after what is in it' "$(jq -c '[.folders[] | select(.path | startswith("wp-content/uploads/cmbk")) | [.path[23:], .mode]]' <<<"$LISTED")" '[["/a/b",493],["/a",493],["/a.d",493],["/closed",0],["/empty",488],["/shut",420],["",493]]'
cat >"$WORK/same.py" <<'PY'
# Compares the tool's list with what is on the disk.
import base64, json, os, stat, sys
d, root, want, dirs = json.load(sys.stdin), sys.argv[1].encode(), {}, {}
for at, names, files in os.walk(root):
    for name in names:
        if not os.path.islink(os.path.join(at, name)):
            dirs[os.path.relpath(os.path.join(at, name), root)] = os.lstat(os.path.join(at, name)).st_mode & 0o7777
    if not os.access(at, os.X_OK):  # its names can be read, what is in it can't
        continue
    for f in files:
        s = os.lstat(os.path.join(at, f))
        if stat.S_ISREG(s.st_mode) and f not in (b"unreadable", b"debug.log"):
            want[os.path.relpath(os.path.join(at, f), root)] = (s.st_size, int(s.st_mtime), int(s.st_ctime), s.st_mode & 0o7777)
got = {(base64.b64decode(f["path"][4:]) if f["path"].startswith("b64:") else f["path"].encode()): (f["size"], f["mtime"], f["ctime"], f["mode"]) for f in d["files"]}
listed = {f["path"].encode(): f["mode"] for f in d["folders"]}
twice = len(d["files"]) - len(got) + len(d["folders"]) - len(listed)
print(d["pages"] > 3, len(got) > 3000, twice, sorted(set(got) ^ set(want))[:5], [k for k in want if k in got and got[k] != want[k]][:5], sorted(set(dirs.items()) ^ set(listed.items()))[:5])
PY
check 'every file and folder, once, with size, times and mode, over many pages' "$(bk list wordpress 700 | python3 "$WORK/same.py" "$SITE_ROOT")" 'True True 0 [] [] []'
page() { bcallt backup-list-files "$(jq -cn --arg a "wp-content/uploads/cmbk/$1" --argjson l "$2" '{root: "wordpress", after: $a, limit: $l}')" | jq -c '[[.files[].path[24:]], [.folders[].path[24:]], .next[24:]]'; }
# A folder that is done counts too, so "next" can be a folder: go on after all of it.
check 'pages of 1' "$(page a/a 1)$(page a/b 1)$(page a 1)$(page a.d 1)" '[["a/b/1.txt"],["a/b","a"],"a"][[],["a"],"a"][["a.d/x"],["a.d"],"a.d"][["a.txt"],[],"a.txt"]'
check 'going on after a file that is gone' "$(page a/b/0/gone.txt 2)" '[["a/b/1.txt"],["a/b","a"],"a"]'
check 'going on where a folder became a file' "$(page a.txt/x 1)" '[["a.txt"],[],"a.txt"]'
check 'going on in a link lists nothing behind it' "$(page link-dir/a 3)" '!~secret'

# --- What is left out
mkdir -p "$CONTENT"/{updraft,ai1wm-backups,cache/x,upgrade,node_modules/x} "$CONTENT/plugins/cmbk/"{node_modules/y,.git,tests} "$SITE_ROOT/shop/wp-content" "$SITE_ROOT/staging/sub" "$CONTENT/wpshq-restore-$RID"
touch "$CONTENT"/{updraft,ai1wm-backups,cache/x,upgrade,node_modules/x}/f "$CONTENT/plugins/cmbk/"{node_modules/y,.git,tests}/f "$SITE_ROOT/shop/wp-load.php" "$SITE_ROOT/staging/sub/wp-config.php" "$CONTENT/plugins/cmbk/tests/wp-config.php" "$SITE_ROOT/error_log" "$CONTENT/debug.log" "$SITE_ROOT/wpshq-restore-$RID.php" "$CONTENT/wpshq-restore-$RID/f"
echo '<?php // SECRET-SHOP' >"$SITE_ROOT/shop/wp-config.php"
wpe 'wpshq_kept_make_root(wpshq_kept_fs());' >/dev/null; KEPT=$(wpe 'echo wpshq_kept_dir_name();')
S=$(bcallt backup-start)
check 'known before the first backup' "$(jq -c '[.left_out[] | select(.what == "folder" or .what == "file") | .path + " " + .why] | sort' <<<"$S")" "[\"error_log log\",\"shop other_site\",\"wp-content/ai1wm-backups other_backups\",\"wp-content/cache cache\",\"wp-content/debug.log log\",\"wp-content/node_modules node_modules\",\"wp-content/updraft other_backups\",\"wp-content/upgrade temporary\",\"wp-content/wpshq-kept-* kept_versions\",\"wp-content/wpshq-restore-$RID restore\",\"wpshq-restore-$RID.php restore\"]"
LISTED=$(bk list wordpress)
check 'the ones further down are named by the list' "$(jq -c '[.problems[] | select(.why != "link" and .why != "unreadable" and .why != "not_a_file") | .path + " " + .why] | sort' <<<"$LISTED")" "[\"error_log log\",\"shop other_site\",\"staging/sub other_site\",\"wp-content/ai1wm-backups other_backups\",\"wp-content/cache cache\",\"wp-content/debug.log log\",\"wp-content/node_modules node_modules\",\"wp-content/plugins/cmbk/.git git\",\"wp-content/plugins/cmbk/node_modules node_modules\",\"wp-content/updraft other_backups\",\"wp-content/upgrade temporary\",\"wp-content/wpshq-kept-* kept_versions\",\"wp-content/wpshq-restore-$RID restore\",\"wpshq-restore-$RID.php restore\"]"
check 'and nothing of them is listed' "$(jq -r '.files[].path' <<<"$LISTED" | grep -cE '^shop|^staging/sub|updraft|node_modules|/\.git/|wpshq-(kept|restore)|error_log')" 0
check "a plugin's sample wp-config.php does not leave the plugin out" "$(jq -r '.files[].path' <<<"$LISTED" | grep -c 'plugins/cmbk/tests/')" 2
touch "$CONTENT/wp-config.php" "$SITE_ROOT/wp-admin/wp-load.php"
check "nor one in the site's own folders" "$(bk list wordpress | jq -r '.files[].path' | grep -cE '^wp-content/index.php$|^wp-admin/admin.php$')" 2
rm "$CONTENT/wp-config.php" "$SITE_ROOT/wp-admin/wp-load.php"
check 'the name of the kept folder is not told' "$S$LISTED" "!~$KEPT"
for p in shop/wp-config.php staging/sub/wp-config.php wp-content/cache/x/f "wp-content/$KEPT/index.php" wp-content/plugins/cmbk/.git/f error_log; do
    check "left out, so not read either: ${p/$KEPT/kept}" "$(read1 "$p")" 'not_allowed 0 0 '
done

# --- Uploads, themes and links that lead elsewhere: named, never opened. Only wp-config.php can place uploads outside.
ELSE=$CONTENT/mu-plugins/cm-bk-elsewhere.php; mkdir -p "$CONTENT/mu-plugins"
elsewhere() { # PHP -> [roots], [left_out outside the roots], what the uploads root says about a file there
    echo "<?php $1" >"$ELSE"
    local s; s=$(bcallt backup-start)
    jq -c --arg s "$SECRET" --arg r "$(realpath "$SITE_ROOT")" '[[.roots[].id], [.left_out[] | select(.root == null and (.what == "folder" or .what == "file")) | (.path | sub($s; "OUT") | sub($r; "SITE")) + " " + .why]]' <<<"$s"
    [[ $s != *secret.txt* ]] || echo 'NAMES A FILE IN IT'
    read1 secret.txt 0 100 uploads
}
upload_path() { (cd "$SITE_ROOT" && $WP_CMD option update upload_path "$1" --quiet); }
touch "$SECRET/error_log" # the list of what is left out looks for these, but not out there
NO=$'\n''not_allowed 0 0 '
check 'uploads where they belong' "$(elsewhere '')" "[[\"wordpress\"],[]]$NO"
upload_path "$SECRET"; check 'uploads placed by the database' "$(elsewhere '')" "[[\"wordpress\"],[\"OUT elsewhere\"]]$NO"
upload_path /; check 'the whole server as uploads' "$(elsewhere '')" "[[\"wordpress\"],[\"/ elsewhere\"]]$NO"
upload_path wp-content/uploads/none/here; check 'uploads that are not there' "$(elsewhere '')" "[[\"wordpress\"],[\"SITE/wp-content/uploads/none/here not_found\"]]$NO"
upload_path "$SITE_ROOT/shop"; check "another site's folder as uploads is still another site" "$(elsewhere '')$(read1 shop/wp-config.php)" "[[\"wordpress\"],[]]${NO}not_allowed 0 0 "
upload_path ''
check 'uploads in a bucket' "$(elsewhere "stream_wrapper_register( 's3', 'stdClass' ); add_filter( 'upload_dir', fn( \$d ) => array( 'basedir' => 's3://bucket/up' ) + \$d );")" "[[\"wordpress\"],[\"s3://bucket/up elsewhere\"]]$NO"
check 'uploads placed by wp-config.php' "$(elsewhere "define( 'UPLOADS', '$(realpath --relative-to="$SITE_ROOT" "$SECRET")' );")" $'[["wordpress","uploads"],[]]\nok 15 15 SECRET-OUTSIDE'
check 'themes elsewhere' "$(elsewhere "add_action( 'init', fn() => \$GLOBALS['wp_theme_directories'][] = '$SECRET' );")" "[[\"wordpress\"],[\"OUT elsewhere\"]]$NO"
rm "$ELSE" "$SECRET/error_log"
mv "$CONTENT/uploads" "$SECRET/up"; touch "$SECRET/up/error_log"; ln -s "$SECRET/up" "$CONTENT/uploads"
check 'uploads that are a link' "$(bcallt backup-start | jq -c '[.left_out[] | select(.path | test("uploads")) | .why]') $(bk list wordpress | jq -c '[.problems[] | select(.path | test("uploads")) | .path + " " + .why], [.files[].path | select(test("uploads"))]' | tr '\n' ' ')" '["elsewhere"] ["wp-content/uploads link"] [] '
rm "$CONTENT/uploads" "$SECRET/up/error_log"; mv "$SECRET/up" "$CONTENT/uploads"

# --- Reading
printf AAAA >"$F/two"; touch -d @1700000000 "$F/two"
part() { bcallt backup-read-files "{\"items\":[{\"root\":\"wordpress\",\"path\":\"wp-content/uploads/cmbk/two\",\"offset\":$1,\"length\":2}]}" | jq -c ".parts[0] | [.size, .mtime$2]"; }
ONE=$(part 0) ONE_C=$(part 0 ', .ctime'); sleep 1.1; printf BBBB >"$F/two.new"; touch -d @1700000000 "$F/two.new"; mv "$F/two.new" "$F/two"
check 'a file replaced between two parts, same size and time, shows in ctime' "$([[ $ONE == "$(part 2)" && $ONE_C != "$(part 2 ', .ctime')" ]] && echo shows)" shows
check 'wp-config.php' "$(read1 wp-config.php 0 4000000 | head -1)" '~ok '
check 'a part from the middle' "$(read1 wp-content/uploads/cmbk/a.txt 1 2)" 'ok 2 4 wo'
check 'past the end' "$(read1 wp-content/uploads/cmbk/a.txt 100 2)" 'ok 0 4 '
check 'an empty file' "$(read1 wp-content/uploads/cmbk/zero)" 'ok 0 0 '
check 'a name with a line break' "$(read1 $'wp-content/uploads/cmbk/line\nbreak.txt')" 'ok 2 2 nl'
check 'a name with a backslash' "$(read1 'wp-content/uploads/cmbk/back\slash.txt')" 'ok 5 5 back'
check 'a name that starts with b64:' "$(read1 'wp-content/uploads/cmbk/b64:eA==')" 'ok 4 4 b64'
check 'a name that is not UTF-8' "$(read1 "b64:$(B 'wp-content/uploads/cmbk/bad\xff\xfe.txt')")" 'ok 3 3 bad'
check 'a file that cannot be opened' "$(read1 wp-content/uploads/cmbk/unreadable)" 'unreadable 0 0 '
check 'a file that is gone' "$(read1 wp-content/uploads/cmbk/gone)" 'missing 0 0 '
R=$(bcallt backup-read-files '{"items":[{"root":"wordpress","path":"../x","offset":0,"length":5},{"root":"nope","path":"index.php","offset":0,"length":5},{"root":"wordpress","path":"index.php","offset":0,"length":5}]}')
check 'one bad item does not stop the others' "$(jq -c '[.parts[].error]' <<<"$R")" '["not_allowed","not_allowed",null]'
head -c 9000000 /dev/urandom >"$F/big.bin"
R=$(bcallt backup-read-files "$(jq -cn '{items: [range(0; 3) | {root: "wordpress", path: "wp-content/uploads/cmbk/big.bin", offset: (. * 3000000), length: 3000000}]}')")
check 'one answer holds 4 MB at most, the rest is asked for again' "$(jq -c '[[.parts[].length], [.parts[].gz], [.parts[].size]]' <<<"$R")" '[[3000000,1194304],[false,false],[9000000,9000000]]'
rm "$F/big.bin"
invalid() { bcallt backup-read-files "$1" | jq -r .code; }
check 'more than 4 MB, 501 items or a negative offset is refused' "$(invalid '{"items":[{"root":"wordpress","path":"index.php","offset":0,"length":4194305}]}') $(invalid "$(jq -cn '{items: [range(0; 501) | {root: "wordpress", path: "index.php", offset: 0, length: 1}]}')") $(invalid '{"items":[{"root":"wordpress","path":"index.php","offset":-1,"length":1}]}')" 'ability_invalid_input ability_invalid_input ability_invalid_input'

# --- Attacks on paths
UP=$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], os.path.realpath(sys.argv[2])))' "$SECRET/secret.txt" "$SITE_ROOT")
check 'the way out used below is right' "$(cat "$(realpath "$SITE_ROOT")/$UP")" SECRET-OUTSIDE
attack() { check "attack: $1" "$(read1 "$2" 0 1000 "${3-wordpress}")" '!~ok '; }
attack '..' "$UP"
attack '.. in the middle' "wp-content/../$UP"
attack '.. that stays inside' wp-content/../wp-config.php
attack 'encoded ..' "${UP//../%2e%2e}"
attack 'twice encoded ..' "${UP//../%252e%252e}"
attack 'overlong UTF-8 ..' "b64:$(B '\xc0\xae\xc0\xae/etc/passwd')"
attack '.. in b64' "b64:$(B "$UP")"
attack 'absolute' /etc/passwd
attack "absolute, this site's own" "$SITE_ROOT/wp-config.php"
attack 'two slashes first' //etc/passwd
attack 'two slashes inside' wp-content//index.php
attack 'a dot' ./wp-config.php
attack 'a slash at the end' wp-config.php/
attack 'a null byte' "b64:$(B 'wp-config.php\0.txt')"
attack 'a null byte at the end' "b64:$(B 'index.php\0')"
attack 'a null byte in JSON' $'index.php\x01'
attack 'backslashes' "${UP//\//\\}"
attack 'php filter' php://filter/convert.base64-encode/resource=wp-config.php
attack 'phar' phar://wp-content/uploads/cmbk/a.txt/x
attack 'file://' file:///etc/passwd
attack 'data:' data:text/plain,x
attack 'glob' 'glob://*'
attack 'proc' /proc/self/environ
attack 'upper case' WP-CONFIG.PHP
attack 'a space at the end' 'wp-config.php '
attack 'a link to a folder outside' wp-content/uploads/cmbk/link-dir/secret.txt
attack 'a link to a file outside' wp-content/uploads/cmbk/link-file
attack 'a link to /etc' wp-content/uploads/cmbk/etc/passwd
attack 'a link that stays inside' wp-content/uploads/cmbk/link-inside
attack 'a folder' wp-content
attack 'a pipe (would wait for ever)' wp-content/uploads/cmbk/pipe
attack 'a path of 5,000 characters' "$(python3 -c 'print("a/" * 2500 + "x")')"
attack 'one name of 5,000 characters' "$(python3 -c 'print("a" * 5000)')"
attack 'b64 that is not needed' "b64:$(B 'wp-config.php')"
attack 'b64 that is broken' 'b64:%%%'
attack 'b64 of nothing' b64:
attack 'nothing' ''
attack 'an absolute root' passwd /etc
attack 'an empty root' index.php ''
check 'attack: a path that is no text' "$(invalid '{"items":[{"root":"wordpress","path":["wp-config.php"],"offset":0,"length":1}]}')" ability_invalid_input
for a in '../..' /etc .. wp-content/../.. b64:Li4= ''; do
    check "attack: list after '$a'" "$(bcallt backup-list-files "$(jq -cn --arg a "$a" '{root: "wordpress", after: $a}')" | jq -r .code)" cm_backup_path
done
check 'attack: list another root' "$(bcallt backup-list-files '{"root":"/etc"}' | jq -r .code)" cm_backup_path

# A link swapped in after listing. PHP remembers real paths for two minutes, in each process of the server.
printf inside >"$F/swap.txt"; mkdir "$F/swapdir"; printf inside >"$F/swapdir/secret.txt"
both() { for _ in 1 2 3 4 5 6 7 8; do read1 wp-content/uploads/cmbk/swap.txt; read1 wp-content/uploads/cmbk/swapdir/secret.txt; done | sort | uniq -c | tr -s ' '; }
check 'before: a file and a file in a folder are read' "$(both)" ' 16 ok 6 6 inside'
ln -sfn "$SECRET/secret.txt" "$F/swap.txt"; rm "$F/swapdir/secret.txt"; rmdir "$F/swapdir"; ln -s "$SECRET" "$F/swapdir"
check 'swapped for links: neither is' "$(both)" ' 16 not_allowed 0 0 '
# The same as fast as it goes, while reading.
cat >"$WORK/flip.php" <<'PHP'
<?php
[ , $dir, $secret ] = $argv;
mkdir( "$dir/real" );
file_put_contents( "$dir/real/secret.txt", "inside\n" );
symlink( $secret, "$dir/fake" );
$end = microtime( true ) + 12;
while ( microtime( true ) < $end ) {
	rename( "$dir/real", "$dir/race" );
	usleep( 20 );
	rename( "$dir/race", "$dir/real" );
	rename( "$dir/fake", "$dir/race" );
	usleep( 20 );
	rename( "$dir/race", "$dir/fake" );
}
PHP
cat >"$WORK/race.py" <<'PY'
import base64, collections, json, subprocess, sys, time
args = json.dumps({"items": [{"root": "wordpress", "path": "wp-content/uploads/cmbk/race/secret.txt", "offset": 0, "length": 100}] * 500})
got, end = collections.Counter(), time.time() + 10
while time.time() < end:
    a = json.loads(subprocess.run([sys.executable, sys.argv[1], "call", "backup-read-files", args], capture_output=True, text=True).stdout)
    for p in a["parts"]:
        got[p["error"] or base64.b64decode(p["data"]).decode().strip()] += 1
print(dict(got), "ran" if got["inside"] > 20 and got["not_allowed"] > 20 else "did not run")
PY
php "$WORK/flip.php" "$F" "$SECRET" & FLIP=$!
sleep 0.3
RACE=$(python3 "$WORK/race.py" "$HERE/backup-client.py" 2>&1)
wait "$FLIP"
echo "race: $RACE"
check 'swapped as fast as possible: never a file from outside' "$RACE" '!~SECRET'
check 'and the race really ran' "$RACE" '!~did not run'

# The same on the functions themselves, thousands of times faster, and the folder PHP stands in is put back every time.
stubs() { cat <<PHP
define( 'ABSPATH', '$1/' ); define( 'MB_IN_BYTES', 1048576 ); define( 'KB_IN_BYTES', 1024 );
$2
define( 'WPMU_PLUGIN_DIR', WP_CONTENT_DIR . '/mu-plugins' );
function wp_upload_dir() { return array( 'basedir' => WP_CONTENT_DIR . '/uploads' ); }
function get_theme_root() { return WP_CONTENT_DIR . '/themes'; }
function get_option( \$n ) { return 'home' === \$n ? 'https://x.test' : 'https://x.test/wp'; }
function path_join( \$a, \$b ) { return str_starts_with( \$b, '/' ) ? \$b : rtrim( \$a, '/' ) . '/' . \$b; }
function wp_is_stream( \$p ) { return false; }
function wpshq_backup_limits() { return array( 'deadline' => microtime( true ) + 10 ); }
require '$SITE_ROOT/wp-content/plugins/wp-sites-hq/connector/backup/files.php';
PHP
}
rm -rf "$F/real" "$F/fake" "$F/race"
{ echo '<?php'; stubs "$(realpath "$SITE_ROOT")" "define( 'WP_CONTENT_DIR', ABSPATH . 'wp-content' ); define( 'WP_PLUGIN_DIR', WP_CONTENT_DIR . '/plugins' );"; cat <<'PHP'
chdir( '/usr' );
$n = array( 'inside' => 0, 'OUTSIDE' => 0, 'refused' => 0, 'listed outside' => 0, 'moved' => 0 );
$end = microtime( true ) + 11;
while ( microtime( true ) < $end ) {
	$b = ''; $s = null;
	$e = wpshq_backup_read_bytes( 'wordpress', 'wp-content/uploads/cmbk/race/secret.txt', 0, 100, $b, $s );
	++$n[ null !== $e ? 'refused' : ( str_contains( $b, 'OUTSIDE' ) ? 'OUTSIDE' : 'inside' ) ];
	$n['listed outside'] += in_array( 'only-outside', wpshq_backup_names( ABSPATH . 'wp-content/uploads/cmbk/race', null, 9 ) ?? array(), true );
	$n['moved'] += '/usr' !== getcwd();
}
try { wpshq_backup_in( rtrim( ABSPATH, '/' ), function () { throw new Error( 'x' ); } ); } catch ( Error $e ) { $n['moved'] += '/usr' !== getcwd(); }
wpshq_backup_in( '/nowhere', 'getcwd' );
$n['moved'] += '/usr' !== getcwd();
echo json_encode( $n );
PHP
} >"$WORK/tight.php"
touch "$SECRET/only-outside"
php "$WORK/flip.php" "$F" "$SECRET" & FLIP=$!
sleep 0.3; TIGHT=$(php "$WORK/tight.php" 2>&1); wait "$FLIP"
echo "tight race: $TIGHT"
check 'thousands of times: never from outside, and back where it was' "$(jq -c '[.OUTSIDE, .["listed outside"], .moved, .inside > 1000, .refused > 1000]' <<<"$TIGHT")" '[0,0,0,true,true]'

# --- Other layouts, each in a PHP process of its own: the constants can't change on a running site.
layout() { # PHP that defines constants; prints roots, the config list, the content list, WordPress's problems and four reads
    cat >"$WORK/layout.php" <<PHP
<?php
$(stubs "$WORK/site/wp" "$1")
\$read = function ( \$p ) { \$b = ''; \$s = null; return wpshq_backup_read_bytes( 'config', \$p, 0, 100, \$b, \$s ) . \$b; };
echo json_encode( array( str_replace( '$WORK/', '', wpshq_backup_roots() ), wpshq_backup_list( 'config', null, 2000 ), array_column( wpshq_backup_list( 'content', null, 2000 )['files'], 'path' ), wpshq_backup_list( 'wordpress', null, 2000 )['problems'], array_map( \$read, array( 'wp-config.php', 'other/x', '../data/content/index.php', 'wp/wp-load.php' ) ), str_replace( '$WORK/', '', array_column( wpshq_backup_elsewhere( array( '$WORK/blog2', 'wp-content/uploads/3' ) ), 'path' ) ) ), JSON_UNESCAPED_SLASHES );
PHP
    php "$WORK/layout.php" 2>&1
}
mkdir -p "$WORK/site/wp/wp-admin" "$WORK/site/wp/wp-includes" "$WORK/site/other" "$WORK/data/content/plugins" "$WORK/data/content/uploads"
touch "$WORK/site/wp/wp-load.php" "$WORK/site/other/x" "$WORK/data/content/index.php"; echo '<?php // UP' >"$WORK/site/wp-config.php"; touch "$WORK/site/index.php" "$WORK/site/.htaccess"; mkdir "$WORK/blog2" "$WORK/data/content/uploads/3"; ln -s "$WORK/data/content" "$WORK/site/wp/wp-content"
R=$(layout "define( 'WP_CONTENT_DIR', ABSPATH . 'wp-content' ); define( 'WP_PLUGIN_DIR', WP_CONTENT_DIR . '/plugins' );")
check 'wp-content behind a link, wp-config.php one folder up' "$(jq -c '[.[0], [.[1].files[].path], .[1].next, .[2], .[3]]' <<<"$R")" '[{"wordpress":"site/wp","content":"data/content","config":"site"},["wp-config.php"],null,["index.php"],[]]'
check 'only wp-config.php can be read up there' "$(jq -c '.[4]' <<<"$R")" '["<?php // UP\n","not_allowed","not_allowed","not_allowed"]'
check "the front files one folder up and a network site's uploads elsewhere are named" "$(jq -c '.[5]' <<<"$R")" '["blog2","site/index.php","site/.htaccess"]'
R=$(layout "define( 'WP_CONTENT_DIR', '$WORK/data/content' ); define( 'WP_PLUGIN_DIR', '$WORK/site/other' );")
check 'plugins outside both folders are a root of their own' "$(jq -c '.[0]' <<<"$R")" '{"wordpress":"site/wp","content":"data/content","plugins":"site/other","config":"site"}'

clean; rm -rf "${SECRET:?}"
backup_done
