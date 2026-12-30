# WP Sites HQ connector test suites

Bash suites that drive the MCP endpoint and the OAuth server over HTTP (curl) and check state with WP-CLI. Ported from Classic Monks Free (`tests/mcp/`), which ported them from Pro. They run against this plugin, which bundles the shared connector (`connector/`). Nothing secret is committed; `bin/build-zip.sh` leaves this folder out of the zip.

Each suite sources `lib.sh`, which mints a throwaway MCP connection for user 1 (an Application Password tagged with Pro's MCP `app_id`, which the connector still accepts so a site moved from Pro keeps it) plus a plain Application Password, and revokes both on exit. Suites that need a real OAuth grant use `oauth-lib.sh` (consent form included) and sign in as admin/admin (`CM_ADMIN_USER` / `CM_ADMIN_PASS`).

## Run

`ci.sh` downloads WordPress (`CM_WP_VERSION`, default 7.1.3), installs the SQLite drop-in, copies this plugin in (run `composer install` and `npm run build` first), turns the connector on, serves the site with PHP's built-in server on `127.0.0.1:${CM_PORT:-8889}` and runs the suites. Needs PHP with pdo_sqlite, WP-CLI, curl, unzip, jq, openssl, python3 and rsync.

```bash
bash tests/mcp/ci.sh                 # all suites on a fresh temp site
bash tests/mcp/ci.sh smoke oauth     # selected suites
CM_WOO=1 CM_ELEMENTOR=1 CM_BRICKS_ZIP=/path/to/bricks.zip bash tests/mcp/ci.sh   # with WooCommerce, Elementor and Bricks
CM_WP_VERSION=7.0.7 bash tests/mcp/ci.sh   # below 7.1: runs legacy.sh
CM_DB=mariadb bash tests/mcp/ci.sh   # on a throwaway MariaDB: the backup suites
CM_DB=mysql bash tests/mcp/ci.sh     # the same on MySQL 8.4
```

`CM_DB=mariadb` starts MariaDB (11.7 or newer) as the current user, with its data in a temp folder, on `127.0.0.1:${CM_DB_PORT:-9559}`, and removes it at the end. `CM_MARIADB` is the folder that holds `bin/mariadbd` (default `/usr`; an unpacked package will do) and PHP needs mysqli. `CM_DB=mysql` and `CM_MYSQL` (the folder that holds `bin/mysqld`) do the same with MySQL 8.4. `CM_PHP_INI="-d memory_limit=64M -d max_execution_time=30"` gives the site a small host's limits; `CM_DB_ARGS` goes to the server.

`CM_WOO=1` installs WooCommerce, `CM_ELEMENTOR=1` Elementor, and `CM_BRICKS_ZIP` installs and activates the Bricks theme from a local zip (Bricks is licensed: keep the zip outside the repo). `content.sh` then also creates, edits and reads their post types (`product`, `elementor_library`, `bricks_template`) and WooCommerce product categories.

Bricks is a paid theme, so without `CM_BRICKS_ZIP` `content.sh` prints `SKIP bricks_template`. Run the Bricks checks locally.

Against another site, set `CM_SITE` (URL), `CM_SITE_ROOT` (WordPress root) and `CM_WP` (WP-CLI command, e.g. `studio wp`), and run a suite with `bash tests/mcp/<suite>.sh`.

## Suites

| Suite | Covers |
|---|---|
| `annotations.sh` | Every `classic-monks/*` ability's readonly/destructive/idempotent annotations against `annotations.snapshot` (same values as Pro). `UPDATE=1` rewrites the snapshot. |
| `smoke.sh` | Endpoint basics, credential confinement (REST, XML-RPC), `X-CM-Authorization` fallback. |
| `protocol.sh` | MCP 2026-07-28 and legacy versions, URL elicitation for approvals, JSON-RPC batches. |
| `approvals.sh`, `pending-approvals.sh` | Approval gate, drift, trusted connections, approve-similar, always-ask tools, `list-pending-approvals`. |
| `plugin-tools.sh` | Tools of other plugins: what one runs, now or later in the request, asks for approval with the app's own sign-in too, and gets no app-only tools; one MCP message per request. Direct calls of the app, batches, approved retries, trusted connections and a host plugin's tools work as before. Checks that start with NEW fail before connector 1.0.8. Adds its test tools through a mu-plugin and removes them. |
| `trust.sh` | Scopes, the activity log and redaction, the error contract. |
| `site.sh`, `updates.sh`, `snapshot.sh` | Tool groups, plugin/theme/core tools, `list-updates`, `update-translations`, `get-site-snapshot`. |
| `wrappers.sh`, `wrappers2.sh`, `content.sh` | Comments, terms, media, posts and any post type, capabilities. |
| `m6.sh` | WP Sites HQ content tools: terms for any taxonomy, custom fields, dates, Elementor and Bricks pages kept, `list-post-types`, revisions, untrash, chunked `upload-media`. Adds a test post type through a mu-plugin and removes it. |
| `m7.sh` | WP Sites HQ user tools: `send-password-reset` (mail caught by a mu-plugin), the roles `get-users` offers and filters by, and `delete-user` handing content to another user. Removes its test users and role. |
| `m10.sh` | WP Sites HQ safe update helpers: `get-http-status` (with the fatal error scrape), `get-error-log-since`, `set-maintenance-mode` and `update-plugin`'s safe mode rolling back an update that fatals. Installs a fixture plugin, offers it updates from zips in uploads through a mu-plugin and removes them all, and any `.maintenance`, at the end. |
| `rollback.sh` | Safe updates of plugins and themes (child and parent): an update that breaks only `/shop/`, a page that turns 404, the REST index alone, a single-file plugin and a plugin that is not on WordPress.org are put back in the same request; pages broken before are left out. Uses `rollback-lib.sh` (fixtures, removed at the end). |
| `rollback-attacks.sh` | `expect_version`; bad check paths and requests to other sites; a blocked loopback; a fatal and a timeout during the check (maintenance mode is lifted); a store or plugins folder that cannot be written (the update still counts, `kept: false`); symlinks. |
| `kept-versions.sh` | The store of kept versions: one copy each, 14 days, pruning; `restore-previous-version`, every credential that must not use it, traversal through ids, stylesheets and versions, forged index entries; the connector's own `list-plugin-versions` and `rollback-plugin` (Akismet's releases from WordPress.org). |
| `kept-apache.sh` | Not in the default run: a real Apache (`httpd:alpine` through podman, on `CM_APACHE_PORT`) refuses every file in the store, also when the kept plugin brings its own `.htaccess`. |
| `m8.sh` | WP Sites HQ `install-zip`: a small plugin zip and theme zip sent in chunks (retries, wrong offsets, non-zips, an installed copy without overwrite), replaced and activated, file changes off, abandoned uploads cleaned up. Removes the plugin, the theme, its test user and mu-plugin, and switches the previous theme back on. |
| `media2.sh` | WP Sites HQ media manager: `get-media` details (author, file name, usage, allowed types, upload limit, month and id filters), `upload-media` for any allowed type, `update-media`, `replace-media` (same ID and URL, sizes made again, one backup, type rules) and `restore-replaced-media`. Undo runs each ability's undo callback on the logged data. Images are made with PHP's GD; uploads and backups are deleted at the end. |
| `acf.sh` | WP Sites HQ `get-acf-fields` and `update-acf-fields`: installs ACF free from wordpress.org, then Secure Custom Fields for the PRO types (repeater, gallery, flexible content); reads, saves, ACF validation as plain messages, refusals and undo. The field group comes from `acf-fixture.php`, which also sets up a Studio site (`studio wp eval-file tests/mcp/acf-fixture.php "Monks test fields" <post ID>`). Both plugins, the groups and the posts are deleted at the end. |
| `oauth.sh`, `oauth-grace.sh`, `revoke.sh`, `operator.sh`, `login-link.sh` | Discovery, DCR, CIMD, PKCE, refresh rotation with the 60-second replay grace, revoke, operator grants, one-time login links. |
| `oauth-objcache.sh` | Sign-in on a site whose object cache keeps nothing between requests (issue #26): installs `object-cache-fixture.php` as the `object-cache.php` drop-in, runs authorize, consent and code exchange, checks a second redemption fails, and removes the drop-in. |
| `hq-status.sh` | `get-hq-status` (plugin, connector version and hosts), the WordPress 7.1 header and readme. |
| `admin-page.sh` | Settings › WP Sites HQ and its REST routes: the switch, connections, approval requests, activity and undo; editors are refused. |
| `loader.sh` | Version-wins loader: a fixture plugin bundles a newer copy (9.9.9), which runs while the bundled copy sleeps; host versions, the `wpshq_register_abilities` hook, grants kept when either plugin is deactivated. |
| `folder-password.sh` | Sites behind a folder password (issue #38): `router.php` acts as the host's HTTP Basic Auth (`staging:staging`) while `.cm-folder-password` exists in the site root; `X-CM-Authorization` carries the app's credential (Bearer on MCP only, Application Passwords on any REST route, MCP passwords confined), wrong values fail without trying the folder credentials, nothing outside REST. |
| `backup-refused.sh` | The backup tools answer nobody but the app: every tool with every other kind of sign-in, over MCP, REST and in PHP, through another tool, and (`CM_MULTISITE=1`) on a network's other sites; sent on by another plugin's tool while it runs, after it threw or ended the request; in a batch; without `chdir()`; what the activity log says; on SQLite they say they can't run. |
| `backup-files.sh` | `CM_DB=mariadb` or `mysql`. What is listed and left out, odd file names, reading in parts, some 45 attacks on paths, folders and links swapped in as fast as possible while reading, uploads and themes elsewhere, WordPress in other folder layouts. |
| `backup-rows.sh` | `CM_DB=mariadb` or `mysql`. `backup-rows.sql`: every column type, character set and kind of key comes back byte for byte in 1 KB and 4 MB pages, whatever the session's settings; one moment per answer; busy tables without snapshots, tables altered between pages, users tables with another prefix, what a page costs the database, a query that hangs; attacks on names and positions. |
| `backup-proof.sh` | `CM_DB=mariadb` or `mysql`. Rebuilds the whole site with `backup-client.py`, compares every file and row, renders the home page from the copy, and checks that reading changed nothing. Also run it with `CM_WOO=1` and with a small host's limits. |
| `backup-big.sh` | Never by default: 200,000 files, a 3 GB file and 5 million rows, with times and PHP's highest memory. Needs 20 GB of disk and some minutes. |
| `restore.sh` | `CM_DB=mariadb` or `mysql`. A whole site is restored, undone, restored again and kept, with `restore-client.py` as the app: every file and row, the connections of apps, users and roles, foreign keys, a second site beside it. |
| `restore-safety.sh` | `CM_DB=mariadb` or `mysql`. What a restore may not bring back, break or promise: sign-ins and Application Passwords, foreign tables and triggers, files that PHP is told to run, names that wait, undo while an update runs, what ends by itself and what doesn't, automatic updates and AI apps while one is open, and that nothing public shows the working folder. |
| `restore-attacks.sh` | `CM_DB=mariadb` or `mysql`. Wrong secrets and methods, paths and links that lead out, rows and tables that are more than data, requests at the same moment, a full disk. |
| `restore-network.sh` | `CM_DB=mariadb` or `mysql`. A network of three sites with one more and one less since the backup: every file and row of each, connections on each site, numbers of sites that were given again, who may manage which, undo, cleanup and uninstall. Then the same network dead, restored by hand. |
| `restore-hand.sh` | `CM_DB=mariadb` or `mysql`. The restore file a person puts there: a site without files and tables, without a database, without files, damaged; every file and row back, no sign-in, and undone to what was there. |
| `restore-hand-config.sh` | `CM_DB=mariadb` or `mysql`. The same file: a server without the database, a fresh WordPress in the way, a login somebody types in and where its password may be, every kind of `wp-config.php`, folders outside WordPress. |
| `restore-hand-attacks.sh` | `CM_DB=mariadb` or `mysql`. The same file as a door: addresses, wrong secrets, its end; values, folders, links, paths and logins from a backup that lies; another restore beside it. |
| `restore-hand-kill.sh` | `CM_DB=mariadb` or `mysql`. As `restore-kill.sh`, for that file: on a damaged site whose `wp-config.php` gets another login, and on an empty one. Every step takes about half an hour; `KILL_EVERY=12` tries one in 12. |
| `restore-cache.sh` | `CM_DB=mariadb` or `mysql`. What a site keeps between requests, with a real Redis or Valkey (`CM_REDIS`: its path) on a port of its own, Redis Object Cache and WP Super Cache (zips from `CM_ZIPS`, else WordPress.org): what is read and who gets in after a switch and an undo, for every kind of first request and twenty at once, without the plugin, with requests from before, with files of the site that crash, end, print or hang while it is cleared. Then kept pages and a network. `CACHE_ONLY=site`, `hand`, `pages` or `network` runs one part. |
| `restore-kill.sh` | `CM_DB=mariadb` or `mysql`. PHP is killed at every step of a switch and an undo, then goes on or back: the site is always whole, and what PHP is told to run is always there. `KILL_EVERY=30` tries one step in 30. |
| `restore-servers.sh` | Not in the default run: needs php-fpm (`CM_FPM`), Caddy, and Apache through podman, with `CM_DB=mariadb`. Each side of a restore has a `.user.ini` that names a file the other doesn't have; php-fpm is killed on the way, with an empty and with a full memory of it. Rules in an `.htaccess` that shut the restore file. |
| `deactivate.sh`, `uninstall.sh` | Deactivation parks the MCP passwords and reactivation brings every connection back; uninstall revokes every connection and deletes the kept plugin and theme versions. They run last; use a throwaway site. |
| `legacy.sh` | WordPress below 7.1: the connector stays off and cannot be switched on. |
