<?php
/**
 * WP Sites HQ connector: reading a site for a backup.
 *
 * Four tools that hand the site's files and database to the WP Sites HQ app, a few megabytes per request. Nothing is
 * written on the server: no archive, no temporary file, no option. Every answer stands alone and can be asked again.
 *
 * They read wp-config.php and every row, so who may call them is checked in five places: the ability is not in core's
 * REST API, the MCP tool list and tools/call hide it from every connection that is not the app's own (cm_operator_only),
 * its permission callback and its execute function both ask wpshq_backup_allowed(), and it is not marked read-only:
 * an app may run a read-only tool without asking anybody.
 *
 * @package WPSitesHQ\Connector
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

require_once __DIR__ . '/files.php';
require_once __DIR__ . '/rows.php';
require_once __DIR__ . '/begin.php';

// Bytes before compression one answer holds at most, and the smallest size a full server still gets.
const WPSHQ_BACKUP_CHUNK     = 4194304;
const WPSHQ_BACKUP_CHUNK_MIN = 65536;

/**
 * Whether the current user may read the whole site (of a network: every site).
 *
 * @return bool
 */
function wpshq_backup_user_may() {
	return current_user_can( is_multisite() ? 'manage_network' : 'manage_options' );
}

/**
 * Whether the tool list names the backup tools (cm_list_if). Not on the other sites of a network: they can't run there.
 *
 * @return bool
 */
function wpshq_backup_listed() {
	return wpshq_backup_user_may() && is_main_site();
}

/**
 * The one check: the app's own sign-in called this very tool, for a user who may read everything.
 * "This very tool": the one the app's message names, and no other code of the request.
 *
 * @param string $tool Tool name.
 * @return bool
 */
function wpshq_backup_allowed( $tool ) {
	return wpshq_is_operator_request() && WPSHQ_MCP_Server::called_tool() === 'classic-monks/' . $tool && wpshq_backup_user_may();
}

/**
 * Why a tool can't run, or null. Every execute function starts with it.
 *
 * @param string $tool Tool name.
 * @return WP_Error|null
 */
function wpshq_backup_refusal( $tool ) {
	global $wpdb;
	if ( ! wpshq_backup_allowed( $tool ) ) {
		return new WP_Error( 'cm_operator_only', __( 'Only the WP Sites HQ app can use this tool.', 'wp-sites-hq' ), array( 'status' => 403 ) );
	}
	if ( ! is_main_site() ) {
		$main = preg_replace( '#^https?://#', '', untrailingslashit( get_home_url( get_main_site_id() ) ) );
		/* translators: %s: address of the network's main site. */
		$text = 'restore-begin' === $tool ? __( 'This is one site in a network. Restore it from %s.', 'wp-sites-hq' ) : __( 'This is one site in a network. Back it up from %s.', 'wp-sites-hq' );
		return new WP_Error( 'cm_network_site', sprintf( $text, $main ), array( 'status' => 400 ) );
	}
	if ( ! class_exists( 'mysqli' ) || ! $wpdb->dbh instanceof mysqli ) {
		return new WP_Error( 'cm_backup_database', __( 'This site doesn\'t keep its data in MySQL or MariaDB the usual way, so it can\'t be backed up from here.', 'wp-sites-hq' ), array( 'status' => 400 ) );
	}
	// Without them a folder can be swapped for a link while a file in it is opened.
	if ( ! function_exists( 'chdir' ) || ! function_exists( 'getcwd' ) ) {
		return new WP_Error( 'cm_backup_chdir', __( 'This site\'s host has turned off the PHP functions chdir and getcwd, which reading files safely needs. Ask the host to allow them.', 'wp-sites-hq' ), array( 'status' => 400 ) );
	}
	return null;
}

/**
 * What one request may use, measured when the first tool runs.
 *
 * @return array{seconds:int, memory:int, free:int, chunk:int, deadline:float} memory 0: no limit.
 */
