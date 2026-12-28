<?php
/**
 * WP Sites HQ connector: kept copies.
 *
 * The version a plugin or theme had before its last update through the connector, so it can go back without
 * WordPress.org: premium and custom items too. One copy per item, for 14 days.
 *
 * Files: wp-content/wpshq-kept-<32 hex>/{plugins,themes}/<slug> (site option wpshq_kept_dir). A folder, or the file
 * itself for a plugin that is one file. held/<time>-<slug>: old files while an update is being checked.
 * Index: site option wpshq_kept, "plugins/<slug>" => id, file, name, version, at. "id" is what the item is called now,
 * "file" what it was called when it was kept: an update can move a plugin ("hello.php" becomes "hello-dolly/hello.php").
 *
 * @package WPSitesHQ\Connector
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

/**
 * The connected WordPress filesystem, or null when WordPress cannot write files.
 *
 * @return WP_Filesystem_Base|null
 */
function wpshq_kept_fs() {
	global $wp_filesystem;
	require_once ABSPATH . 'wp-admin/includes/file.php';
	if ( $wp_filesystem instanceof WP_Filesystem_Base && ! $wp_filesystem->errors->has_errors() ) {
		return $wp_filesystem;
	}
	return WP_Filesystem() ? $wp_filesystem : null;
}

/**
 * Name of an item's folder in wp-content/plugins or its theme root; of the file for a plugin that is one file.
 *
 * @param string $type plugin or theme.
 * @param string $id   Plugin file or stylesheet.
 * @return string
 */
function wpshq_kept_slug( $type, $id ) {
	return 'plugin' === $type && '.' !== dirname( $id ) ? dirname( $id ) : $id;
}

/**
 * Whether a slug is one plain folder or file name: a path in the index must never lead out of the store.
 * (A theme in a subfolder has a "/" in its stylesheet; WordPress cannot back those up either.)
 *
 * @param string $slug wpshq_kept_slug().
 * @return bool
 */
function wpshq_kept_is_name( $slug ) {
	return '' !== $slug && '.' !== $slug && '..' !== $slug && ! preg_match( '#[/\\\\]#', $slug );
}

/**
 * Where WordPress puts the old files during an update.
 *
 * @param WP_Filesystem_Base $fs   Filesystem.
 * @param string             $type plugin or theme.
 * @return string Path with a trailing slash; the folder exists unless it could not be made.
 */
function wpshq_kept_temp_dir( $fs, $type ) {
	$dir = $fs->wp_content_dir() . 'upgrade-temp-backup/';
	foreach ( array( $dir, $dir . $type . 's/' ) as $path ) {
		if ( ! $fs->is_dir( $path ) ) {
			$fs->mkdir( $path, FS_CHMOD_DIR );
		}
	}
	return $dir . $type . 's/';
}

/**
 * Folder name of the store, '' when there is none (or the stored name is not one this file makes).
 *
 * @return string
 */
function wpshq_kept_dir_name() {
	$name = get_site_option( 'wpshq_kept_dir', '' );
	return is_string( $name ) && preg_match( '/^wpshq-kept-[0-9a-f]{32}$/D', $name ) && ! is_link( WP_CONTENT_DIR . '/' . $name ) ? $name : '';
}

/**
 * The files that keep visitors out of a folder: name => content.
 *
 * @return array<string, string>
 */
function wpshq_kept_guards() {
	return array(
		'index.php'  => "<?php\n// Silence is golden.\n",
		// RedirectMatch too: a kept plugin's own .htaccess can grant access again, but not take a redirect away.
		'.htaccess'  => "<IfModule mod_authz_core.c>\n\tRequire all denied\n</IfModule>\n<IfModule !mod_authz_core.c>\n\tOrder deny,allow\n\tDeny from all\n</IfModule>\n<IfModule mod_alias.c>\n\tRedirectMatch 403 ^\n</IfModule>\n",
		'web.config' => "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<configuration>\n\t<system.webServer>\n\t\t<security>\n\t\t\t<authorization>\n\t\t\t\t<remove users=\"*\" roles=\"\" verbs=\"\" />\n\t\t\t\t<add accessType=\"Deny\" users=\"*\" />\n\t\t\t</authorization>\n\t\t</security>\n\t</system.webServer>\n</configuration>\n",
	);
}

