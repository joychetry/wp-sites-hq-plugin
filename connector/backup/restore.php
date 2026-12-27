<?php
/**
 * WP Sites HQ connector: the restore file.
 *
 * restore-begin (begin.php) writes a copy of this file into the site's WordPress folder with the three values below filled
 * in. The copy runs without WordPress and includes nothing: a restore replaces WordPress itself. It answers the WP Sites HQ
 * app alone, which knows a secret this file only has the hash of. To everybody else it is not there.
 *
 * Until "switch" nothing of the site changes: files wait as .part files in the working folder, rows in tables of their own.
 * The switch only renames, and keeps what was there, so "undo" is the same steps backwards. What is where on the disk and in
 * the database decides what a step still has to do, so each one can be cut off anywhere and be asked for again, in either
 * direction. The journal says where to go on and which way it was going.
 *
 * Inside WordPress this file only defines functions: the path and database rules here are the ones for reading, too.
 *
 * @package WPSitesHQ\Connector
 */

// phpcs:disable WordPress.WP.AlternativeFunctions -- there is no WordPress here: WP_Filesystem and the wp_* functions don't exist
// phpcs:disable WordPress.PHP.NoSilencedErrors -- files change under a running site; every result is checked
// phpcs:disable WordPress.DB.RestrictedFunctions, WordPress.DB.RestrictedClasses -- no $wpdb here
// phpcs:disable WordPress.Security.EscapeOutput.ExceptionNotEscaped -- codes for the app, sent as JSON

// Filled in by restore-begin. Without them this file answers nothing.
const WPSHQ_RESTORE_SECRET  = ''; // SHA-256 of the secret.
const WPSHQ_RESTORE_EXPIRES = 0;
const WPSHQ_RESTORE_WORK    = ''; // The working folder.

// Wrong secrets until the file deletes itself.
const WPSHQ_RESTORE_TRIES = 20;
// The most one request may bring, as JSON.
const WPSHQ_RESTORE_BODY = 8388608;

// How a session has to be set up to load the rows and structures as they were read, one statement each.
const WPSHQ_BACKUP_SESSION = array(
	'SET NAMES utf8mb4',
	"SET SESSION sql_mode='NO_AUTO_VALUE_ON_ZERO,ALLOW_INVALID_DATES', time_zone='+00:00', foreign_key_checks=0, unique_checks=0",
);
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
 * Why a file or folder is left out of a backup; '' when it belongs in it.
 *
 * @param string $full   Real path of the folder it is in + "/" + its name.
 * @param bool   $is_dir Folder.
 * @param array  $places From wpshq_backup_places().
 * @return string
 */
