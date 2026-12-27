<?php
/**
 * WP Sites HQ connector: a site's database, for a backup (abilities.php decides who may ask).
 *
 * Rows come as SQL that puts back the same bytes: one INSERT per line, line breaks escaped, everything that is not plain
 * UTF-8 text as hex. Load it in a session set up as backup-start's database.session says. A table name from a request is
 * only ever compared with the names the database itself lists; it never becomes part of a query otherwise.
 *
 * @package WPSitesHQ\Connector
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

// How a session has to be set up to load the rows and structures as they were read, one statement each.
const WPSHQ_BACKUP_SESSION = array(
	'SET NAMES utf8mb4',
	"SET SESSION sql_mode='NO_AUTO_VALUE_ON_ZERO,ALLOW_INVALID_DATES', time_zone='+00:00', foreign_key_checks=0, unique_checks=0",
);
// Rows looked at per query at most, with a key and without, and bytes per INSERT: a loading server must accept the
// statement (max_allowed_packet).
const WPSHQ_BACKUP_ROWS      = 5000;
const WPSHQ_BACKUP_COUNTED   = 50000;
const WPSHQ_BACKUP_STATEMENT = 262144;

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
 * Runs $read inside one read-only snapshot, in a session that shows the stored bytes: UTC for TIMESTAMP, no conversion
 * of text, no SQL mode that changes what is shown. No query may run longer than the request does: PHP does not notice when
 * the app gives up, and the database would go on. The session is the site's own, so it is put back afterwards.
 *
 * @param callable $read Gets the mysqli connection.
 * @return mixed What $read returns.
 * @throws RuntimeException When the database cannot be read.
 */
