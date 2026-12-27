#!/usr/bin/env bash
# The database of a backup: every type, character set and kind of key comes back byte for byte (backup-rows.sql), whatever
# the server's settings; which tables are left out; attacks on names and positions. Needs CM_DB=mariadb (11.7 or newer).
# Run: CM_DB=mariadb bash tests/mcp/ci.sh backup-rows
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
"$DB_BASE/bin/mariadb-tzinfo-to-sql" /usr/share/zoneinfo/Europe/Berlin Europe/Berlin 2>/dev/null | mariadb_sql mysql # a zone with summer time
mariadb_sql wp <"$HERE/backup-rows.sql" || { echo 'FAIL the fixtures did not load'; exit 1; }
rows() { bcallt backup-read-rows "$1"; }
text() { python3 -c '
import base64, gzip, json, sys
p = json.load(sys.stdin)["parts"][int(sys.argv[1]) if len(sys.argv) > 1 else 0]
d = base64.b64decode(p["data"]); sys.stdout.buffer.write(gzip.decompress(d) if p["gz"] else d)' "$@"; }

# --- The same bytes, in the smallest pages (1 KB) and in big ones
SMALL=$(bk rows "$WORK/small.sql" 1024 wp_cmbk_); BIG=$(bk rows "$WORK/big.sql" 4194304 wp_cmbk_)
echo "1 KB pages: $(jq -c '{requests, pages}' <<<"$SMALL"); 4 MB: $(jq -c '{requests, pages}' <<<"$BIG")"
check 'no table had an error' "$(jq -c .errors <<<"$SMALL")$(jq -c .errors <<<"$BIG")" '{}{}'
check 'paged as often as it should be' "$(jq '.pages > 200' <<<"$SMALL") $(jq .pages <<<"$BIG")" 'true 1'
check 'the same rows either way' "$(jq -cS .rows <<<"$SMALL")" "$(jq -cS .rows <<<"$BIG")"
check 'loads without a word (small)' "$(load cmbk_small "$WORK/small.sql")" ''
check 'loads without a word (big)' "$(load cmbk_big "$WORK/big.sql")" ''
N=$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp' AND TABLE_NAME LIKE 'wp\\\\_cmbk\\\\_%'")
check 'every table comes back, byte for byte (small pages)' "$(compare_db cmbk_small 'wp\_cmbk\_%')" "$N tables"
check 'every table comes back, byte for byte (big pages)' "$(compare_db cmbk_big 'wp\_cmbk\_%')" "$N tables"
sql "UPDATE wp_cmbk_types SET fl = 0.10000002 WHERE id = 11"
check 'the comparison itself sees one bit' "$(compare_db cmbk_big 'wp\_cmbk\_types')" '~wp_cmbk_types: checksum'
sql "UPDATE wp_cmbk_types SET fl = 123456.789 WHERE id = 11"

# --- Settings of the server and of the session must not show, and the session is put back
CFG=$SITE_ROOT/wp-content/mu-plugins/cm-bk-session.php
mkdir -p "${CFG%/*}"
cat >"$CFG" <<PHP
<?php
// The session a hostile host or plugin leaves, and whether it is the same after a tool ran.
function cm_bk_vars() { global \$wpdb; return json_encode( \$wpdb->dbh->query( 'SELECT @@sql_mode, @@time_zone, @@character_set_client, @@character_set_connection, @@character_set_results, @@collation_connection, @@sql_quote_show_create, @@transaction_isolation, @@in_transaction, @@autocommit' )->fetch_row() ); }
add_action( 'wp_loaded', function () { global \$wpdb; \$wpdb->dbh->query( "SET sql_mode='ANSI,NO_BACKSLASH_ESCAPES,PAD_CHAR_TO_FULL_LENGTH,HIGH_NOT_PRECEDENCE,NO_ZERO_DATE,STRICT_ALL_TABLES', time_zone='Europe/Berlin', sql_quote_show_create=0, character_set_results=latin1, collation_connection=latin1_german1_ci, character_set_client=latin1, transaction_isolation='READ-COMMITTED'" ); \$GLOBALS['cm_bk'] = cm_bk_vars(); } );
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
sql "CREATE VIEW wp_cmbk_view AS SELECT 1 a; CREATE SEQUENCE wp_cmbk_seq; CREATE TRIGGER wp_cmbk_trg BEFORE INSERT ON wp_cmbk_empty FOR EACH ROW SET NEW.id = NEW.id; CREATE TABLE other_t (id int); CREATE TABLE wpx_t (id int);
    CREATE TABLE wp_shop_options (id int); CREATE TABLE wp_shop_posts (id int); CREATE TABLE wp_shop_postmeta (id int); CREATE TABLE wp_shop_term_taxonomy (id int); CREATE TABLE wp_shop_extra (id int);
    CREATE TABLE wp_form_options (id int); CREATE TABLE wp_form_posts (id int)"
S=$(bcallt backup-start)
check 'views, triggers, sequences and the other site are named' "$(jq -c '[.left_out[] | select(.what != "folder" and .what != "file") | [.what, .path, .why] | join(" ")] | sort' <<<"$S")" '["sequence wp_cmbk_seq sequence","table wp_shop_extra other_site","table wp_shop_options other_site","table wp_shop_postmeta other_site","table wp_shop_posts other_site","table wp_shop_term_taxonomy other_site","trigger wp_cmbk_trg trigger","view wp_cmbk_view view"]'
check 'and are not among the tables' "$(jq -c '[.tables[].name | select(test("shop|view|seq$|other_t|wpx"))]' <<<"$S")" '[]'
check "a plugin's own ..._options table is not another site" "$(jq -c '[.tables[].name | select(test("form"))]' <<<"$S")" '["wp_form_options","wp_form_posts"]'
check 'parents come before their details' "$(jq -c '[.tables[].name | select(test("cmbk|form") | not)][:9]' <<<"$S")" '["wp_users","wp_comments","wp_links","wp_posts","wp_term_taxonomy","wp_terms","wp_commentmeta","wp_postmeta","wp_term_relationships"]'
keys() { jq -c "[.tables[] | select(.name == (\"wp_cmbk_$1\")) | .key][0]" <<<"$S"; }
check 'the paging keys' "$(keys types)$(keys key_two)$(keys key_null)$(keys key_enum)$(keys key_ignored)$(keys nokey)$(keys key_second)" '["id"]["a","b"][][]["b"][]["b.`c'"'"'\""]'
check 'what it says about the server' "$(jq -c '[.prefix, .multisite, .zlib, .database.server, (.database.version | test("MariaDB")), .database.charset, .limits.chunk, [.roots[] | [.id, .writable]], .wordpress == "'"$(wpe 'echo get_bloginfo("version");')"'"]' <<<"$S")" '["wp_",false,true,"MariaDB",true,"utf8mb4",4194304,[["wordpress",true]],true]'

T=$(rows '{"tables":[{"name":"wp_cm_mcp_oauth_tokens"}]}')
check "the apps' sign-ins: structure without rows" "$(jq -c '.parts[0] | [.rows, .done, .next, .data, (.structure | test("token_hash"))]' <<<"$T") $(sql 'SELECT COUNT(*) > 0 FROM wp_cm_mcp_oauth_tokens')" '[0,true,null,"",true] 1'

# --- Attacks on names and positions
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

sql "SET foreign_key_checks=0; DROP VIEW wp_cmbk_view; DROP SEQUENCE wp_cmbk_seq; DROP TABLE other_t, wpx_t, wp_shop_options, wp_shop_posts, wp_shop_postmeta, wp_shop_term_taxonomy, wp_shop_extra, wp_form_options, wp_form_posts; DROP DATABASE cmbk_small; DROP DATABASE cmbk_big"
sql "SELECT CONCAT('DROP TABLE \`', REPLACE(TABLE_NAME, '\`', '\`\`'), '\`;') FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp' AND TABLE_NAME LIKE 'wp\\\\_cmbk\\\\_%'" | mariadb_sql --init-command='SET foreign_key_checks=0' wp
backup_done