function wpshq_backup_limits() {
	static $limits = null;
	if ( null === $limits ) {
		// A row has to fit into the memory whole. As much as the site gives its own admin pages, where the host allows it.
		wp_raise_memory_limit( 'admin' );
		$time    = (int) ini_get( 'max_execution_time' );
		$seconds = $time > 0 ? max( 1, min( 20, intdiv( $time, 2 ) ) ) : 20;
		$memory  = max( 0, wp_convert_hr_to_bytes( (string) ini_get( 'memory_limit' ) ) );
		$free    = $memory ? max( 0, $memory - memory_get_usage( true ) ) : 256 * MB_IN_BYTES;
		$limits  = array(
			'seconds'  => $seconds,
			'memory'   => $memory,
			'free'     => $free,
			// An answer exists up to six times at once: read, compressed, as base64, as JSON, on its way out.
			'chunk'    => (int) max( WPSHQ_BACKUP_CHUNK_MIN, min( WPSHQ_BACKUP_CHUNK, $free / 8 ) ),
			'deadline' => (float) ( $_SERVER['REQUEST_TIME_FLOAT'] ?? microtime( true ) ) + $seconds, // phpcs:ignore WordPress.Security.ValidatedSanitizedInput -- set by PHP, cast to a number
		);
	}
	return $limits;
}

/**
 * Bytes as they travel: base64 of gzip, or of the bytes themselves when gzip does not make them smaller.
 *
 * @param string $bytes Bytes.
 * @return array{sha256:string, data:string, gz:bool}
 */
function wpshq_backup_pack( $bytes ) {
	$hash = hash( 'sha256', $bytes );
	$gz   = '' !== $bytes && function_exists( 'gzencode' ) ? gzencode( $bytes ) : false;
	$use  = false !== $gz && strlen( $gz ) < strlen( $bytes );
	return array(
		'sha256' => $hash,
		'data'   => base64_encode( $use ? $gz : $bytes ), // phpcs:ignore WordPress.PHP.DiscouragedPHPFunctions.obfuscation_base64_encode -- JSON cannot carry bytes
		'gz'     => $use,
	);
}

/**
 * Registers one tool with what all of them share.
 *
 * @param string $tool        Tool name; its execute function is wpshq_execute_<name>.
 * @param string $label       Label.
 * @param string $description Description.
 * @param array  $input       Input properties.
 * @param array  $required    Required ones.
 * @param array  $output      Output properties.
 * @param string $quiet       The tool whose row in the activity log stands for the app's calls of this one; '' for none.
 * @param bool   $destructive Marked as a tool that can destroy something.
 */
function wpshq_backup_register( $tool, $label, $description, $input, $required, $output, $quiet, $destructive = false ) {
	$schema = array(
		'type'                 => 'object',
		'properties'           => $input,
		'additionalProperties' => false,
	);
	if ( $required ) {
		$schema['required'] = $required;
	}
	wp_register_ability(
		'classic-monks/' . $tool,
		array(
			'label'               => $label,
			'description'         => $description,
			// In a tool group every sign-in of the app has, so nobody has to sign in again.
			'category'            => 'system',
			'input_schema'        => $schema,
			'output_schema'       => array(
				'type'       => 'object',
				'properties' => $output,
			),
			'execute_callback'    => 'wpshq_execute_' . str_replace( '-', '_', $tool ),
			'permission_callback' => function () use ( $tool ) {
				return wpshq_backup_allowed( $tool );
			},
			'meta'                => array(
				'show_in_rest'       => false,
				'cm_operator_only'   => true,
				'cm_list_if'         => 'wpshq_backup_listed',
				'cm_structured_only' => true,
				'cm_quiet'           => $quiet ? 'classic-monks/' . $quiet : false,
				'annotations'        => array(
					// It only reads, but an app may run a read-only tool without asking anybody.
					'readonly'    => false,
					'destructive' => $destructive,
					'idempotent'  => ! $destructive,
				),
			),
		)
	);
}

