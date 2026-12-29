#!/usr/bin/env bash
# For the backup-*.sh suites that read a real site: the app's own sign-in, the client, and comparing two databases.
# Source after lib.sh. Needs CM_DB=mariadb or mysql (ci.sh): DB_BASE, DB_CLIENT and DB_SOCK come from there.
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/oauth-lib.sh"
[[ -n ${DB_SOCK:-} ]] || { echo "SKIP: needs CM_DB=mariadb or mysql"; exit 0; }
mariadb_sql() { "$DB_BASE/bin/$DB_CLIENT" --no-defaults --default-character-set=utf8mb4 --socket="$DB_SOCK" -uroot "$@"; }
# MariaDB's SQL as MySQL says it, on MySQL: numbers from a query, the nearest type for those it lacks.
dialect() {
    [[ $DB_CLIENT == mysql ]] || { cat; return; }
    sed -E 's/\bseq_([0-9]+)_to_([0-9]+)\b/(WITH RECURSIVE s(seq) AS (SELECT \1 UNION ALL SELECT seq + 1 FROM s WHERE seq < \2) SELECT seq FROM s) seqs/g
        s/\buu uuid, i6 inet6, i4 inet4\b/uu varchar(36), i6 varchar(45), i4 varchar(15)/; s/\bve vector\(3\)/ve varbinary(12)/; s/VEC_FromText\([^)]*\)/X'"'"'00FF27'"'"'/
        s/INVISIBLE DEFAULT 7/DEFAULT 7 INVISIBLE/; s/\) IGNORED\)/) INVISIBLE)/; s/ENGINE=Aria/ENGINE=MyISAM/; /-- MariaDB only$/d'
}
# Without MySQL's strict mode, which takes no table with WordPress' own default dates.
sql() { mariadb_sql -N -B wp -e "$([[ $DB_CLIENT != mysql ]] || echo "SET sql_mode='';")$(dialect <<<"$1")"; }
drop_fixtures() {
    { echo 'SET FOREIGN_KEY_CHECKS=0;'; mariadb_sql -N -B -r -e "SELECT CONCAT('DROP TABLE \`', REPLACE(TABLE_NAME, '\`', '\`\`'), '\`;') FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp' AND TABLE_NAME LIKE 'wp\\_cmbk\\_%'"; } | mariadb_sql wp
}
fixtures() { # the tables of backup-rows.sql, without those a suite before this one left, and a zone with summer time
    drop_fixtures
    "$DB_BASE/bin/$([[ $DB_CLIENT == mysql ]] && echo mysql_tzinfo_to_sql || echo mariadb-tzinfo-to-sql)" /usr/share/zoneinfo/Europe/Berlin Europe/Berlin 2>/dev/null | mariadb_sql mysql
    dialect <"$HERE/backup-rows.sql" | mariadb_sql wp || { echo 'FAIL the fixtures did not load'; exit 1; }
}

GRANT=$(connect "${CM_ADMIN_USER:-admin}" "${CM_ADMIN_PASS:-admin}" 'WP Sites HQ' -d scope=full -d operator=1)
BK_TOKEN=$(jq -r .access_token <<<"$GRANT")
export BK_TOKEN BK_URL=$MCP
bk() { python3 "$HERE/backup-client.py" "$@" 2>&1; }
bcallt() { local args=${2:-'{}'}; bk call "$1" "$args"; }
WORK=$(mktemp -d)
backup_done() { revoke_grant "$(jq -r .family <<<"$GRANT")"; rm -rf "${WORK:?}"; rm -f "${OAUTH_JARS[@]}"; done_checks; }