/**
 * Path of the store with a trailing slash, made on demand with the files that keep visitors out.
 *
 * @param WP_Filesystem_Base $fs Filesystem.
 * @return string '' when it cannot be made or closed off.
 */
function wpshq_kept_make_root( $fs ) {
	$name = wpshq_kept_dir_name();
	if ( '' === $name ) {
		// The name is the real protection: nginx reads neither .htaccess nor web.config.
		$name = 'wpshq-kept-' . bin2hex( random_bytes( 16 ) );
		update_site_option( 'wpshq_kept_dir', $name );
	}
	$root = $fs->wp_content_dir() . $name . '/';
	foreach ( array( $root, $root . 'plugins/', $root . 'themes/', $root . 'held/' ) as $dir ) {
		if ( ! $fs->is_dir( $dir ) && ! $fs->mkdir( $dir, FS_CHMOD_DIR ) ) {
			return '';
		}
	}
	foreach ( wpshq_kept_guards() as $file => $content ) {
		if ( ! $fs->exists( $root . $file ) && ! $fs->put_contents( $root . $file, $content, FS_CHMOD_FILE ) ) {
			return '';
		}
	}
	return $root;
}

/**
 * The index of kept copies.
 *
 * @return array[]
 */
function wpshq_kept_index() {
	$index = get_site_option( 'wpshq_kept', array() );
	return is_array( $index ) ? array_filter( $index, 'is_array' ) : array();
}

/**
 * The kept copy of an installed item, or null. Its files are at WP_CONTENT_DIR/<wpshq_kept_dir_name()>/<key>.
 *
 * @param string $type plugin or theme.
 * @param string $id   Plugin file or stylesheet.
 * @return array|null The index entry with its key.
 */
function wpshq_kept_get( $type, $id ) {
	$slug  = wpshq_kept_slug( $type, $id );
	$key   = $type . 's/' . $slug;
	$entry = wpshq_kept_index()[ $key ] ?? null;
	$name  = wpshq_kept_dir_name();
	if ( ! $entry || $id !== $entry['id'] || ! wpshq_kept_is_name( $slug ) || ! wpshq_kept_is_name( wpshq_kept_slug( $type, $entry['file'] ) ) || wpshq_kept_expired( $entry ) || '' === $name || ! file_exists( WP_CONTENT_DIR . '/' . $name . '/' . $key ) ) {
		return null;
	}
	return $entry + array( 'key' => $key );
}

/**
 * Whether a copy is past its 14 days.
 *
 * @param array $entry Index entry.
 * @return bool
 */
function wpshq_kept_expired( $entry ) {
	return ( $entry['at'] ?? 0 ) < time() - 14 * DAY_IN_SECONDS;
}

/**
 * Takes an item out of the index.
 *
 * @param string $key Index key.
 */
function wpshq_kept_forget( $key ) {
	$index = wpshq_kept_index();
	unset( $index[ $key ] );
	update_site_option( 'wpshq_kept', $index );
}

/**
 * Moves the old files out of WordPress' temporary backup while the update is checked: a weekly cron event
 * (wp_delete_temp_updater_backups) empties that folder, also in the middle of an update.
 *
 * @param WP_Filesystem_Base $fs   Filesystem.
 * @param string             $from Their path.
 * @return string Where they are now; $from when they could not be moved.
 */