function wpshq_backup_reading( $read ) {
	global $wpdb;
	$db   = $wpdb->dbh;
	$vars = array( 'character_set_client', 'character_set_results', 'collation_connection', 'sql_mode', 'time_zone', 'sql_quote_show_create' );
	$was  = wpshq_backup_query( $db, 'SELECT @@SESSION.' . implode( ', @@SESSION.', $vars ) )->fetch_row();
	// MariaDB counts in seconds, MySQL in milliseconds. A server that knows neither has no limit.
	list( $limit, $second ) = false !== stripos( (string) $db->server_info, 'mariadb' ) ? array( 'max_statement_time', 1 ) : array( 'max_execution_time', 1000 );
	$limited                = null;
	try {
		$limited = wpshq_backup_query( $db, 'SELECT @@SESSION.' . $limit )->fetch_row()[0];
		wpshq_backup_query( $db, 'SET SESSION ' . $limit . ' = ' . wpshq_backup_limits()['seconds'] * $second );
	} catch ( RuntimeException $e ) {
		$limited = null;
	}
	try {
		wpshq_backup_query( $db, "SET NAMES utf8mb4, character_set_results = NULL, sql_mode = 'ALLOW_INVALID_DATES', time_zone = '+00:00', sql_quote_show_create = 1" );
		// A snapshot needs this level, and hosts change the default. It holds for the next transaction only.
		wpshq_backup_query( $db, 'SET TRANSACTION ISOLATION LEVEL REPEATABLE READ' );
		wpshq_backup_query( $db, 'START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY' );
		return $read( $db );
	} finally {
		$back = array();
		foreach ( $vars as $i => $var ) {
			$back[] = $var . ' = ' . ( null === $was[ $i ] ? 'NULL' : wpshq_backup_quote( $was[ $i ] ) );
		}
		$back[5] = 'sql_quote_show_create = ' . (int) $was[5];
		if ( null !== $limited ) {
			$back[] = $limit . ' = ' . (float) $limited;
		}
		try {
			wpshq_backup_query( $db, 'ROLLBACK' );
			wpshq_backup_query( $db, 'SET ' . implode( ', ', $back ) );
		} catch ( RuntimeException $e ) {
			$db->close(); // A session in a state nobody expects is worse than none: WordPress connects again.
		}
	}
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
 * What the database has for this site, and what it has that is left out.
 *
 * @param mysqli $db Connection.
 * @return array{tables: array<string, array>, left_out: array[]} Tables as information_schema.TABLES lists them.
 */
function wpshq_backup_site_tables( $db ) {
	global $wpdb;
	$prefix = $wpdb->base_prefix;
	// Where the server ignores the case of table names, "WP_posts" may be stored as "wp_posts".
	$fold  = '0' !== (string) wpshq_backup_query( $db, 'SELECT @@lower_case_table_names' )->fetch_row()[0];
	$plain = function ( $name ) use ( $fold ) {
		return $fold ? strtolower( $name ) : $name;
	};
	$found = array();
	$rest  = array();
	foreach ( wpshq_backup_all( $db, 'SELECT TABLE_NAME, TABLE_TYPE, ENGINE, TABLE_ROWS, DATA_LENGTH FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE()' ) as $row ) {
		if ( str_starts_with( $plain( $row['table_name'] ), $plain( $prefix ) ) ) {
			$found[ $plain( $row['table_name'] ) ] = $row;
		} else {
			$rest[ $plain( $row['table_name'] ) ] = $row;
		}
	}
	// Another WordPress whose prefix starts with ours ("wp_" and "wp_shop_"). All four, because a plugin may well have a
	// table called wp_something_options. "wp_2_" is a site of this network.
	$others = array();
	foreach ( array_keys( $found ) as $name ) {
		$name  = (string) $name;
		$other = substr( $name, 0, -strlen( 'options' ) );
		if ( str_ends_with( $name, 'options' ) && $other !== $plain( $prefix ) && isset( $found[ $other . 'posts' ], $found[ $other . 'postmeta' ], $found[ $other . 'term_taxonomy' ] )
			&& ! ( is_multisite() && preg_match( '/^\d+_$/D', substr( $other, strlen( $prefix ) ) ) ) ) {
			$others[] = $other;
		}
	}
	$out = array(
		'tables'   => array(),
		'left_out' => array(),
	);
	foreach ( $found as $name => $row ) {
		$why = 'VIEW' === $row['table_type'] || 'SEQUENCE' === $row['table_type'] ? strtolower( $row['table_type'] ) : '';
		foreach ( $others as $other ) {
			$why = str_starts_with( (string) $name, $other ) ? 'other_site' : $why;
		}
		if ( '' === $why ) {
			$out['tables'][ $row['table_name'] ] = $row;
		} else {
			$out['left_out'][] = wpshq_backup_left_out_name( 'other_site' === $why ? 'table' : $why, $row['table_name'], $why );
		}
	}
	// CUSTOM_USER_TABLE and CUSTOM_USER_META_TABLE can name any table, also one that several sites share.
	foreach ( array( $wpdb->users, $wpdb->usermeta ) as $name ) {
		$row = $rest[ $plain( $name ) ] ?? null;
		if ( isset( $found[ $plain( $name ) ] ) ) {
			continue;
		}
		if ( $row && 'BASE TABLE' === $row['table_type'] && wpshq_backup_users_alone( $db, ( $found + $rest )[ $plain( $wpdb->usermeta ) ] ?? null ) ) {
			$out['tables'][ $row['table_name'] ] = $row;
		} else {
			$out['left_out'][] = wpshq_backup_left_out_name( 'table', $name, $row ? 'shared_users' : 'other_database' );
		}
		unset( $rest[ $plain( $name ) ] );
	}
	foreach ( $rest as $row ) {
		$out['left_out'][] = wpshq_backup_left_out_name( in_array( $row['table_type'], array( 'VIEW', 'SEQUENCE' ), true ) ? strtolower( $row['table_type'] ) : 'table', $row['table_name'], 'other_prefix' );
	}
	return $out;
}

/**
 * Whether users with another prefix belong to this site alone. Every site keeps a user's role under its own prefix, so
 * what else is in there tells. A plugin's name that looks like another site's counts as one: then the tables are only named.
 *
 * @param mysqli     $db   Connection.
 * @param array|null $meta The table of user details, when it is in this database.
 * @return bool
 */
function wpshq_backup_users_alone( $db, $meta ) {
	global $wpdb;
	if ( ! $meta ) {
		return false;
	}
	$keys = array_column( wpshq_backup_query( $db, 'SELECT DISTINCT meta_key FROM ' . wpshq_backup_name( $meta['table_name'] ) . " WHERE meta_key LIKE '%capabilities'" )->fetch_all(), 0 );
	$ours = preg_grep( '/^' . preg_quote( $wpdb->base_prefix, '/' ) . ( is_multisite() ? '(\d+_)?' : '' ) . 'capabilities$/D', $keys );
	return $keys && count( $ours ) === count( $keys );
}

/**
 * Whether two pages of a table inside one transaction are of one moment.
 *
 * @param array $row From wpshq_backup_site_tables().
 * @return bool
 */
function wpshq_backup_has_snapshot( $row ) {
	return 'innodb' === strtolower( (string) $row['engine'] );
}

/**
 * An entry of left_out that is not a file.
 *
 * @param string $what table, rows (the table comes without them), view, sequence, trigger, procedure, function or event.
 * @param string $name Its name.
 * @param string $why  Why.
 * @return array
 */
function wpshq_backup_left_out_name( $what, $name, $why ) {
	return array(
		'what' => $what,
		'root' => null,
		'path' => $name,
		'why'  => $why,
	);
}

/**
 * Reading order: parents before their details, so a row added meanwhile leaves a detail too many, not a post without one.
 *
 * @param string $name Table without the prefix.
 * @return int
 */
function wpshq_backup_rank( $name ) {
	$name = (string) preg_replace( '/^\d+_/', '', $name );
	foreach ( array(
		'/^users$/D',
		'/^(posts|comments|terms|term_taxonomy|links)$/D',
		'/^(user|post|comment|term)meta$|^term_relationships$/D',
		'/^(wc_orders|woocommerce_order_items)$/D',
		'/^(wc_order|woocommerce_order)/',
	) as $rank => $pattern ) {
		if ( preg_match( $pattern, $name ) ) {
			return $rank;
		}
	}
	return 9;
}

/**
 * The database for backup-start.
 *
 * @param mysqli $db Connection.
 * @return array{server: array, tables: array[], left_out: array[], uploads: string[]} Uploads: the folders a network's other
 *                                                                                     sites were given in the database.
 */
function wpshq_backup_database( $db ) {
	global $wpdb;
	$version = (string) wpshq_backup_query( $db, 'SELECT VERSION()' )->fetch_row()[0];
	$found   = wpshq_backup_site_tables( $db );
	$shapes  = wpshq_backup_shapes( $db, null );
	$tables  = array();
	$uploads = array();
	foreach ( $found['tables'] as $name => $row ) {
		$name     = (string) $name;
		$key      = $shapes[ $name ]['key'] ?? array();
		$tables[] = array(
			'name'     => $name,
			'rows'     => (int) $row['table_rows'],
			'bytes'    => (int) $row['data_length'],
			'key'      => $key,
			'paged'    => $key ? 'key' : 'count',
			'engine'   => (string) $row['engine'],
			'snapshot' => wpshq_backup_has_snapshot( $row ),
		);
		if ( wpshq_backup_is_sign_ins( $name ) ) {
			$found['left_out'][] = wpshq_backup_left_out_name( 'rows', $name, 'sign_ins' );
		}
		if ( is_multisite() && preg_match( '/^\d+_options$/D', substr( $name, strlen( $wpdb->base_prefix ) ) ) ) {
			$uploads = array_merge( $uploads, array_column( wpshq_backup_query( $db, 'SELECT option_value FROM ' . wpshq_backup_name( $name ) . " WHERE option_name = 'upload_path' AND option_value <> ''" )->fetch_all(), 0 ) );
		}
	}
	$rank = function ( $name ) use ( $wpdb ) {
		return array( $name === $wpdb->users ? 0 : ( $name === $wpdb->usermeta ? 2 : wpshq_backup_rank( substr( $name, strlen( $wpdb->base_prefix ) ) ) ), $name );
	};
	usort(
		$tables,
		function ( $a, $b ) use ( $rank ) {
			return $rank( $a['name'] ) <=> $rank( $b['name'] );
		}
	);
	foreach ( wpshq_backup_all( $db, 'SELECT TRIGGER_NAME, EVENT_OBJECT_TABLE FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = DATABASE()' ) as $row ) {
		if ( isset( $found['tables'][ $row['event_object_table'] ] ) ) {
			$found['left_out'][] = wpshq_backup_left_out_name( 'trigger', $row['trigger_name'], 'trigger' );
		}
	}
	// They have no prefix, so whose they are can't be told. The database shows only those its user may see.
	foreach ( array(
		'routine' => 'SELECT ROUTINE_TYPE what, ROUTINE_NAME name FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE()',
		'event'   => "SELECT 'event' what, EVENT_NAME name FROM information_schema.EVENTS WHERE EVENT_SCHEMA = DATABASE()",
	) as $kind => $query ) {
		try {
			foreach ( wpshq_backup_all( $db, $query ) as $row ) {
				$found['left_out'][] = wpshq_backup_left_out_name( strtolower( $row['what'] ), $row['name'], strtolower( $row['what'] ) );
			}
		} catch ( RuntimeException $e ) {
			$found['left_out'][] = wpshq_backup_left_out_name( $kind, '*', 'unreadable' );
		}
	}
	return array(
		'server'   => array(
			'server'  => false !== stripos( $version, 'mariadb' ) ? 'MariaDB' : 'MySQL',
			'version' => $version,
			'charset' => (string) $wpdb->charset,
			'session' => WPSHQ_BACKUP_SESSION,
		),
		'tables'   => $tables,
		'left_out' => $found['left_out'],
		'uploads'  => $uploads,
	);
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
 * Columns and paging key of a table, or of every table.
 *
 * The key is the primary key, or a unique key without NULL, of types that compare with a written value the way they are
 * sorted. An ENUM is sorted by its position but compared as text, so a table with one in its key is paged by counting. So is
 * one whose key holds only the start of a value or a hash of it, or runs backwards: the server then sorts by itself, and
 * only by the first kilobyte of each value.
 *
 * @param mysqli      $db    Connection.
 * @param string|null $table A name the database listed.
 * @return array<string, array{columns: array<string, array>, key: string[], index: string}>
 */
function wpshq_backup_shapes( $db, $table ) {
	$where  = ' WHERE TABLE_SCHEMA = DATABASE()' . ( null === $table ? '' : ' AND TABLE_NAME = ' . wpshq_backup_quote( $table ) );
	$shapes = array();
	foreach ( wpshq_backup_all( $db, 'SELECT TABLE_NAME, COLUMN_NAME, DATA_TYPE, CHARACTER_SET_NAME, EXTRA FROM information_schema.COLUMNS' . $where . ' ORDER BY TABLE_NAME, ORDINAL_POSITION' ) as $row ) {
		$type    = strtolower( $row['data_type'] );
		$charset = strtolower( (string) $row['character_set_name'] );
		$shapes[ $row['table_name'] ]['columns'][ $row['column_name'] ] = array(
			'kind'      => wpshq_backup_column_kind( $type, $charset ),
			'charset'   => $charset,
			'sorts'     => ! in_array( $type, array( 'enum', 'set', 'bit', 'json', 'vector' ), true ) && ! str_contains( $type, 'geom' ),
			'generated' => (bool) preg_match( '/\b(VIRTUAL|STORED|PERSISTENT)\b/i', $row['extra'] ),
		);
	}
	$keys = array();
	foreach ( wpshq_backup_all( $db, 'SELECT * FROM information_schema.STATISTICS' . $where . ' AND NON_UNIQUE = 0 ORDER BY TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX' ) as $row ) {
		$column = $shapes[ $row['table_name'] ]['columns'][ (string) $row['column_name'] ] ?? null;
		$good   = $column && $column['sorts'] && 'BTREE' === $row['index_type'] && null === $row['sub_part'] && 'A' === $row['collation'] && 'YES' !== $row['nullable'] && 'NO' !== ( $row['is_visible'] ?? '' ) && 'YES' !== ( $row['ignored'] ?? '' );
		$keys[ $row['table_name'] ][ $row['index_name'] ][] = $good ? $row['column_name'] : null;
	}
	foreach ( $shapes as $name => $shape ) {
		$good            = array_filter(
			$keys[ $name ] ?? array(),
			function ( $columns ) {
				return ! in_array( null, $columns, true );
			}
		);
		$index           = isset( $good['PRIMARY'] ) ? 'PRIMARY' : (string) key( $good );
		$shapes[ $name ] = $shape + array(
			'key'   => $good[ $index ] ?? array(),
			'index' => $index,
		);
	}
	return $shapes;
}

/**
 * How a column's values are written: number, float, text or hex.
 *
 * @param string $type    DATA_TYPE.
 * @param string $charset Its character set, '' when it has none.
 * @return string
 */
function wpshq_backup_column_kind( $type, $charset ) {
	// PHP hands out a BIT as a decimal number, not as its bytes.
	if ( in_array( $type, array( 'tinyint', 'smallint', 'mediumint', 'int', 'bigint', 'decimal', 'bit' ), true ) ) {
		return 'number';
	}
	if ( 'float' === $type || 'double' === $type ) {
		return 'float';
	}
	// Dates, UUID and INET are plain text here; JSON has no character set of its own in MySQL and is always UTF-8.
	$text = array( 'date', 'datetime', 'timestamp', 'time', 'year', 'uuid', 'inet4', 'inet6', 'json' );
	return ( '' !== $charset && 'binary' !== $charset ) || in_array( $type, $text, true ) ? 'text' : 'hex';
}

/**
 * What to select for a column. FLOAT is shown rounded to six digits; times 1e0 it is a DOUBLE, which is shown in full.
 *
 * @param string $name   Column.
 * @param array  $column From wpshq_backup_shapes().
 * @return string
 */
function wpshq_backup_select( $name, $column ) {
	return wpshq_backup_name( $name ) . ( 'float' === $column['kind'] ? ' * 1e0' : '' );
}

/**
 * A stored value as SQL that gives the same bytes back.
 *
 * @param array       $column From wpshq_backup_shapes().
 * @param string|null $value  Bytes as the server sent them.
 * @return string
 */
function wpshq_backup_literal( $column, $value ) {
	if ( null === $value ) {
		return 'NULL';
	}
	if ( 'number' === $column['kind'] || 'float' === $column['kind'] ) {
		// Only digits go into a query unquoted; this value may come from a request.
		if ( preg_match( '/^-?\d+(\.\d+)?(e[+-]?\d+)?$/Di', $value ) ) {
			return 'float' === $column['kind'] && false === stripos( $value, 'e' ) ? $value . 'e0' : $value; // -0 is a negative zero only as a float.
		}
		return "''";
	}
	if ( '' === $value ) {
		return "''";
	}
	$charset = $column['charset'];
	if ( 'text' === $column['kind'] ) {
		$utf8 = '' === $charset || 'ascii' === $charset || str_starts_with( $charset, 'utf8' );
		if ( $utf8 ? preg_match( '//u', $value ) : ( 'latin1' === $charset && ! preg_match( '/[\x80-\xff]/', $value ) ) ) {
			return wpshq_backup_quote( $value );
		}
	}
	return ( 'text' === $column['kind'] && '' !== $charset ? '_' . $charset . ' ' : '' ) . "X'" . bin2hex( $value ) . "'";
}

/**
 * The same for a comparison with a key column: text always in the column's own character set, so its collation decides.
 *
 * @param array  $column From wpshq_backup_shapes().
 * @param string $value  Bytes.
 * @return string
 */
function wpshq_backup_key_literal( $column, $value ) {
	return 'text' === $column['kind'] && '' !== $column['charset'] ? '_' . $column['charset'] . " X'" . bin2hex( $value ) . "'" : wpshq_backup_literal( $column, $value );
}

/**
 * Where a page starts. "k:<hex>,<hex>" are the key values of the last row read, "o:<n>" a number of rows.
 *
 * @param array $shape From wpshq_backup_shapes().
 * @param mixed $after "next" of the page before.
 * @return array|int|null Key values, a count, or null when it does not fit this table.
 */
function wpshq_backup_after( $shape, $after ) {
	if ( null === $after || '' === $after ) {
		return $shape['key'] ? array() : 0;
	}
	if ( ! $shape['key'] ) {
		return preg_match( '/^o:(\d{1,18})$/D', $after, $m ) ? (int) $m[1] : null;
	}
	if ( strlen( $after ) > 16384 || ! preg_match( '/^k:((?:[0-9a-f]{2})*(?:,(?:[0-9a-f]{2})*)*)$/D', $after, $m ) ) {
		return null;
	}
	$values = array_map( 'hex2bin', explode( ',', $m[1] ) );
	return count( $values ) === count( $shape['key'] ) ? $values : null;
}

/**
 * WHERE, ORDER BY and LIMIT of a page.
 *
 * `(a, b) > (1, 2)` reads the whole index from its start on MySQL, so it is written out, with a first condition the
 * index can use.
 *
 * @param array     $shape From wpshq_backup_shapes().
 * @param array|int $after From wpshq_backup_after().
 * @param int       $limit Rows.
 * @return string Starts with the index hint.
 */
function wpshq_backup_page( $shape, $after, $limit ) {
	if ( ! $shape['key'] ) {
		// Without indexes, or the order of the rows could depend on the columns asked for.
		return ' USE INDEX () LIMIT ' . $limit . ' OFFSET ' . (int) $after;
	}
	$where = '';
	for ( $i = count( $after ) - 1; $i >= 0; $i-- ) {
		$name  = wpshq_backup_name( $shape['key'][ $i ] );
		$value = wpshq_backup_key_literal( $shape['columns'][ $shape['key'][ $i ] ], $after[ $i ] );
		$where = '' === $where ? "$name > $value" : "$name >= $value AND ($name > $value OR ($name = $value AND $where))";
	}
	return ' FORCE INDEX (' . wpshq_backup_name( $shape['index'] ) . ')' . ( '' === $where ? '' : ' WHERE ' . $where )
		. ' ORDER BY ' . implode( ', ', array_map( 'wpshq_backup_name', $shape['key'] ) ) . ' LIMIT ' . $limit;
}

/**
 * Rows of the tables asked for, all from this moment, until the answer is full.
 *
 * @param mysqli  $db     Connection inside wpshq_backup_reading().
 * @param array[] $wanted Input "tables".
 * @param int     $bytes  Bytes before compression.
 * @return array Output of backup-read-rows.
 */
function wpshq_backup_rows( $db, $wanted, $bytes ) {
	$out    = array(
		'parts'    => array(),
		'snapshot' => time(),
	);
	$tables = wpshq_backup_site_tables( $db )['tables'];
	foreach ( $wanted as $want ) {
		$name  = $want['name'];
		$after = $want['after'] ?? null;
		if ( $out['parts'] && ( $bytes <= 0 || microtime( true ) > wpshq_backup_limits()['deadline'] ) ) {
			break;
		}
		$part = array(
			'rows'           => 0,
			'next'           => $after,
			'done'           => false,
			'structure'      => null,
			'structure_hash' => null,
			'error'          => null,
		);
		$sql  = '';
		if ( ! isset( $tables[ $name ] ) ) {
			$part['error'] = 'not_allowed';
		} else {
			try {
				$name = (string) $tables[ $name ]['table_name'];
				$part = wpshq_backup_table( $db, $tables[ $name ], $after, $bytes, ! $out['parts'], $sql );
			} catch ( RuntimeException $e ) {
				$sql           = '';
				$codes         = array(
					1146 => 'missing',
					1412 => 'changed', // Its structure changed after the snapshot began.
					1969 => 'timeout', // MariaDB, and MySQL.
					3024 => 'timeout',
				);
				$part['error'] = $codes[ $e->getCode() ] ?? 'unreadable';
			}
		}
		$full = ! $part['done'] && null === $part['error'];
		if ( $full && 0 === $part['rows'] && $out['parts'] ) {
			break; // Not one row fits any more: the next request starts with it.
		}
		$bytes         -= strlen( $sql );
		$out['parts'][] = array( 'table' => $name ) + wpshq_backup_pack( $sql ) + $part;
		if ( $full ) {
			break;
		}
	}
	return $out;
}

/**
 * Rows of one table.
 *
 * @param mysqli      $db    Connection.
 * @param array       $row   The table, from wpshq_backup_site_tables().
 * @param string|null $after "next" of the page before.
 * @param int         $bytes Bytes left in this answer.
 * @param bool        $first Nothing is in the answer yet: at least one row then, whatever its size.
 * @param string      $sql   The rows.
 * @return array rows, next, done, structure, structure_hash, error.
 */
function wpshq_backup_table( $db, $row, $after, $bytes, $first, &$sql ) {
	$table = (string) $row['table_name'];
	$part  = array(
		'rows'           => 0,
		'next'           => $after,
		'done'           => false,
		'structure'      => null,
		'structure_hash' => null,
		'error'          => null,
	);
	// From here to the end of the transaction nobody can change the structure: it and the rows belong together.
	wpshq_backup_query( $db, 'SELECT 1 FROM ' . wpshq_backup_name( $table ) . ' LIMIT 0' );
	$shape = wpshq_backup_shapes( $db, $table )[ $table ] ?? null;
	if ( ! $shape ) {
		throw new RuntimeException( 'gone', 1146 );
	}
	// These names are in every INSERT, and a statement is one line.
	if ( strpbrk( $table . implode( '', array_keys( $shape['columns'] ) ), "\r\n" ) ) {
		$part['error'] = 'line_break_in_name';
		return $part;
	}
	$from = wpshq_backup_after( $shape, $after );
	if ( null === $from ) {
		$part['error'] = 'bad_position';
		return $part;
	}
	$structure = (string) wpshq_backup_query( $db, 'SHOW CREATE TABLE ' . wpshq_backup_name( $table ) )->fetch_row()[1];
	// The counter for new rows is in there too, and is no change.
	$part['structure_hash'] = hash( 'sha256', (string) preg_replace( '/^(\) .*?) AUTO_INCREMENT=\d+/m', '$1', $structure, 1 ) );
	if ( null === $after || '' === $after ) {
		$part['structure'] = $structure;
	}
	if ( wpshq_backup_is_sign_ins( $table ) ) {
		$part['next'] = null;
		$part['done'] = true;
		return $part;
	}

	$select = array();
	$insert = array();
	$size   = array( '0' );
	foreach ( $shape['columns'] as $name => $column ) {
		$select[] = wpshq_backup_select( $name, $column );
		if ( ! $column['generated'] ) {
			$insert[] = wpshq_backup_name( $name );
			// Written length: text about as long as it is, hex twice, everything else short.
			$short  = 'number' === $column['kind'] || 'float' === $column['kind'];
			$plain  = 'text' === $column['kind'] && ( '' === $column['charset'] || str_starts_with( $column['charset'], 'utf8' ) );
			$size[] = $short ? '20' : 'IFNULL(LENGTH(' . wpshq_backup_name( $name ) . '), 0)' . ( $plain ? '' : ' * 2' ) . ' + 8';
		}
	}
	$columns = array_values( $shape['columns'] );
	$key     = array_map(
		function ( $name ) use ( $shape ) {
			return array_search( (string) $name, array_map( 'strval', array_keys( $shape['columns'] ) ), true );
		},
		$shape['key']
	);
	$head    = 'INSERT INTO ' . wpshq_backup_name( $table ) . ' (' . implode( ',', $insert ) . ') VALUES ';
	$source  = ' FROM ' . wpshq_backup_name( $table );
	$limits  = wpshq_backup_limits();
	$line    = 0; // Length of the INSERT being written; 0: none.
	// Measuring a row reads it, so with a key a few rows are measured first and more when they turn out small. Counting
	// starts from the table's first row at every query: there it is one good guess, from the average row.
	$most  = $shape['key'] ? WPSHQ_BACKUP_ROWS : WPSHQ_BACKUP_COUNTED;
	$limit = $shape['key'] ? 1 : (int) max( 1, min( $most, $bytes / max( 20, (int) $row['data_length'] / max( 1, (int) $row['table_rows'] ) ) ) );

	while ( true ) {
		// Sizes first: they decide how many rows fit, and a row too big for this server must not be fetched at all.
		$sizes = wpshq_backup_query( $db, 'SELECT ' . implode( ' + ', $size ) . $source . wpshq_backup_page( $shape, $from, $limit ) );
		$found = $sizes->num_rows;
		$count = 0;
		$big   = 0;
		$used  = 0;
		$room  = $bytes - strlen( $sql );
		while ( $count < $found ) {
			$row_size = (int) $sizes->fetch_row()[0];
			if ( $row_size > $room && ! ( $first && 0 === $part['rows'] + $count ) ) {
				break;
			}
			$big   = max( $big, $row_size );
			$room -= $row_size;
			$used += $row_size;
			++$count;
		}
		$sizes->free();
		// A row exists as often as an answer does (wpshq_backup_limits()).
		if ( $big > $limits['chunk'] && $big > $limits['free'] / 6 ) {
			$part['error'] = 'row_too_large';
			break;
		}
		if ( $count ) {
			$result = wpshq_backup_query( $db, 'SELECT ' . implode( ', ', $select ) . $source . wpshq_backup_page( $shape, $from, $count ), MYSQLI_USE_RESULT );
			$last   = null;
			$before = $part['rows'];
			while ( $values_of = $result->fetch_row() ) { // phpcs:ignore Generic.CodeAnalysis.AssignmentInCondition
				$last   = array();
				$values = '';
				foreach ( $key as $i ) {
					$last[] = (string) $values_of[ $i ];
				}
				foreach ( $columns as $i => $column ) {
					if ( ! $column['generated'] ) {
						$values         .= ( '' === $values ? '(' : ',' ) . wpshq_backup_literal( $column, $values_of[ $i ] );
						$values_of[ $i ] = null; // A big value is needed only once.
					}
				}
				$values = ( '' === $values ? '(' : $values ) . ')';
				if ( $line && $line + strlen( $values ) > WPSHQ_BACKUP_STATEMENT ) {
					$sql .= ";\n";
					$line = 0;
				}
				$sql  .= $line ? ',' : $head;
				$sql  .= $values;
				$line += strlen( $values ) + ( $line ? 1 : strlen( $head ) );
				++$part['rows'];
			}
			$result->free();
			// fetch_row() ends the same way after the last row and after a lost connection.
			if ( $db->errno ) {
				throw new RuntimeException( 'read failed', (int) $db->errno );
			}
			if ( null !== $last ) {
				$from = $shape['key'] ? $last : (int) $from + $part['rows'] - $before;
			}
		}
		// Without a snapshot rows can arrive between two queries: then only one that finds nothing more is the end.
		if ( 0 === $found || ( $count === $found && $found < $limit && wpshq_backup_has_snapshot( $row ) ) ) {
			$part['done'] = true;
			break;
		}
		// A guess that was too low is followed by another, but not to fill the last corner by counting again.
		$filled = $shape['key'] || $found < $limit ? strlen( $sql ) >= $bytes : 2 * strlen( $sql ) >= $bytes;
		if ( $count < $found || $filled || microtime( true ) > $limits['deadline'] ) {
			break;
		}
		$limit = (int) max( 1, min( $most, 8 * $limit, 1 + ceil( ( $bytes - strlen( $sql ) ) * $count / max( 1, $used ) ) ) );
	}
	$sql .= $line ? ";\n" : '';
	if ( $part['done'] ) {
		$part['next'] = null;
	} elseif ( $part['rows'] ) {
		$part['next'] = $shape['key'] ? 'k:' . implode( ',', array_map( 'bin2hex', $from ) ) : 'o:' . $from;
	}
	return $part;
}