add_action( 'wp_abilities_api_init', 'wpshq_register_backup_abilities' );
function wpshq_register_backup_abilities() {
	$text    = array( 'type' => 'string' );
	$number  = array( 'type' => 'integer' );
	$yes_no  = array( 'type' => 'boolean' );
	$or_null = array( 'type' => array( 'string', 'null' ) );
	$list_of = function ( $properties ) {
		return array(
			'type'  => 'array',
			'items' => array(
				'type'       => 'object',
				'properties' => $properties,
			),
		);
	};

	wpshq_backup_register(
		'backup-start',
		__( 'Start a Backup', 'wp-sites-hq' ),
		__( 'WP Sites HQ only. What a backup of this site holds: folders, tables, what is left out and why, and how much one request may read. Changes nothing.', 'wp-sites-hq' ),
		array(
			'note'      => array(
				'type'        => 'string',
				'maxLength'   => 200,
				'description' => 'Why the backup is made, for the activity log.',
			),
			'since'     => array(
				'type'        => 'integer',
				'minimum'     => 0,
				'description' => 'Unix time of an older backup: also say what the site gained since, which a restore would lose, and what stands in the way of one.',
			),
			'last_user' => array(
				'type'        => 'integer',
				'minimum'     => 0,
				'description' => 'The highest user id of that backup.',
			),
		),
		array(),
		array(
			'wordpress' => $text,
			'php'       => $text,
			'database'  => array( 'type' => 'object' ),
			'prefix'    => $text,
			'multisite' => $yes_no,
			'layout'    => array(
				'type'       => 'object',
				'properties' => array(
					'address'  => $text,
					'users'    => $text,
					'usermeta' => $text,
					'folders'  => array(
						'type'                 => 'object',
						'additionalProperties' => $or_null,
					),
				),
			),
			'roots'     => $list_of(
				array(
					'id'       => $text,
					'writable' => $yes_no,
					'mode'     => $number,
				)
			),
			'tables'    => $list_of(
				array(
					'name'     => $text,
					'rows'     => $number,
					'bytes'    => $number,
					'key'      => array( 'type' => 'array' ),
					'paged'    => $text,
					'engine'   => $text,
					'snapshot' => $yes_no,
				)
			),
			'limits'    => array( 'type' => 'object' ),
			'left_out'  => $list_of(
				array(
					'what' => $text,
					'root' => $or_null,
					'path' => $text,
					'why'  => $text,
				)
			),
			'zlib'      => $yes_no,
			'gained'    => array( 'type' => array( 'object', 'null' ) ),
			'ties'      => array( 'type' => array( 'object', 'null' ) ),
			'people'    => array( 'type' => array( 'object', 'null' ) ),
		),
		''
	);

	wpshq_backup_register(
		'backup-list-files',
		__( 'List Files for a Backup', 'wp-sites-hq' ),
		__( 'WP Sites HQ only. The files below one folder of backup-start, in a fixed order, a page at a time.', 'wp-sites-hq' ),
		array(
			'root'  => $text,
			'after' => $or_null,
			'limit' => array(
				'type'    => 'integer',
				'minimum' => 1,
				'maximum' => 2000,
				'default' => 2000,
			),
		),
		array( 'root' ),
		array(
			'files'    => $list_of(
				array(
					'path'  => $text,
					'size'  => $number,
					'mtime' => $number,
					'ctime' => $number,
					'mode'  => $number,
				)
			),
			'folders'  => $list_of(
				array(
					'path' => $text,
					'mode' => $number,
				)
			),
			'next'     => $or_null,
			'time'     => $number,
			'problems' => $list_of(
				array(
					'path' => $text,
					'why'  => $text,
				)
			),
		),
		'backup-start'
	);

	wpshq_backup_register(
		'backup-read-files',
		__( 'Read Files for a Backup', 'wp-sites-hq' ),
		__( 'WP Sites HQ only. Parts of files, checked with SHA-256. Items that no longer fit in one answer are missing from it: ask again for those.', 'wp-sites-hq' ),
		array(
			'items' => array(
				'type'     => 'array',
				'minItems' => 1,
				'maxItems' => 500,
				'items'    => array(
					'type'                 => 'object',
					'required'             => array( 'root', 'path', 'offset', 'length' ),
					'properties'           => array(
						'root'   => $text,
						'path'   => $text,
						'offset' => array(
							'type'    => 'integer',
							'minimum' => 0,
						),
						'length' => array(
							'type'    => 'integer',
							'minimum' => 0,
							'maximum' => WPSHQ_BACKUP_CHUNK,
						),
					),
					'additionalProperties' => false,
				),
			),
		),
		array( 'items' ),
		array(
			'parts' => $list_of(
				array(
					'root'   => $text,
					'path'   => $text,
					'offset' => $number,
					'length' => $number,
					'size'   => $number,
					'mtime'  => $number,
					'ctime'  => $number,
					'sha256' => $text,
					'data'   => $text,
					'gz'     => $yes_no,
					'error'  => $or_null,
				)
			),
		),
		'backup-start'
	);

	wpshq_backup_register(
		'backup-read-rows',
		__( 'Read Table Rows for a Backup', 'wp-sites-hq' ),
		__( 'WP Sites HQ only. Rows of the tables in backup-start as SQL, checked with SHA-256, all from one moment. Tables that no longer fit in one answer are missing from it.', 'wp-sites-hq' ),
		array(
			'tables' => array(
				'type'     => 'array',
				'minItems' => 1,
				'maxItems' => 500,
				'items'    => array(
					'type'                 => 'object',
					'required'             => array( 'name' ),
					'properties'           => array(
						'name'  => $text,
						'after' => $or_null,
					),
					'additionalProperties' => false,
				),
			),
			'bytes'  => array(
				'type'    => 'integer',
				'minimum' => 1024,
				'maximum' => WPSHQ_BACKUP_CHUNK,
				'default' => WPSHQ_BACKUP_CHUNK,
			),
		),
		array( 'tables' ),
		array(
			'parts'    => $list_of(
				array(
					'table'          => $text,
					'data'           => $text,
					'gz'             => $yes_no,
					'rows'           => $number,
					'sha256'         => $text,
					'next'           => $or_null,
					'done'           => $yes_no,
					'structure'      => $or_null,
					'structure_hash' => $or_null,
					'error'          => $or_null,
				)
			),
			'snapshot' => $number,
		),
		'backup-start'
	);
}