function wpshq_backup_left_out( $full, $is_dir, $places ) {
	$slash = (int) strrpos( $full, '/' ); // basename() drops bytes that are not letters in the server's locale.
	$name  = substr( $full, $slash + 1 );
	$in    = substr( $full, 0, $slash );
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
		chdir( false === $was ? __DIR__ : $was );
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
 * Runs a query on the site's own connection.
 *
 * @param mysqli $db   Connection.
 * @param string $sql  Query.
 * @param int    $mode MYSQLI_STORE_RESULT or MYSQLI_USE_RESULT.
 * @return mysqli_result|true
 * @throws RuntimeException With the server's error number.
 */
function wpshq_backup_query( $db, $sql, $mode = MYSQLI_STORE_RESULT ) {
	try {
		$result = $db->query( $sql, $mode );
	} catch ( mysqli_sql_exception $e ) { // Another plugin may have turned exceptions on.
		$result = false;
	}
	if ( false === $result ) {
		throw new RuntimeException( 'query failed', (int) $db->errno );
	}
	return $result;
}

/**
 * All rows of a query, column names in lower case (MySQL 8 and MariaDB differ in information_schema).
 *
 * @param mysqli $db  Connection.
 * @param string $sql Query.
 * @return array[]
 */
function wpshq_backup_all( $db, $sql ) {
	return array_map( 'array_change_key_case', wpshq_backup_query( $db, $sql )->fetch_all( MYSQLI_ASSOC ) );
}

/**
 * A quoted name.
 *
 * @param string $name Table, column or index.
 * @return string
 */
function wpshq_backup_name( $name ) {
	return '`' . str_replace( '`', '``', $name ) . '`';
}

/**
 * A quoted string of valid UTF-8, on one line.
 *
 * @param string $text Text.
 * @return string
 */
function wpshq_backup_quote( $text ) {
	return "'" . strtr(
		$text,
		array(
			'\\'   => '\\\\',
			"'"    => "\\'",
			"\0"   => '\\0',
			"\n"   => '\\n',
			"\r"   => '\\r',
			"\x1a" => '\\Z',
		)
	) . "'";
}

/**
 * The connections of apps to this site: credentials that would come back to life with a restore, so without their rows.
 *
 * @param string $table Table.
 * @return bool
 */
function wpshq_backup_is_sign_ins( $table ) {
	return str_ends_with( strtolower( $table ), 'cm_mcp_oauth_tokens' );
}

/**
 * Opens a file of the folder PHP stands in, and nothing else that took its name.
 *
 * @param string $name "./" and its name.
 * @param string $full Its whole path.
 * @param string $mode For fopen().
 * @return resource|string An error: unreadable or not_allowed.
 */
function wpshq_backup_open( $name, $full, $mode ) {
	$handle = @fopen( $name, $mode );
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
	return $handle;
}

/**
 * Why a step stopped: a code the app knows, and the file or table it was at.
 */
final class WPSHQ_Restore_Stop extends Exception {

	/**
	 * File (as it travels) or table.
	 *
	 * @var string
	 */
	public $at;

	/**
	 * The database's error number.
	 *
	 * @var int
	 */
	public $number;

	public function __construct( $error, $at = '', $number = 0 ) {
		parent::__construct( $error );
		$this->at     = $at;
		$this->number = $number;
	}
}

/**
 * Answers one request.
 */
function wpshq_restore_door() {
	error_reporting( 0 ); // phpcs:ignore WordPress.PHP.DiscouragedPHPFunctions, WordPress.PHP.DevelopmentFunctions -- a warning would show paths
	ini_set( 'display_errors', '0' ); // phpcs:ignore WordPress.PHP.IniSet -- as above
	ignore_user_abort( true ); // A step finishes even if the app goes away.
	header( 'Cache-Control: no-store' );
	header_remove( 'X-Powered-By' );
	if ( '' === WPSHQ_RESTORE_SECRET ) {
		wpshq_restore_no();
	}
	if ( time() >= WPSHQ_RESTORE_EXPIRES ) {
		unlink( __FILE__ );
		wpshq_restore_no();
	}
	$secret = $_SERVER['HTTP_X_WPSHQ_RESTORE'] ?? ''; // phpcs:ignore WordPress.Security -- only its hash is used
	if ( ! is_string( $secret ) || '' === $secret ) {
		wpshq_restore_no();
	}
	$site = wpshq_restore_site( WPSHQ_RESTORE_WORK );
	if ( ! hash_equals( WPSHQ_RESTORE_SECRET, hash( 'sha256', $secret ) ) ) {
		// A try that can't be counted counts as the last one.
		$tries = WPSHQ_RESTORE_WORK . '/tries';
		if ( ! wpshq_backup_is_real( WPSHQ_RESTORE_WORK ) || ! file_put_contents( $tries, '.', FILE_APPEND | LOCK_EX ) || strlen( (string) file_get_contents( $tries ) ) >= WPSHQ_RESTORE_TRIES ) {
			unlink( __FILE__ );
		}
		wpshq_restore_no();
	}
	if ( 'POST' !== ( $_SERVER['REQUEST_METHOD'] ?? '' ) || ( ! empty( $site['https'] ) && ! wpshq_restore_is_https() ) ) {
		wpshq_restore_no();
	}
	$body  = (int) ( $_SERVER['CONTENT_LENGTH'] ?? 0 ) > WPSHQ_RESTORE_BODY ? '' : (string) file_get_contents( 'php://input', false, null, 0, WPSHQ_RESTORE_BODY + 1 );
	$input = strlen( $body ) > WPSHQ_RESTORE_BODY ? null : json_decode( $body, true );
	unset( $body );
	header( 'Content-Type: application/json' );
	header( 'X-Content-Type-Options: nosniff' );
	echo json_encode( is_array( $input ) ? wpshq_restore_answer( $site, $input ) : array( 'error' => 'bad_request' ) ); // phpcs:ignore WordPress.WP.AlternativeFunctions
}

/**
 * The one answer to everything that is wrong.
 *
 * @return never
 */
function wpshq_restore_no() {
	http_response_code( 404 );
	exit;
}

/**
 * Whether this request came encrypted, also through a proxy that says so. Lying about it only exposes the liar's own secret.
 *
 * @return bool
 */
function wpshq_restore_is_https() {
	foreach ( array( 'HTTPS', 'REQUEST_SCHEME', 'HTTP_X_FORWARDED_PROTO', 'HTTP_X_FORWARDED_SSL', 'HTTP_CF_VISITOR' ) as $name ) {
		$said = strtolower( (string) ( $_SERVER[ $name ] ?? '' ) ); // phpcs:ignore WordPress.Security -- compared, never used
		if ( 'on' === $said || '1' === $said || preg_match( '/^https\b|"https"/', $said ) ) {
			return true;
		}
	}
	return '443' === (string) ( $_SERVER['SERVER_PORT'] ?? '' );
}

/**
 * What the connector wrote down about the site, or null when the working folder is gone.
 *
 * @param string $work Working folder.
 * @return array|null
 */
function wpshq_restore_site( $work ) {
	$text = @file_get_contents( $work . '/site.php' );
	$site = false === $text ? null : json_decode( (string) strstr( $text, "\n" ), true );
	return is_array( $site ) ? $site : null;
}

/**
 * Runs what the app asked for.
 *
 * @param array|null $site  From wpshq_restore_site().
 * @param array      $input The request.
 * @return array
 */
function wpshq_restore_answer( $site, $input ) {
	$do = $input['do'] ?? '';
	if ( null === $site || ! wpshq_backup_is_real( WPSHQ_RESTORE_WORK ) ) {
		// "keep" and "discard" delete the working folder first and this file last.
		if ( 'keep' !== $do && 'discard' !== $do ) {
			return array( 'error' => 'gone' );
		}
		return array( 'done' => unlink( __FILE__ ) );
	}
	$steps = array(
		'look'    => 'wpshq_restore_look',
		'compare' => 'wpshq_restore_compare',
		'put'     => 'wpshq_restore_put',
		'rows'    => 'wpshq_restore_rows',
		'switch'  => 'wpshq_restore_switch',
		'settle'  => 'wpshq_restore_settle',
		'undo'    => 'wpshq_restore_undo',
		'keep'    => 'wpshq_restore_keep',
		'discard' => 'wpshq_restore_discard',
		'state'   => 'wpshq_restore_state',
	);
	if ( ! is_string( $do ) || ! isset( $steps[ $do ] ) ) {
		return array( 'error' => 'unknown' );
	}
	$c = wpshq_restore_context( WPSHQ_RESTORE_WORK, $site );
	// One step at a time: the app may have given up on a request that is still at work.
	$lock = fopen( WPSHQ_RESTORE_WORK . '/lock', 'cb' );
	if ( ! $lock || ! flock( $lock, LOCK_EX | LOCK_NB ) ) {
		return array( 'error' => $lock ? 'busy' : 'not_writable' );
	}
	try {
		$out = $steps[ $do ]( $c, $input );
		if ( ! empty( $out['done'] ) && ( 'keep' === $do || 'discard' === $do ) ) {
			$out['done'] = unlink( __FILE__ );
		}
		return $out;
	} catch ( WPSHQ_Restore_Stop $e ) {
		return array(
			'error'  => $e->getMessage(),
			'at'     => $e->at,
			'number' => $e->number,
		);
	} catch ( RuntimeException $e ) {
		return array(
			'error'  => wpshq_restore_database_error( $e->getCode() ),
			'at'     => '',
			'number' => $e->getCode(),
		);
	} catch ( Throwable $e ) {
		return array(
			'error' => 'internal',
			'at'    => $e->getLine() . '',
		);
	}
}

/**
 * What every step needs.
 *
 * @param string      $work Working folder.
 * @param array       $site From wpshq_restore_site().
 * @param mysqli|null $db   An open connection; otherwise one is made when it is needed.
 * @return array
 */
function wpshq_restore_context( $work, $site, $db = null ) {
	$time = (int) ini_get( 'max_execution_time' );
	return array(
		'work'     => $work,
		'id'       => substr( $work, -32, 8 ),
		'site'     => $site,
		'db'       => $db,
		'deadline' => (float) ( $_SERVER['REQUEST_TIME_FLOAT'] ?? microtime( true ) ) + ( $time > 0 ? max( 1, min( 20, intdiv( $time, 2 ) ) ) : 20 ), // phpcs:ignore WordPress.Security.ValidatedSanitizedInput -- set by PHP, cast to a number
	);
}

/**
 * The app's word for a database error.
 *
 * @param int $number Error number.
 * @return string
 */
function wpshq_restore_database_error( $number ) {
	$words = array(
		3    => 'disk_full',
		28   => 'disk_full',
		1021 => 'disk_full',
		1114 => 'disk_full',
		1153 => 'row_too_large',
		2006 => 'row_too_large', // How a server takes a statement bigger than it allows.
		1205 => 'in_use',
		1969 => 'in_use',
		3024 => 'in_use',
	);
	return $words[ $number ] ?? 'database';
}

/**
 * The site's database, in the session the backup's rows were written for.
 *
 * @param array $c Context.
 * @return mysqli
 * @throws WPSHQ_Restore_Stop When it can't be opened.
 */
function wpshq_restore_db( &$c ) {
	if ( $c['db'] ) {
		return $c['db'];
	}
	$login = $c['site']['db'] ?? wpshq_restore_config( $c['site']['config'] );
	if ( ! $login || ! class_exists( 'mysqli' ) ) {
		throw new WPSHQ_Restore_Stop( 'no_database' );
	}
	mysqli_report( MYSQLI_REPORT_OFF );
	$db = mysqli_init();
	list( $host, $port, $socket ) = wpshq_restore_host( $login['DB_HOST'] );
	if ( ! $db || ! @$db->real_connect( $host, $login['DB_USER'], $login['DB_PASSWORD'], $login['DB_NAME'], $port, $socket, (int) ( $login['flags'] ?? 0 ) ) ) {
		throw new WPSHQ_Restore_Stop( 'no_database', '', mysqli_connect_errno() );
	}
	foreach ( WPSHQ_BACKUP_SESSION as $sql ) {
		wpshq_backup_query( $db, $sql );
	}
	// Whoever holds a table must not keep the site waiting.
	wpshq_backup_query( $db, 'SET SESSION lock_wait_timeout = 15' );
	$c['db'] = $db;
	return $db;
}

/**
 * Host, port and socket of a DB_HOST, the way WordPress reads it.
 *
 * @param string $host DB_HOST.
 * @return array{0: string, 1: int, 2: string|null}
 */
function wpshq_restore_host( $host ) {
	$socket = null;
	$at     = strpos( $host, ':/' );
	if ( false !== $at ) {
		$socket = substr( $host, $at + 1 );
		$host   = substr( $host, 0, $at );
	}
	$parts = substr_count( $host, ':' ) > 1 ? '/^\[?([0-9a-f:]+)(?:\]:(\d+))?/i' : '/^([^:\/]*)(?::(\d+))?/';
	preg_match( $parts, $host, $found );
	$name = $found[1] ?? '';
	return array( str_contains( $name, ':' ) ? '[' . $name . ']' : $name, (int) ( $found[2] ?? 0 ), $socket );
}

/**
 * The database's name and login in a wp-config.php, read without running it: only values written out as plain strings.
 *
 * @param string $file wp-config.php.
 * @return array<string, string>|null DB_NAME, DB_USER, DB_PASSWORD, DB_HOST and prefix; null when one can't be told.
 */
function wpshq_restore_config( $file ) {
	$code = @file_get_contents( $file );
	if ( false === $code || ! function_exists( 'token_get_all' ) ) {
		return null;
	}
	$tokens = array();
	foreach ( token_get_all( $code ) as $token ) {
		if ( ! is_array( $token ) || ! in_array( $token[0], array( T_WHITESPACE, T_COMMENT, T_DOC_COMMENT ), true ) ) {
			$tokens[] = $token;
		}
	}
	$text  = function ( $token ) {
		if ( ! is_array( $token ) || T_CONSTANT_ENCAPSED_STRING !== $token[0] ) {
			return null;
		}
		$inside = substr( $token[1], 1, -1 );
		if ( "'" === $token[1][0] ) {
			return strtr(
				$inside,
				array(
					'\\\\' => '\\',
					"\\'"  => "'",
				)
			);
		}
		return str_contains( $inside, '\\' ) ? null : $inside;
	};
	$found = array();
	foreach ( $tokens as $i => $token ) {
		if ( is_array( $token ) && 'define' === strtolower( ltrim( $token[1], '\\' ) ) && '(' === ( $tokens[ $i + 1 ] ?? '' ) && ',' === ( $tokens[ $i + 3 ] ?? '' ) ) {
			$name = $text( $tokens[ $i + 2 ] );
			// The first define() counts, as in PHP.
			if ( in_array( $name, array( 'DB_NAME', 'DB_USER', 'DB_PASSWORD', 'DB_HOST' ), true ) && ! array_key_exists( $name, $found ) ) {
				$found[ $name ] = ')' === ( $tokens[ $i + 5 ] ?? '' ) ? $text( $tokens[ $i + 4 ] ) : null;
			}
		} elseif ( is_array( $token ) && '$table_prefix' === $token[1] && '=' === ( $tokens[ $i + 1 ] ?? '' ) ) {
			$found['prefix'] = ';' === ( $tokens[ $i + 3 ] ?? '' ) ? $text( $tokens[ $i + 2 ] ) : null;
		}
	}
	return 5 === count( $found ) && ! in_array( null, $found, true ) ? $found : null;
}

/**
 * Bytes as wpshq_backup_pack() packed them, or null when they are not what was sent.
 *
 * @param array $in data, gz and sha256.
 * @return string|null
 */
function wpshq_restore_unpack( $in ) {
	$bytes = base64_decode( (string) ( $in['data'] ?? '' ), true ); // phpcs:ignore WordPress.PHP.DiscouragedPHPFunctions.obfuscation_base64_decode -- JSON cannot carry bytes
	if ( false !== $bytes && ! empty( $in['gz'] ) ) {
		// Zeros pack a thousand times: stop at more than any request is meant to bring.
		$bytes = @gzdecode( $bytes, WPSHQ_RESTORE_BODY );
	}
	return is_string( $bytes ) && hash( 'sha256', $bytes ) === ( $in['sha256'] ?? '' ) ? $bytes : null;
}

/**
 * Whether the time for this request is up.
 *
 * @param array $c Context.
 * @return bool
 */
function wpshq_restore_late( $c ) {
	return microtime( true ) > $c['deadline'];
}

/**
 * Where a file of the site is or belongs: only what a backup can hold, by the same rules.
 *
 * @param array $c    Context.
 * @param mixed $root Root id.
 * @param mixed $path Path as it travels.
 * @return array{root: string, rel: string, full: string, dir: string, name: string}|null
 */
function wpshq_restore_target( $c, $root, $path ) {
	$dir = is_string( $root ) ? $c['site']['roots'][ $root ] ?? null : null;
	$rel = wpshq_backup_path_in( $path );
	if ( null === $dir || null === $rel || ( 'config' === $root && 'wp-config.php' !== $rel ) || '.maintenance' === $rel ) {
		return null;
	}
	$parts = explode( '/', $rel );
	$at    = $dir;
	foreach ( $parts as $i => $part ) {
		$at   .= '/' . $part;
		$last  = count( $parts ) - 1 === $i;
		$why   = wpshq_backup_left_out( $at, true, $c['site']['places'] );
		// A second WordPress is where the app decides: it may be one, or a file somebody left to hide a folder.
		if ( ( '' !== $why && 'other_site' !== $why ) || ( $last && '' !== wpshq_backup_left_out( $at, false, $c['site']['places'] ) ) ) {
			return null;
		}
	}
	$slash = (int) strrpos( $at, '/' );
	return array(
		'root' => $dir,
		'rel'  => $rel,
		'full' => $at,
		'dir'  => substr( $at, 0, $slash ),
		'name' => './' . substr( $at, $slash + 1 ),
	);
}

/**
 * Before anything is sent: can this be done here?
 *
 * @param array $c Context.
 * @return array
 */
function wpshq_restore_look( $c ) {
	$disk    = @lstat( $c['work'] );
	$folders = array();
	$apart   = array();
	foreach ( $c['site']['roots'] as $id => $dir ) {
		$stat = @stat( $dir . '/' );
		if ( 'config' !== $id && ! is_writable( $dir . '/' ) ) {
			$folders[] = $id;
		}
		// Between two disks a file is copied, not renamed.
		if ( 'config' !== $id && ( ! $stat || ! $disk || $stat['dev'] !== $disk['dev'] ) ) {
			$apart[] = $id;
		}
	}
	$db      = wpshq_restore_db( $c );
	$version = (string) wpshq_backup_query( $db, 'SELECT VERSION()' )->fetch_row()[0];
	$try     = array( wpshq_restore_table( $c, 'n', 0 ), wpshq_restore_table( $c, 'o', 0 ) );
	$rename  = true;
	try {
		// What the switch does, on a table of its own.
		wpshq_backup_query( $db, 'DROP TABLE IF EXISTS ' . $try[1] );
		wpshq_restore_progress( $c );
		wpshq_backup_query( $db, "RENAME TABLE $try[0] TO $try[1]" );
		wpshq_backup_query( $db, "RENAME TABLE $try[1] TO $try[0]" );
		wpshq_backup_query( $db, "INSERT INTO $try[0] VALUES (0, 0, 0, 0)" );
		wpshq_backup_query( $db, "DELETE FROM $try[0] WHERE t = 0" );
	} catch ( RuntimeException $e ) {
		$rename = false;
	}
	$free = function_exists( 'disk_free_space' ) ? @disk_free_space( $c['work'] ) : false;
	$post = wpshq_restore_bytes( (string) ini_get( 'post_max_size' ) );
	return array(
		'php'          => PHP_VERSION,
		'database'     => $version,
		'url'          => $c['site']['url'],
		'free'         => false === $free ? null : (int) $free,
		'not_writable' => $folders,
		'other_disk'   => $apart,
		'rename'       => $rename,
		'updating'     => wpshq_restore_someone_updates( $c ),
		'zlib'         => function_exists( 'gzdecode' ),
		// Bytes one request may bring, as JSON.
		'body'         => $post > 0 ? min( $post, WPSHQ_RESTORE_BODY ) : WPSHQ_RESTORE_BODY,
		'time'         => time(),
	);
}

/**
 * "8M" as a number of bytes.
 *
 * @param string $size From php.ini.
 * @return int
 */
function wpshq_restore_bytes( $size ) {
	$powers = array(
		'k' => 1,
		'm' => 2,
		'g' => 3,
	);
	return (int) $size * 1024 ** ( $powers[ strtolower( substr( trim( $size ), -1 ) ) ] ?? 0 );
}

/**
 * Which parts of files are already as the app has them. What time didn't allow is null.
 *
 * @param array $c     Context.
 * @param array $input items: r, p, at, len, sha256, and size, the whole file's.
 * @return array
 */
function wpshq_restore_compare( $c, $input ) {
	$same = array();
	foreach ( array_slice( (array) ( $input['items'] ?? array() ), 0, 5000 ) as $item ) {
		if ( $same && wpshq_restore_late( $c ) ) {
			$same[] = null;
			continue;
		}
		$target = wpshq_restore_target( $c, $item['r'] ?? null, $item['p'] ?? null );
		$same[] = null !== $target && true === wpshq_backup_in(
			$target['dir'],
			function () use ( $target, $item ) {
				if ( 'file' !== wpshq_backup_kind( @lstat( $target['name'] ) ) ) {
					return false; // A pipe would wait for ever.
				}
				$file = wpshq_backup_open( $target['name'], $target['full'], 'rbn' );
				if ( is_string( $file ) ) {
					return false;
				}
				$stat = fstat( $file );
				$hash = hash_init( 'sha256' );
				fseek( $file, (int) $item['at'] );
				$read = hash_update_stream( $hash, $file, (int) $item['len'] );
				fclose( $file );
				return $stat && $stat['size'] === (int) $item['size'] && $read === (int) $item['len'] && hash_equals( hash_final( $hash ), (string) $item['sha256'] );
			}
		);
	}
	return array( 'same' => $same );
}

/**
 * Path of something in the working folder.
 *
 * @param array      $c   Context.
 * @param int|string $id  A line of the plan, or a name.
 * @param string     $end part (new), old, or aside.
 * @return string
 */
function wpshq_restore_kept( $c, $id, $end ) {
	return $c['work'] . '/' . ( is_int( $id ) ? sprintf( '%06d', $id ) : $id ) . '.' . $end;
}

/**
 * Takes in pieces: of files, by their line in the plan, of the plan itself ("files", "tables") and of rows ("s1").
 *
 * @param array $c     Context.
 * @param array $input items: id, at, size (the whole file's), data, gz, sha256.
 * @return array
 * @throws WPSHQ_Restore_Stop When a piece can't be stored.
 */
function wpshq_restore_put( $c, $input ) {
	wpshq_restore_before_switch( $c );
	$done = 0;
	foreach ( (array) ( $input['items'] ?? array() ) as $item ) {
		$id = $item['id'] ?? null;
		if ( ! is_int( $id ) && ( ! is_string( $id ) || ! preg_match( '/^(files|tables|s\d{1,9})$/D', $id ) ) || ( is_int( $id ) && $id < 1 ) ) {
			throw new WPSHQ_Restore_Stop( 'bad_request' );
		}
		$bytes = wpshq_restore_unpack( $item );
		if ( null === $bytes ) {
			throw new WPSHQ_Restore_Stop( 'broken_piece', (string) $id );
		}
		$full  = wpshq_restore_kept( $c, $id, 'part' );
		$error = wpshq_backup_in(
			$c['work'],
			function () use ( $full, $item, $bytes ) {
				return wpshq_restore_write( './' . basename( $full ), $full, (int) $item['at'], (int) $item['size'], $bytes );
			}
		);
		if ( '' !== $error ) {
			throw new WPSHQ_Restore_Stop( $error ?? 'not_allowed', (string) $id );
		}
		++$done;
	}
	return array( 'done' => $done );
}

/**
 * Writes a piece into a file of the folder PHP stands in, and reads it back.
 *
 * @param string $name  "./" and its name.
 * @param string $full  Its whole path.
 * @param int    $at    Where the piece belongs.
 * @param int    $size  How big the whole file gets.
 * @param string $bytes The piece.
 * @return string An error, or ''.
 */
function wpshq_restore_write( $name, $full, $at, $size, $bytes ) {
	$kind = wpshq_backup_kind( @lstat( $name ) );
	if ( '' !== $kind && 'file' !== $kind ) {
		return 'not_allowed';
	}
	// "x" never follows a link that appears in this moment.
	$file = wpshq_backup_open( $name, $full, '' === $kind ? 'x+b' : 'r+b' );
	if ( is_string( $file ) ) {
		return 'not_allowed' === $file ? $file : 'not_writable';
	}
	$stat  = fstat( $file );
	$end   = $at + strlen( $bytes );
	$error = '';
	if ( ! $stat || 1 !== $stat['nlink'] ) {
		$error = 'not_allowed'; // Another name of a file somewhere else.
	} elseif ( $at < 0 || $at > $stat['size'] || $end > $size ) {
		$error = 'bad_position';
	} elseif ( 0 !== fseek( $file, $at ) || strlen( $bytes ) !== fwrite( $file, $bytes ) || ! fflush( $file ) || ! ftruncate( $file, $end ) ) {
		$error = 'disk_full';
	} else {
		fseek( $file, $at );
		$hash = hash_init( 'sha256' );
		hash_update_stream( $hash, $file, strlen( $bytes ) );
		$error = hash_final( $hash ) === hash( 'sha256', $bytes ) ? '' : 'disk_full';
	}
	fclose( $file );
	return $error;
}

/**
 * The state of the switch.
 *
 * @param array $c Context.
 * @return array{phase: string, at: int, since: int} Phase: "0" nothing switched, "F" on the way, "S" switched, "R" on the way
 *                                                   back, "U" back, "K" and "X" cleaning up; at: lines of the plan that are ready.
 */
function wpshq_restore_journal( $c ) {
	$text = (string) @file_get_contents( $c['work'] . '/journal', false, null, 0, WPSHQ_RESTORE_HEAD );
	return array(
		'phase' => '' === $text ? '0' : $text[0],
		'since' => (int) substr( $text, 1, 12 ),
		'at'    => max( 0, (int) @filesize( $c['work'] . '/journal' ) - WPSHQ_RESTORE_HEAD ),
	);
}
// The journal's first line: the phase and when the site was switched. After it one letter per line of the plan.
const WPSHQ_RESTORE_HEAD = 16;

/**
 * Nothing may be sent once the switch has begun.
 *
 * @param array $c Context.
 * @throws WPSHQ_Restore_Stop When it has.
 */
function wpshq_restore_before_switch( $c ) {
	if ( '0' !== wpshq_restore_journal( $c )['phase'] ) {
		throw new WPSHQ_Restore_Stop( 'switched' );
	}
}

/**
 * A quoted table name of this restore: "n" for new tables, "o" for the ones they replaced. Table 0 counts what is loaded.
 *
 * @param array  $c Context.
 * @param string $kind n or o.
 * @param int    $i    Its place in the plan.
 * @return string
 */
function wpshq_restore_table( $c, $kind, $i ) {
	return '`wpshq' . $kind . '_' . $c['id'] . '_' . $i . '`';
}

/**
 * Whether a name is one of a restore's own tables.
 *
 * @param string $name Table.
 * @return bool
 */
function wpshq_restore_is_own_table( $name ) {
	return (bool) preg_match( '/^wpshq[no]_[0-9a-f]{8}_\d+$/iD', $name );
}

/**
 * Makes the table that counts what is loaded: per table the last segment, its rows, and 1 while rows are on their way that
 * can't be taken back, 2 when it is complete.
 *
 * @param array $c Context.
 */
function wpshq_restore_progress( $c ) {
	wpshq_backup_query( $c['db'], 'CREATE TABLE IF NOT EXISTS ' . wpshq_restore_table( $c, 'n', 0 ) . ' (t INT PRIMARY KEY, seq INT NOT NULL, loaded BIGINT NOT NULL, state INT NOT NULL)' );
}

/**
 * The plan's tables: 1, 2, 3 and so on, each this site's own.
 *
 * @param array $c Context.
 * @return array<int, array{name: string, gone: bool}> Gone: it is not in the backup and is moved out of the way.
 * @throws WPSHQ_Restore_Stop When one is not this site's.
 */
function wpshq_restore_tables( $c ) {
	$text = @file_get_contents( wpshq_restore_kept( $c, 'tables', 'part' ) );
	$list = false === $text ? array() : json_decode( $text, true );
	$out  = array();
	$site = $c['site'];
	foreach ( is_array( $list ) ? $list : array( null ) as $entry ) {
		$name = $entry['name'] ?? null;
		if ( ! is_string( $name ) || '' === $name || strlen( $name ) > 256 || in_array( $name, array_column( $out, 'name' ), true ) || in_array( $name, $site['others'], true ) || wpshq_restore_is_own_table( $name )
			|| ( ! str_starts_with( $name, $site['prefix'] ) && $name !== $site['users'] && $name !== $site['usermeta'] ) ) {
			throw new WPSHQ_Restore_Stop( 'not_allowed', is_string( $name ) ? $name : '' );
		}
		$out[ count( $out ) + 1 ] = array(
			'name' => $name,
			'gone' => ! empty( $entry['gone'] ) && ! wpshq_backup_is_sign_ins( $name ),
		);
	}
	return $out;
}

/**
 * Loads a table of the backup into a new one: segment 0 is its structure, 1 and on are its rows, "count" closes it.
 *
 * @param array $c     Context.
 * @param array $input table, seq, and structure and session, or data, gz and sha256, or part (a file from "put"), or count.
 * @return array{next: int, done?: bool}
 * @throws WPSHQ_Restore_Stop When it can't be loaded, with its name.
 */
function wpshq_restore_rows( $c, $input ) {
	wpshq_restore_before_switch( $c );
	$i      = (int) ( $input['table'] ?? 0 );
	$tables = wpshq_restore_tables( $c );
	if ( ! isset( $tables[ $i ] ) || $tables[ $i ]['gone'] ) {
		throw new WPSHQ_Restore_Stop( 'bad_request' );
	}
	$db = wpshq_restore_db( $c );
	try {
		wpshq_restore_progress( $c );
		return wpshq_restore_load( $c, $db, $tables, $i, $input );
	} catch ( RuntimeException $e ) {
		$codes = array(
			1115 => 'unknown_charset',
			1273 => 'unknown_collation',
			1286 => 'unknown_engine',
			1118 => 'row_format',
			1478 => 'row_format',
		);
		throw new WPSHQ_Restore_Stop( $codes[ $e->getCode() ] ?? wpshq_restore_database_error( $e->getCode() ), $tables[ $i ]['name'], $e->getCode() );
	} catch ( WPSHQ_Restore_Stop $e ) {
		$e->at = $tables[ $i ]['name'];
		throw $e;
	}
}

/**
 * The work of wpshq_restore_rows().
 *
 * @param array  $c      Context.
 * @param mysqli $db     Connection.
 * @param array  $tables From wpshq_restore_tables().
 * @param int    $i      The table.
 * @param array  $input  The request.
 * @return array
 * @throws WPSHQ_Restore_Stop When something is not as a backup writes it.
 */
function wpshq_restore_load( $c, $db, $tables, $i, $input ) {
	$name  = $tables[ $i ]['name'];
	$new   = wpshq_restore_table( $c, 'n', $i );
	$count = wpshq_restore_table( $c, 'n', 0 );
	$seq   = (int) ( $input['seq'] ?? 0 );
	$row   = wpshq_backup_query( $db, "SELECT seq, loaded, state FROM $count WHERE t = $i" )->fetch_row();
	if ( $row && 1 === (int) $row[2] ) {
		$row = null; // Cut off between rows that can't be taken back: begin the table again.
	}
	$next = $row ? (int) $row[0] + 1 : 0;
	if ( $seq !== $next ) {
		return array( 'next' => $next );
	}
	if ( 0 === $seq ) {
		if ( ( $input['session'] ?? null ) !== WPSHQ_BACKUP_SESSION ) {
			throw new WPSHQ_Restore_Stop( 'unknown_session' );
		}
		$sql = wpshq_restore_structure( $c, $db, (string) ( $input['structure'] ?? '' ), $tables, $i );
		wpshq_backup_query( $db, "DELETE FROM $count WHERE t = $i" );
		wpshq_backup_query( $db, "DROP TABLE IF EXISTS $new" );
		wpshq_backup_query( $db, $sql );
		// Some servers put another engine or row format in place of one they don't know, and only mention it.
		foreach ( wpshq_backup_query( $db, 'SHOW WARNINGS' )->fetch_all() as $warning ) {
			if ( in_array( (int) $warning[1], array( 1266, 1478 ), true ) ) {
				throw new WPSHQ_Restore_Stop( 1266 === (int) $warning[1] ? 'unknown_engine' : 'row_format', '', (int) $warning[1] );
			}
		}
		wpshq_backup_query( $db, "INSERT INTO $count VALUES ($i, 0, 0, 0)" );
		return array( 'next' => 1 );
	}
	if ( isset( $input['count'] ) ) {
		// Its own query, so that a slow count doesn't undo what is loaded.
		$there = (int) wpshq_backup_query( $db, "SELECT COUNT(*) FROM $new" )->fetch_row()[0];
		if ( (int) $row[1] !== (int) $input['count'] || $there !== (int) $input['count'] ) {
			throw new WPSHQ_Restore_Stop( 'row_count' );
		}
		wpshq_backup_query( $db, "UPDATE $count SET state = 2 WHERE t = $i" );
		return array(
			'next' => $next,
			'done' => true,
		);
	}
	$part = isset( $input['part'] ) ? 's' . (int) $input['part'] : null;
	if ( null === $part ) {
		$bytes = wpshq_restore_unpack( $input );
		if ( null === $bytes ) {
			throw new WPSHQ_Restore_Stop( 'broken_piece' );
		}
		$lines = fopen( 'php://memory', 'w+b' );
		fwrite( $lines, $bytes );
		rewind( $lines );
		unset( $bytes );
	} else {
		$lines = fopen( wpshq_restore_kept( $c, $part, 'part' ), 'rb' );
		if ( ! $lines ) {
			throw new WPSHQ_Restore_Stop( 'missing_part' );
		}
	}
	$engine = (string) wpshq_backup_query( $db, "SELECT ENGINE FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '" . trim( $new, '`' ) . "'" )->fetch_row()[0];
	$whole  = 'innodb' === strtolower( $engine );
	if ( $whole ) {
		wpshq_backup_query( $db, 'START TRANSACTION' );
	} else {
		wpshq_backup_query( $db, "UPDATE $count SET state = 1 WHERE t = $i" );
	}
	$loaded = 0;
	$head   = 'INSERT INTO ' . wpshq_backup_name( $name );
	while ( false !== ( $line = fgets( $lines ) ) ) { // phpcs:ignore Generic.CodeAnalysis.AssignmentInCondition
		if ( ! wpshq_restore_is_insert( $line, $head ) ) {
			throw new WPSHQ_Restore_Stop( 'not_allowed' );
		}
		wpshq_backup_query( $db, 'INSERT INTO ' . $new . substr( $line, strlen( $head ), -2 ) );
		$loaded += $db->affected_rows;
	}
	fclose( $lines );
	wpshq_backup_query( $db, "UPDATE $count SET seq = $seq, loaded = loaded + $loaded, state = 0 WHERE t = $i" );
	if ( $whole ) {
		wpshq_backup_query( $db, 'COMMIT' );
	}
	if ( null !== $part ) {
		unlink( wpshq_restore_kept( $c, $part, 'part' ) );
	}
	return array( 'next' => $next + 1 );
}

/**
 * Whether a line is one INSERT as a backup writes it, with written-out values and nothing else.
 *
 * @param string $line Line, with its line feed.
 * @param string $head INSERT INTO and the table's name.
 * @return bool
 */
function wpshq_restore_is_insert( $line, $head ) {
	if ( ! str_starts_with( $line, $head . ' (' ) || ! preg_match( '/\G(?:`(?:[^`]++|``)*+`(?:,(?=`)|(?=\))))*+\) VALUES \(/A', $line, $found, 0, strlen( $head ) + 2 ) ) {
		return false;
	}
	$at = strlen( $head ) + 2 + strlen( $found[0] );
	if ( ')' === ( $line[ $at ] ?? '' ) ) {
		return preg_match( '/\G\)(?:,\(\))*+;\n$/AD', $line, $found, 0, $at ) > 0; // A table of generated columns only.
	}
	while ( true ) {
		if ( "'" === ( $line[ $at ] ?? '' ) ) {
			++$at;
			while ( true ) {
				$at += strcspn( $line, "'\\", $at );
				if ( "'" === ( $line[ $at ] ?? '' ) ) {
					++$at;
					break;
				}
				if ( ! isset( $line[ $at + 1 ] ) ) {
					return false;
				}
				$at += 2;
			}
		} elseif ( preg_match( "/\\G(?:_[a-z0-9]++ )?X'/A", $line, $found, 0, $at ) ) {
			$at += strlen( $found[0] );
			$hex = strspn( $line, '0123456789abcdef', $at );
			$at += $hex + 1;
			if ( $hex % 2 || "'" !== ( $line[ $at - 1 ] ?? '' ) ) {
				return false;
			}
		} elseif ( preg_match( '/\G(?:NULL|-?\d++(?:\.\d++)?(?:e[+-]?\d++)?)/Ai', $line, $found, 0, $at ) ) {
			$at += strlen( $found[0] );
		} else {
			return false;
		}
		if ( ',' === ( $line[ $at ] ?? '' ) ) {
			++$at;
		} elseif ( ')' === ( $line[ $at ] ?? '' ) ) {
			if ( ";\n" === substr( $line, $at + 1 ) ) {
				return true;
			}
			if ( ',(' !== substr( $line, $at + 1, 2 ) ) {
				return false;
			}
			$at += 3;
		} else {
			return false;
		}
	}
}

/**
 * The CREATE TABLE of a backup for the new name. Foreign keys lose their names, which only one table in a database can have,
 * and point to the new tables; the switch renames both ends.
 *
 * @param array  $c      Context.
 * @param mysqli $db     Connection.
 * @param string $sql    As SHOW CREATE TABLE said it.
 * @param array  $tables From wpshq_restore_tables().
 * @param int    $i      The table.
 * @return string
 * @throws WPSHQ_Restore_Stop When it says more than what a table looks like.
 */
function wpshq_restore_structure( $c, $db, $sql, $tables, $i ) {
	preg_match_all( "/'(?:[^'\\\\]++|\\\\.)*+'|`(?:[^`]++|``)*+`|[^'`\"]++/s", $sql, $found );
	$parts = $found[0];
	$plain = '';
	foreach ( $parts as $part ) {
		$plain .= "'" === $part[0] || '`' === $part[0] ? '?' : $part;
	}
	if ( implode( '', $parts ) !== $sql || ! str_starts_with( $sql, 'CREATE TABLE ' . wpshq_backup_name( $tables[ $i ]['name'] ) . ' (' )
		|| preg_match( '/;|--|#|\/\*(?!!\d{5,6}\b)|\b(?:SELECT|DIRECTORY|CONNECTION|UNION|LOAD_FILE)\b|^CREATE TABLE\b.*\bTABLE\b/is', $plain ) ) {
		throw new WPSHQ_Restore_Stop( 'not_allowed' );
	}
	$parts[1] = wpshq_restore_table( $c, 'n', $i );
	// A name for a check has to be the only one in the database on MySQL.
	$checks = false === stripos( (string) $db->server_info, 'mariadb' ) ? '|CHECK' : '';
	$names  = array();
	foreach ( $tables as $n => $table ) {
		$names[ wpshq_backup_name( $table['name'] ) ] = wpshq_restore_table( $c, 'n', $n );
	}
	foreach ( $parts as $n => $part ) {
		if ( preg_match( '/\bCONSTRAINT $/D', $part ) && preg_match( '/^ (?:FOREIGN KEY' . $checks . ')\b/', $parts[ $n + 2 ] ?? '' ) ) {
			$parts[ $n ]     = substr( $part, 0, -strlen( 'CONSTRAINT ' ) );
			$parts[ $n + 1 ] = '';
		} elseif ( preg_match( '/\bREFERENCES $/D', $part ) && ! str_starts_with( $parts[ $n + 2 ] ?? '', '.' ) ) {
			$parts[ $n + 1 ] = $names[ $parts[ $n + 1 ] ] ?? $parts[ $n + 1 ];
		}
	}
	return implode( '', $parts );
}

/**
 * Whether somebody else has the site in maintenance now: an update is running.
 *
 * @param array $c Context.
 * @return bool
 */
function wpshq_restore_someone_updates( $c ) {
	$file = $c['site']['roots']['wordpress'] . '/.maintenance';
	clearstatcache();
	$text = (string) @file_get_contents( $file );
	// WordPress itself ignores the file after ten minutes.
	return '' !== $text && ! str_contains( $text, basename( $c['work'] ) ) && @filemtime( $file ) > time() - 600;
}

/**
 * Where the restore is, how many lines of the plan there are, and, once the site is switched, what it gained since.
 *
 * @param array $c Context.
 * @return array
 */
function wpshq_restore_state( $c ) {
	$journal = wpshq_restore_journal( $c );
	$free    = function_exists( 'disk_free_space' ) ? @disk_free_space( $c['work'] ) : false;
	return array(
		'phase'   => $journal['phase'],
		'since'   => $journal['since'],
		'expires' => WPSHQ_RESTORE_EXPIRES,
		'time'    => time(),
		'free'    => false === $free ? null : (int) $free,
		'gained'  => 'S' === $journal['phase'] ? wpshq_restore_gained( wpshq_restore_db( $c ), $c['site'], $journal['since'] ) : null,
	);
}

/**
 * What the site gained since a moment: a restore, or undoing one, loses it. Posts that only changed count as well.
 *
 * @param mysqli $db    Connection.
 * @param array  $site  prefix and users.
 * @param int    $since Unix time.
 * @return array{posts: int, comments: int, orders: int, users: int}
 */
function wpshq_restore_gained( $db, $site, $since ) {
	$since = "'" . gmdate( 'Y-m-d H:i:s', $since ) . "'";
	$count = function ( $table, $where ) use ( $db ) {
		try {
			return (int) wpshq_backup_query( $db, 'SELECT COUNT(*) FROM ' . wpshq_backup_name( $table ) . ' WHERE ' . $where )->fetch_row()[0];
		} catch ( RuntimeException $e ) {
			return 0; // Not every site has every table.
		}
	};
	$posts = $site['prefix'] . 'posts';
	return array(
		'posts'    => $count( $posts, "post_modified_gmt >= $since AND post_status NOT IN ('auto-draft', 'inherit') AND post_type NOT IN ('revision', 'shop_order', 'shop_order_refund', 'shop_order_placehold', 'scheduled-action', 'customize_changeset', 'oembed_cache')" ),
		'comments' => $count( $site['prefix'] . 'comments', "comment_date_gmt >= $since AND comment_type IN ('', 'comment', 'review', 'pingback', 'trackback')" ),
		// WooCommerce keeps orders in one of two places, or in both.
		'orders'   => max(
			$count( $posts, "post_type = 'shop_order' AND post_date_gmt >= $since AND post_status <> 'auto-draft'" ),
			$count( $site['prefix'] . 'wc_orders', "type = 'shop_order' AND date_created_gmt >= $since AND status <> 'auto-draft'" )
		),
		'users'    => $count( $site['users'], "user_registered >= $since" ),
	);
}

function wpshq_restore_switch( $c ) {
	throw new WPSHQ_Restore_Stop( 'not_yet' );
}
function wpshq_restore_settle( $c ) {
	throw new WPSHQ_Restore_Stop( 'not_yet' );
}
function wpshq_restore_undo( $c ) {
	throw new WPSHQ_Restore_Stop( 'not_yet' );
}
function wpshq_restore_maintenance( $c, $on ) {
}
function wpshq_restore_phase( $c, $phase ) {
	file_put_contents( $c['work'] . '/journal', $phase );
}

/**
 * Deletes the old files and tables: the restore stays.
 *
 * @param array $c Context.
 * @return array
 * @throws WPSHQ_Restore_Stop When the site is not switched.
 */
function wpshq_restore_keep( $c ) {
	if ( ! in_array( wpshq_restore_journal( $c )['phase'], array( 'S', 'K' ), true ) ) {
		throw new WPSHQ_Restore_Stop( 'not_switched' );
	}
	wpshq_restore_phase( $c, 'K' );
	return array( 'done' => wpshq_restore_clean( $c ) );
}

/**
 * Deletes everything that was sent. The site is as it was.
 *
 * @param array $c Context.
 * @return array
 * @throws WPSHQ_Restore_Stop When the site is switched, or half.
 */
function wpshq_restore_discard( $c ) {
	if ( ! in_array( wpshq_restore_journal( $c )['phase'], array( '0', 'U', 'X' ), true ) ) {
		throw new WPSHQ_Restore_Stop( 'switched' );
	}
	wpshq_restore_phase( $c, 'X' );
	return array( 'done' => wpshq_restore_clean( $c ) );
}

/**
 * Deletes this restore's tables and its working folder, as far as the time allows. What says how far it is goes last.
 *
 * @param array $c Context.
 * @return bool Whether all of it is gone.
 */
function wpshq_restore_clean( $c ) {
	$db = wpshq_restore_db( $c );
	wpshq_restore_maintenance( $c, false );
	$checks = wpshq_backup_query( $db, 'SELECT @@SESSION.foreign_key_checks' )->fetch_row()[0];
	wpshq_backup_query( $db, 'SET SESSION foreign_key_checks = 0' );
	foreach ( wpshq_backup_query( $db, 'SHOW TABLES' )->fetch_all() as $row ) {
		if ( wpshq_restore_is_own_table( $row[0] ) && $c['id'] === strtolower( substr( $row[0], 7, 8 ) ) ) {
			if ( wpshq_restore_late( $c ) ) {
				return false;
			}
			wpshq_backup_query( $db, 'DROP TABLE IF EXISTS ' . wpshq_backup_name( $row[0] ) );
		}
	}
	wpshq_backup_query( $db, 'SET SESSION foreign_key_checks = ' . (int) $checks );
	return wpshq_restore_empty( $c, $c['work'], array( 'journal', 'site.php', 'index.php', '.htaccess', 'web.config', 'lock' ) )
		&& wpshq_restore_empty( $c, $c['work'], array() ) && rmdir( $c['work'] );
}

/**
 * Empties a folder without ever following a link out of it.
 *
 * @param array    $c    Context.
 * @param string   $dir  Folder (real path).
 * @param string[] $last Names to leave.
 * @return bool
 */
function wpshq_restore_empty( $c, $dir, $last ) {
	$names = wpshq_backup_in(
		$dir,
		function () {
			return @scandir( '.' );
		}
	);
	$gone  = is_array( $names );
	foreach ( array_diff( $gone ? $names : array(), array( '.', '..' ), $last ) as $name ) {
		if ( wpshq_restore_late( $c ) ) {
			return false;
		}
		$folder = 'dir' === wpshq_backup_kind( @lstat( $dir . '/' . $name ) );
		if ( $folder ) {
			wpshq_backup_in(
				$dir,
				function () use ( $name ) {
					return is_link( './' . $name ) || @chmod( './' . $name, 0700 );
				}
			);
			$gone = wpshq_restore_empty( $c, $dir . '/' . $name, array() ) && $gone;
		}
		$gone = true === wpshq_backup_in(
			$dir,
			function () use ( $name, $folder ) {
				return $folder ? @rmdir( './' . $name ) : @unlink( './' . $name );
			}
		) && $gone;
	}
	return $gone;
}

// Asked for by its own address, not loaded by the connector.
if ( ! defined( 'ABSPATH' ) ) {
	wpshq_restore_door();
}
