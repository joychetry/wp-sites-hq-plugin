# Changelog

All notable changes to the WP Sites HQ plugin. Versions follow semver. The
connector library in `connector/` has its own version, named in each entry.

## Unreleased

- Connector 1.2.0: the site can hand its files and database to the WP Sites HQ
  app for a backup, a few megabytes at a time. Nothing is packed or stored on
  the server, and reading changes nothing on the site.
- Only the WP Sites HQ app can do this, signed in by an administrator (on a
  network: a network administrator, from the main site). AI apps, other
  connections and Application Passwords are refused and don't see these tools.
  Each backup is one line in the activity log, and so is reading without
  starting one first.
- Caches, logs, other plugins' backups, a second WordPress in a subfolder and
  the sign-ins of connected apps are left out. Whatever is left out is named
  with the reason: also uploads kept outside WordPress, tables that aren't this
  site's, stored procedures, and folders that can't be opened.
- The WP Sites HQ app can restore a backup. Everything is sent and checked
  beside the running site first. Then visitors see a maintenance page for a
  moment while files and tables are switched, and for 24 hours the restore can be
  undone. A restore that is cut off at any moment can be finished or put back.
- After a restore, and after undoing one, the site shows and does what the
  database says at once, also when it has an object cache such as Redis: old
  settings, plugins and people who were removed don't come back from there. The
  cache is cleared before the site opens again, and once more some minutes later.
  If that can't be done, the app says so. Pages kept in `wp-content/cache` go too.
- What SQLite Object Cache keeps is left out of backups, like other caches.
- File types and folders you leave out in the WP Sites HQ app, at first `.zip`
  files, aren't read for a backup, and a restore leaves them on the site.
- A restore is only kept by itself when the app found the site well after it.
  Otherwise it stays open until a person decides, and what was there before stays
  on the site and takes room.
- A restore opens the site through one file with a random name that only answers
  the app, over https. It closes itself after 20 wrong tries and deletes itself
  when the restore ends. AI apps can't start or see one, and can't change the
  site until it is kept or undone. Automatic updates wait for that long too.
- After a restore of the database, and after undoing one, everybody signs in
  again, with the passwords of the backup. Application Passwords that were
  revoked since the backup stay revoked.
- Files that PHP and the web server read on every request, such as `.user.ini`
  and `.htaccess`, change last in a restore, and what they name is never missing.
- If another program's tables point into the site's, or its tables have
  triggers, only the files can be restored. The app names them first.
- After a restore, apps you disconnected since the backup stay disconnected, and
  the ones you use stay connected without gaining rights.
- A site that shows an error, is empty or lost this plugin can be restored too:
  the WP Sites HQ app makes one file, and you put it into the WordPress folder. It
  works with nothing else there, also into another database, whose password is
  written only into the site's own `wp-config.php`. Tables of another WordPress in
  the same database are left alone.
- After such a restore of the database nobody and no app is signed in: nobody can
  say which sign-ins of a site that was down were still good. Connect your apps
  again.
- A network of sites is restored as a whole, from its main site, and so are its
  administrators, connected apps and sites that were added or deleted since the
  backup.
- Fixed: a backup from before a site had connected apps could not be restored.
- Fixed: on a site that keeps its users in another database, a restore of the
  database stopped half way.
- Sites that keep their data in SQLite instead of MySQL or MariaDB can't be
  backed up this way, and are told so.
- Fixed: connecting WP Sites HQ or an AI app works on a site where another plugin
  sends everybody to one page after the login. The login now goes on to the page
  that asks whether to connect. Logins for anything else go where that plugin
  says.
- Connector 1.1.0: safer updates. When WP Sites HQ updates a plugin or theme in
  safe mode, it now also loads the pages you choose, such as your shop or
  contact page, and the part of WordPress other apps talk to. If the update
  breaks one of them, the old version goes straight back. Themes have this
  check too. A page that was already broken before the update is left out and
  named in the result.
- The previous version of a plugin or theme is kept for 14 days after an update
  made through WP Sites HQ, so you can go back to it later, premium plugins
  included. Only the latest previous version is kept, in a folder visitors
  cannot open, and it is deleted with the plugin. If there is no room for the
  copy, the update still finishes and the result says no copy was kept.
- AI apps can list a WordPress.org plugin's versions and go back to one of them
  without Classic Monks Pro. With Classic Monks Pro active, its own rollback is
  used.
- An update can be tied to one version: if a different one is on offer by then,
  nothing is changed.
- Fixed: an update that fails for a plugin made of a single file can no longer
  put the other plugins on the site at risk.

## 0.4.2 - 2026-12-27

- Security fix, connector 1.0.8. Everyone who connects AI apps should update,
  and update the WP Sites HQ app to 0.7.2 too. On some sites an AI app could
  make a change without the approval a person has to give. It takes another
  plugin that offers its own tools to AI apps, and an administrator who allowed
  that plugin for the app's connection, which is off by default.
