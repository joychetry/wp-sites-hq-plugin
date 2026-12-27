#!/usr/bin/env bash
# For the backup-*.sh suites that read a real site: the app's own sign-in, the client, and comparing two databases.
# Source after lib.sh. Needs CM_DB=mariadb (ci.sh): DB_BASE and DB_SOCK come from there.
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/oauth-lib.sh"
[[ -n ${DB_SOCK:-} ]] || { echo "SKIP: needs CM_DB=mariadb"; exit 0; }
mariadb_sql() { "$DB_BASE/bin/mariadb" --no-defaults --default-character-set=utf8mb4 --socket="$DB_SOCK" -uroot "$@"; }
sql() { mariadb_sql -N -B wp -e "$1"; }

GRANT=$(connect "${CM_ADMIN_USER:-admin}" "${CM_ADMIN_PASS:-admin}" 'WP Sites HQ' -d scope=full -d operator=1)
BK_TOKEN=$(jq -r .access_token <<<"$GRANT")
export BK_TOKEN BK_URL=$MCP
bk() { python3 "$HERE/backup-client.py" "$@" 2>&1; }
bcallt() { local args=${2:-'{}'}; bk call "$1" "$args"; }
WORK=$(mktemp -d)
backup_done() { revoke_grant "$(jq -r .family <<<"$GRANT")"; rm -rf "${WORK:?}"; rm -f "${OAUTH_JARS[@]}"; done_checks; }

quote() { local s=${1//\\/\\\\}; echo "'${s//\'/\'\'}'"; }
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
        # HEX() of a number would round it, and a FLOAT is rounded when shown: those as text, the rest as their bytes.
        cols=$(mariadb_sql -N -B -r -e "SET SESSION group_concat_max_len=10000000; SELECT GROUP_CONCAT(CONCAT(
            CASE WHEN DATA_TYPE IN ('float','double') THEN 'HEX(CONCAT(1e0*' WHEN DATA_TYPE LIKE '%int' OR DATA_TYPE IN ('decimal','year','bit') THEN 'HEX(CONCAT(' ELSE 'HEX((' END,
            '\`', REPLACE(COLUMN_NAME, '\`', '\`\`'), '\`))') ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='wp' AND BINARY TABLE_NAME=$(quote "$t")")
        d=$(mariadb_sql -N -B -r -e "SELECT (SELECT COUNT(*) FROM (SELECT $cols FROM wp.\`$q\` EXCEPT ALL SELECT $cols FROM \`$copy\`.\`$q\`) x) + (SELECT COUNT(*) FROM (SELECT $cols FROM \`$copy\`.\`$q\` EXCEPT ALL SELECT $cols FROM wp.\`$q\`) y)" 2>&1)
        [[ -n $a && $a == "$b" && $d == 0 ]] || echo "$t: checksum $a/$b, rows that differ: ${d:0:300}"
        a=$(mariadb_sql -N -B -r -e "SHOW CREATE TABLE wp.\`$q\`"); b=$(mariadb_sql -N -B -r -e "SHOW CREATE TABLE \`$copy\`.\`$q\`" 2>&1)
        [[ $a == "$b" ]] || echo "$t: its structure differs"
    done < <(mariadb_sql -N -B -r -e "SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA='wp' AND TABLE_TYPE IN ('BASE TABLE','SYSTEM VERSIONED') AND TABLE_NAME LIKE '$like'")
    echo "$n tables"
}
# load COPY FILE: a new database from the SQL file.
load() { mariadb_sql -e "DROP DATABASE IF EXISTS \`$1\`; CREATE DATABASE \`$1\` CHARACTER SET utf8mb4" && mariadb_sql --binary-mode "$1" <"$2" 2>&1; }
