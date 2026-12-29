#!/usr/bin/env bash
# The database of a backup: every type, character set and kind of key comes back byte for byte (backup-rows.sql), whatever
# the server's settings; which tables are left out; attacks on names and positions. Needs CM_DB=mariadb (11.7 or newer) or mysql (8.4).
# Run: CM_DB=mariadb bash tests/mcp/ci.sh backup-rows
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
fixtures
rows() { bcallt backup-read-rows "$1"; }
text() { python3 -c '
import base64, gzip, json, sys
p = json.load(sys.stdin)["parts"][int(sys.argv[1]) if len(sys.argv) > 1 else 0]
d = base64.b64decode(p["data"]); sys.stdout.buffer.write(gzip.decompress(d) if p["gz"] else d)' "$@"; }

# --- The same bytes, in the smallest pages (1 KB) and in big ones
SMALL=$(bk rows "$WORK/small.sql" 1024 wp_cmbk_); BIG=$(bk rows "$WORK/big.sql" 4194304 wp_cmbk_)
echo "1 KB pages: $(jq -c '{requests, pages}' <<<"$SMALL"); 4 MB: $(jq -c '{requests, pages}' <<<"$BIG")"
check 'no table had an error' "$(jq -c .errors <<<"$SMALL")$(jq -c .errors <<<"$BIG")" '{}{}'
check 'paged as often as it should be' "$(jq '.pages > 200' <<<"$SMALL") $(jq '.pages < 4' <<<"$BIG")" 'true true'
check 'the same rows either way' "$(jq -cS .rows <<<"$SMALL")" "$(jq -cS .rows <<<"$BIG")"
check 'loads without a word (small)' "$(load cmbk_small "$WORK/small.sql")" ''
check 'loads without a word (big)' "$(load cmbk_big "$WORK/big.sql")" ''
N=$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp' AND TABLE_NAME LIKE 'wp\\\\_cmbk\\\\_%'")
check 'every table comes back, byte for byte (small pages)' "$(compare_db cmbk_small 'wp\_cmbk\_%')" "$N tables"
check 'every table comes back, byte for byte (big pages)' "$(compare_db cmbk_big 'wp\_cmbk\_%')" "$N tables"
check 'every line of the rows is one whole statement' "$(rows '{"tables":[{"name":"wp_cmbk_types"},{"name":"wp_cmbk_wide"}]}' | { R=$(cat); text 0 <<<"$R"; text 1 <<<"$R"; } | LC_ALL=C grep -avc '^INSERT INTO `.*;$')" 0
sql "UPDATE wp_cmbk_types SET fl = 0.10000002 WHERE id = 11"
check 'the comparison itself sees one bit' "$(compare_db cmbk_big 'wp\_cmbk\_types')" '~wp_cmbk_types: checksum'
sql "UPDATE wp_cmbk_types SET fl = 123456.789 WHERE id = 11"

# --- Settings of the server and of the session must not show, and the session is put back
CFG=$SITE_ROOT/wp-content/mu-plugins/cm-bk-session.php
LIMIT=max_statement_time IN_TRX=@@in_transaction # the time one query may take; MySQL has another name for it, and none for the other
[[ $DB_CLIENT != mysql ]] || LIMIT=max_execution_time IN_TRX=0
mkdir -p "${CFG%/*}"
cat >"$CFG" <<PHP
<?php
// The session a hostile host or plugin leaves, and whether it is the same after a tool ran.
function cm_bk_vars() { global \$wpdb; return json_encode( \$wpdb->dbh->query( 'SELECT @@$LIMIT, @@sql_mode, @@time_zone, @@character_set_client, @@character_set_connection, @@character_set_results, @@collation_connection, @@sql_quote_show_create, @@transaction_isolation, $IN_TRX, @@autocommit' )->fetch_row() ); }
add_action( 'wp_loaded', function () { global \$wpdb; \$wpdb->dbh->query( "SET sql_mode='ANSI,NO_BACKSLASH_ESCAPES,PAD_CHAR_TO_FULL_LENGTH,HIGH_NOT_PRECEDENCE,NO_ZERO_DATE,STRICT_ALL_TABLES', time_zone='Europe/Berlin', $LIMIT=1234, sql_quote_show_create=0, character_set_results=latin1, collation_connection=latin1_german1_ci, character_set_client=latin1, transaction_isolation='READ-COMMITTED'" ); \$GLOBALS['cm_bk'] = cm_bk_vars(); } );
add_action( 'shutdown', function () { file_put_contents( '$WORK/session', cm_bk_vars() === \$GLOBALS['cm_bk'] ? "same\n" : \$GLOBALS['cm_bk'] . ' ' . cm_bk_vars() . "\n", FILE_APPEND ); } );
PHP
ODD=$(bk rows "$WORK/odd.sql" 4194304 wp_cmbk_)
check 'odd settings of the session: the same bytes' "$(jq -c .errors <<<"$ODD") $(cmp "$WORK/odd.sql" "$WORK/big.sql" && echo same)" '{} same'
rows '{"tables":[{"name":"wp_nope"},{"name":"wp_cmbk_empty","after":"x"}]}' >/dev/null
check 'and the session is as it was afterwards' "$(sort -u "$WORK/session")" same
rm "$CFG"

# --- A row that would use up the memory of a small server is refused before it is fetched
sql "CREATE TABLE wp_cmbk_big (id int PRIMARY KEY, t longtext) SELECT seq id, IF(seq = 3, REPEAT('wide', 3000000), IF(seq = 2, REPEAT('wide', 1500000), 'x')) t FROM seq_1_to_4"
$CM_WP --path="$SITE_ROOT" config set WP_MAX_MEMORY_LIMIT 64M --quiet; sleep 3 # a host that gives no more; PHP looks at a changed file again after 2 seconds
echo "<?php ini_set( 'memory_limit', '64M' );" >"$CFG"
R=$(bk rows "$WORK/wide.sql" 4194304 wp_cmbk_big)
check '64 MB: a row of 6 MB comes, one of 12 MB is said to be too large' "$(jq -c '[.rows.wp_cmbk_big, .errors, .halved]' <<<"$R")" '[2,{"wp_cmbk_big":"row_too_large"},0]'
check 'and the next table still comes' "$(rows '{"tables":[{"name":"wp_cmbk_big","after":"k:32"},{"name":"wp_cmbk_parent"}]}' | jq -c '[.parts[] | [.error, .rows, .next]]')" '[["row_too_large",0,"k:32"],[null,1,null]]'
$CM_WP --path="$SITE_ROOT" config set WP_MAX_MEMORY_LIMIT 128M --quiet; sleep 3
echo "<?php ini_set( 'memory_limit', '128M' );" >"$CFG"
check '128 MB: all of it comes' "$(bk rows "$WORK/wide.sql" 4194304 wp_cmbk_big | jq -c '[.rows, .errors]')" '[{"wp_cmbk_big":4},{}]'
$CM_WP --path="$SITE_ROOT" config delete WP_MAX_MEMORY_LIMIT --quiet; sleep 3
if [[ ! ${CM_PHP_INI:-} =~ memory_limit=([0-9]+M) ]]; then
    echo "<?php ini_set( 'memory_limit', '64M' );" >"$CFG"
    check '64 MB that the site may raise: all of it comes' "$(bk rows "$WORK/wide.sql" 4194304 wp_cmbk_big | jq -c '[.rows, .errors]')" '[{"wp_cmbk_big":4},{}]'
else
    $CM_WP --path="$SITE_ROOT" config set WP_MAX_MEMORY_LIMIT "${BASH_REMATCH[1]}" --quiet
fi
rm "$CFG"
sql 'DROP TABLE wp_cmbk_big'

# --- One moment per answer
S0=$(sql 'SELECT MAX(ID) FROM wp_posts')
cat >"$CFG" <<'PHP'
<?php
// Somebody writes between two queries of the same answer.
add_filter( 'wp_ability_permission_result', function ( $ok, $name ) {
	if ( 'classic-monks/backup-read-rows' === $name ) {
		$GLOBALS['wpdb']->query( 'SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED' );
	}
	return $ok;
}, 10, 2 );
PHP
( for _ in $(seq 40); do sql "INSERT INTO wp_cmbk_parent (id) SELECT MAX(id) + 1 FROM wp_cmbk_parent; INSERT INTO wp_cmbk_child (id, two) SELECT MAX(id) + 1, (SELECT MAX(id) FROM wp_cmbk_parent) FROM wp_cmbk_child"; done ) & WRITER=$!
BAD=0
for _ in $(seq 8); do
    rows '{"tables":[{"name":"wp_cmbk_parent"},{"name":"wp_cmbk_types"},{"name":"wp_cmbk_child"}]}' >"$WORK/moment"
    P=$(text 0 <"$WORK/moment" | grep -o '([0-9]*)' | wc -l); C=$(text 2 <"$WORK/moment" | grep -oE '\([0-9]+,' | wc -l)
    # One parent and two children at first; a parent is written before its child.
    ((C == P + 1 || C == P)) || { BAD=1; echo "parents $P, children $C"; }
done
wait "$WRITER"; rm "$CFG"
check 'all tables of one answer are from one moment' "$BAD" 0
check 'the site was not written to' "$(sql 'SELECT MAX(ID) FROM wp_posts')" "$S0"
sql 'DELETE FROM wp_cmbk_child WHERE id > 2; DELETE FROM wp_cmbk_parent WHERE id > 1'

# --- Which tables
SEQ='"sequence wp_cmbk_seq sequence",'
[[ $DB_CLIENT != mysql ]] && sql 'CREATE SEQUENCE wp_cmbk_seq' || SEQ=
sql "CREATE VIEW wp_cmbk_view AS SELECT 1 a; CREATE TRIGGER wp_cmbk_trg BEFORE INSERT ON wp_cmbk_empty FOR EACH ROW SET NEW.id = NEW.id; CREATE TABLE other_t (id int); CREATE TABLE wpx_t (id int);
    CREATE TABLE wp_shop_options (id int); CREATE TABLE wp_shop_posts (id int); CREATE TABLE wp_shop_postmeta (id int); CREATE TABLE wp_shop_term_taxonomy (id int); CREATE TABLE wp_shop_extra (id int);
    CREATE TABLE wp_form_options (id int); CREATE TABLE wp_form_posts (id int); CREATE PROCEDURE cm_bk_proc() SELECT 1; CREATE FUNCTION cm_bk_func() RETURNS int DETERMINISTIC RETURN 1; CREATE EVENT cm_bk_event ON SCHEDULE EVERY 1 YEAR DISABLE DO SELECT 1"
S=$(bcallt backup-start)
check 'whatever is left out is named' "$(jq -c '[.left_out[] | select(.what != "folder" and .what != "file") | [.what, .path, .why] | join(" ")] | sort' <<<"$S")" '["event cm_bk_event event","function cm_bk_func function","procedure cm_bk_proc procedure","rows wp_cm_mcp_oauth_tokens sign_ins",'"$SEQ"'"table other_t other_prefix","table wp_shop_extra other_site","table wp_shop_options other_site","table wp_shop_postmeta other_site","table wp_shop_posts other_site","table wp_shop_term_taxonomy other_site","table wpx_t other_prefix","trigger wp_cmbk_trg trigger","view wp_cmbk_view view"]'
check 'and are not among the tables' "$(jq -c '[.tables[].name | select(test("shop|view|seq$|other_t|wpx"))]' <<<"$S")" '[]'
check "a plugin's own ..._options table is not another site" "$(jq -c '[.tables[].name | select(test("form"))]' <<<"$S")" '["wp_form_options","wp_form_posts"]'
check 'parents come before their details' "$(jq -c '[.tables[].name | select(test("cmbk|form") | not)][:9]' <<<"$S")" '["wp_users","wp_comments","wp_links","wp_posts","wp_term_taxonomy","wp_terms","wp_commentmeta","wp_postmeta","wp_term_relationships"]'
keys() { jq -c "[.tables[] | select(.name == (\"wp_cmbk_$1\")) | .key][0]" <<<"$S"; }
check 'the paging keys' "$(keys types)$(keys key_two)$(keys key_null)$(keys key_enum)$(keys key_ignored)$(keys nokey)$(keys key_second)$(keys key_part)$(keys key_down)$(keys key_hash)$(keys key_prefix)" '["id"]["a","b"][][]["b"][]["b.`c'"'"'\""][][][][]'
check 'tables that are counted through are marked' "$(jq -c '[.tables[] | select((.paged == "key") != (.key != []))] , [.tables[] | select(.name == "wp_cmbk_nokey" or .name == "wp_cmbk_types") | .paged]' <<<"$S" | tr -d '\n')" '[]["count","key"]'
check 'and those without a snapshot' "$(jq -c '[.tables[] | select(.snapshot | not) | .name]' <<<"$S")" '["wp_cmbk_aria","wp_cmbk_key_hash","wp_cmbk_nokey_myisam"]'
check 'what it says about the server' "$(jq -c '[.prefix, .multisite, .zlib, (.database.server | ascii_downcase), (.database.version | test("MariaDB")), .database.charset, .limits.chunk, [.roots[] | [.id, .writable]], .wordpress == "'"$(wpe 'echo get_bloginfo("version");')"'"]' <<<"$S")" '["wp_",'"$(wpe 'echo is_multisite() ? "true" : "false";')"',true,"'"$DB_CLIENT"'",'"$([[ $DB_CLIENT == mariadb ]] && echo true || echo false)"',"utf8mb4",4194304,[["wordpress",true]],true]'

T=$(rows '{"tables":[{"name":"wp_cm_mcp_oauth_tokens"}]}')
check "the apps' sign-ins: structure without rows" "$(jq -c '.parts[0] | [.rows, .done, .next, .data, (.structure | test("token_hash"))]' <<<"$T") $(sql 'SELECT COUNT(*) > 0 FROM wp_cm_mcp_oauth_tokens')" '[0,true,null,"",true] 1'

# --- Users in a table with another prefix (CUSTOM_USER_TABLE): backed up when only this site uses it
sql "CREATE TABLE elsewhere_users LIKE wp_users; INSERT INTO elsewhere_users SELECT * FROM wp_users; CREATE TABLE elsewhere_usermeta LIKE wp_usermeta; INSERT INTO elsewhere_usermeta SELECT * FROM wp_usermeta"
users() { # what is said of them, and whether rows come
    bcallt backup-start | jq -c '[[.tables[].name | select(startswith("elsewhere"))], ([.left_out[] | select(.path | test("elsewhere|other_db")) | .path + " " + .why] | sort)]'
    rows '{"tables":[{"name":"elsewhere_users"}]}' | jq -c '.parts[0] | [.error, .rows > 0]'
}
echo "<?php \$GLOBALS['wpdb']->users = 'elsewhere_users'; \$GLOBALS['wpdb']->usermeta = 'elsewhere_usermeta';" >"$CFG"
check "another prefix, this site's alone: backed up" "$(users)" $'[["elsewhere_users","elsewhere_usermeta"],[]]\n[null,true]'
check 'and first, like any users' "$(bcallt backup-start | jq -c '.tables[0].name')" '"elsewhere_users"'
sql "INSERT INTO elsewhere_usermeta (user_id, meta_key, meta_value) VALUES (1, 'shop_capabilities', '')"
check 'shared with another site: only named' "$(users)" $'[[],["elsewhere_usermeta shared_users","elsewhere_users shared_users"]]\n["not_allowed",false]'
sql "DELETE FROM elsewhere_usermeta WHERE meta_key = 'shop_capabilities'"
echo "<?php add_filter( 'wp_ability_permission_result', function ( \$ok ) { \$GLOBALS['wpdb']->users = 'other_db.people'; return \$ok; } );" >"$CFG"
check 'in another database: only named' "$(users | head -1)" '[[],["elsewhere_usermeta other_prefix","elsewhere_users other_prefix","other_db.people other_database"]]'
rm "$CFG"; sql 'DROP TABLE elsewhere_users, elsewhere_usermeta'

# --- A table whose structure changes between two pages
sql "CREATE TABLE wp_cmbk_alter (id int AUTO_INCREMENT PRIMARY KEY, a varchar(200) COMMENT ') ENGINE=x AUTO_INCREMENT=5') SELECT seq id, REPEAT('a', 150) a FROM seq_1_to_50"
hash() { rows "$1" | jq -r '.parts[0].structure_hash'; }
H1=$(hash '{"tables":[{"name":"wp_cmbk_alter"}],"bytes":1024}'); NEXT='{"tables":[{"name":"wp_cmbk_alter","after":"k:3130"}],"bytes":1024}'
sql "INSERT INTO wp_cmbk_alter (a) VALUES ('new')"
check 'every page has the same hash of the structure, also after new rows' "$([[ ${#H1} == 64 && $H1 == "$(hash "$NEXT")" ]] && echo same)" same
sql 'ALTER TABLE wp_cmbk_alter ADD COLUMN c int DEFAULT 7'
check 'and another once it changed' "$([[ $H1 != "$(hash "$NEXT")" ]] && echo another)" another
R=$(BK_BETWEEN="$DB_BASE/bin/$DB_CLIENT --no-defaults --socket=$DB_SOCK -uroot wp -e 'ALTER TABLE wp_cmbk_alter DROP COLUMN c, ADD COLUMN d int DEFAULT 8'" bk rows "$WORK/alter.sql" 2000 wp_cmbk_alter)
check 'a client that starts it again gets a table that loads' "$(jq -c '[.again, .errors, .rows]' <<<"$R")$(load cmbk_alter "$WORK/alter.sql")$(compare_db cmbk_alter 'wp\_cmbk\_alter')" '[1,{},{"wp_cmbk_alter":51}]1 tables'
sql 'DROP DATABASE cmbk_alter; DROP TABLE wp_cmbk_alter'

# --- A busy table without snapshots: what was there all along is in every answer that says it is done
sql "CREATE TABLE wp_cmbk_busy (id int PRIMARY KEY, t varchar(4000)) ENGINE=MyISAM SELECT seq + 1000000 id, REPEAT('m', 700) t FROM seq_1_to_3000"
cat >"$WORK/busy.py" <<'PY'
import base64, gzip, json, os, re, subprocess, sys, threading, time
writer, stop = subprocess.Popen(sys.argv[2:], stdin=subprocess.PIPE), False
def write():
    i = 0
    while not stop:
        i += 1
        writer.stdin.write(b"INSERT INTO wp_cmbk_busy VALUES (%d, 'new');\n" % i + (b"DELETE FROM wp_cmbk_busy WHERE id < 1000000;\n" if i % 400 == 0 else b""))
        writer.stdin.flush()
        time.sleep(0.002)
t = threading.Thread(target=write); t.start()
done = lacking = 0
end = time.time() + 12
while time.time() < end:
    p = json.loads(subprocess.run([sys.executable, sys.argv[1], "call", "backup-read-rows", '{"tables":[{"name":"wp_cmbk_busy"}]}'], capture_output=True, text=True).stdout)["parts"][0]
    d = base64.b64decode(p["data"]); d = gzip.decompress(d) if p["gz"] else d
    done += p["done"]
    lacking += p["done"] and not set(range(1000001, 1003001)) <= {int(x) for x in re.findall(rb"\((\d+),'m", d)}
stop = True; t.join(); writer.stdin.close(); writer.wait()
print("read" if done > 20 else f"only {done} times done", lacking)
PY
check 'rows added while it is read push none out' "$(python3 "$WORK/busy.py" "$HERE/backup-client.py" "$DB_BASE/bin/$DB_CLIENT" --no-defaults --socket="$DB_SOCK" -uroot -n wp 2>&1)" 'read 0'
sql 'DROP TABLE wp_cmbk_busy'

# --- What a page costs the database: rows it looks at, and 16 KB pages it reads
cost() { # COUNTER REQUEST
    local a b; a=$(sql "SHOW GLOBAL STATUS LIKE '$1'" | cut -f2); rows "$2" >"$WORK/cost"; b=$(sql "SHOW GLOBAL STATUS LIKE '$1'" | cut -f2); echo $((b - a))
}
sql "CREATE TABLE wp_cmbk_heavy (id int PRIMARY KEY, b longblob) SELECT seq id, REPEAT(UNHEX(SHA2(seq, 512)), 4700) b FROM seq_1_to_300; CREATE TABLE wp_cmbk_loose (a int, t varchar(100)) SELECT seq a, MD5(seq) t FROM seq_1_to_300000; ANALYZE TABLE wp_cmbk_heavy, wp_cmbk_loose" >/dev/null
pages() { cost Innodb_buffer_pool_read_requests "$1"; }
NONE=$(pages '{"tables":[{"name":"wp_cmbk_empty"}]}') # what looking up the table costs
FULL=$(($(pages '{"tables":[{"name":"wp_cmbk_heavy"}]}') - NONE)) LESS=$(($(pages '{"tables":[{"name":"wp_cmbk_heavy"}],"bytes":262144}') - NONE))
echo "rows of 300 KB: 4 MB asked, $FULL pages read; 256 KB asked, $LESS"
check 'big rows: it reads about what it returns, and less when asked for less' "$((FULL < 1500)) $((LESS * 2 < FULL))" '1 1'
sql 'DROP TABLE wp_cmbk_heavy'
# A query that takes for ever: somebody holds the table.
echo "<?php ini_set( 'max_execution_time', 4 );" >"$CFG"
{ echo 'LOCK TABLES wp_cmbk_loose WRITE;'; sleep 9; } | mariadb_sql -n wp & HOLD=$!
sleep 1; T0=$SECONDS
R=$(rows '{"tables":[{"name":"wp_cmbk_loose"}]}' | jq -c '.parts[0] | [.error, .rows, .done]')
check 'a query that takes too long is ended by the database' "$R $((SECONDS - T0 < 6))" '["timeout",0,false] 1'
wait "$HOLD"; rm "$CFG"; sql 'DROP TABLE wp_cmbk_loose'

# --- Attacks on names and positions
printf 'CREATE TABLE `wp_cmbk_x;\nDROP TABLE wp_users;\n-- x` (id int PRIMARY KEY); INSERT INTO `wp_cmbk_x;\nDROP TABLE wp_users;\n-- x` VALUES (1); CREATE TABLE wp_cmbk_y (`a;\nDROP TABLE wp_users;\n-- x` int, b int); INSERT INTO wp_cmbk_y VALUES (1, 2);' | mariadb_sql wp
check 'a line break in a name: refused, and it says which table' "$(rows '{"tables":[{"name":"wp_cmbk_x;\nDROP TABLE wp_users;\n-- x"},{"name":"wp_cmbk_y"},{"name":"wp_cmbk_empty"}]}' | jq -c '[.parts[] | [.table[:9], .error, .data]]')" '[["wp_cmbk_x","line_break_in_name",""],["wp_cmbk_y","line_break_in_name",""],["wp_cmbk_e",null,""]]'
printf 'DROP TABLE wp_cmbk_y, `wp_cmbk_x;\nDROP TABLE wp_users;\n-- x`;' | mariadb_sql wp
for t in other_t wpx_t wp_shop_posts wp_cmbk_view wp_cmbk_seq wp_nope WP_USERS 'wp_users ' ' wp_users' 'wp.wp_users' '`wp_users`' 'wp_users`' 'wp_users; DROP TABLE wp_cmbk_empty' "wp_users' OR '1'='1" 'wp_users` UNION SELECT * FROM other_t -- ' mysql.user information_schema.TABLES '' "wp_users\\u0000" 'wp_%'; do
    check "attack: table '$t'" "$(rows "$(jq -cn --arg t "$t" '{tables: [{name: $t}]}' | sed 's/\\\\u0000/\\u0000/')" | jq -c '.parts[0] | [.error, .rows, .data, .structure]')" '["not_allowed",0,"",null]'
done
hex() { printf %s "$1" | od -An -tx1 | tr -d ' \n'; }
for a in "k:" "k:$(hex "1 OR 1=1")" "k:$(hex "1) OR (1=1")" "k:$(hex "0 UNION SELECT user_pass FROM wp_users")"; do
    check "attack: position ${a:0:40}: a number that is none is never run as SQL" "$(rows "$(jq -cn --arg a "$a" '{tables: [{name: "wp_users", after: $a}], bytes: 1024}')" | jq -c '.parts[0] | [.error, .rows, .done]')" '[null,1,true]'
done
for a in '1' "1 OR 1=1" "k:31' OR '1'='1" 'k:3' 'k:3132,33' 'K:31' 'k:31 ' 'k:zz' $'k:31\n' 'o:0' 'k:31,' '%'; do
    check "attack: position '$a'" "$(rows "$(jq -cn --arg a "$a" '{tables: [{name: "wp_users", after: $a}]}')" | jq -c '.parts[0] | [.error, .rows, .data]')" '["bad_position",0,""]'
done
for a in 'o:-1' 'o:1;x' 'o:99999999999999999999999' 'k:31' 'o:'; do
    check "attack: position '$a' without a key" "$(rows "$(jq -cn --arg a "$a" '{tables: [{name: "wp_cmbk_nokey", after: $a}]}')" | jq -c '.parts[0] | [.error, .rows]')" '["bad_position",0]'
done
check 'attack: text in a key cannot leave its quotes' "$(rows "$(jq -cn --arg a "k:30,$(hex "' OR 1=1 -- ")" '{tables: [{name: "wp_cmbk_key_two", after: $a}]}')" | jq -c '.parts[0] | [.error, .done, .rows < 301]')" '[null,true,true]'
check 'attack: too few or too many bytes' "$(rows '{"tables":[{"name":"wp_users"}],"bytes":1}' | jq -r .code) $(rows '{"tables":[{"name":"wp_users"}],"bytes":99999999}' | jq -r .code) $(rows '{"tables":[]}' | jq -r .code)" 'ability_invalid_input ability_invalid_input ability_invalid_input'
check 'nothing was dropped' "$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp' AND TABLE_NAME = 'wp_cmbk_empty'")" 1
check 'one bad table does not stop the others' "$(rows '{"tables":[{"name":"wp_nope"},{"name":"wp_cmbk_empty"}]}' | jq -c '[.parts[] | [.error, .done]]')" '[["not_allowed",false],[null,true]]'

sql "SET foreign_key_checks=0; DROP VIEW wp_cmbk_view; DROP PROCEDURE cm_bk_proc; DROP FUNCTION cm_bk_func; DROP EVENT cm_bk_event; DROP TABLE other_t, wpx_t, wp_shop_options, wp_shop_posts, wp_shop_postmeta, wp_shop_term_taxonomy, wp_shop_extra, wp_form_options, wp_form_posts; DROP DATABASE cmbk_small; DROP DATABASE cmbk_big"
sql "SELECT CONCAT('DROP TABLE \`', REPLACE(TABLE_NAME, '\`', '\`\`'), '\`;') FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp' AND TABLE_NAME LIKE 'wp\\\\_cmbk\\\\_%'" | mariadb_sql --init-command='SET foreign_key_checks=0' wp
backup_done
