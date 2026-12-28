<?php
/**
 * WP Sites HQ connector: letting the app restore a backup.
 *
 * restore-begin puts a copy of restore.php into the WordPress folder and makes its working folder. Everything after that
 * goes through the copy. Who may call it is decided by the same code as for the backup tools (abilities.php).
 *
 * @package WPSitesHQ\Connector
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

require_once __DIR__ . '/restore.php';

// phpcs:disable WordPress.WP.AlternativeFunctions -- the restore file writes as PHP's own user, so what it needs is made that way too
// phpcs:disable WordPress.PHP.NoSilencedErrors -- every result is checked

/**
 * What a restore needs to know and can't find out without WordPress.
 *
 * @return array
 */
function wpshq_restore_about_site() {
	global $wpdb;
	$roots  = wpshq_backup_roots();
	$config = ( $roots['config'] ?? $roots['wordpress'] ) . '/wp-config.php';
	$login  = array(
		'DB_NAME'     => DB_NAME,
		'DB_USER'     => DB_USER,
		'DB_PASSWORD' => DB_PASSWORD,
		'DB_HOST'     => DB_HOST,
		'prefix'      => $wpdb->base_prefix,
	);
	$flags  = defined( 'MYSQL_CLIENT_FLAGS' ) ? (int) MYSQL_CLIENT_FLAGS : 0;
	$others = array();
	foreach ( wpshq_backup_site_tables( $wpdb->dbh )['left_out'] as $entry ) {
		$others[] = $entry['path'];
	}
	// phpcs:ignore Universal.Operators.StrictComparisons -- the order doesn't matter
	$plain = ! $flags && wpshq_restore_config( $config ) == $login;
	return array(
		'url'      => home_url(),
		'https'    => ! wpshq_restore_is_local( home_url() ),
		'roots'    => $roots,
		'places'   => wpshq_backup_places(),
		'config'   => $config,
		// Only when wp-config.php doesn't spell it out.
		'db'       => $plain ? null : $login + array( 'flags' => $flags ),
		'prefix'   => $wpdb->base_prefix,
		'users'    => $wpdb->users,
		'usermeta' => $wpdb->usermeta,
		'others'   => $others,
	);
}

/**
 * Whether an address is on this computer or a local network, where plain http is all there is. The app has the same list.
 *
 * @param string $url Address.
 * @return bool
 */
function wpshq_restore_is_local( $url ) {
	$host = trim( strtolower( (string) wp_parse_url( $url, PHP_URL_HOST ) ), '[]' );
	if ( filter_var( $host, FILTER_VALIDATE_IP ) ) {
		return ! filter_var( $host, FILTER_VALIDATE_IP, FILTER_FLAG_NO_PRIV_RANGE | FILTER_FLAG_NO_RES_RANGE );
	}
	return 'localhost' === $host || preg_match( '/\.(local|localhost|test|internal|lan|home\.arpa)$/D', $host );
}

add_action( 'wp_abilities_api_init', 'wpshq_register_restore_abilities' );
function wpshq_register_restore_abilities() {
	$text = array( 'type' => 'string' );
	$hex  = function ( $length ) {
		return array(
			'type'    => 'string',
			'pattern' => '^[0-9a-f]{' . $length . '}$',
		);
	};
	wpshq_backup_register(
		'restore-begin',
		__( 'Begin a Restore', 'wp-sites-hq' ),
		__( 'WP Sites HQ only. Puts a file into the WordPress folder through which the app restores a backup, for at most 24 hours. Changes nothing else yet.', 'wp-sites-hq' ),
		array(
			'name'          => array(
				'type'    => 'string',
				'pattern' => '^wpshq-restore-[0-9a-f]{32}\.php$',
			),
			'secret_sha256' => $hex( 64 ),
			'expires_at'    => array( 'type' => 'integer' ),
			'work'          => $hex( 32 ),
		),
		array( 'name', 'secret_sha256', 'expires_at', 'work' ),
		array(
			'url'        => $text,
			'work_ready' => array( 'type' => 'boolean' ),
			'free_bytes' => array( 'type' => array( 'integer', 'null' ) ),
		),
		'',
		true
	);
}

