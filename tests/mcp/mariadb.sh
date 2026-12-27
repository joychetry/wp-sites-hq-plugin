#!/usr/bin/env bash
# A throwaway MariaDB as the current user, for CM_DB=mariadb. Source it: `. tests/mcp/mariadb.sh`, then
#   mariadb_start DIR    starts a server with its data in DIR; sets DB_PORT, DB_PID and DB_SOCK; root has no password
#   mariadb_sql [args]   the client as root
#   mariadb_stop         stops it
# CM_MARIADB: the folder that holds bin/mariadbd (an unpacked package will do); default: /usr.

DB_BASE=${CM_MARIADB:-/usr}
DB_PID=
mariadb_sql() { "$DB_BASE/bin/mariadb" --no-defaults --default-character-set=utf8mb4 --socket="$DB_SOCK" -uroot "$@"; }
mariadb_start() {
    local dir=$1
    [[ -x $DB_BASE/bin/mariadbd ]] || { echo "no MariaDB in $DB_BASE (set CM_MARIADB)"; return 1; }
    mkdir -p "$dir"
    "$DB_BASE/bin/mariadb-install-db" --no-defaults --basedir="$DB_BASE" --datadir="$dir/data" --auth-root-authentication-method=normal --skip-test-db >"$dir/install.log" 2>&1 || { tail -5 "$dir/install.log"; return 1; }
    # A socket path has a limit of about 100 characters, so not in $dir.
    DB_SOCK=$(mktemp -u /tmp/wpshq-db-XXXXXX.sock)
    DB_PORT=${CM_DB_PORT:-9559}
    "$DB_BASE/bin/mariadbd" --no-defaults --basedir="$DB_BASE" --datadir="$dir/data" --plugin-dir="$DB_BASE/lib/mysql/plugin" \
        --socket="$DB_SOCK" --port="$DB_PORT" --bind-address=127.0.0.1 --pid-file="$dir/pid" ${CM_DB_ARGS:-} >"$dir/server.log" 2>&1 &
    DB_PID=$!
    local i
    for i in $(seq 120); do
        kill -0 "$DB_PID" 2>/dev/null || break
        "$DB_BASE/bin/mariadb-admin" --no-defaults --socket="$DB_SOCK" -uroot ping >/dev/null 2>&1 && return 0
        sleep 0.25
    done
    tail -5 "$dir/server.log"
    mariadb_stop
    return 1
}
mariadb_stop() {
    [[ -n $DB_PID ]] || return 0
    kill "$DB_PID" 2>/dev/null || true
    wait "$DB_PID" 2>/dev/null || true
    rm -f "$DB_SOCK"
    DB_PID=
}
