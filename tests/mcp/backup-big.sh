#!/usr/bin/env bash
# A big site through the backup tools: 200,000 files, a 3 GB file, 5 million rows, 400,000 rows without a key and rows of
# 5 and 20 MB. Prints times and PHP's highest memory use. Not part of any default run: it needs about 12 GB of disk
# and several minutes. Run it on a small host's limits:
#   CM_DB=mariadb CM_DB_ARGS=--max-allowed-packet=64M CM_PHP_INI="-d memory_limit=128M -d max_execution_time=30" bash tests/mcp/ci.sh backup-big
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
(($(df -Pk "$WORK" | awk 'END {print int($4 / 1048576)}') > 20 && $(awk '/MemAvailable/ {print int($2 / 1048576)}' /proc/meminfo) >= 3)) || { echo 'FAIL needs 20 GB of disk and 3 GB of memory free'; exit 1; }
U=$SITE_ROOT/wp-content/uploads/cmbk-big
trap 'revoke "$MCP_UUID"; revoke "$PLAIN_UUID"; rm -rf "${U:?}" "${WORK:?}"' EXIT
mkdir -p "$U" "$SITE_ROOT/wp-content/mu-plugins"
echo "<?php add_action( 'shutdown', function () { if ( str_ends_with( \$_SERVER['REQUEST_URI'], '/mcp' ) ) { file_put_contents( '$WORK/peak', memory_get_peak_usage( true ) . ' ' . ini_get( 'memory_limit' ) . \"\\n\", FILE_APPEND ); } } );" >"$SITE_ROOT/wp-content/mu-plugins/cm-bk-peak.php"
peak() { sort -n "$WORK/peak" | tail -1 | awk '{printf "highest memory %.1f MB of %s", $1 / 1048576, $2}'; rm -f "$WORK/peak"; }

python3 - "$U" <<'PY'
import os, sys
# 100,000 in one folder, 100,000 in 1,000 folders.
os.mkdir(sys.argv[1] + "/one")
for i in range(100000):
    open(f"{sys.argv[1]}/one/image-{i}-300x200.jpg", "w").write(f"file {i}" * (i % 50))
    if i % 100 == 0:
        os.makedirs(f"{sys.argv[1]}/many/{i // 10000}/{i // 100}")
    open(f"{sys.argv[1]}/many/{i // 10000}/{i // 100}/{i}.txt", "w").write(str(i))
PY
head -c 3221225472 /dev/urandom >"$U/big.mp4"
sql "CREATE TABLE wp_cmbk_five (id bigint unsigned PRIMARY KEY, a int, d datetime, t varchar(200)) SELECT seq id, seq * 7 % 1000 a, '2020-01-01' + INTERVAL seq SECOND d, REPEAT(MD5(seq), 1 + seq % 3) t FROM seq_1_to_5000000;
    CREATE TABLE wp_cmbk_loose (a int, t varchar(200)) SELECT seq a, MD5(seq) t FROM seq_1_to_400000;
    CREATE TABLE wp_cmbk_wide5 (id int PRIMARY KEY, b longblob) SELECT 1 id, REPEAT(UNHEX('00FF27'), 1747626) b;
    CREATE TABLE wp_cmbk_wide20 (id int PRIMARY KEY, t longtext) SELECT seq id, IF(seq = 2, REPEAT('wide row ', 2330168), 'small') t FROM seq_1_to_3" || exit 1

T0=$SECONDS; LIST=$(bk list wordpress | jq -c '[(.files | length), .pages]'); echo "listing: $LIST in $((SECONDS - T0)) s, $(peak)"
check 'every file is listed' "$(jq '.[0]' <<<"$LIST")" "$(find "$SITE_ROOT" -type f ! -name debug.log ! -path '*/wp-content/upgrade/*' | wc -l)"
FILES=$(bk files "$WORK/copy"); echo "files: $FILES, $(peak)"
check 'every file came back, byte for byte' "$(diff -rq "$U" "$WORK/copy/wordpress/wp-content/uploads/cmbk-big" 2>&1 | head -3)" ''
for t in five loose wide5 wide20; do
    R=$(bk rows "$WORK/$t.sql" 4194304 "wp_cmbk_$t"); echo "$t: $(jq -c 'del(.left_out)' <<<"$R"), $(peak)"
    [[ $R == *row_too_large* ]] && { echo "NOTE $t holds a row this server has no memory for; the rest of the table stops there"; continue; }
    check "$t loads" "$(load big_copy "$WORK/$t.sql")" ''
    check "$t: the same checksum" "$(mariadb_sql -N big_copy -e "CHECKSUM TABLE wp_cmbk_$t EXTENDED" | cut -f2)" "$(sql "CHECKSUM TABLE wp_cmbk_$t EXTENDED" | cut -f2)"
done
revoke_grant "$(jq -r .family <<<"$GRANT")"; rm -f "${OAUTH_JARS[@]}"
done_checks
