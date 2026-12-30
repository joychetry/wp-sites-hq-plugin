# The connector for host plugins

`connector/` is the library that WP Sites HQ, Classic Monks and Classic Monks Pro
each bundle. This page is the contract between the connector and the plugin
that bundles it (the host).

## Names

Every global symbol the connector declares uses the `wpshq_` prefix:
functions `wpshq_*`, classes `WPSHQ_*` (`WPSHQ_MCP_Server`, `WPSHQ_MCP_OAuth`,
`WPSHQ_MCP_Approvals`, `WPSHQ_AI_Activity_Log`), constants `WPSHQ_*` and hooks
`wpshq_*`. That includes the loader and the host API: `wpshq_connector_register()`
and the other `wpshq_connector_*()` functions, `WPSHQ_Connector`,
`WPSHQ_Connector_UI`, `WPSHQ_CONNECTOR_VERSION`, `WPSHQ_CONNECTOR_DIR`, and the
hooks hosts add to (`wpshq_register_abilities`, `wpshq_load_abilities`,
`wpshq_toolsets`, `wpshq_hq_status` and the rest). `docs/connector-prefix-map.json` lists the names development builds used and
their current names, for host code that needs renaming. No old name is kept as
an alias.

Stored and wire names keep their `cm_` / `classic-monks` names, which the
connector shares with Classic Monks:
options (`cm_mcp_enabled`, ...), transients, user meta (`cm_mcp_scopes`, ...),
tables, the REST namespace `classic-monks/v1`, ability names
(`classic-monks/*`), OAuth storage, the cron hook `cm_ai_chunk_expire`, nonce
actions, admin page slugs, script and style handles, element ids, `WP_Error`
codes, the ability meta keys `cm_undo_callback`, `cm_preview_callback` and
`cm_always_approve`, and the `CM_MCP_DISABLE_AUTH_FALLBACK` constant a site can
set in `wp-config.php`.

Host code that calls connector classes or functions must use the current names.
Development builds before 1.0.0 used other loader names, so such a copy does
not see 1.x copies and boots too, which fails with a fatal error (the connector
classes are declared twice). Every plugin that bundles the connector on a site
must bundle 1.0.0 or later.

## Hooks the connector fires for hosts

| Hook | Type | Was | What for |
| --- | --- | --- | --- |
| `wpshq_ai_log_reads` | filter | `cm_ai_log_reads` | Return true to log read-only tool calls too. |
| `wpshq_ai_operation_logged` | action | `cm_ai_operation_logged` | `( $id, $ability, $status )` after an activity row is written. |
| `wpshq_mcp_skills` | filter | `cm_mcp_skills` | Skills served as MCP prompts and resources. |
| `wpshq_theme_sandbox_check_url` | filter | `cm_theme_sandbox_check_url` | URL the theme activation check loads. |
| `wpshq_media_replaced` | action | new in 2.0.0 | `( $attachment_id )` after a file was replaced or restored. |
| `wpshq_svg_sanitizer` | filter | new in 2.0.0 | Callable that cleans SVG markup. |

The connector fires only the new names. A host that still hooks a `cm_*` name
gets no calls.

## Calls into the host

The connector never calls host code by name. A host registers callbacks instead:

- **After media is replaced** (`replace-media`, `restore-media`): hook
  `wpshq_media_replaced` to flush page caches and bust cached file URLs.

  ```php
  add_action( 'wpshq_media_replaced', function ( $attachment_id ) {
  	acme_flush_page_caches( $attachment_id );
  } );
  ```

- **SVG uploads and imports**: return a callable from `wpshq_svg_sanitizer`.
  It gets the SVG markup and returns clean markup or a `WP_Error`. Without one,
  SVG files are refused (SVG can carry scripts).

  ```php
  add_filter( 'wpshq_svg_sanitizer', function () {
  	return 'acme_sanitize_svg';
  } );
  ```

## Signing in to connect an app

