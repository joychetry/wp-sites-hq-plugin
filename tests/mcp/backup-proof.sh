#!/usr/bin/env bash
# The proof: a site rebuilt from the four backup tools alone is the same site. Files and database are compared byte for
# byte, WordPress starts on the copy, and reading all of it changed nothing on the original.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh backup-proof   (also with CM_WOO=1, and on a small host:
#      CM_PHP_INI="-d memory_limit=64M -d max_execution_time=30")
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
CONTENT=$SITE_ROOT/wp-content
U=$CONTENT/uploads/cmbk
(cd "$SITE_ROOT" && $WP_CMD config set DISABLE_WP_CRON true --raw --quiet) # cron writes in any request, not only in these

# --- A site with something in it
fixtures
wpe 'foreach (range(1, 40) as $i) { $p = wp_insert_post(["post_title" => "Proof 🎉 $i", "post_content" => str_repeat("日本 \"q\" \\\\ é\n", 400), "post_status" => "publish"]); add_post_meta($p, "_cm_bk", ["a" => "ü", "n" => $i]); wp_insert_comment(["comment_post_ID" => $p, "comment_content" => "c’est $i"]); }' >/dev/null
mkdir -p "$U/deep/er" "$CONTENT/cache"
head -c 9500000 /dev/urandom >"$U/big.bin"; head -c 12000000 /dev/zero >"$U/zeros.bin"; : >"$U/empty"
printf x >"$U/"$'bad\xff.txt'; printf x >"$U/deep/er/ünï \"'&.txt"; mkdir -m 710 "$U/deep/nothing"; printf x >"$CONTENT/cache/left-out"; ln -s big.bin "$U/link"
chmod 600 "$U/empty"; touch -d '2001-02-03 04:05:06' "$U/empty"
# What each backup request needed, written outside the site.
mkdir -p "$CONTENT/mu-plugins"
echo "<?php add_action( 'shutdown', function () { if ( str_ends_with( \$_SERVER['REQUEST_URI'], '/mcp' ) ) { file_put_contents( '$WORK/peak', memory_get_peak_usage( true ) . ' ' . ini_get( 'memory_limit' ) . ' ' . ini_get( 'max_execution_time' ) . \"\\n\", FILE_APPEND ); } } );" >"$CONTENT/mu-plugins/cm-bk-peak.php"
curl -s "$SITE/" >/dev/null; bcallt backup-start >/dev/null # whatever a first visit sets up

# --- Everything on the site before and after: files with their times, tables with their contents
LOG=wp_cm_ai_log
state() {
    (cd "$SITE_ROOT" && find . -printf '%p\0%y %m %s %T@ %C@ %l\0' | sort -z | sha256sum; find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum)
    sql "SELECT CONCAT('CHECKSUM TABLE \`', REPLACE(TABLE_NAME, '\`', '\`\`'), '\` EXTENDED;') FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp' ORDER BY BINARY TABLE_NAME" \
        | grep -vE "\`($LOG|wp_cm_mcp_oauth_tokens)\`" | mariadb_sql -N -B wp
}
logged() { sql "SELECT COUNT(*) FROM $LOG"; }
state >"$WORK/before"; L0=$(logged)
FILES=$(bk files "$WORK/copy"); ROWS=$(bk rows "$WORK/db.sql")
state >"$WORK/after"
echo "files: $FILES"
echo "rows: $(jq -c 'del(.rows, .left_out)' <<<"$ROWS")"
echo "memory limit, seconds and highest use: $(sort -n "$WORK/peak" | tail -1 | awk '{printf "%s, %s, %.1f MB", $2, $3, $1 / 1048576}')"
check 'reading everything changed no file and no table' "$(diff "$WORK/before" "$WORK/after")" ''
check 'one line in the log per backup' "$(($(logged) - L0))" 2
check 'no request was too much for this server' "$(jq .halved <<<"$FILES") $(jq .halved <<<"$ROWS")" '0 0'
check 'no table had an error' "$(jq -c .errors <<<"$ROWS")" '{}'

