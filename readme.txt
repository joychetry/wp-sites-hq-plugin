=== WP Sites HQ ===
Contributors: goodmonks
Tags: site management, remote management, updates, mcp, oauth
Requires at least: 7.1
Tested up to: 7.2
Requires PHP: 8.1
Stable tag: 0.4.2
License: GPL-2.0-or-later
License URI: https://www.gnu.org/licenses/gpl-2.0.html

Connects this site to the WP Sites HQ app, so you can manage it with your other WordPress sites from one place.

== Description ==

WP Sites HQ is a free desktop app for managing many WordPress sites from one place. This plugin is the site connector: install it, add the site in the app, and approve the connection in wp-admin. The app can then check and run updates, manage plugins and themes, posts, pages, media, users and comments, and show you what changed.

* Each app signs in with OAuth 2.1 (PKCE) as a WordPress user who approved it on a consent screen, and can only do what that user can do.
* You choose which tool groups each app gets. Changes that delete or replace something wait for your approval in wp-admin, unless an administrator marked the app as their own.
* Every change is logged on the WP Sites HQ screen. Many changes have an Undo there, and you can revoke any app.
* AI agents can use the same tools through the site's MCP endpoint, with their own connection and the same approvals.
* Classic Monks and Classic Monks Pro include the same connector. With any mix of them installed, only one connector runs and existing connections keep working.

== Installation ==

1. Download `wp-sites-hq.zip` from the latest release at https://github.com/joychetry/wp-sites-hq-plugin/releases.
2. In wp-admin, go to Plugins > Add New Plugin > Upload Plugin, choose the zip and activate it.
3. Open Settings > WP Sites HQ and turn on Allow WP Sites HQ to connect.
4. In the WP Sites HQ app, add the site and approve the connection when wp-admin asks.

== Frequently Asked Questions ==

= Does it need the WP Sites HQ app? =

Yes. The plugin has no features of its own beyond the connection: it lets the app (and AI agents you allow) manage the site.

= Which WordPress and PHP versions does it need? =

WordPress 7.1 or newer and PHP 8.1 or newer. The connector relies on the Abilities API that WordPress 7.1 brings.

= Can I use it with Classic Monks or Classic Monks Pro? =

Yes. All three bundle the same connector. Whichever copy is newest runs and the others stay asleep, so the site never runs two connectors, and connections survive adding, removing or switching plugins.

= What can a connected app do? =

Only what the WordPress user who approved it can do, and only in the tool groups you ticked on the consent screen. Deleting or replacing something waits for your approval unless an administrator marked the app as their own.

= How do I disconnect an app? =

Open Settings > WP Sites HQ and revoke it under Connected apps. Turning off Allow WP Sites HQ to connect stops every connection at once.

= What happens when I deactivate or delete the plugin? =

While it is deactivated no connection works, unless Classic Monks or Classic Monks Pro is still active and keeps the connector running. Activate it again within 30 days and every connection is back. A user whose WordPress password was changed in the meantime has to connect their apps again, and so does everyone after 30 days. Deleting it removes its settings, and removes the connector's data only when no other plugin still needs it.

= My staging site has a folder password =

When you add the site in the WP Sites HQ app, enter the folder username and password too. The app sends them to your host on every request, and signs in to WordPress separately. This needs an up-to-date WP Sites HQ plugin on the site.

= How does it update? =

From the GitHub releases of this plugin, like any other plugin update in wp-admin. The update is installed only when the zip's SHA-256 matches the checksum published with the release.

== External services ==

This plugin checks GitHub for updates. It sends nothing else anywhere on its own.

* What: a request to the GitHub API (api.github.com) for the latest release of joychetry/wp-sites-hq-plugin, and, when you update, the download of the release zip and its SHA-256 checksum from github.com.
* When: during WordPress's regular plugin update checks, at most once every 12 hours, and when you install an update.
* What is sent: a standard HTTP request. WordPress adds your site's address to the User-Agent header of every request it makes. No other site data is sent.
* GitHub's terms: https://docs.github.com/en/site-policy/github-terms/github-terms-of-service
* GitHub's privacy statement: https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement

Other requests happen only when a connected app or you ask for them, and only to the address that task needs: verifying a plugin's files fetches its checksums from downloads.wordpress.org, importing an image fetches the image link the app gives, an app signing in has its client details read from its own address, and health checks load this site's own pages. Plugin, theme and core installs and updates go through WordPress itself.

== Changelog ==

= 0.4.2 - 2026-12-27 =
* Security fix. If you connect AI apps to this site, please update, and update the WP Sites HQ app to 0.7.2 too. On some sites an AI app could make a change without the approval you have to give. It takes another plugin that offers its own tools to AI apps, and an administrator who allowed that plugin for the app's connection, which is off unless somebody turned it on. Now a change that another plugin's tool makes through this connector waits for your approval, also when the request came through the WP Sites HQ app. What you do in the app yourself works as before.