function wpshq_execute_restore_begin( $input ) {
	$refusal = wpshq_backup_refusal( 'restore-begin' );
	if ( $refusal ) {
		return $refusal;
	}
	$no = function ( $code, $message ) {
		return new WP_Error( $code, $message, array( 'status' => 400 ) );
	};
	if ( is_multisite() ) {
		return $no( 'cm_restore_network', __( 'A network of sites can\'t be restored from WP Sites HQ yet.', 'wp-sites-hq' ) );
	}
	// The schema says the same; "$" there lets a line feed through.
	if ( ! preg_match( '/^wpshq-restore-[0-9a-f]{32}\.php$/D', $input['name'] ) || ! preg_match( '/^[0-9a-f]{64}$/D', $input['secret_sha256'] ) || ! preg_match( '/^[0-9a-f]{32}$/D', $input['work'] ) ) {
		return $no( 'cm_restore_input', __( 'That is not how the app asks for a restore.', 'wp-sites-hq' ) );
	}
	if ( $input['expires_at'] <= time() || $input['expires_at'] > time() + DAY_IN_SECONDS + 5 * MINUTE_IN_SECONDS ) {
		return $no( 'cm_restore_time', __( 'The end time has to be within the next 24 hours. Is the clock of this computer or of the server wrong?', 'wp-sites-hq' ) );
	}
	if ( ! wpshq_restore_is_local( home_url() ) && ( ! is_ssl() || 'https' !== wp_parse_url( site_url(), PHP_URL_SCHEME ) ) ) {
		return $no( 'cm_needs_https', __( 'A restore needs a site with a secure address (https).', 'wp-sites-hq' ) );
	}
	$roots = wpshq_backup_roots();
	$work  = wpshq_backup_real( WP_CONTENT_DIR ) . '/wpshq-restore-' . $input['work'];
	wpshq_restore_prune();
	// One restore at a time. The same one may get a new door: its file ended or closed itself.
	$other = array_diff( wpshq_restore_folders(), array( $work ) );
	if ( $other || ( ! is_dir( $work ) && wpshq_restore_doors() ) ) {
		return $no( 'cm_restore_open', __( 'Another restore of this site isn\'t finished.', 'wp-sites-hq' ) );
	}
	$code = (string) file_get_contents( __DIR__ . '/restore.php' );
	foreach ( array(
		// The guard that closes the plugin's own copy: with it the new file could never answer.
		"if ( ! defined( 'ABSPATH' ) ) {\n\theader( 'Cache-Control: no-store' );\n\theader_remove( 'X-Powered-By' );\n\thttp_response_code( 404 );\n\texit;\n}\n" => '',
		"const WPSHQ_RESTORE_SECRET  = '';" => "const WPSHQ_RESTORE_SECRET  = '" . $input['secret_sha256'] . "';",
		'const WPSHQ_RESTORE_EXPIRES = 0;'  => 'const WPSHQ_RESTORE_EXPIRES = ' . (int) $input['expires_at'] . ';',
		"const WPSHQ_RESTORE_WORK    = '';" => 'const WPSHQ_RESTORE_WORK    = ' . var_export( $work, true ) . ';', // phpcs:ignore WordPress.PHP.DevelopmentFunctions.error_log_var_export -- writes a string as PHP
	) as $empty => $filled ) {
		if ( 1 !== substr_count( $code, $empty ) ) {
			return $no( 'cm_not_writable', __( 'The plugin\'s restore file is damaged. Install the plugin again.', 'wp-sites-hq' ) );
		}
		$code = str_replace( $empty, $filled, $code );
	}
	$ready = is_dir( $work );
	$about = wpshq_restore_about_site();
	$file  = $roots['wordpress'] . '/' . $input['name'];
	array_map( 'unlink', wpshq_restore_doors() );
	if ( ! wpshq_restore_make_work( $work, $about ) || strlen( $code ) !== @file_put_contents( $file, $code, LOCK_EX ) ) {
		@unlink( $file );
		if ( ! $ready ) {
			wpshq_restore_empty( wpshq_restore_context( $work, $about ), $work, array() );
			@rmdir( $work );
		}
		return $no( 'cm_not_writable', __( 'The site\'s folders can\'t be written to, so it can\'t be restored from here.', 'wp-sites-hq' ) );
	}
	chmod( $file, fileperms( ABSPATH . 'wp-load.php' ) & 0777 ); // Some hosts refuse to run a file with other rights.
	wpshq_restore_schedule();
	$free = function_exists( 'disk_free_space' ) ? @disk_free_space( $work ) : false;
	return array(
		'url'        => site_url( '/' . $input['name'] ),
		'work_ready' => $ready,
		'free_bytes' => false === $free ? null : (int) $free,
	);
}

/**
 * Makes the working folder, closed to visitors like the one with kept versions, and writes down what the site is.
 *
 * @param string $work  Folder.
 * @param array  $about From wpshq_restore_about_site().
 * @return bool
 */