function wpshq_kept_hold( $fs, $from ) {
	$root = $fs->exists( $from ) ? wpshq_kept_make_root( $fs ) : '';
	if ( '' === $root ) {
		return $from;
	}
	if ( ! wp_next_scheduled( 'wpshq_kept_prune' ) ) {
		wp_schedule_event( time() + DAY_IN_SECONDS, 'daily', 'wpshq_kept_prune' ); // In case this request dies.
	}
	$held = $root . 'held/' . time() . '-' . basename( $from );
	return $fs->move( $from, $held, true ) ? $held : $from;
}

/**
 * Moves the files an update replaced into the store.
 * A rename: no copy time and no extra disk space. When it fails, the update is still fine; there is just no copy.
 *
 * @param WP_Filesystem_Base $fs      Filesystem.
 * @param string             $type    plugin or theme.
 * @param string             $id      What the item is called now.
 * @param string             $file    What it was called before the update.
 * @param string             $name    Its name.
 * @param string             $version The version being kept.
 * @param string             $from    Path of the files.
 * @return bool
 */
function wpshq_kept_keep( $fs, $type, $id, $file, $name, $version, $from ) {
	$slug = wpshq_kept_slug( $type, $id );
	$old  = wpshq_kept_slug( $type, $file );
	// A linked folder is somebody's working copy, not ours to store.
	if ( '' === $version || ! wpshq_kept_is_name( $slug ) || ! wpshq_kept_is_name( $old ) || ! $fs->exists( $from ) || is_link( str_replace( $fs->wp_content_dir(), trailingslashit( WP_CONTENT_DIR ), $from ) ) ) {
		return false;
	}
	$root = wpshq_kept_make_root( $fs );
	$key  = $type . 's/' . $slug;
	// Out of the index before its files go: a copy that is only half deleted must never be put back.
	$index = wpshq_kept_index();
	unset( $index[ $type . 's/' . $old ], $index[ $key ] );
	update_site_option( 'wpshq_kept', $index );
	if ( '' === $root || ( $fs->exists( $root . $key ) && ! wpshq_kept_delete( $fs, $root . $key ) ) ) {
		return false;
	}
	// And in it before the new files come: wpshq_kept_prune() deletes folders it does not know.
	$index[ $key ] = array(
		'id'      => $id,
		'file'    => $file,
		'name'    => $name,
		'version' => $version,
		'at'      => time(),
	);
	update_site_option( 'wpshq_kept', $index );
	// Not move_dir(): it falls back to copying, which fills a full disk and skips a subfolder named like the plugin.
	if ( ! $fs->move( $from, $root . $key ) ) {
		wpshq_kept_forget( $key );
		return false;
	}
	if ( ! wp_next_scheduled( 'wpshq_kept_prune' ) ) {
		wp_schedule_event( time() + DAY_IN_SECONDS, 'daily', 'wpshq_kept_prune' );
	}
	return true;
}

/**
 * Puts the files at $from in place as $in and moves what is installed as $out aside. Only renames, so either it
 * happens completely or nothing changed: deleting first (as restore_temp_backup() does) can stop halfway.
 *
 * @param WP_Filesystem_Base $fs   Filesystem.
 * @param string             $type plugin or theme.
 * @param string             $from Path of the files.
 * @param string             $in   Plugin file or stylesheet they become.
 * @param string             $out  Plugin file or stylesheet installed now.
 * @return string|false Path of the replaced files ('' when nothing was installed); false when nothing changed.
 */
function wpshq_kept_swap( $fs, $type, $from, $in, $out ) {
	$base = $fs->find_folder( 'theme' === $type ? get_theme_root( $out ) : WP_PLUGIN_DIR );
	if ( ! $base || ! $fs->exists( $from ) ) {
		return false;
	}
	$target  = trailingslashit( $base ) . wpshq_kept_slug( $type, $in );
	$current = trailingslashit( $base ) . wpshq_kept_slug( $type, $out );
	$aside   = '';
	if ( $fs->exists( $current ) ) {
		$aside = wpshq_kept_temp_dir( $fs, $type ) . basename( $current ) . '-wpshq-' . bin2hex( random_bytes( 8 ) );
		if ( ! $fs->move( $current, $aside ) ) {
			return false;
		}
	}
	if ( $fs->exists( $target ) || ! $fs->move( $from, $target ) ) {
		if ( '' !== $aside ) {
			$fs->move( $aside, $current );
		}
		return false;
	}
	clearstatcache( true );
	if ( $fs->is_dir( $target ) ) {
		wp_opcache_invalidate_directory( $target );
	} else {
		wp_opcache_invalidate( $target, true );
	}
	return $aside;
}