= 0.4.1 - 2026-12-23 =
* Updates no longer show a plugin or theme as waiting when its own updater keeps offering the version you already have (seen with Admin and Site Enhancements Pro, which kept showing "9.5.3 to 9.5.3" after the update ran). Only a newer version counts as an update now, and the update tools refuse a same or older version instead of reinstalling or going back a version. Thanks to kwsim539 for reporting it.
* WordPress 7.2 support: undoing a change from the activity log and approving a waiting change now check the request the way WordPress 7.2 expects. WordPress 7.1 works as before.

= 0.4.0 - 2026-12-10 =
* Staging sites behind a folder password (the username and password prompt your host shows before the site opens) now work with the WP Sites HQ app. Enter the folder username and password in the app when you add the site. Thanks to Medeon-68 for asking.
* Deactivating the plugin no longer deletes your AI and WP Sites HQ connections, and the warning about it on the Plugins screen is gone. While the plugin is off, no connection works. They come back when you turn it on again within 30 days, unless that user's password was changed in the meantime. Deleting the plugin still removes them.
* Security: when this plugin and Classic Monks were turned off together in one bulk action, AI connection passwords kept working across the whole site API. Now they stop working until one of them is turned on again.
* Settings > WP Sites HQ always shows the "Allow WP Sites HQ to connect" switch, even on sites where Classic Monks or Classic Monks Pro runs the connection. Before, the switch was hidden there, so the app could not add those sites. If the app said "This site has no WP Sites HQ connection", turn this switch on and add the site again. Thanks to Ken Sim for reporting it.
* The Plugins screen shows a Settings link next to Deactivate.
* Tested with WordPress 7.2.

* Settings > WP Sites HQ always shows the "Allow WP Sites HQ to connect" switch, even on sites where Classic Monks or Classic Monks Pro runs the connection. Before, the switch was hidden there, so the app could not add those sites. If the app said "This site has no WP Sites HQ connection", turn this switch on and add the site again.
* The Plugins screen shows a Settings link next to Deactivate.
* Tested with WordPress 7.2.

= 0.3.1 - 2026-11-26 =
* Connecting the WP Sites HQ app works on hosts that block /.well-known/ addresses (many LiteSpeed, Hostinger and nginx setups). Before, the app said "This site has no WP Sites HQ connection" even with the plugin installed and on.

= 0.3.0 - 2026-11-21 =
* Connecting the WP Sites HQ app works on sites that also run Novamira. Before, Novamira's sign-in page opened and the app failed with "Missing Mcp-Session-Id header".
* Connecting no longer fails with "The authorization code is invalid, expired or already used" on sites whose caching plugin loses data between wp-admin and the REST API.
* The plugin's internal names are WP Sites HQ throughout. Settings saved by older versions are not carried over, so check Settings > WP Sites HQ after updating.
* The login link page works with Content Security Policy plugins.

= 0.2.1 - 2026-11-02 =
* Connector 1.2.1: dates from the read tools (posts, pages, users, comments, media) now use the standard RFC 3339 format, so strict AI clients no longer reject them.

= 0.2.0 - 2026-10-31 =
* Renamed WP Sites HQ, in folder wp-sites-hq.
* Connector 1.2.0: WP Sites HQ in every visible string; the app's old grants show the new name.

= 0.1.3 - 2026-10-29 =
* No PHP warnings when WordPress loads the plugin twice, for example right after an update.

= 0.1.2 - 2026-10-29 =
* Updates: Check again now looks past the cached answer and asks GitHub again.
* Updates: the version that is already installed is no longer offered as an update.
* Updates: release notes no longer break off in the middle of a sentence.
* Consent page: the buttons are styled, the 'name not verified' label is readable, and the card intros have room around them.

= 0.1.1 =
* Connector 1.1.1: MCP credentials can no longer post unfiltered HTML.
* Connector 1.1.1: an agent account is removed when its last connection is revoked, and its content goes to the administrator who revoked it.

= 0.1.0 =
* First release: the WP Sites HQ site connector (connector 1.1.0) with OAuth 2.1 sign-in, the MCP endpoint, approvals, the activity log with Undo, login links, and tools for plugins, themes, updates, content, media, custom fields, users, comments and site snapshots.
* Settings > WP Sites HQ: connected apps and their permissions, changes waiting for approval, and activity.
* Its own consent page for apps signing in.
* Updates from GitHub releases, installed only when the SHA-256 checksum matches.
* Runs alongside Classic Monks and Classic Monks Pro: one connector runs, connections are kept.