function wpshq_restore_make_work( $work, $about ) {
	if ( ! is_dir( $work ) && ! @mkdir( $work, 0700 ) ) {
		return false;
	}
	require_once dirname( __DIR__ ) . '/kept-versions.php';
	// In a PHP file that ends at once: it can hold the database's password, and nginx reads no .htaccess.
	$files = wpshq_kept_guards() + array( 'site.php' => "<?php exit; ?>\n" . wp_json_encode( $about ) );
	foreach ( $files as $name => $text ) {
		if ( strlen( $text ) !== @file_put_contents( $work . '/' . $name, $text, LOCK_EX ) ) {
			return false;
		}
	}
	chmod( $work . '/site.php', 0600 );
	@unlink( $work . '/tries' );
	return wpshq_backup_is_real( $work );
}

/**
 * The working folders on this site.
 *
 * @return string[]
 */
function wpshq_restore_folders() {
	$dir   = (string) wpshq_backup_real( WP_CONTENT_DIR );
	$names = preg_grep( '/^wpshq-restore-[0-9a-f]{32}$/D', (array) @scandir( $dir ) );
	$found = array();
	foreach ( $names ? $names : array() as $name ) {
		if ( 'dir' === wpshq_backup_kind( @lstat( $dir . '/' . $name ) ) ) {
			$found[] = $dir . '/' . $name;
		}
	}
	return $found;
}

/**
 * The restore files on this site.
 *
 * @return string[]
 */
function wpshq_restore_doors() {
	$dir   = wpshq_backup_roots()['wordpress'];
	$names = preg_grep( '/^wpshq-restore-[0-9a-f]{32}\.php$/D', (array) @scandir( $dir ) );
	return array_map(
		function ( $name ) use ( $dir ) {
			return $dir . '/' . $name;
		},
		array_values( $names ? $names : array() )
	);
}

/**
 * The daily event that cleans up after a restore nobody ended.
 */
function wpshq_restore_schedule() {
	if ( ! wp_next_scheduled( 'wpshq_restore_prune' ) ) {
		wp_schedule_event( time() + DAY_IN_SECONDS, 'daily', 'wpshq_restore_prune' );
	}
}

/**
 * Whether a restore of this site is open: something was sent, or it is switched and neither kept nor undone.
 *
 * @return bool
 */
function wpshq_restore_is_open() {
	return array() !== wpshq_restore_folders();
}

/**
 * Ends restores whose time is over: one that was switched stays, one that never was is removed. One that is half switched is
 * left alone with its door, and so is one the app hasn't called well after the switch: then a person decides.
 *
 * @param bool $now Also those with time left (uninstall).
 */
function wpshq_restore_prune( $now = false ) {
	global $wpdb;
	$folders = wpshq_restore_folders();
	$locks   = array();
	foreach ( $folders as $work ) {
		$lock = wpshq_restore_lock( $work );
		if ( 'busy' === $lock && ! $now ) {
			return; // A step is at work.
		}
		$locks[] = $lock;
	}
	$stay = array_filter( $folders, fn( $work ) => ! wpshq_restore_may_end( $work ) );
	$ends = 0;
	foreach ( wpshq_restore_doors() as $file ) {
		$until = preg_match( '/^const WPSHQ_RESTORE_EXPIRES = (\d+);/m', (string) file_get_contents( $file ), $found ) ? (int) $found[1] : 0;
		if ( $now || ( $until <= time() && ! $stay ) ) {
			unlink( $file );
		} else {
			$ends = $until;
		}
	}
	if ( ! $ends && $wpdb->dbh instanceof mysqli ) {
		foreach ( $now ? $folders : array_diff( $folders, $stay ) as $work ) {
			$site  = wpshq_restore_site( $work );
			$c     = wpshq_restore_context( $work, $site ? $site : wpshq_restore_about_site(), $wpdb->dbh );
			$phase = wpshq_restore_journal( $c )['phase'];
			// A door that closed itself after wrong secrets leaves the rest its day.
			if ( ! in_array( $phase, array( 'F', 'R' ), true ) && ( $now || (int) @filemtime( $work . '/site.php' ) < time() - DAY_IN_SECONDS ) ) {
				try {
					wpshq_restore_end( $c, 'S' === $phase || 'K' === $phase ? 'K' : 'X' );
				} catch ( Exception $e ) {
					continue; // Tomorrow again.
				}
			}
		}
		$folders = wpshq_restore_folders();
	}
	unset( $locks );
	if ( ! $ends && ! $folders ) {
		wp_clear_scheduled_hook( 'wpshq_restore_prune' );
	}
}

/**
 * The first request after a switch: what the object cache kept belongs to another database. One request wins.
 */
function wpshq_restore_first_request() {
	if ( @unlink( WP_CONTENT_DIR . '/wpshq-restore-done.php' ) ) {
		wp_cache_flush();
		wpshq_restore_schedule(); // The schedule came with the database.
	}
}
