#!/usr/bin/env bash
# Boots a throwaway WordPress (SQLite, PHP built-in server, like Studio) with this plugin and runs the WP Sites HQ suites.
# Runs locally; needs php (pdo_sqlite), wp-cli, curl, unzip, jq, openssl, python3, rsync.
# Run: bash tests/mcp/ci.sh [suite ...]   (default: every suite below; env: CM_WP_VERSION, CM_PORT, CM_SITE_ROOT, CM_WOO, CM_ELEMENTOR)
# CM_WOO=1 installs WooCommerce, CM_ELEMENTOR=1 Elementor; CM_BRICKS_ZIP=<path to the Bricks theme zip> installs and activates
# Bricks. Bricks is licensed: pass a local zip, never commit it. content.sh then also checks their post types.
# CM_DB=mariadb runs the site on a throwaway MariaDB instead of SQLite (CM_MARIADB: its folder, see mariadb.sh; CM_DB_PORT),
# CM_DB=mysql on MySQL 8.4 (CM_MYSQL);
# the default suites are then the backup ones. PHP needs mysqli. CM_PHP_INI: more options for the site's PHP, e.g. "-d memory_limit=64M".
set -u
PLUGIN_DIR=$(cd "$(dirname "$0")/../.." && pwd)
# deactivate.sh and uninstall.sh go last: they deactivate and uninstall the plugin.
# Below 7.1 the connector is off, so the default is legacy.sh, which checks that.
WP_VERSION=${CM_WP_VERSION:-7.1.3}
SUITES=("$@")
((${#SUITES[@]})) || [[ $(printf '%s\n' 7.1 "$WP_VERSION" | sort -V | head -1) == 7.1 ]] || SUITES=(legacy)
((${#SUITES[@]})) || [[ -z ${CM_DB:-} ]] || SUITES=(backup-refused backup-files backup-rows backup-proof restore restore-safety restore-attacks restore-kill restore-hand restore-hand-config restore-hand-attacks restore-hand-kill restore-cache restore-network)
((${#SUITES[@]})) || SUITES=(annotations smoke protocol approvals trust site wrappers wrappers2 content m6 m7 m10 m8 media2 acf oauth oauth-objcache hq-status pending-approvals plugin-tools revoke oauth-grace operator login-link updates rollback rollback-attacks kept-versions backup-refused snapshot admin-page loader folder-password deactivate uninstall)

PORT=${CM_PORT:-8889}
export CM_SITE_ROOT=${CM_SITE_ROOT:-$(mktemp -d)}
export CM_SITE=http://127.0.0.1:$PORT
# Through php so the ini applies: the core tarball needs >128M to unpack, and notices must stay off stdout (suites parse it).
export CM_WP="php -d memory_limit=1G -d display_errors=stderr $(command -v wp)"
ROOT=$CM_SITE_ROOT
SERVER_LOG=${ROOT%/}.server.log # not in the site: a backup would find it changed at every request
w() { $CM_WP --path="$ROOT" "$@"; }

SERVER=
# shellcheck source=/dev/null
. "$PLUGIN_DIR/tests/mcp/mariadb.sh"
stop() { [[ -z $SERVER ]] || { pkill -P "$SERVER" || true; kill "$SERVER" 2>/dev/null || true; }; mariadb_stop; rm -f "$SERVER_LOG"; [[ -z ${DB_DIR:-} ]] || rm -rf "$DB_DIR"; } # workers are children of $SERVER
trap stop EXIT
trap 'exit 130' INT TERM

set -e
# The zip: unpacking the .tar.gz, PHP cuts the last letters off some long file names.
w core download "https://downloads.wordpress.org/release/wordpress-$WP_VERSION.zip" --quiet
DB_HOST=localhost
if [[ -n ${CM_DB:-} ]]; then
    DB_DIR=$(mktemp -d)
    # Through the environment, so the PHP processes WP-CLI starts itself have it too.
    if ! php -m | grep -qix mysqli; then
        mkdir "$DB_DIR/ini"
        echo 'extension=mysqli' >"$DB_DIR/ini/mysqli.ini"
        export PHP_INI_SCAN_DIR=":$DB_DIR/ini"
    fi
    mariadb_start "$DB_DIR"
    DB_HOST=127.0.0.1:$DB_PORT
    export DB_BASE DB_CLIENT DB_SOCK DB_PORT
    mariadb_sql -e "CREATE DATABASE wp CHARACTER SET utf8mb4; CREATE USER wp@'127.0.0.1' IDENTIFIED BY 'wp'; GRANT ALL ON *.* TO wp@'127.0.0.1'"
else
    curl -sSfL -o "$ROOT/sqlite.zip" https://downloads.wordpress.org/plugin/sqlite-database-integration.zip
    unzip -q "$ROOT/sqlite.zip" -d "$ROOT/wp-content/plugins" && rm "$ROOT/sqlite.zip"
    SQ="$ROOT/wp-content/plugins/sqlite-database-integration"
    sed -e "s#{SQLITE_IMPLEMENTATION_FOLDER_PATH}#$SQ#" -e 's#{SQLITE_PLUGIN}#sqlite-database-integration/load.php#' "$SQ/db.copy" >"$ROOT/wp-content/db.php"
fi
# OAuth tokens need HTTPS or a local environment; notices must not leak into JSON responses.
w config create --dbname=wp --dbuser=wp --dbpass=wp --dbhost="$DB_HOST" --skip-check --quiet --extra-php <<'PHP'
define( 'WP_ENVIRONMENT_TYPE', 'local' );
define( 'WP_DEBUG', true );
define( 'WP_DEBUG_LOG', true );
define( 'WP_DEBUG_DISPLAY', false );
// Throwaway test site: never auto-update core, plugins, themes or translations from cron mid-run (it answers 503 while it does).
define( 'AUTOMATIC_UPDATER_DISABLED', true );
define( 'WP_AUTO_UPDATE_CORE', false );
PHP
# A small host's limit is one the site can't raise by itself.
[[ ! ${CM_PHP_INI:-} =~ memory_limit=([0-9]+M) ]] || w config set WP_MAX_MEMORY_LIMIT "${BASH_REMATCH[1]}" --quiet
w core install --url="$CM_SITE" --title='WP Sites HQ CI' --admin_user=admin --admin_password=admin --admin_email=admin@example.com --skip-email --quiet
w rewrite structure '/%postname%/' --quiet
# CM_MULTISITE=1: a subdirectory network; the plugin is network-activated. Only the main site is served.
[[ -z ${CM_MULTISITE:-} ]] || w core multisite-convert --quiet
# The plugin runs from vendor/ (autoload) and build/ (screens): composer install and npm run build first.
[[ -f $PLUGIN_DIR/vendor/autoload.php && -f $PLUGIN_DIR/build/admin.js ]] || { echo "run composer install and npm run build first"; exit 1; }
rsync -a --exclude=.git --exclude=node_modules --exclude=dist --exclude=tests "$PLUGIN_DIR/" "$ROOT/wp-content/plugins/wp-sites-hq/"
if [[ $(printf '%s\n' 7.1 "$WP_VERSION" | sort -V | head -1) == 7.1 ]]; then
    w plugin activate wp-sites-hq ${CM_MULTISITE:+--network} --quiet
else
    # Requires at least 7.1 blocks activation; legacy.sh covers a site that was active before, on older WordPress.
    w option update active_plugins '["wp-sites-hq/wp-sites-hq.php"]' --format=json --quiet
fi
if [[ -n ${CM_WOO:-} ]]; then
    w plugin install woocommerce --activate --quiet
    w transient delete _wc_activation_redirect --quiet # else the first wp-admin visit, a suite's sign-in, lands on its setup
fi
if [[ -n ${CM_ELEMENTOR:-} ]]; then
    # Elementor's CLI logger prints its own deprecations at shutdown, which breaks the output suites parse;
    # WordPress's shutdown hook runs before Elementor's shutdown function, so clear the error there.
    mkdir -p "$ROOT/wp-content/mu-plugins"
    echo '<?php add_action( "shutdown", function () { error_clear_last(); }, 0 );' >"$ROOT/wp-content/mu-plugins/zz-ci-elementor-quiet.php"
    w plugin install elementor --activate --quiet
    w transient delete elementor_activation_redirect --quiet # else the first wp-admin visit lands on its onboarding
fi
[[ -z ${CM_BRICKS_ZIP:-} ]] || w theme install "$CM_BRICKS_ZIP" --activate --quiet
# Connect to WP Sites HQ is off by default.
w option update cm_mcp_enabled 1 --quiet
if [[ $(printf '%s\n' 7.1 "$WP_VERSION" | sort -V | head -1) == 7.1 ]]; then
    [[ $(w eval 'echo class_exists("WPSHQ_MCP_Server") ? "on" : "off";') == on ]] || { echo "WP Sites HQ did not load"; exit 1; }
fi
set +e

curl -s -o /dev/null "$CM_SITE/" && { echo "port $PORT is already in use (set CM_PORT)"; exit 1; }
# shellcheck disable=SC2086
# The suites rewrite small plugin files and expect the next request to run the new one.
PHP_CLI_SERVER_WORKERS=4 php -d opcache.revalidate_freq=0 ${CM_PHP_INI:-} -S "127.0.0.1:$PORT" -t "$ROOT" "$PLUGIN_DIR/tests/mcp/router.php" >"$SERVER_LOG" 2>&1 &
SERVER=$!
for _ in $(seq 50); do curl -s -o /dev/null "$CM_SITE/" && break; sleep 0.2; done

FAILED=()
for s in "${SUITES[@]}"; do
    echo "::group::$s"
    bash "$PLUGIN_DIR/tests/mcp/$s.sh"
    rc=$?
    echo "::endgroup::"
    ((rc)) && FAILED+=("$s")
done

if ((${#FAILED[@]})); then
    echo "FAILED suites: ${FAILED[*]}"
    echo "--- debug.log (tail)"; tail -n 50 "$ROOT/wp-content/debug.log" 2>/dev/null
    exit 1
fi
echo "All ${#SUITES[@]} suites passed."