function wpshq_execute_backup_start( $input = array() ) {
	global $wpdb;
	$refusal = wpshq_backup_refusal( 'backup-start' );
	if ( $refusal ) {
		return $refusal;
	}
	$limits = wpshq_backup_limits();
	try {
		$database = wpshq_backup_reading( 'wpshq_backup_database' );
	} catch ( RuntimeException $e ) {
		return wpshq_backup_database_error();
	}
	$site = wpshq_backup_whose();
	try {
		$ties = isset( $input['since'] ) ? wpshq_restore_ties( $wpdb->dbh, array_column( $database['tables'], 'name' ) ) : null;
	} catch ( RuntimeException $e ) {
		return wpshq_backup_database_error();
	}
	try {
		// Who may manage the site now: a restore of this backup says who gets that back.
		$people = array(
			'last'   => (int) wpshq_backup_query( $wpdb->dbh, 'SELECT MAX(ID) FROM ' . wpshq_backup_name( $wpdb->users ) )->fetch_row()[0],
			'admins' => wpshq_restore_administrators( $wpdb->dbh, $site ),
		);
	} catch ( RuntimeException $e ) {
		$people = null; // They are kept in another database, and not in the backup either.
	}
	$roots = array();
	foreach ( wpshq_backup_roots() as $id => $dir ) {
		$roots[] = array(
			'id'       => $id,
			'mode'     => (int) @fileperms( $dir . '/' ) & 07777, // phpcs:ignore WordPress.PHP.NoSilencedErrors -- a folder can vanish at any moment
			'writable' => is_writable( '' === $dir ? '/' : $dir ), // phpcs:ignore WordPress.WP.AlternativeFunctions.file_system_operations_is_writable -- WP_Filesystem would need credentials, and this only asks
		);
	}
	return array(
		'wordpress' => get_bloginfo( 'version' ),
		'php'       => PHP_VERSION,
		'database'  => $database['server'],
		'prefix'    => $wpdb->base_prefix,
		'multisite' => is_multisite(),
		'layout'    => wpshq_backup_layout(),
		'roots'     => $roots,
		'tables'    => $database['tables'],
		'limits'    => array(
			'seconds' => $limits['seconds'],
			'memory'  => $limits['memory'],
			'chunk'   => $limits['chunk'],
		),
		'left_out'  => array_merge( wpshq_backup_left_out_files(), wpshq_backup_elsewhere( $database['uploads'] ), $database['left_out'] ),
		'zlib'      => function_exists( 'gzencode' ),
		'gained'    => isset( $input['since'] ) ? wpshq_restore_gained( $wpdb->dbh, $site, $input['since'], $input['last_user'] ?? 0 ) : null,
		'ties'      => $ties,
		'people'    => $people,
	);
}

