<?php
/**
 * WP Sites HQ connector: a site's files, for a backup (abilities.php decides who may ask).
 *
 * A path is relative to a named root. A file is read only when its real path is exactly root + path: that one rule
 * refuses links, "..", doubled slashes and everything outside the root. The same rules decide what is listed and read.
 *
 * @package WPSitesHQ\Connector
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

// The rules for a path are the same for reading here and for writing there.
require_once __DIR__ . '/restore.php';

// phpcs:disable WordPress.WP.AlternativeFunctions -- WP_Filesystem reads whole files only and may use FTP; this reads ranges and never writes
// phpcs:disable WordPress.PHP.NoSilencedErrors -- a file can vanish or be unreadable at any moment; every result is checked

/**
 * The uploads folder when wp-config.php moved it, or null.
 *
 * @return string|null
 */
function wpshq_backup_configured_uploads() {
	// @phpstan-ignore phpstanWP.wpConstant.fetch (wp_upload_dir() can't tell who chose the folder, and that is the question)
	return defined( 'UPLOADS' ) ? ABSPATH . UPLOADS : null;
}

/**
 * The folders of this site, real paths: the WordPress folder, and what wp-config.php places outside it. Never what only
 * the database or a plugin says (the upload_path option): that could be any folder of the server. wpshq_backup_elsewhere()
 * names those. "config" stands for the wp-config.php one folder up and for nothing else there.
 *
 * @return array<string, string>
 */
function wpshq_backup_roots() {
	static $roots = null;
	if ( null === $roots ) {
		clearstatcache( true );
		$roots   = array();
		$dirs    = array(
			'wordpress'  => ABSPATH,
			'content'    => WP_CONTENT_DIR,
			'plugins'    => WP_PLUGIN_DIR,
			'mu-plugins' => WPMU_PLUGIN_DIR,
		);
		$uploads = wpshq_backup_configured_uploads();
		if ( null !== $uploads ) {
			$dirs['uploads'] = $uploads;
		}
		foreach ( $dirs as $id => $dir ) {
			$real = wpshq_backup_real( $dir );
			if ( null === $real || ! is_dir( $real . '/' ) ) {
				continue;
			}
			$roots[ $id ] = $real;
		}
		$roots = wpshq_backup_outer( $roots );
		// The same test as wp-load.php.
		$up = dirname( ABSPATH );
		if ( ! file_exists( ABSPATH . 'wp-config.php' ) && file_exists( $up . '/wp-config.php' ) && ! file_exists( $up . '/wp-settings.php' ) ) {
			$roots['config'] = (string) wpshq_backup_real( $up );
		}
	}
	return $roots;
}

/**
 * Folders with a fixed place that a backup leaves out, real path => why; and the ones WordPress itself uses.
 *
 * @return array{left_out: array<string, string>, own: string[], content: string, uploads: string}
 */
function wpshq_backup_places() {
	static $places = null;
	if ( null === $places ) {
		$site    = (string) wpshq_backup_real( ABSPATH );
		$content = (string) wpshq_backup_real( WP_CONTENT_DIR );
		$uploads = (string) wpshq_backup_real( wpshq_backup_configured_uploads() ?? WP_CONTENT_DIR . '/uploads' );
		$own     = array( $content, $uploads );
		foreach ( array( ABSPATH . 'wp-admin', ABSPATH . 'wp-includes', WP_PLUGIN_DIR, WPMU_PLUGIN_DIR, get_theme_root() ) as $dir ) {
			$own[] = (string) wpshq_backup_real( $dir );
		}
		$places = wpshq_backup_make_places( $site, $content, $uploads, (string) wpshq_backup_real( WP_PLUGIN_DIR ), $own );
	}
	return $places;
}

/**
 * What a backup has to know to be put back where nothing answers any more: the site's address, its users' tables, and where
 * each folder is, seen from the WordPress folder ("wp-content", "../app", "" for itself). A place that no backup holds
 * is null.
 *
 * @return array{address: string, users: string, usermeta: string, folders: array<string, string|null>}
 */
function wpshq_backup_layout() {
	global $wpdb;
	$roots   = wpshq_backup_roots();
	$places  = wpshq_backup_places();
	$folders = array( 'wordpress' => '' );
	foreach ( array(
		'content'    => $places['content'],
		'uploads'    => $places['uploads'],
		'plugins'    => wpshq_backup_real( WP_PLUGIN_DIR ),
		'mu-plugins' => wpshq_backup_real( WPMU_PLUGIN_DIR ),
		'themes'     => wpshq_backup_real( get_theme_root() ),
	) as $id => $dir ) {
		$folders[ $id ] = $dir && wpshq_backup_in_roots( $dir ) ? wpshq_backup_from( $roots['wordpress'], $dir ) : null;
	}
	return array(
		'address'  => site_url(),
		'users'    => $wpdb->users,
		'usermeta' => $wpdb->usermeta,
		'folders'  => $folders + array( 'config' => isset( $roots['config'] ) ? wpshq_backup_from( $roots['wordpress'], $roots['config'] ) : '' ),
	);
}

