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

// phpcs:disable WordPress.WP.AlternativeFunctions -- WP_Filesystem reads whole files only and may use FTP; this reads ranges and never writes
// phpcs:disable WordPress.PHP.NoSilencedErrors -- a file can vanish or be unreadable at any moment; every result is checked

/**
 * A folder's real path without a trailing slash and with "/" between its parts; null when it is not there.
 *
 * @param string $dir Folder.
 * @return string|null
 */
function wpshq_backup_real( $dir ) {
	$real = realpath( $dir );
	return false === $real ? null : rtrim( str_replace( DIRECTORY_SEPARATOR, '/', $real ), '/' );
}

/**
 * Whether $path is $dir or inside it (both from wpshq_backup_real()).
 *
 * @param string $path Path.
 * @param string $dir  Folder.
 * @return bool
 */
function wpshq_backup_inside( $path, $dir ) {
	return str_starts_with( $path . '/', $dir . '/' );
}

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
			foreach ( $roots as $root ) {
				if ( wpshq_backup_inside( $real, $root ) ) {
					continue 2;
				}
			}
			$roots[ $id ] = $real;
		}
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
		$places = array(
			'left_out' => array(
				$content . '/cache'               => 'cache',
				$content . '/upgrade'             => 'temporary',
				$content . '/upgrade-temp-backup' => 'temporary',
				$content . '/updraft'             => 'other_backups',
				$content . '/ai1wm-backups'       => 'other_backups',
				$content . '/backups-dup-lite'    => 'other_backups',
				$content . '/backups-dup-pro'     => 'other_backups',
				$content . '/wpvividbackups'      => 'other_backups',
				$site . '/wp-snapshots'           => 'other_backups',
				wpshq_backup_real( WP_PLUGIN_DIR ) . '/all-in-one-wp-migration/storage' => 'other_backups',
			),
			'own'      => array_filter( $own ),
			'content'  => $content,
			'uploads'  => $uploads,
		);
	}
	return $places;
}

/**
 * Why a file or folder is left out of a backup; '' when it belongs in it.
 *
 * @param string $full   Real path of the folder it is in + "/" + its name.
 * @param bool   $is_dir Folder.
 * @return string
 */
function wpshq_backup_left_out( $full, $is_dir ) {
	$places = wpshq_backup_places();
	$slash  = (int) strrpos( $full, '/' ); // basename() drops bytes that are not letters in the server's locale.
	$name   = substr( $full, $slash + 1 );
	$in     = substr( $full, 0, $slash );
	if ( ! $is_dir ) {
		if ( 'error_log' === $name || 'debug.log' === $name ) {
			return 'log';
		}
		return preg_match( '/^wpshq-restore-.*\.php$/sD', $name ) ? 'restore' : '';
	}
	if ( isset( $places['left_out'][ $full ] ) ) {
		return $places['left_out'][ $full ];
	}
	if ( 'node_modules' === $name || '.git' === $name ) {
		return ltrim( $name, '.' );
	}
	if ( str_starts_with( $name, 'wpshq-kept-' ) && $in === $places['content'] ) {
		return 'kept_versions';
	}
	if ( str_starts_with( $name, 'wpshq-restore-' ) ) {
		return 'restore';
	}
	if ( str_starts_with( $name, 'backwpup' ) && $in === $places['uploads'] ) {
		return 'other_backups';
	}
	// Another WordPress in a subfolder. Never a folder this site itself runs from, whatever file somebody left in it; and
	// inside wp-content a lone wp-config.php is a plugin's sample, not a site.
	if ( file_exists( $full . '/wp-load.php' ) || ( file_exists( $full . '/wp-config.php' ) && ! wpshq_backup_inside( $full, $places['content'] ) ) ) {
		foreach ( $places['own'] as $own ) {
			if ( wpshq_backup_inside( $own, $full ) ) {
				return '';
			}
		}
		return 'other_site';
	}
	return '';
}

/**
 * A path as it travels. Names that are not UTF-8 go as "b64:<base64>", as does a name that starts with "b64:" itself.
 *
 * @param string $path Path.
 * @return string
 */
function wpshq_backup_path_out( $path ) {
	return str_starts_with( $path, 'b64:' ) || ! preg_match( '//u', $path ) ? 'b64:' . base64_encode( $path ) : $path; // phpcs:ignore WordPress.PHP.DiscouragedPHPFunctions.obfuscation_base64_encode -- JSON cannot carry other bytes
}

/**
 * The path a caller means, or null when it could not be one from the list: nothing is cleaned up or guessed.
 *
 * @param mixed $path As it came.
 * @return string|null
 */
