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
- **`readonly` stays false,** although they only read: WP Sites HQ 0.7.0 runs
  tools a site marks read-only with its own sign-in when an AI agent asks.
- **Nothing is written.** No archive, temporary file, transient or option.
  `backup-start` is one row in the activity log, the other three none.
- **Limits.** `limits.chunk` is the most bytes (before compression) one answer
  holds: 4 MB, or an eighth of the free memory, at least 64 KB. A request stops
  taking on work after half of `max_execution_time`, at most 20 seconds. What
  did not fit is missing from the answer or shorter than asked: ask again.
- **Files.** Paths are relative to a root from `backup-start`. A file is read
  only if its real path is exactly root + path, checked again once it is open.
  Names that are not UTF-8 travel as `b64:<base64>`. Links are named in
  `problems` and never followed. `wpshq_backup_left_out()` is the one place
  that decides what is left out, for the list and for reading.
- **Rows.** SQL, one `INSERT` per line, to be loaded in a session set up as
  `database.session` says. One answer is one read-only snapshot; two answers are
  two moments. Pages follow the primary key or a unique key without NULL;
  tables without one are counted through (`o:<n>`), which gets slower with
  size and can miss or repeat rows that move meanwhile.
- **Errors in a part.** Files: `not_allowed`, `missing`, `unreadable`. Tables:
  `not_allowed`, `missing`, `changed`, `unreadable`, `bad_position`,
  `row_too_large`. They never stop the rest of the answer.
- **Needs** `$wpdb->dbh` to be `mysqli` on MySQL or MariaDB.

Three meta keys any ability can use:

| Meta | Effect |
|---|---|
| `cm_list_if` | A callback; `tools/list` leaves the tool out when it returns false. Calling it is not affected: that is the permission callback's job |
| `cm_structured_only` | The answer is only in `structuredContent`; `content` is empty, so big data is not sent twice |
| `cm_quiet` | No activity log row when the app itself calls it. Everybody else's tries are logged |

## Renaming again

`bin/connector-prefix.php` did the rename with PHP's tokenizer: it changes
symbols, callback strings, `class_exists()` names and the hook argument of the
hook functions, and leaves stored names alone. To rename a copy or host code
from the old names:

```sh
php bin/connector-prefix.php apply docs/connector-prefix-map.json <path>...
```

It prints every change. Lines marked `REVIEW` need a look by hand.