New in 1.2.0. The consent page is `admin.php?page=cm-mcp-authorize`, and who isn't
signed in gets there through `wp-login.php`. The connector hooks `login_redirect`
at `PHP_INT_MAX`: when the login was asked for with that address (scheme `http` or
`https`; host, port, path and `page` exactly this site's), it goes there whatever
another plugin says. Any other address is left to them. Nothing is stored, and
the page checks the request, the user and the nonce as always. A plugin that
redirects and ends the request itself, for example in `wp_login`, still wins: the
page has to be opened again.

## Safe updates and kept versions

New in 1.1.0. `connector/safe-updates.php` replaces a plugin or theme, checks
the site and puts the old files back; `connector/kept-versions.php` keeps the
old files after an update that worked.

- **Tools.** `update-plugin` and `update-theme` take `check_paths` (up to 5
  paths), `expect_version` and `safe`. `restore-previous-version` puts the kept
  copy back and only answers WP Sites HQ's own connection, not an AI app,
  another Application Password or a browser session.
- **Rollback tools and hosts.** The connector registers its own
  `list-plugin-versions` and `rollback-plugin` on `wp_abilities_api_init` at
  priority 30, each only when `wp_has_ability()` says no host did. A host that
  has its own registers it on `wpshq_register_abilities`, which runs before that
  (Classic Monks Pro does), and the host's tool is used.
- **Where copies live.** `wp-content/wpshq-kept-<32 hex>/{plugins,themes}/<slug>`.
  The name is random and stored in the site option `wpshq_kept_dir`; the index
  is the site option `wpshq_kept`. Neither is autoloaded. `.htaccess` and
  `web.config` refuse visitors; nginx ignores both, so there the name nobody
  can guess is the protection. Do not print it: the activity log hides it.
  While an update is checked, the old files wait in `held/` there: WordPress's
  weekly cleanup can empty `upgrade-temp-backup` at any moment.
- **How long.** One copy per plugin or theme for 14 days. The daily event
  `wpshq_kept_prune` deletes older ones. `wpshq_connector_uninstall()` deletes
  the folder, both options and the event when no other installed plugin bundles
  the connector.
- **Maintenance mode** is lifted on every way out, also after a fatal error or
  a timeout. Only a PHP process killed from outside leaves it on, until
  WordPress ignores it after 10 minutes.

## Backup tools

New in 1.2.0, in `connector/backup/`. `backup-start`, `backup-list-files`,
`backup-read-files` and `backup-read-rows` read a site for the WP Sites HQ app.
They hand out `wp-config.php` and every row, so read this before changing them.

- **Who.** Only `wpshq_backup_allowed( $tool )`: the app's own sign-in, calling
  this very tool by name (`WPSHQ_MCP_Server::called_tool()`, so not through
  another ability or a plugin's code), as a user with `manage_options`, or
  `manage_network` on a network. The permission callback and the execute
  function both ask it. On a network's other sites they answer with the address
  of the main site. They are not in core's REST API.
- **One message per request.** The MCP endpoint answers the message of an HTTP
  request once. Code that runs inside a tool, or that a tool leaves for later in
  the same request, gets `-32600` when it sends another one. A batch is one
  message; the backup tools are refused in it (`-32600`), the rest of it runs.
- **`readonly` stays false,** although they only read: an app may run a tool
  marked read-only without asking anybody.
- **Nothing is written.** No archive, temporary file, transient or option.
  `backup-start` is one row in the activity log. The other three leave none if
  the same connection called `backup-start` in the last 6 hours, else one row
  per tool, without what was read.
- **Limits.** `limits.chunk` is the most bytes (before compression) one answer
  holds: 4 MB, or an eighth of the free memory, at least 64 KB. A request stops
  taking on work after half of `max_execution_time`, at most 20 seconds. What
  did not fit is missing from the answer or shorter than asked: ask again. The
  database gets the same limit for each query, where it has one
  (`max_statement_time` in MariaDB, `max_execution_time` in MySQL).
- **Roots.** The WordPress folder, and `wp-content`, the two plugin folders and
  uploads if `wp-config.php` puts them elsewhere (`WP_CONTENT_DIR`,
  `WP_PLUGIN_DIR`, `WPMU_PLUGIN_DIR`, `UPLOADS`). A folder that only the database or a filter names
  is never read: it is in `left_out` as `elsewhere`, or as `not_found`.
- **Files.** Paths are relative to a root. PHP changes into the file's folder,
  checks that it is there, and opens the bare name; once open, the file has to
  be the one at that path. So a folder swapped for a link meanwhile can't lead
  out. This needs `chdir()` and `getcwd()`: where a host turns them off, all
  of these tools answer `cm_backup_chdir`. In a PHP built for threads they don't
  change the real folder, and only the check of the path remains.
- **Lists.** `files` with size, `mtime`, `ctime` and mode; `folders` with mode,
  each after what is in it, empty ones too; `time`, the server's clock. `next`
  can name a folder. A file whose `ctime` differs between two parts was changed
  in between: read it again from the start. Names that are not UTF-8 travel as
  `b64:<base64>`. Links, and folders that can't be entered, are named in
  `problems`. `wpshq_backup_left_out()` is the one place that decides what is
  left out, for the list and for reading. What a person has the app leave out,
  by file type or folder, is listed all the same: the app sorts it out and
  doesn't read it.
- **Tables.** Those with the site's prefix. A users table with another prefix
  (`CUSTOM_USER_TABLE`) is included if it is in the same database and no other
  site has roles in it. Everything else in the database is in `left_out` with a
  reason: other tables, views, triggers, sequences, procedures, functions,
  events, and the rows with the connected apps' sign-ins.
- **Rows.** To be loaded in a session set up by the statements in
  `database.session`, in their order. One answer is one read-only snapshot; two
  answers are two moments. `snapshot: false` marks tables whose engine has none
  (all but InnoDB): rows can change while they are read.
- **How statements are separated.** `structure` is one statement, without a
  semicolon. `data` is one `INSERT` per line: each ends with `;` and a line feed,
  and no other line feed is in it, because those in values are written `\n`. So
  split `data` at line feeds, and never at semicolons. A table with a line break
  in its name or a column's is refused as `line_break_in_name`.
- **Pages.** `paged: "key"`: by a primary or unique BTREE key of whole columns,
  ascending and without NULL. `paged: "count"`: no such key, so the rows are
  counted through (`o:<n>`), at most 50,000 a page. That gets slower with size,
  and rows that are deleted or move meanwhile can be missed or come twice.
  `done` is only true once a query after the last row found nothing.
- **When a table changes shape.** Every page has `structure_hash`. If it differs
  from the first page's, throw away what you have of that table and start it
  again without `after`.
- **Errors in a part.** Files: `not_allowed`, `missing`, `unreadable`. Tables:
  `not_allowed`, `missing`, `changed`, `unreadable`, `bad_position`,
  `row_too_large`, `line_break_in_name`, `timeout`. They never stop the rest of
  the answer. A table named twice in one request is refused (`cm_backup_twice`).
- **Needs** `$wpdb->dbh` to be `mysqli` on MySQL or MariaDB.
- **`layout`** in `backup-start` is what a restore has to know when the site is
  down: `address` (`site_url()`), `users` and `usermeta` (the names of the two
  tables), and `folders`: `wordpress`, `content`, `uploads`, `plugins`,
  `mu-plugins`, `themes` and `config` (where `wp-config.php` is), each as a path
  from the WordPress folder: `wp-content`, `../app`, or empty for that folder
  itself. A place that is in no backup is null. The app keeps it with the backup.
- **`people`** in `backup-start`: `last`, the highest user id, and `admins`, the
  administrators with `id` and `login` (on a network those who manage it, and
  the administrators of each site), or null when the site can't read its users. The app keeps it with the backup, to
  name who gets that role back in a restore.
- **`since`** (Unix time, optional) makes `backup-start` also answer `gained`:
  how many `posts` (pages and the post types of plugins too), `media` files,
  `comments`, `orders` and `users` are new since then, the administrators among
  those users (`admins`), and how many posts, pages and media files that were
  there before were `changed`. The date of a post tells new from changed.
  WordPress dates a draft anew each time it is saved, so a changed draft counts
  as new. A restore of a backup from that moment loses all of it. Not counted
  are what WordPress makes itself (menus, templates, styles, patterns, fonts,
  revisions), and changes to orders, comments, users and settings.
  With `last_user`, the backup's `people.last`, users are counted by number,
  whatever their date says. It also answers `ties`, as `look` does below.

## Restoring

`restore-begin` (`connector/backup/begin.php`) is refused to everybody the
backup tools are refused to, by the same code. It copies
`connector/backup/restore.php` to `wpshq-restore-<32 hex>.php` in the WordPress
folder, with the SHA-256 of the app's secret and an end time at most 24 hours
away, and makes the working folder `wp-content/wpshq-restore-<32 hex>/`. The
file works without WordPress, because the site's own code is what gets replaced.
The copy in the plugin has no secret, and a guard at its top that answers 404.
`restore-begin` leaves the guard out, and writes no file when it can't.

- **The door.** `POST` with the secret in `X-WPSHQ-Restore`, JSON both ways.
  Everything else gets an empty 404: another method, a wrong secret, plain http
  (but for local addresses). After 20 wrong secrets the file deletes itself. After
  its end time too, but only when nothing was switched yet, or when the app said
  that the site is well (`good`). Half switched, half undone or not found well,
  it stays. `restore-begin` with the same `work` makes a new one that
  goes on where the last one was. One request at a time: a second one is
  answered `busy`.
- **`do`** is one of these, and each can be asked again after a lost answer:
  `look` (can it be done here), `compare` (which files are already the same,
  or with `id` what of them was already sent),
  `put` (pieces of files and of the plan), `rows` (tables), `switch`, `settle`
  (clears the object cache and ends the maintenance page), `clear` (the object
  cache once more), `undo`, `keep`, `discard`, `state`, `good`, `stays`. What a time limit cut short answers `done: false`: ask again. With
  `wait` in it, ask again after that many seconds.
- **`good`** (`is`: true or false), after the switch: whether the app found the
  site well. Without it nothing ends a switched restore by itself, and what was
  there before stays.
- **`stays`** (`items`: `[{"r", "p"}]`) answers for each path whether an undo
  would leave it as it is now, because the restore has nothing to do with it.
- **What a restore of the database would break** is in `ties` of `look`:
  `tables`, those outside the plan with a foreign key into a table that is
  replaced, and `triggers` on one (`name`, `table`). `switch` refuses with
  `tied` while there is one. Files alone can be restored. Both are only seen if
  the site's database user may see them.
- **Until `switch` nothing of the site changes.** Files wait in the working
  folder as `<line of the plan>.part`, tables as `wpshqn_<8 hex>_<n>`.
- **The plan.** `tables`: `[{"name": "wp_posts"}, {"name": "wp_new", "gone":
  true}]`, sent before any rows. `files`: one JSON object per line. `k` is
  `file`, `dir` (made if it isn't there), `swap` (a folder that replaces what is
  there with everything in it) or `gone`; `r` and `p` name it as the lists do;
  `s`, `m` and `o` are size, time and mode. A folder comes before what is in it.
  The rules for paths are those of the reading tools.
- **Rows** are the lines of `backup-read-rows`, in segments cut at line feeds. A
  line is taken apart to the last value: only an `INSERT` of plain values into
  its own table runs. `structure` has to be one plain `CREATE TABLE`, `session`
  exactly `database.session`. A segment and its number are one transaction; a
  table whose engine has none begins again after a stop. `count` closes a table.
- **The switch** first looks at every line of the plan. Then the maintenance
  page goes up and it waits until no other connection has the site's database
  open, ten seconds at most: a request that began before would write what it read
  into the other database. A switch that is taken up after WordPress has opened the
  site again waits anew. Then all tables are renamed in one statement and each file with
  `rename()`: what is there to `.old` (tables: `wpshqo_`), what comes in to its
  place. Nothing is deleted or copied. `journal` holds the phase and one byte
  per line, so after a stop `switch` goes on and `undo` goes back, from any
  moment and as often as you like. `undo` is the same steps backwards. It is
  refused with `updating` while an update runs, but going on with half a switch
  or half an undo is not.
- **Files that rule PHP and the server change last**, and first on the way back:
  `.user.ini`, `php.ini`, `.htaccess`, `web.config`, and what an
  `auto_prepend_file` or `auto_append_file` in them names. A named file is
  replaced in one step, so it is never missing. PHP remembers a `.user.ini` for
  some minutes (`user_ini.cache_ttl`), so a file that only the old ones name
  stays in its place until `keep`, and one that only the new ones name stays
  after an `undo` until `discard`. Both then answer `wait` until PHP has
  forgotten it. If the backup's own rules name a file that is neither in the
  backup nor on the site, `switch` refuses with `names_missing`.
- **What waits can't run.** Files wait under names no server runs as PHP: a
  `.part`, or the old name with its dots replaced, also inside folders that were
  moved out as a whole.
- **Phases** in `state`: `0` nothing switched, `F` on the way, `S` switched, `R`
  on the way back, `U` back, `K` and `X` cleaning up after `keep` and `discard`.
- **Sign-ins.** A restore of the database signs everybody out, and an undo does
  too: `session_tokens` never come in. An Application Password comes in only if
  the live site has the same one at the switch (user, uuid and hash). An undo
  brings back those the restore took away, but none that was revoked between
  the switch and the undo. Login passwords are those of the backup.
- **Connections of apps** come from the site as it is, not from the backup: one
  that was ended since stays ended, one that is in use goes on with the rights it
  has now. If the restore gives its user back a role with more rights, the
  connection is left out; the app's own stays. Approvals that wait or were given,
  allowances and links to sign in end. When the users are kept in another database
  nobody can tell who gains rights, so no connection goes on, not after an undo
  either.
- **Foreign keys** keep their names only on MariaDB 12.1 and later. Elsewhere a
  name can be used once in a database, and both tables are there, so the server
  gives new ones.
- **The object cache** holds the options, users and roles of the other database
  after a switch. When there is an `object-cache.php`, `switch` and `undo` answer
  `done: false` after the last rename, and the request after that clears it before
  the maintenance page goes. This is the one step in which the restore file runs
  code of the site: `wp-load.php` with `SHORTINIT`, so `wp-config.php` and the
  drop-in, but no plugin, no theme and no page cache. (W3 Total Cache's drop-in
  works only with the plugin's own classes, so those are loaded for it.) The last answer of `switch`,
  `undo` and `settle` has `cache`: `cleared` (and looked at whether that is true),
  `nothing` (there is none) or `failed`. It is tried once: if a file of the site
  ends the request, the next one opens the site and says `failed`. `clear` does
  the same while the site is open, for the app to ask before `keep` and `discard`.
  Once `switch` or `undo` has answered with phase `S` or `U`, ask for `settle`.
  Send no `typed` with `settle` and `clear`: they need none, and code of the site
  could read it.
- **Kept pages.** When tables were switched, `wp-content/cache` is moved into the
  working folder and an empty folder takes its place, if it is a folder of its own
  on the same disk. What PHP can't delete of it at the end, because another user of
  the server owns it, goes back into `wp-content/cache` as a closed folder
  `wpshq-<random>`.
- **The note for the plugin**, `wp-content/wpshq-restore-done.php`: the first
  request that sees it clears the object cache and asks known page caches to clear
  themselves; the next one plans the daily cleanup; the first one five minutes
  later clears once more, for requests from before the switch that outlived the
  wait, and deletes it. The command line clears too but leaves the note as it is:
  some caches are in the web server's memory. `keep` and `discard` leave it where a WordPress with this
  plugin will find it.
- **While a restore is open** WordPress's own automatic updates wait, and tools
  that change something are refused to everybody but the app
  (`cm_restore_open`). Reading works.
- **A restore nobody ends:** the daily event `wpshq_restore_prune` removes one
  that was never switched and keeps one that was switched and found well.
  Anything else stays as it is, with its door, until a person decides. It takes
  the same lock as the door. Uninstalling the plugin ends every restore at once.
- **The name of the working folder** is all that keeps visitors out of it on
  servers that don't read `.htaccess`. No answer, page, header, log or
  maintenance page of the site shows it, and a wrong name looks like any
  missing page.
- **Errors:** `{"error", "at", "number"}`; `at` is the file or table. `busy`,
  `gone`, `unknown`, `bad_request`, `broken_piece`, `bad_position`,
  `missing_part`, `not_allowed`, `not_writable`, `disk_full`, `other_disk`,
  `other_config` (a `wp-config.php` of another database), `updating`,
  `tied`, `names_missing`, `switched`, `not_switched`, `ended`, `in_use`, `cant_rename`, `no_database`,
  `database`, `unknown_session`, `unknown_collation`, `unknown_charset`,
  `unknown_engine`, `row_format`, `row_count`, `row_too_large`, `internal`.
- **A network of sites** is restored as a whole, from its main site, by whoever
  has `manage_network`. On another site `restore-begin` says where
  (`cm_network_site`). A site made since the backup goes, one deleted since comes
  back, and `gained` counts all sites. What a connection may do is one list for
  the network, its sign-in belongs to one site: whoever gets more rights on any
  site, or over the network, brings no connection along on any of them. A site that
  comes back lets no app in until somebody turns that on there again; so does one
  whose number belongs to another site when it comes back, also in an undo. While a
  restore is open, updates wait and tools are refused on every site.

### Restoring a site that is down

A site that answers with an error, is empty or lost its plugin has no
`restore-begin`. Then the app fills in the constants of `restore.php` itself, and a
person puts it into the WordPress folder, as `wpshq-restore-<32 hex>.php`. That is
where `wp-load.php` is or was; `wp-config.php` can be one folder up. It needs
nothing else there: no WordPress, no `wp-content`, no tables. All of the above
applies, with these differences.

- **The guard** at the top (`if ( ! defined( 'ABSPATH' ) )` with its five lines) is left
  out, or the file answers nobody. Each of the five pieces has to be there exactly once.
- **The constants.** `WPSHQ_RESTORE_SECRET` and `WPSHQ_RESTORE_EXPIRES` as above.
  `WPSHQ_RESTORE_WORK` is only the 32 hex digits: the file finds `wp-content`
  itself. `WPSHQ_RESTORE_HAND` is base64 of JSON: `url`, `https`, `prefix`,
  `users`, `usermeta`, `multisite` and `layout`, all from the backup. No password
  and no secret. A value that isn't what it has to be: `bad_file` to everything.
- **Who.** Also only for requests to the host of `url`, with its port if it names
  one; `www.` is another host. Plain http only if `https` is false and the address
  is local. A wrong secret before `open` can't be counted, so it deletes the file.
- **When it goes.** Nobody can put a new file there unasked, so a restore that is
  switched has 24 hours from then on, whatever `WPSHQ_RESTORE_EXPIRES` says;
  `expires` in `state` tells. After that the rule above holds: it goes if the app
  said that the site is well, and stays otherwise. When the file may not delete itself, `keep` and
  `discard` answer `file_left: true`, and a person has to do it. Until then it
  goes on answering nobody but the app.
- **`open`** comes first, and can be repeated. It makes the working folder, and the
  folders of `layout` that are missing. An undo empties those again, a `discard`
  removes them. It answers `outside` (folders outside the WordPress folder that a
  restore would write to, for a person to confirm), `here` (`wordpress`, `config`:
  whether there are some) and `php`. It refuses with `outside` when a folder is
  neither in the WordPress folder nor in the one around it, or belongs to another
  WordPress; with `other_restore` when another one is switched or half way; with
  `not_writable`.
- **`login`** (`config`: the backup's `wp-config.php` as a piece; `typed`:
  `DB_NAME`, `DB_USER`, `DB_PASSWORD`, `DB_HOST`; both optional) tries the login of
  the `wp-config.php` on the site, of the backup's, and the typed one. For `site`,
  `backup` and `typed` it answers null or `name`, `host`, `user`, `prefix`,
  `opens`, `number` (the server's error) and `tables` (how many of the backup's
  prefix are there). `wp-config.php` is read, never run. Nothing is written down.
- **`use`** (`which`: `site`, `backup` or `typed`, with `config` and `typed` as for
  `login`; `replace`: true for the backup's `wp-config.php` in any case) chooses.
  A typed password is written down nowhere: send `typed` with every request but `settle` and `clear` from
  then on, or the ones that need the database answer `need_login`. `config` in the
  answer says what becomes of `wp-config.php`. `keep`: the one on the site opens
  that database with the backup's prefix, and stays. `backup`: the backup's comes
  in. `changed`: the same with the chosen login, which is written at the switch
  into its place and nowhere else. `elsewhere`: the backup's takes its login from
  somewhere else, or names it twice, and goes in as it is. For all but `keep` the
  plan needs a line for `wp-config.php`, with the backup's file. `switch` checks
  that the site ends up with the one that was decided on (`other_config`,
  `missing_part`), and that it opens the chosen database.
- **`files`** (`root`, `after`, `limit`), **`tables`** (`tables`, `left_out`) and
  **`gained`** (`since`, `last_user`; answers `gained`, `ties` and `people`, each
  null without tables) tell what the backup tools tell.
- **Tables of another prefix** are somebody else's, also those of a fresh WordPress
  in the same place: they are not listed, and stay.
- **Sign-ins.** A site that is down can't say which were still good, and some may be
  of whoever broke in. So after a restore of the database by hand there are none,
  neither from the backup nor from the tables that were there: no session,
  Application Password, connection of an app, allowance or link to sign in, and
  approvals have ended. The app signs in again, also while the restore is open. An
  undo brings the old tables back as they were, but without sessions. A restore of
  files alone changes nothing about sign-ins.
- **Not restored:** a `wp-content` that is itself a link, which isn't in a backup
  either, and the mode of folders outside WordPress that are roots themselves.
- **More errors:** `bad_file`, `outside`, `other_restore`, `need_login`,
  `other_database` (the login of the database that was chosen before is needed, to
  take away what was sent there), `config_unreadable`.

Three meta keys any ability can use:

| Meta | Effect |
|---|---|
| `cm_list_if` | A callback; `tools/list` leaves the tool out when it returns false. Calling it is not affected: that is the permission callback's job |
| `cm_structured_only` | The answer is only in `structuredContent`; `content` is empty, so big data is not sent twice. Refused in a batch |
| `cm_quiet` | The name of a tool. No activity log row when the app itself calls this one within 6 hours of that one. Everybody else's tries are logged |

## Renaming again

`bin/connector-prefix.php` did the rename with PHP's tokenizer: it changes
symbols, callback strings, `class_exists()` names and the hook argument of the
hook functions, and leaves stored names alone. To rename a copy or host code
from the old names:

```sh
php bin/connector-prefix.php apply docs/connector-prefix-map.json <path>...
```

It prints every change. Lines marked `REVIEW` need a look by hand.