function wpshq_backup_path_in( $path ) {
	if ( ! is_string( $path ) || strlen( $path ) > 8192 ) {
		return null;
	}
	if ( str_starts_with( $path, 'b64:' ) ) {
		$sent = $path;
		$path = (string) base64_decode( substr( $path, 4 ), true ); // phpcs:ignore WordPress.PHP.DiscouragedPHPFunctions.obfuscation_base64_decode -- wpshq_backup_path_out()
		if ( wpshq_backup_path_out( $path ) !== $sent ) {
			return null;
		}
	}
	// On Windows a "\" is a slash and a ":" starts a drive or a stream; elsewhere both are plain letters of a name.
	if ( '' === $path || strlen( $path ) >= 4096 || str_contains( $path, "\0" ) || ( '\\' === DIRECTORY_SEPARATOR && strpbrk( $path, '\\:' ) ) ) {
		return null;
	}
	return array_intersect( explode( '/', $path ), array( '', '.', '..' ) ) ? null : $path;
}

/**
 * Whether a path leads through no link right now. PHP remembers real paths for two minutes, so it is told to forget.
 *
 * @phpstan-impure
 * @param string $full Root + path.
 * @return bool
 */
function wpshq_backup_is_real( $full ) {
	clearstatcache( true );
	return wpshq_backup_real( $full ) === $full;
}

/**
 * Runs $do inside a folder. Once PHP stands in it and it is the right one, a name opened there can't come from elsewhere,
 * whatever somebody swaps for a link on the way to it. PHP built for threads only pretends to change folders, so what is
 * read is checked by its path as well.
 *
 * @param string   $dir Folder (real path).
 * @param callable $do  What to do there.
 * @return mixed What $do returns; null when it can't be entered or is no longer that folder.
 */
function wpshq_backup_in( $dir, $do ) {
	$was = getcwd();
	try {
		if ( ! @chdir( $dir . '/' ) || rtrim( str_replace( DIRECTORY_SEPARATOR, '/', (string) getcwd() ), '/' ) !== $dir ) {
			return null;
		}
		return $do();
	} finally {
		chdir( false === $was ? ABSPATH : $was );
	}
}

/**
 * What is at a path: "file", "dir", "link", "other" (a socket, a pipe, a device) or "" when nothing is.
 *
 * @param array|false $stat lstat().
 * @return string
 */
function wpshq_backup_kind( $stat ) {
	$kinds = array(
		0100000 => 'file',
		0040000 => 'dir',
		0120000 => 'link',
	);
	return $stat ? $kinds[ $stat['mode'] & 0170000 ] ?? 'other' : '';
}

/**
 * Up to $count names in a folder after a name, sorted by their bytes. Never holds the whole folder: one can have
 * hundreds of thousands of files.
 *
 * @param string      $dir   Folder (real path).
 * @param string|null $after Name.
 * @param int         $count How many.
 * @return string[]|null Null when it cannot be read or entered, or is no longer that folder.
 */
function wpshq_backup_names( $dir, $after, $count ) {
	$handle = wpshq_backup_in(
		$dir,
		function () {
			return @opendir( '.' );
		}
	);
	if ( ! $handle ) {
		return null;
	}
	$names = array();
	$last  = null; // Names after this one can't be among the first $count.
	while ( false !== ( $name = readdir( $handle ) ) ) { // phpcs:ignore Generic.CodeAnalysis.AssignmentInCondition
		if ( '.' === $name || '..' === $name || ( null !== $after && strcmp( $name, $after ) <= 0 ) || ( null !== $last && strcmp( $name, $last ) > 0 ) ) {
			continue;
		}
		$names[] = $name;
		if ( count( $names ) >= 2 * $count ) {
			sort( $names, SORT_STRING );
			$names = array_slice( $names, 0, $count );
			$last  = end( $names );
		}
	}
	closedir( $handle );
	sort( $names, SORT_STRING );
	// Asked after reading: a folder swapped for a link meanwhile must not name files from elsewhere.
	return wpshq_backup_is_real( $dir ) ? array_slice( $names, 0, $count ) : null;
}

/**
 * Lists a root in a fixed order: each folder's names sorted by their bytes, a folder's content at its place.
 *
 * @param string $root  Root id.
 * @param mixed  $after "next" of the page before.
 * @param int    $limit Entries per page.
 * @return array|WP_Error
 */
function wpshq_backup_list( $root, $after, $limit ) {
	$dir  = wpshq_backup_roots()[ $root ] ?? null;
	$from = null === $after ? '' : wpshq_backup_path_in( $after );
	if ( null === $dir || null === $from ) {
		return new WP_Error( 'cm_backup_path', __( 'That folder is not part of this site\'s backup.', 'wp-sites-hq' ), array( 'status' => 400 ) );
	}
	$page = array(
		'time'     => time(),
		'files'    => array(),
		'folders'  => array(),
		'problems' => array(),
		'last'     => null,
		'seen'     => 0,
		'limit'    => $limit,
		'only'     => 'config' === $root ? 'wp-config.php' : null,
	);
	$done = wpshq_backup_walk( $page, $dir, '', '' === $from ? array() : explode( '/', $from ) );
	return array(
		'files'    => $page['files'],
		'folders'  => $page['folders'],
		'time'     => $page['time'],
		'next'     => $done || null === $page['last'] ? null : wpshq_backup_path_out( $page['last'] ),
		'problems' => $page['problems'],
	);
}