/**
 * Lists a root, see wpshq_backup_list_in().
 *
 * @param string $root  Root id.
 * @param mixed  $after "next" of the page before.
 * @param int    $limit Entries per page.
 * @return array|WP_Error
 */
function wpshq_backup_list( $root, $after, $limit ) {
	$page = wpshq_backup_list_in( wpshq_backup_roots(), wpshq_backup_places(), wpshq_backup_limits()['deadline'], $root, $after, $limit );
	return $page ?? new WP_Error( 'cm_backup_path', __( 'That folder is not part of this site\'s backup.', 'wp-sites-hq' ), array( 'status' => 400 ) );
}

/**
 * Left-out folders and files people should know of before the first backup: those with a fixed place, and what is
 * directly in the main folders. The list names the ones further down as it finds them.
 *
 * @return array[]
 */
function wpshq_backup_left_out_files() {
	$places = wpshq_backup_places();
	$roots  = wpshq_backup_roots();
	unset( $roots['config'] );
	$found = array_filter( $places['left_out'], 'is_dir', ARRAY_FILTER_USE_KEY );
	foreach ( array_unique( array_merge( array_values( $roots ), array( $places['content'], $places['uploads'] ) ) ) as $dir ) {
		// The uploads folder can be a link to somewhere else.
		$names = wpshq_backup_in_roots( $dir ) ? wpshq_backup_names( $dir, null, 2000 ) : null;
		foreach ( $names ? $names : array() as $name ) {
			$kind = wpshq_backup_kind( @lstat( $dir . '/' . $name ) );
			$why  = 'dir' === $kind || 'file' === $kind ? wpshq_backup_left_out( $dir . '/' . $name, 'dir' === $kind, $places ) : '';
			if ( '' !== $why ) {
				$found[ $dir . '/' . $name ] = $why;
			}
		}
	}
	$out = array();
	foreach ( $found as $full => $why ) {
		foreach ( $roots as $id => $root ) {
			if ( wpshq_backup_inside( $full, $root ) ) {
				$out[] = array(
					'what' => is_dir( $full ) ? 'folder' : 'file',
					'root' => $id,
					'path' => wpshq_backup_path_out( wpshq_backup_hide( substr( $full, strlen( $root ) + 1 ), $why ) ),
					'why'  => $why,
				);
				break;
			}
		}
	}
	return $out;
}

/**
 * Whether a folder or file is part of this site's folders. The one that only holds wp-config.php does not count.
 *
 * @param string $real From wpshq_backup_real().
 * @return bool
 */
function wpshq_backup_in_roots( $real ) {
	foreach ( wpshq_backup_roots() as $id => $root ) {
		if ( 'config' !== $id && wpshq_backup_inside( $real, $root ) ) {
			return true;
		}
	}
	return false;
}

/**
 * What the site uses but a backup does not hold because it is outside its folders or not there: uploads and themes placed
 * by the database or a plugin, and the front files of a WordPress that lives in a folder of its own. Named, never opened.
 *
 * @param string[] $uploads The upload_path options of a network's other sites.
 * @return array[] Entries of left_out.
 */
function wpshq_backup_elsewhere( $uploads ) {
	$paths = array( wp_upload_dir( null, false )['basedir'] => 'folder' );
	foreach ( (array) ( $GLOBALS['wp_theme_directories'] ?? array() ) as $dir ) {
		$paths[ $dir ] = 'folder';
	}
	foreach ( $uploads as $dir ) {
		$paths[ path_join( ABSPATH, $dir ) ] = 'folder';
	}
	if ( get_option( 'home' ) !== get_option( 'siteurl' ) ) {
		foreach ( array( 'index.php', '.htaccess' ) as $name ) {
			if ( file_exists( dirname( ABSPATH ) . '/' . $name ) ) {
				$paths[ dirname( ABSPATH ) . '/' . $name ] = 'file';
			}
		}
	}
	$out = array();
	foreach ( $paths as $path => $what ) {
		$real = wpshq_backup_real( (string) $path );
		if ( null === $real || ! wpshq_backup_in_roots( $real ) ) {
			$out[] = array(
				'what' => $what,
				'root' => null,
				'path' => wpshq_backup_path_out( (string) $path ),
				'why'  => null === $real && ! wp_is_stream( (string) $path ) ? 'not_found' : 'elsewhere',
			);
		}
	}
	return $out;
}