- While another plugin's tool runs, and for whatever it leaves for later in the
  same request, the WP Sites HQ app's own sign-in no longer skips approval, and
  tools reserved for the app are refused. A change waits for approval in
  wp-admin and runs once after it. What the app asks for itself, connections
  marked "skip approvals" and the tools of Classic Monks Pro work as before.
- The MCP endpoint answers one message per HTTP request. A JSON-RPC batch still
  counts as one message.

## 0.4.1 - 2026-12-23

- Connector 1.0.7: a plugin or theme whose own updater keeps offering the
  version that is already installed (seen with Admin and Site Enhancements Pro)
  is no longer reported as an update, so WP Sites HQ stops listing
  "9.5.3 -> 9.5.3" after the update ran. The update tools also refuse such
  offers instead of reinstalling the same version or downgrading. Reported by
  kwsim539 (wp-sites-hq#48).
- WordPress 7.2: the undo permission check and approvals pass input through
  `WP_Ability::prepare_input()` before `check_permissions()`, the way 7.2
  expects (falls back to `normalize_input()` on
  7.1) (#25).

## 0.4.0 - 2026-12-10

- Connector 1.0.4: deactivating the last plugin that runs the connector no
  longer deletes every connection, and the Plugins screen no longer warns about
  it. MCP passwords are parked where WordPress cannot use them and come back
  when the plugin is activated again within 30 days, with their settings and
  OAuth sign-ins. If someone's WordPress password was changed in the meantime,
  their connections do not come back and their apps are signed out. Deleting
  the plugin still removes them.
- Connector 1.0.5: MCP passwords are now also parked when every plugin that
  runs the connector is deactivated at once, for example with the Plugins
  screen's bulk action or `wp plugin deactivate` with several plugins. Before,
  they kept working as ordinary Application Passwords on every REST route.
- Connector 1.0.6: staging sites behind a folder password (HTTP Basic Auth set
  up at the host) now work with the WP Sites HQ app. Enter the folder username
  and password in the app when you add the site. Thanks to Medeon-68 for
  reporting it (GitHub issue #38).
- The Plugins screen shows a Settings link next to Deactivate, so people who
  just installed the plugin can find Settings > WP Sites HQ. It shows only to
  users who can open that screen.
- Settings > WP Sites HQ always shows the "Allow WP Sites HQ to connect"
  switch, even when Classic Monks or Classic Monks Pro runs the connection.
  Before, the switch was hidden on those sites, so the app could not add them.
  Reported by Ken Sim.
- Connector: approving, re-running and undoing an AI action works on WordPress
  7.2. The permission check now gets the validated input WordPress 7.2 expects
  (`prepare_input()`), and still uses `normalize_input()` on 7.1.

## 0.3.1 - 2026-11-26

Connection fix for hosts that block `/.well-known/`. Reported by Mike Murphy
(Mike080453) and in joychetry/wp-sites-hq#30.

- Connector 1.0.3: sites on hosts that block `/.well-known/` (many LiteSpeed,
  Hostinger and nginx setups refuse any dot-folder before WordPress runs) can
  now connect to the WP Sites HQ app. The OAuth discovery documents are also
  served as normal REST routes, `/wp-json/classic-monks/v1/oauth/protected-resource`
  and `/wp-json/classic-monks/v1/oauth/server-metadata` (or
  `?rest_route=/classic-monks/v1/oauth/...` with plain permalinks). The
  `/.well-known/` URLs keep working for standard MCP clients. Reported in
  joychetry/wp-sites-hq#25 and #30.

## 0.3.0 - 2026-11-21

Sign-in fixes for the WP Sites HQ app. Reported by Medeon-68, Miran Zgec,
Manny Contales and William Hoffmann.

- Connector 1.0.2: sign-in no longer fails with "The authorization code is
  invalid, expired or already used" on sites whose object cache loses or does
  not share transients between wp-admin and the REST API. Authorization codes
  now live in the connector's own token table and are redeemed once with a
  single database update.
- Connector 1.0.1: the MCP OAuth server now has its own issuer,
  `{home}/classic-monks/v1`, and answers discovery only on exact paths built
  from that issuer and the MCP endpoint URL. Another OAuth server on the same
  site (such as Novamira, whose issuer is the home URL) no longer hijacks
  sign-in. Server metadata is served on the RFC 8414 and OIDC insert forms
  and on the `{issuer}/.well-known/...` append forms. The 401 challenge always
  points at the resource-specific protected-resource URL, including on
  subfolder installs. Existing grants and tokens keep working. Bundle 1.0.1
  so the fixed copy wins over older ones.
- Connector 1.0.0, the first public version of the shared connector library.
  Every name uses the WP Sites HQ prefix: functions and hooks `wpshq_*`,
  classes and constants `WPSHQ_*`, the loader `wpshq_connector_register()`
  (and `_copies`, `_pick`, `_boot`, `_other_hosts`, `_uninstall`),
  `WPSHQ_Connector`, `WPSHQ_Connector_UI`, `WPSHQ_CONNECTOR_VERSION` and
  `WPSHQ_CONNECTOR_DIR`. The host API is the hooks `wpshq_register_abilities`,
  `wpshq_load_abilities`, `wpshq_toolsets`, `wpshq_hq_status` and the rest, plus
  `wpshq_media_replaced` and `wpshq_svg_sanitizer`. Every plugin that bundles
  the connector on a site must bundle 1.0.0 or later. Earlier development
  builds (0.x to 3.0.0) used other names and are not supported.
- The login link page prints its auto-submit script with
  `wp_print_inline_script_tag()`, so Content Security Policy plugins can add
  their nonce.
- The plugin's own names are WP Sites HQ throughout: namespace `WPSitesHQ`,
  constants `WPSHQ_VERSION`, `WPSHQ_FILE`, `WPSHQ_DIR` and `WPSHQ_URL`, the
  option `wpshq_settings`, the update cache `wpshq_release`, the REST
  namespace `wp-sites-hq/v1`, the settings page `options-general.php?page=wp-sites-hq`,
  the ability category `wp-sites-hq`, script, style and CSS names
  `wp-sites-hq-*` and the `window.wpshqAdmin` object. Settings saved under the
  old option are not carried over.
- Releases carry only `wp-sites-hq.zip` and its SHA-256: the 0.1.4 bridge zip
  is no longer attached.

## 0.2.1 - 2026-11-02

- Connector 1.2.1: dates from the read tools (posts, pages, users, comments,
  media) now use the standard RFC 3339 format, so strict AI clients no longer
  reject them.

## 0.2.0 - 2026-10-31

Renamed WP Sites HQ; one click moves the plugin folder.

- The plugin is WP Sites HQ, in folder `wp-sites-hq` with main file
  `wp-sites-hq.php` and text domain `wp-sites-hq`. Settings, connections and
  every stored name stay as they were.
- Sites on 0.1.x under the old name: the update installs the 0.1.4 bridge (it
  reads 0.1.4, although the Updates screen says 0.2.0). Its "Move this site"
  button installs WP Sites HQ, activates it and deactivates the old plugin. Then
  delete the old plugin. To move by hand, activate WP Sites HQ before deleting
  the old plugin, or the site's connections are removed.
- Connector 1.2.0: every visible string says WP Sites HQ. Grants named
  with the old name (and its AI agents grant) are renamed once to
  "WP Sites HQ" and "WP Sites HQ (AI agents)". Activity rows keep their names.
- With both folders active, deactivating either one keeps connections.
- Updates come from `joychetry/wp-sites-hq-plugin`, asset `wp-sites-hq.zip`.
  Each release also carries the bridge zip for 0.1.x sites.

## 0.1.3 - 2026-10-29

- No PHP warnings when WordPress loads the plugin twice, for example right
  after an update.

## 0.1.2 - 2026-10-29

- Updates: Check again now looks past the cached answer and asks GitHub again.
- Updates: the version that is already installed is no longer offered as an
  update.
- Updates: release notes no longer break off in the middle of a sentence.
- Consent page: the buttons are styled, the 'name not verified' label is
  readable, and the card intros have room around them.

## 0.1.1 - 2026-10-29

- Connector 1.1.1. MCP credentials can no longer post unfiltered HTML, even for
  administrators, so content an agent writes cannot carry script that approves
  its own requests.
- Connector 1.1.1. Revoking the last connection of an agent account the host
  plugin created deletes that account and gives its content to the
  administrator revoking it. Connection rows say so beforehand (`agent_user`).
- Tests: the pending-approval count no longer fails when a request left over
  from an earlier suite expires during the test.

## 0.1.0 - 2026-10-29

First release: the site connector for the app.

- Connector 1.1.0, shared with Classic Monks and Classic Monks Pro. Each plugin
  registers its bundled copy and the highest version runs, so any mix of the
  three gives one connector. It keeps the existing tables and option names, so
  connections survive adding, removing or switching plugins.
- OAuth 2.1 sign-in with PKCE and a consent page per app: tool groups, access
  level, and an administrator's "this is my app" (operator) flag.
- MCP endpoint for the app and for AI agents, with their own connection.
- Approvals: changes that delete or replace something wait in wp-admin unless
  the app is the operator's.
- Activity log with Undo, login links, and tools for plugins, themes, core and
  translation updates, posts and pages, media (upload, import, replace and
  restore), ACF fields, terms, users, comments, revisions, checksums, error log
  and site snapshots.
- The settings screen: allow the app to connect, connected apps with their
  permissions, Waiting for your approval, and Activity. Built with React and
  DataViews, loaded on that screen only.
- Filters and abilities for a host plugin's own UI: tool groups, hints, status
  and permissions.
- Updates from the latest GitHub release, installed only when the zip's SHA-256
  matches the published checksum. `bin/build-zip.sh --wporg` leaves the updater
  out for a future WordPress.org build.
- Uninstall removes the plugin's settings, and the connector's data only when no
  other plugin still needs it. Deactivating the last copy revokes every
  connection.
- Requires WordPress 7.1 and PHP 8.1. Zero runtime dependencies.
- Built on [wp-plugin-starter](https://github.com/joychetry/wp-plugin-starter)
  0.1.0.