/**
 * Deletes a file or folder. Links go first: WP_Filesystem follows them and would empty the folder they point to.
 *
 * @param WP_Filesystem_Base $fs   Filesystem.
 * @param string             $path Path.
 * @return bool
 */
function wpshq_kept_delete( $fs, $path ) {
	if ( 'direct' === $fs->method ) {
		if ( is_link( $path ) ) {
			return wp_delete_file( $path );
		}
		if ( is_dir( $path ) && is_readable( $path ) ) {
			$items = new RecursiveIteratorIterator( new RecursiveDirectoryIterator( $path, FilesystemIterator::SKIP_DOTS ), RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD );
			foreach ( iterator_to_array( $items, false ) as $item ) {
				if ( $item->isLink() && ! wp_delete_file( $item->getPathname() ) ) {
					return false;
				}
			}
		}
	}
	return $fs->delete( $path, true );
}

/**
 * Daily (cron wpshq_kept_prune): deletes copies older than 14 days, folders the index does not know, and entries
 * whose folder is gone.
 */
function wpshq_kept_prune() {
	$fs   = wpshq_kept_fs();
	$name = wpshq_kept_dir_name();
	if ( ! $fs ) {
		return;
	}
	$root  = $fs->wp_content_dir() . $name . '/';
	$found = array();
	foreach ( '' === $name ? array() : array( 'plugins', 'themes' ) as $dir ) {
		$list = $fs->dirlist( $root . $dir );
		foreach ( array_keys( $list ? $list : array() ) as $slug ) {
			$found[ $dir . '/' . $slug ] = true;
		}
	}
	// Read after the folders: a copy being kept right now is in the index before its folder exists.
	$index = wpshq_kept_index();
	foreach ( $index as $key => $entry ) {
		if ( wpshq_kept_expired( $entry ) || ( ! isset( $found[ $key ] ) && ( $entry['at'] ?? 0 ) < time() - HOUR_IN_SECONDS ) ) {
			unset( $index[ $key ] );
		}
	}
	update_site_option( 'wpshq_kept', $index );
	// Held files of a request that died; a running check is minutes old at most.
	$held = '' === $name ? array() : $fs->dirlist( $root . 'held' );
	foreach ( array_keys( $held ? $held : array() ) as $file ) {
		$found[ 'held/' . $file ] = true;
		if ( (int) $file > time() - HOUR_IN_SECONDS ) {
			$index[ 'held/' . $file ] = true; // Not saved: only spared below.
		}
	}
	$left = 0;
	foreach ( array_keys( array_diff_key( $found, $index ) ) as $key ) {
		$left += wpshq_kept_delete( $fs, $root . $key ) ? 0 : 1;
	}
	if ( ! $index && ! $left ) {
		wp_clear_scheduled_hook( 'wpshq_kept_prune' );
	}
}

/**
 * Deletes the store and its options (uninstall.php; the event is cleared there per site).
 */
function wpshq_kept_uninstall() {
	$fs   = wpshq_kept_fs();
	$name = wpshq_kept_dir_name();
	if ( $fs && '' !== $name && $fs->exists( $fs->wp_content_dir() . $name ) ) {
		wpshq_kept_delete( $fs, $fs->wp_content_dir() . $name );
	}
	delete_site_option( 'wpshq_kept' );
	delete_site_option( 'wpshq_kept_dir' );
}