/**
 * The database refused to be read at all. Its own message can hold names and hosts, so it is not passed on.
 *
 * @return WP_Error
 */
function wpshq_backup_database_error() {
	return new WP_Error( 'cm_backup_unreadable', __( 'The site\'s database could not be read.', 'wp-sites-hq' ), array( 'status' => 500 ) );
}

function wpshq_execute_backup_list_files( $input ) {
	$refusal = wpshq_backup_refusal( 'backup-list-files' );
	return $refusal ? $refusal : wpshq_backup_list( $input['root'], $input['after'] ?? null, (int) ( $input['limit'] ?? 2000 ) );
}

function wpshq_execute_backup_read_files( $input ) {
	$refusal = wpshq_backup_refusal( 'backup-read-files' );
	if ( $refusal ) {
		return $refusal;
	}
	$limits = wpshq_backup_limits();
	$left   = $limits['chunk'];
	$parts  = array();
	foreach ( $input['items'] as $item ) {
		if ( $parts && ( $left <= 0 || microtime( true ) > $limits['deadline'] ) ) {
			break;
		}
		$part    = wpshq_backup_read_part( $item['root'], $item['path'], (int) $item['offset'], min( (int) $item['length'], $left ) );
		$left   -= $part['length'];
		$parts[] = $part;
	}
	return array( 'parts' => $parts );
}

function wpshq_execute_backup_read_rows( $input ) {
	$refusal = wpshq_backup_refusal( 'backup-read-rows' );
	if ( $refusal ) {
		return $refusal;
	}
	if ( count( array_unique( array_column( $input['tables'], 'name' ) ) ) < count( $input['tables'] ) ) {
		return new WP_Error( 'cm_backup_twice', __( 'Ask for each table once per request.', 'wp-sites-hq' ), array( 'status' => 400 ) );
	}
	$bytes = min( (int) ( $input['bytes'] ?? WPSHQ_BACKUP_CHUNK ), wpshq_backup_limits()['chunk'] );
	try {
		return wpshq_backup_reading(
			function ( $db ) use ( $input, $bytes ) {
				return wpshq_backup_rows( $db, $input['tables'], $bytes );
			}
		);
	} catch ( RuntimeException $e ) {
		return wpshq_backup_database_error();
	}
}
