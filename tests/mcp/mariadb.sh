#!/usr/bin/env bash
# A throwaway MariaDB (CM_DB=mariadb) or MySQL 8.4 (CM_DB=mysql) as the current user. Source it: `. tests/mcp/mariadb.sh`, then
#   mariadb_start DIR    starts a server with its data in DIR; sets DB_PORT, DB_PID and DB_SOCK; root has no password
#   mariadb_sql [args]   the client as root
#   mariadb_stop         stops it
# CM_MARIADB: the folder that holds bin/mariadbd (an unpacked package will do); CM_MYSQL: the same for bin/mysqld. Default: /usr.

DB_BASE=${CM_MARIADB:-/usr} DB_CLIENT=mariadb
[[ ${CM_DB:-} != mysql ]] || DB_BASE=${CM_MYSQL:-/usr} DB_CLIENT=mysql
DB_PID=
mariadb_sql() { "$DB_BASE/bin/$DB_CLIENT" --no-defaults --default-character-set=utf8mb4 --socket="$DB_SOCK" -uroot "$@"; }
mariadb_start() {
    local dir=$1
    [[ -x $DB_BASE/bin/${DB_CLIENT}d ]] || { echo "no ${DB_CLIENT}d in $DB_BASE/bin (set CM_MARIADB or CM_MYSQL)"; return 1; }
    mkdir -p "$dir"
    # Several of these at once use up what the system allows of its own asynchronous reads.
    local own=(--innodb-use-native-aio=0 --plugin-dir="$DB_BASE/lib/mysql/plugin")
    if [[ $DB_CLIENT == mysql ]]; then
        # The suites make numbers with a recursive query where MariaDB has its seq_1_to_n tables.
        own=(--innodb-use-native-aio=0 --mysqlx=OFF --skip-log-bin --cte-max-recursion-depth=10000000)
        "$DB_BASE/bin/mysqld" --no-defaults --initialize-insecure --basedir="$DB_BASE" --datadir="$dir/data" >"$dir/install.log" 2>&1 || { tail -5 "$dir/install.log"; return 1; }
    else
        "$DB_BASE/bin/mariadb-install-db" --no-defaults --basedir="$DB_BASE" --datadir="$dir/data" --auth-root-authentication-method=normal --skip-test-db --innodb-use-native-aio=0 >"$dir/install.log" 2>&1 || { tail -5 "$dir/install.log"; return 1; }
    fi
    # A socket path has a limit of about 100 characters, so not in $dir.
    DB_SOCK=$(mktemp -u /tmp/wpshq-db-XXXXXX.sock)
    DB_PORT=${CM_DB_PORT:-9559}
    "$DB_BASE/bin/${DB_CLIENT}d" --no-defaults --basedir="$DB_BASE" --datadir="$dir/data" "${own[@]}" \
        --socket="$DB_SOCK" --port="$DB_PORT" --bind-address=127.0.0.1 --pid-file="$dir/pid" ${CM_DB_ARGS:-} >"$dir/server.log" 2>&1 &
    DB_PID=$!
    local i
    for i in $(seq 120); do
        kill -0 "$DB_PID" 2>/dev/null || break
        mariadb_sql -e 'SELECT 1' >/dev/null 2>&1 && return 0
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