/**
 * Walks one folder.
 *
 * @param array    $page  The page being filled.
 * @param string   $dir   Real path of the folder.
 * @param string   $rel   Its path below the root with a trailing slash; '' for the root.
 * @param string[] $after Parts of the path to go on after, seen from this folder.
 * @return bool False when the page is full.
 */
function wpshq_backup_walk( &$page, $dir, $rel, $after ) {
	$last = array_shift( $after );
	if ( $after && ! wpshq_backup_visit( $page, $dir, $rel, $last, $after ) ) {
		return false;
	}
	do {
		$names = null === $page['only'] ? wpshq_backup_names( $dir, $last, $page['limit'] ) : array( $page['only'] );
		if ( null === $names ) {
			$page['problems'][] = array(
				'path' => wpshq_backup_path_out( '' === $rel ? '.' : rtrim( $rel, '/' ) ),
				'why'  => 'unreadable',
			);
			return true;
		}
		foreach ( $names as $name ) {
			// Always at least one entry, or a slow server would never get on.
			if ( $page['seen'] && ( $page['seen'] >= $page['limit'] || microtime( true ) > wpshq_backup_limits()['deadline'] ) ) {
				return false;
			}
			if ( ! wpshq_backup_visit( $page, $dir, $rel, $name, array() ) ) {
				return false;
			}
			$last = $name;
		}
		$more = null === $page['only'] && count( $names ) === $page['limit'];
	} while ( $more );
	return true;
}

/**
 * Lists one entry. A folder is walked first and listed after what is in it.
 *
 * @param array    $page  The page being filled.
 * @param string   $dir   Real path of the folder it is in.
 * @param string   $rel   That folder's path below the root.
 * @param string   $name  Its name.
 * @param string[] $after Where to go on inside it.
 * @return bool False when the page is full.
 */
function wpshq_backup_visit( &$page, $dir, $rel, $name, $after ) {
	$full = $dir . '/' . $name;
	$stat = @lstat( $full );
	$kind = wpshq_backup_kind( $stat );
	$why  = '';
	if ( 'dir' === $kind || 'file' === $kind ) {
		$why = wpshq_backup_left_out( $full, 'dir' === $kind );
		if ( '' === $why && 'dir' === $kind ) {
			// Another root inside this one is listed under its own name.
			if ( ! in_array( $full, wpshq_backup_roots(), true ) ) {
				if ( ! wpshq_backup_walk( $page, $full, $rel . $name . '/', $after ) ) {
					return false;
				}
				$page['folders'][] = array(
					'path' => wpshq_backup_path_out( $rel . $name ),
					'mode' => $stat['mode'] & 07777,
				);
			}
		} elseif ( '' === $why && ! is_readable( $full ) ) {
			$why = 'unreadable';
		}
	} elseif ( 'link' === $kind ) {
		// A link to another root (wp-content kept elsewhere) leaves nothing out.
		$why = in_array( wpshq_backup_real( $full ), wpshq_backup_roots(), true ) ? '' : 'link';
	} elseif ( '' !== $kind ) {
		$why = 'not_a_file';
	}
	if ( '' !== $why ) {
		$page['problems'][] = array(
			'path' => wpshq_backup_path_out( $rel . wpshq_backup_hide( $name, $why ) ),
			'why'  => $why,
		);
	} elseif ( 'file' === $kind ) {
		$page['files'][] = array(
			'path'  => wpshq_backup_path_out( $rel . $name ),
			'size'  => $stat['size'],
			'mtime' => $stat['mtime'],
			'ctime' => $stat['ctime'],
			'mode'  => $stat['mode'] & 07777,
		);
	}
	$page['last'] = $rel . $name;
	++$page['seen'];
	return true;
}

/**
 * The name of the folder of kept versions protects it on nginx, so it is not told.
 *
 * @param string $name Its name or path.
 * @param string $why  Why it is left out.
 * @return string
 */
function wpshq_backup_hide( $name, $why ) {
	return 'kept_versions' === $why ? (string) preg_replace( '#wpshq-kept-[^/]*$#', 'wpshq-kept-*', $name ) : $name;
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
			$why  = 'dir' === $kind || 'file' === $kind ? wpshq_backup_left_out( $dir . '/' . $name, 'dir' === $kind ) : '';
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
	$handle = @fopen( $name, 'rbn' );
	if ( ! $handle ) {
		return 'unreadable';
	}
	// The name may have become a link between the check and fopen(): what is open has to be the file that is there.
	$opened = fstat( $handle );
	$there  = wpshq_backup_is_real( $full ) ? @lstat( $name ) : false;
	if ( ! $opened || 'file' !== wpshq_backup_kind( $there ) || $opened['ino'] !== $there['ino'] || $opened['dev'] !== $there['dev'] ) {
		fclose( $handle );
		return 'not_allowed';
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
	$why            = wpshq_backup_left_out( $dir . '/' . $path, false );
	for ( $up = dirname( $path ); '' === $why && '.' !== $up; $up = dirname( $up ) ) {
		$full             = $dir . '/' . $up;
		$folders[ $full ] = $folders[ $full ] ?? wpshq_backup_left_out( $full, true );
		$why              = $folders[ $full ];
	}
	return $why;
}