# --- The files
cat >"$WORK/tree.py" <<'PY'
# Every difference between two folders: names, bytes, mode, time; folders by name and mode. Links are not backed up.
import hashlib, os, stat, sys
def tree(root):
    out = {}
    for at, _, files in os.walk(root.encode()):
        if not any(p in at + b"/" for p in (b"/wp-content/cache/", b"/wp-content/upgrade/", b"/wpshq-kept-")) and at != root.encode():
            out[os.path.relpath(at, root.encode()) + b"/"] = os.lstat(at).st_mode & 0o7777
        for f in files:
            p = os.path.join(at, f); s = os.lstat(p)
            if stat.S_ISREG(s.st_mode):
                with open(p, "rb") as h:
                    out[os.path.relpath(p, root.encode())] = (hashlib.file_digest(h, "sha256").hexdigest(), s.st_mode & 0o7777, int(s.st_mtime))
    return out
a, b = tree(sys.argv[1]), tree(sys.argv[2])
print(len(b) > 3000, sorted(set(a) - set(b)), sorted(set(b) - set(a)), [k for k in a if k in b and a[k] != b[k]])
PY
LEFT=$(cd "$SITE_ROOT" && find . -name debug.log -o -path './wp-content/upgrade/*' -type f -o -path './wp-content/wpshq-kept-*' -type f | sed "s#^\./#b'#; s#\$#'#" | cat - <(echo "b'wp-content/cache/left-out'") | sort | paste -sd, | sed 's/,/, /g')
check 'every file, byte for byte, with its mode and time, and every folder' "$(python3 "$WORK/tree.py" "$SITE_ROOT" "$WORK/copy/wordpress")" "True [$LEFT] [] []"

# --- The database
check 'the SQL loads without a word' "$(load wp_copy "$WORK/db.sql")" ''
N=$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp'")
check 'every table, by checksum and row by row' "$(BUT=wp_cm_mcp_oauth_tokens compare_db wp_copy)" "$((N - 1)) tables"
check "the apps' sign-ins did not come along" "$(mariadb_sql -N wp_copy -e 'SELECT COUNT(*) FROM wp_cm_mcp_oauth_tokens')" 0

# --- WordPress on the copy
sed -i -E "s/(DB_NAME', *)'wp'/\\1'wp_copy'/" "$WORK/copy/wordpress/wp-config.php"
cat >"$WORK/home.php" <<'PHP'
<?php // The home page without a web server: only one test server runs at a time.
$_SERVER = array( 'HTTP_HOST' => $argv[2], 'SERVER_NAME' => explode( ':', $argv[2] )[0], 'SERVER_PORT' => explode( ':', $argv[2] )[1], 'REQUEST_URI' => '/', 'REQUEST_METHOD' => 'GET', 'SERVER_PROTOCOL' => 'HTTP/1.1', 'SCRIPT_NAME' => '/index.php', 'PHP_SELF' => '/index.php', 'REMOTE_ADDR' => '127.0.0.1', 'SCRIPT_FILENAME' => $argv[1] . '/index.php' ) + $_SERVER;
chdir( $argv[1] );
require $argv[1] . '/index.php';
global $wpdb;
fwrite( STDERR, $wpdb->dbname . ' ' . http_response_code() );
PHP
php -d display_errors=stderr "$WORK/home.php" "$WORK/copy/wordpress" "${SITE#http://}" >"$WORK/home-copy.html" 2>"$WORK/home-copy.err"
curl -s "$SITE/" >"$WORK/home.html"
echo "home page: $(wc -c <"$WORK/home.html") bytes, of the copy: $(wc -c <"$WORK/home-copy.html"); $(cat "$WORK/home-copy.err")"
check 'the home page of the copy comes from the copied database' "$(cat "$WORK/home-copy.err")" '~wp_copy'
check 'and shows the newest post' "$(cat "$WORK/home-copy.html")" '~Proof 🎉 40'
check 'and is the same page' "$(diff "$WORK/home.html" "$WORK/home-copy.html" | head -c 600)" ''
sums() { php -d memory_limit=1G -d display_errors=stderr "$(command -v wp)" --path="$1" core verify-checksums 2>&1 | sort; } # it names files as the disk happens to list them
check "WordPress's own checksums say the same of both" "$(sums "$WORK/copy/wordpress")" "$(sums "$SITE_ROOT")"

rm -rf "$U" "$CONTENT/mu-plugins/cm-bk-peak.php" "$CONTENT/cache/left-out"
mariadb_sql -e 'DROP DATABASE IF EXISTS wp_copy'
backup_done