/**
 * Reads a part of a file.
 *
 * @param string $root   Root id.
 * @param string $path   Path as listed.
 * @param int    $offset From.
 * @param int    $length How many bytes at most.
 * @return array A part; its "error" is null, not_allowed, missing or unreadable.
 */
function wpshq_backup_read_part( $root, $path, $offset, $length ) {
	$bytes = '';
	$stat  = null;
	$error = wpshq_backup_read_bytes( $root, $path, $offset, $length, $bytes, $stat );
	$read  = strlen( $bytes );
	return array(
		'root'   => $root,
		'path'   => $path,
		'offset' => $offset,
		'length' => $read,
		'size'   => $stat['size'] ?? 0,
		'mtime'  => $stat['mtime'] ?? 0,
		'ctime'  => $stat['ctime'] ?? 0,
	) + wpshq_backup_pack( $bytes ) + array( 'error' => $error );
}

/**
 * The checks and the reading.
 *
 * @param string     $root   Root id.
 * @param string     $path   Path as listed.
 * @param int        $offset From.
 * @param int        $length How many bytes at most.
 * @param string     $bytes  What was read; empty on an error.
 * @param array|null $stat   The file's fstat() after reading, so a change during it shows.
 * @return string|null An error.
 */
function wpshq_backup_read_bytes( $root, $path, $offset, $length, &$bytes, &$stat ) {
	$dir  = wpshq_backup_roots()[ $root ] ?? null;
	$path = wpshq_backup_path_in( $path );
	if ( null === $dir || null === $path || ( 'config' === $root && 'wp-config.php' !== $path ) ) {
		return 'not_allowed';
	}
	$full = $dir . '/' . $path;
	$kind = wpshq_backup_kind( @lstat( $full ) );
	if ( '' === $kind ) {
		return 'missing';
	}
	// Not a pipe either: opening one waits for somebody to write to it.
	if ( 'file' !== $kind || ! wpshq_backup_is_real( $full ) || '' !== wpshq_backup_left_out_above( $dir, $path ) ) {
		return 'not_allowed';
	}
	$slash = (int) strrpos( $full, '/' );
	$error = wpshq_backup_in(
		substr( $full, 0, $slash ),
		function () use ( $full, $slash, $offset, $length, &$bytes, &$stat ) {
			return wpshq_backup_read_here( './' . substr( $full, $slash + 1 ), $full, $offset, $length, $bytes, $stat );
		}
	);
	return '' === $error ? null : ( $error ?? 'not_allowed' );
}

/**
 * Opens and reads a file of the folder PHP stands in.
 *
 * @param string     $name   "./" and its name.
 * @param string     $full   Its whole path.
 * @param int        $offset From.
 * @param int        $length How many bytes at most.
 * @param string     $bytes  What was read; empty on an error.
 * @param array|null $stat   As in wpshq_backup_read_bytes().
 * @return string An error, or ''.
 */
function wpshq_backup_read_here( $name, $full, $offset, $length, &$bytes, &$stat ) {
	$handle = wpshq_backup_open( $name, $full, 'rbn' );
	if ( is_string( $handle ) ) {
		return $handle;
	}
	$ok   = 0 === fseek( $handle, $offset );
	$left = $length;
	while ( $ok && $left > 0 && ! feof( $handle ) ) {
		$more = fread( $handle, $left );
		$ok   = false !== $more;
		if ( '' === $more ) {
			break;
		}
		$bytes .= $more;
		$left  -= strlen( (string) $more );
	}
	$after = fstat( $handle );
	fclose( $handle );
	if ( ! $ok || ! $after ) {
		$bytes = '';
		return 'unreadable';
	}
	$stat = $after;
	return '';
}

/**
 * Why a file or a folder above it is left out; '' when none is. A file is only read if it could have been listed.
 *
 * @param string $dir  Root.
 * @param string $path Path.
 * @return string
 */
function wpshq_backup_left_out_above( $dir, $path ) {
	static $folders = array();
	$why            = wpshq_backup_left_out( $dir . '/' . $path, false, wpshq_backup_places() );
	for ( $up = dirname( $path ); '' === $why && '.' !== $up; $up = dirname( $up ) ) {
		$full             = $dir . '/' . $up;
		$folders[ $full ] = $folders[ $full ] ?? wpshq_backup_left_out( $full, true, wpshq_backup_places() );
		$why              = $folders[ $full ];
	}
	return $why;
}