quote() { local s=${1//\\/\\\\}; echo "'${s//\'/\'\'}'"; }
structure() { # DATABASE TABLE. MySQL writes out an inherited character set once a table was loaded from SQL: there, compare what applies.
    mariadb_sql -N -B -r -e "SHOW CREATE TABLE \`$1\`.\`${2//\`/\`\`}\`" 2>&1 | if [[ $DB_CLIENT == mysql ]]; then sed -E 's/( CHARACTER SET \w+)?( COLLATE \w+)?( NOT NULL| NULL| DEFAULT|,$|$)/\3/'; else cat; fi
    [[ $DB_CLIENT != mysql ]] || mariadb_sql -N -B -r -e "SELECT COLUMN_NAME, CHARACTER_SET_NAME, COLLATION_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$1' AND BINARY TABLE_NAME=$(quote "$2") ORDER BY ORDINAL_POSITION"
}
# compare_db COPY [LIKE]: every table of wp against COPY: structure, CHECKSUM TABLE, and each row by the bytes of its
# values, in both directions. Prints what differs, then "<n> tables". Tables named in $BUT are left out.
compare_db() {
    local copy=$1 like=${2:-wp\\_%} t q n=0 cols a b d
    while IFS= read -r t; do
        [[ " ${BUT:-} " == *" $t "* ]] && continue
        ((n++))
        q=${t//\`/\`\`}
        a=$(mariadb_sql -N -B -r -e "CHECKSUM TABLE wp.\`$q\` EXTENDED" | awk -F'\t' '{print $NF}')
        b=$(mariadb_sql -N -B -r -e "CHECKSUM TABLE \`$copy\`.\`$q\` EXTENDED" 2>&1 | awk -F'\t' '{print $NF}')
        # A FLOAT is rounded when shown, so it is made a double first. Hashes, because MySQL takes minutes to compare wide rows.
        cols=$(mariadb_sql -N -B -r -e "SET SESSION group_concat_max_len=10000000; SELECT GROUP_CONCAT(CONCAT(
            CASE WHEN DATA_TYPE IN ('float','double') THEN 'SHA2(CONCAT(1e0*' WHEN DATA_TYPE LIKE '%int' OR DATA_TYPE IN ('decimal','year','bit') THEN 'SHA2(CONCAT(' ELSE 'SHA2((' END,
            '\`', REPLACE(COLUMN_NAME, '\`', '\`\`'), '\`), 256)') ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='wp' AND BINARY TABLE_NAME=$(quote "$t")")
        d=$(mariadb_sql -N -B -r -e "SELECT (SELECT COUNT(*) FROM (SELECT $cols FROM wp.\`$q\` EXCEPT ALL SELECT $cols FROM \`$copy\`.\`$q\`) x) + (SELECT COUNT(*) FROM (SELECT $cols FROM \`$copy\`.\`$q\` EXCEPT ALL SELECT $cols FROM wp.\`$q\`) y)" 2>&1)
        [[ -n $a && $a == "$b" && $d == 0 ]] || echo "$t: checksum $a/$b, rows that differ: ${d:0:300}"
        a=$(structure wp "$t"); b=$(structure "$copy" "$t")
        [[ $a == "$b" ]] || echo "$t: its structure differs"
    done < <(mariadb_sql -N -B -r -e "SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp' AND TABLE_TYPE IN ('BASE TABLE','SYSTEM VERSIONED') AND TABLE_NAME LIKE '$like'")
    echo "$n tables"
}
# load COPY FILE: a new database from the SQL file.
load() { mariadb_sql -e "DROP DATABASE IF EXISTS \`$1\`; CREATE DATABASE \`$1\` CHARACTER SET utf8mb4" && mariadb_sql --binary-mode "$1" <"$2" 2>&1; }

# --- Attacks on paths, for reading and for writing. $F is a folder in uploads (cmbk), $SECRET one outside the site with
# secret.txt, $UP the way there from the site. The suite says what attack NAME PATH [ROOT] does.
B() { printf "$1" | base64 -w0; }
attack_links() { ln -s "$SECRET" "$F/link-dir"; ln -s "$SECRET/secret.txt" "$F/link-file"; ln -s /etc "$F/etc"; ln -s a.txt "$F/link-inside"; mkfifo "$F/pipe"; }
path_attacks() {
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
}
# $WORK/flip.php DIR OUTSIDE: for 12 seconds DIR/race is a folder, then a link to OUTSIDE, as fast as it goes.
flip_file() {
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
}
