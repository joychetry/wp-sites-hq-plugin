<?php
/**
 * AI Activity Log
 *
 * Records every classic-monks/* ability call, whichever path it took (MCP, direct
 * core REST, WP-CLI), plus other plugins' abilities run over MCP, from core's ability
 * execution hooks. Approval requests are rows here too. Shown on the host plugin's connection screen.
 * Read-only abilities are skipped unless the wpshq_ai_log_reads filter says otherwise.
 *
 * @package ClassicMonks
 * @subpackage WPSitesHQ
 * @requires WordPress 7.1+ (wp_ability_invoked)
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

class WPSHQ_AI_Activity_Log {

	const DB_VERSION        = '1.1.0';
	const DB_VERSION_OPTION = 'cm_ai_log_db_version';
	const KEEP_ROWS         = 5000;
	const SUMMARY_MAX       = 500;

	/** @var array<int, array{0:string,1:int}> Rows opened by wp_ability_invoked and not yet finished. */
	private static $open = array();

	public static function init() {
		if ( get_option( self::DB_VERSION_OPTION ) !== self::DB_VERSION ) {
			self::install();
		}
		add_action( 'wp_ability_invoked', array( __CLASS__, 'on_invoked' ), 10, 3 );
		add_action( 'wp_before_execute_ability', array( __CLASS__, 'on_before_execute' ), 10, 1 );
		add_filter( 'wp_ability_execute_result', array( __CLASS__, 'on_execute_result' ), 999, 2 );
		add_action( 'wp_after_execute_ability', array( __CLASS__, 'on_after_execute' ), 10, 3 );
	}

	public static function table() {
		global $wpdb;
		return $wpdb->prefix . 'cm_ai_log';
	}

	public static function install() {
		global $wpdb;
		require_once ABSPATH . 'wp-admin/includes/upgrade.php';

		dbDelta(
			'CREATE TABLE ' . self::table() . " (
            id bigint(20) unsigned NOT NULL AUTO_INCREMENT,
            created_at datetime NOT NULL,
            user_id bigint(20) unsigned NOT NULL DEFAULT 0,
            source varchar(10) NOT NULL DEFAULT '',
            connection_uuid varchar(40) NOT NULL DEFAULT '',
            client_label varchar(190) NOT NULL DEFAULT '',
            ability varchar(190) NOT NULL DEFAULT '',
            input_json longtext,
            status varchar(10) NOT NULL DEFAULT '',
            result_summary text,
            undo_json longtext,
            approval_json longtext,
            PRIMARY KEY  (id),
            KEY connection_uuid (connection_uuid),
            KEY ability (ability)
        ) " . $wpdb->get_charset_collate() . ';'
		);

		update_option( self::DB_VERSION_OPTION, self::DB_VERSION );
	}

	/*
	------------------------------------------------------------------
	 * Caller identity (D3)
	 * ------------------------------------------------------------------ */

	/**
	 * @return array{source:string, uuid:string, label:string}
	 */
	public static function caller() {
		if ( defined( 'WP_CLI' ) && WP_CLI ) {
			return array(
				'source' => 'cli',
				'uuid'   => '',
				'label'  => 'WP-CLI',
			);
		}

		$oauth = class_exists( 'WPSHQ_MCP_OAuth' ) ? WPSHQ_MCP_OAuth::current() : null;
		if ( $oauth ) {
			return array(
				'source' => 'mcp',
				'uuid'   => $oauth['id'],
				'label'  => (string) $oauth['label'],
			);
		}

		$uuid = rest_get_authenticated_app_password();
		if ( $uuid ) {
			$item = WP_Application_Passwords::get_user_application_password( get_current_user_id(), $uuid );
			$mcp  = $item && defined( 'WPSHQ_MCP_APP_ID' ) && WPSHQ_MCP_APP_ID === ( $item['app_id'] ?? '' );
			return array(
				'source' => $mcp ? 'mcp' : 'rest',
				'uuid'   => (string) $uuid,
				'label'  => (string) ( $item['name'] ?? '' ),
			);
		}

		if ( defined( 'REST_REQUEST' ) && REST_REQUEST && is_user_logged_in() ) {
			/**
			 * A signed-in user's own REST call. Hosts that run abilities over REST for their own UI (a chat) name it.
			 */
			return apply_filters(
				'wpshq_activity_caller',
				array(
					'source' => 'rest',
					'uuid'   => '',
					'label'  => __( 'REST API', 'wp-sites-hq' ),
				)
			);
		}

		return array(
			'source' => 'php',
			'uuid'   => '',
			'label'  => '',
		);
	}

	/*
	------------------------------------------------------------------
	 * Hooks
	 * ------------------------------------------------------------------ */

	private static function should_log( $name, $ability ) {
		// Other plugins' abilities are recorded only when an MCP connection runs them; their own UIs are not ours to log.
		if ( 0 !== strpos( $name, 'classic-monks/' ) && ! ( function_exists( 'wpshq_mcp_is_mcp_credential' ) && wpshq_mcp_is_mcp_credential() ) ) {
			return false;
		}
		// cm_quiet names a tool: one of hundreds of calls that follow it, and its row stands for them. Anybody else's try is
		// logged, and so is the first call of a connection that did not start with that tool.
		$start = $ability->get_meta_item( 'cm_quiet' );
		if ( $start && function_exists( 'wpshq_is_operator_request' ) && wpshq_is_operator_request() && self::has_recent( array( $start, $name ) ) ) {
			return false;
		}
		$annotations = class_exists( 'WPSHQ_MCP_Server' ) ? WPSHQ_MCP_Server::annotations( $ability ) : (array) $ability->get_meta_item( 'annotations', array() );
		/**
		 * Whether read-only abilities are logged too. Off by default to keep the log about changes.
		 */
		return empty( $annotations['readonly'] ) || apply_filters( 'wpshq_ai_log_reads', false );
	}

	/**
	 * Whether this connection has a row for one of these abilities from the last six hours.
	 *
	 * @param string[] $names Ability names.
	 * @return bool
	 */
	private static function has_recent( array $names ) {
		global $wpdb;
		$marks = implode( ', ', array_fill( 0, count( $names ), '%s' ) );
		$sql   = "SELECT 1 FROM %i WHERE connection_uuid = %s AND created_at > %s AND ability IN ($marks) LIMIT 1";
		return (bool) $wpdb->get_var( $wpdb->prepare( $sql, array_merge( array( self::table(), self::caller()['uuid'], gmdate( 'Y-m-d H:i:s', time() - 6 * HOUR_IN_SECONDS ) ), $names ) ) ); // phpcs:ignore WordPress.DB.PreparedSQL.NotPrepared, WordPress.DB.DirectDatabaseQuery, PluginCheck.Security.DirectDB.UnescapedDBParameter -- prepared; own log table
	}

	public static function on_invoked( $name, $input, $ability ) {
		if ( ! self::should_log( $name, $ability ) ) {
			return;
		}

		global $wpdb;
		$caller = self::caller();

		// Pre-execution refusals (validation, permission) have no hook, so a row starts as an error.
        // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		$wpdb->insert(
			self::table(),
			array(
				'created_at'      => current_time( 'mysql', true ),
				'user_id'         => get_current_user_id(),
				'source'          => $caller['source'],
				'connection_uuid' => $caller['uuid'],
				'client_label'    => substr( $caller['label'], 0, 190 ),
				'ability'         => $name,
				'input_json'      => substr( (string) wp_json_encode( self::redact( $input ), JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE ), 0, 8000 ),
				'status'          => 'error',
				'result_summary'  => __( 'Refused before running: invalid input or missing permission.', 'wp-sites-hq' ),
			)
		);

		self::$open[] = array( $name, (int) $wpdb->insert_id );

		// Random, not insert_id % 100: hosts with auto_increment_increment > 1 may never hit a multiple of 100.
		if ( 1 === wp_rand( 1, 100 ) ) {
			self::prune();
		}
	}

	/**
	 * Record an event that is not an ability call, such as a login link being used.
	 */
	public static function record( $user_id, $uuid, $label, $ability, $summary ) {
		global $wpdb;
        // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		$wpdb->insert(
			self::table(),
			array(
				'created_at'      => current_time( 'mysql', true ),
				'user_id'         => (int) $user_id,
				'source'          => 'mcp',
				'connection_uuid' => (string) $uuid,
				'client_label'    => substr( (string) $label, 0, 190 ),
				'ability'         => $ability,
				'status'          => 'ok',
				'result_summary'  => self::truncate( (string) $summary ),
			)
		);
	}

	/**
	 * Past the gates, so the row can no longer say "refused". Core skips wp_after_execute_ability
	 * when the output fails validation or the ability throws, and that text would then stay.
	 */
	public static function on_before_execute( $name ) {
		global $wpdb;
		$id = self::current_id( $name );
		if ( $id ) {
            // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
			$wpdb->update( self::table(), array( 'result_summary' => __( 'Ran but did not finish cleanly (an error was thrown or the output failed validation). Changes may have been applied.', 'wp-sites-hq' ) ), array( 'id' => $id ) );
		}
	}

	public static function on_execute_result( $result, $name ) {
		if ( is_wp_error( $result ) ) {
			self::finish( $name, 'error', $result->get_error_message() );
		}
		return $result;
	}

	public static function on_after_execute( $name, $input, $result ) {
		if ( ! self::current_id( $name ) ) {
			return; // Not logged: don't turn megabytes into a summary nobody reads.
		}
		self::remember_after_state( $name, $input );
		// What a quiet tool returns is the site's own data, which has no place in the log.
		$ability = wp_get_ability( $name );
		$quiet   = $ability && $ability->get_meta_item( 'cm_quiet' );
		self::finish( $name, 'ok', $quiet ? __( 'Read the site\'s data without starting a backup first. Further reads with this tool in the next hours are not listed.', 'wp-sites-hq' ) : self::summarize( $result ) );
	}

	/**
	 * Record why a pre-execution gate (toggle, scope, approval) stopped the current call.
	 */
	public static function mark( $name, $status, $summary ) {
		self::finish( $name, $status, $summary );
	}

	/**
	 * Fingerprint of the target right after an undoable change, from the tool's preview callback.
	 * Undo refuses when it no longer matches, so it can't overwrite a newer edit.
	 */
	private static function remember_after_state( $name, $input ) {
		global $wpdb;
		$id = self::current_id( $name );
		if ( ! $id ) {
			return;
		}
		$row  = $wpdb->get_row( $wpdb->prepare( 'SELECT ability, input_json, undo_json FROM %i WHERE id = %d', self::table(), $id ), ARRAY_A ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		$undo = $row ? json_decode( (string) $row['undo_json'], true ) : null;
		if ( ! is_array( $undo ) ) {
			return;
		}
		// input_json is cut at 8000 bytes (page saves); keep the whole input with the undo data instead.
		// A chunked upload's base64 data (replace-media) is not needed to undo it.
		if ( ! is_array( json_decode( (string) $row['input_json'], true ) ) ) {
			$input             = is_array( $input ) ? array_diff_key( $input, array( 'data' => true ) ) : $input;
			$undo['_cm_input'] = json_decode( (string) wp_json_encode( self::redact( $input ), JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE ), true );
		}
		$state = self::target_state( $row, $undo );
		if ( null !== $state ) {
			$undo['_cm_after'] = $state;
		}
		if ( null !== $state || isset( $undo['_cm_input'] ) ) {
			$wpdb->update( self::table(), array( 'undo_json' => wp_json_encode( $undo ) ), array( 'id' => $id ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		}
	}

	/**
	 * A logged call's (redacted) input: the full copy kept with the undo data when input_json was cut.
	 *
	 * @return array|null
	 */
	private static function logged_input( array $row, $undo ) {
		if ( is_array( $undo ) && isset( $undo['_cm_input'] ) && is_array( $undo['_cm_input'] ) ) {
			return $undo['_cm_input'];
		}
		$input = json_decode( (string) $row['input_json'], true );
		return is_array( $input ) ? $input : null;
	}

	/**
	 * Hash of the preview for a logged call's (redacted) input; null when the tool has no preview or the input is unknown.
	 */
	private static function target_state( array $row, $undo ) {
		$ability  = wp_get_ability( $row['ability'] );
		$callback = $ability ? $ability->get_meta_item( 'cm_preview_callback' ) : null;
		$input    = self::logged_input( $row, $undo );
		if ( ! is_callable( $callback ) || ! is_array( $input ) ) {
			return null;
		}
		$input = $ability->normalize_input( $input );
		return is_wp_error( $input ) ? null : md5( (string) wp_json_encode( call_user_func( $callback, $input ) ) );
	}

	/**
	 * The logged change behind an undo, if the current user may undo it now.
	 *
	 * @return array{row: array, callback: callable, undo: array}|WP_Error
	 */
	public static function undo_target( $id ) {
		global $wpdb;
		$table = self::table();
		$row   = $wpdb->get_row( $wpdb->prepare( 'SELECT * FROM %i WHERE id = %d', $table, absint( $id ) ), ARRAY_A ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		$gone  = new WP_Error( 'cm_undo_unavailable', __( 'This change can no longer be undone.', 'wp-sites-hq' ) );

		if ( ! $row || 'ok' !== $row['status'] || empty( $row['undo_json'] ) ) {
			return $gone;
		}

		$ability  = wp_get_ability( $row['ability'] );
		$callback = $ability ? $ability->get_meta_item( 'cm_undo_callback' ) : null;
		if ( ! is_callable( $callback ) ) {
			return $gone;
		}

		// Undo needs the rights the change needed (a sub-site admin can't undo a super admin's change).
		// Without a usable input (old rows whose input_json was cut), only the user who made the change or a super admin may undo.
		$undo  = json_decode( $row['undo_json'], true );
		$input = self::logged_input( $row, $undo );
		if ( is_array( $input ) ) {
			// WP 7.2: check_permissions() expects prepared (validated and sanitized) input, as execute() passes it.
			$input   = method_exists( $ability, 'prepare_input' ) ? $ability->prepare_input( $input ) : $ability->normalize_input( $input );
			$allowed = ! is_wp_error( $input ) && true === $ability->check_permissions( $input );
		} else {
			$allowed = get_current_user_id() === (int) $row['user_id'] || is_super_admin();
		}
		if ( ! $allowed ) {
			return new WP_Error( 'cm_undo_forbidden', __( 'You need the same permissions as the original change to undo it.', 'wp-sites-hq' ), array( 'status' => 403 ) );
		}

		return array(
			'row'      => $row,
			'callback' => $callback,
			'undo'     => (array) $undo,
		);
	}

	/**
	 * Undo one logged change by handing its stored undo data to the ability's cm_undo_callback,
	 * and log the undo as its own row. Used by the dashboard's Undo button and undo-operation.
	 *
	 * @return true|WP_Error
	 */
	public static function undo( $id, $label = '' ) {
		global $wpdb;
		$table  = self::table();
		$target = self::undo_target( $id );
		if ( is_wp_error( $target ) ) {
			return $target;
		}
		$row  = $target['row'];
		$undo = $target['undo'];

		// Claim the row first so a double click or a second admin can't run the undo twice.
		// phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		if ( 1 !== (int) $wpdb->update(
			$table,
			array( 'status' => 'undone' ),
			array(
				'id'     => $row['id'],
				'status' => 'ok',
			)
		) ) {
			return new WP_Error( 'cm_undo_unavailable', __( 'This change can no longer be undone.', 'wp-sites-hq' ) );
		}

		$after = $undo['_cm_after'] ?? null;
		$state = null !== $after ? self::target_state( $row, $undo ) : null;
		unset( $undo['_cm_after'], $undo['_cm_input'] );
		if ( null !== $after && $state !== $after ) {
			$result = new WP_Error( 'cm_undo_drift', __( 'This was changed again since, so undoing it would overwrite the newer edit. Undo the newer change first, or fix it by hand.', 'wp-sites-hq' ) );
		} else {
			$result = call_user_func( $target['callback'], $undo );
		}
		if ( is_wp_error( $result ) ) {
			$wpdb->update( $table, array( 'status' => 'ok' ), array( 'id' => $row['id'] ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
			return $result;
		}

		$wpdb->insert( // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
			$table,
			array(
				'created_at'     => current_time( 'mysql', true ),
				'user_id'        => get_current_user_id(),
				'source'         => 'undo',
				'client_label'   => substr( '' !== $label ? $label : __( 'Dashboard', 'wp-sites-hq' ), 0, 190 ),
				'ability'        => $row['ability'],
				'input_json'     => wp_json_encode( array( 'undo_of' => (int) $row['id'] ) ),
				'status'         => 'ok',
				/* translators: %d: log row ID */
				'result_summary' => sprintf( __( 'Undid change #%d.', 'wp-sites-hq' ), $row['id'] ),
			)
		);

		return true;
	}

	/**
	 * What an approver of an undo sees, recomputed before it runs: the change, what undo restores,
	 * and a fingerprint of the target now (so a newer edit counts as drift).
	 */
	public static function undo_preview( $id ) {
		global $wpdb;
		$row = $wpdb->get_row( $wpdb->prepare( 'SELECT * FROM %i WHERE id = %d', self::table(), absint( $id ) ), ARRAY_A ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		if ( ! $row ) {
			return null;
		}
		$undo = json_decode( (string) $row['undo_json'], true );
		$data = is_array( $undo ) ? array_diff_key(
			$undo,
			array(
				'_cm_after' => 1,
				'_cm_input' => 1,
			)
		) : null;
		return array(
			'id'       => (int) $row['id'],
			'tool'     => preg_replace( '#^classic-monks/#', '', $row['ability'] ),
			'when'     => $row['created_at'],
			'status'   => $row['status'],
			'summary'  => $row['result_summary'],
			'restores' => $data,
			'target'   => is_array( $undo ) ? self::target_state( $row, $undo ) : null,
		);
	}

	/**
	 * Attach undo data to the current call's row. Call from inside an ability whose
	 * meta names a `cm_undo_callback`; the callback receives this array back.
	 */
	public static function set_undo( $name, array $undo ) {
		global $wpdb;
		$id = self::current_id( $name );
		if ( $id ) {
			$wpdb->update( self::table(), array( 'undo_json' => wp_json_encode( $undo ) ), array( 'id' => $id ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		}
	}

	/**
	 * Append a marker such as [trusted] to the current call's source label.
	 */
	public static function tag( $name, $marker ) {
		global $wpdb;
		$id = self::current_id( $name );
		if ( $id ) {
			$label = (string) $wpdb->get_var( $wpdb->prepare( 'SELECT client_label FROM %i WHERE id = %d', self::table(), $id ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
			$wpdb->update( self::table(), array( 'client_label' => substr( trim( $label . ' ' . $marker ), 0, 190 ) ), array( 'id' => $id ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		}
	}

	/**
	 * Turn the current call's row into a pending approval request.
	 *
	 * @return int Row ID (the op id).
	 */
	public static function request_approval( $name, array $approval, $summary ) {
		global $wpdb;
		$id = self::current_id( $name );
		if ( $id ) {
			$wpdb->update( self::table(), array( 'approval_json' => wp_json_encode( $approval ) ), array( 'id' => $id ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
			self::finish( $name, 'pending', $summary );
		}
		return $id;
	}

	/**
	 * Record the current call on an earlier row (its approval request) instead of its own, so a request and
	 * its approved retry are one entry. $id 0 drops the call's row without recording it anywhere.
	 */
	public static function continue_on( $name, $id ) {
		global $wpdb;
		for ( $i = count( self::$open ) - 1; $i >= 0; $i-- ) {
			if ( self::$open[ $i ][0] !== $name ) {
				continue;
			}
			$wpdb->delete( self::table(), array( 'id' => self::$open[ $i ][1] ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
			if ( $id ) {
				self::$open[ $i ][1] = (int) $id;
			} else {
				array_splice( self::$open, $i, 1 );
			}
			return;
		}
	}

	private static function current_id( $name ) {
		for ( $i = count( self::$open ) - 1; $i >= 0; $i-- ) {
			if ( self::$open[ $i ][0] === $name ) {
				return self::$open[ $i ][1];
			}
		}
		return 0;
	}

	private static function finish( $name, $status, $summary ) {
		global $wpdb;

		for ( $i = count( self::$open ) - 1; $i >= 0; $i-- ) {
			if ( self::$open[ $i ][0] !== $name ) {
				continue;
			}
			$id = self::$open[ $i ][1];
			array_splice( self::$open, $i, 1 );

			$wpdb->update( // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
				self::table(),
				array(
					'status'         => $status,
					'result_summary' => self::truncate( (string) $summary ),
				),
				array( 'id' => $id )
			);

			/**
			 * Fires after an AI ability call is recorded.
			 *
			 * @param int    $id     Log row ID.
			 * @param string $name   Ability name.
			 * @param string $status ok|error|denied|pending.
			 */
			do_action( 'wpshq_ai_operation_logged', $id, $name, $status );
			return;
		}
	}

	/*
	------------------------------------------------------------------
	 * Helpers
	 * ------------------------------------------------------------------ */

	/**
	 * Mask secrets by key name or by well-known token shapes.
	 */
	public static function redact( $data ) {
		if ( is_array( $data ) ) {
			foreach ( $data as $k => $v ) {
				// "auth" only as its own word (auth, auth_key, x-authorization), so author fields survive. "work" is a restore's folder.
				$data[ $k ] = is_string( $k ) && preg_match( '/pass|secret|token|api_?key|(^|[_-])auth(entication|orization)?([_-]|$)|cookie|^work$/i', $k ) ? '[redacted]' : self::redact( $v );
			}
			return $data;
		}
		if ( is_string( $data ) ) {
			return preg_replace(
				array(
					'/\b(eyJ[\w-]+\.[\w-]+\.[\w-]+|sk_(live|test)_\w+|sk-[\w-]{16,}|gh[pousr]_\w{20,}|AKIA[0-9A-Z]{16}|AIza[\w-]{35}|cm(at|rt|ll)_[a-f0-9]{64})\b/',
					'/\bBearer\s+[\w.~+\/-]+=*/i',
					'/-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----/s',
					// Application password (six groups of four); a digit and a capital keep plain words out.
					'/\b(?=[^\n]{0,28}\d)(?=[^\n]{0,28}[A-Z])[A-Za-z0-9]{4}(?: [A-Za-z0-9]{4}){5}\b/',
					// The folders of kept versions and of a restore: on nginx their name is what keeps visitors out.
					'/\b(wpshq-(?:kept|restore)-)[0-9a-f]{32}\b/',
				),
				array( '[redacted]', 'Bearer [redacted]', '[redacted]', '[redacted]', '$1[redacted]' ),
				$data
			);
		}
		return $data;
	}

	private static function summarize( $result ) {
		if ( is_string( $result ) ) {
			return $result;
		}
		return (string) wp_json_encode( self::redact( $result ), JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE );
	}

	private static function truncate( $text ) {
		return mb_strlen( $text ) > self::SUMMARY_MAX ? mb_substr( $text, 0, self::SUMMARY_MAX - 1 ) . '…' : $text;
	}

	private static function prune() {
		global $wpdb;
		$table  = self::table();
		$cutoff = (int) $wpdb->get_var( $wpdb->prepare( 'SELECT id FROM %i ORDER BY id DESC LIMIT 1 OFFSET %d', $table, self::KEEP_ROWS ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		if ( $cutoff ) {
			$wpdb->query( $wpdb->prepare( 'DELETE FROM %i WHERE id <= %d', $table, $cutoff ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
		}
	}

	/**
	 * Newest row for a connection, for the Connections list.
	 */
	public static function last_for_connection( $uuid ) {
		global $wpdb;
		return $wpdb->get_row( $wpdb->prepare( 'SELECT ability, status, created_at FROM %i WHERE connection_uuid = %s ORDER BY id DESC LIMIT 1', self::table(), $uuid ), ARRAY_A ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own log table, no core API; rows change on every call
	}

	/*
	------------------------------------------------------------------
	 * Dashboard
	 * ------------------------------------------------------------------ */

	/**
	 * Log rows, newest first, for the connection screen.
	 *
	 * @param array $args filter ('' = all, a source such as chat, or a connection id), ability, status, limit (max 100), offset.
	 * @return array{total: int, rows: array[]}
	 */
	public static function list_rows( array $args = array() ) {
		global $wpdb;
		$filter = (string) ( $args['filter'] ?? '' );
		$where  = array( '1=1' );
		$params = array( self::table() );

		if ( in_array( $filter, array( 'chat', 'rest', 'cli', 'php' ), true ) ) {
			$where[]  = 'source = %s';
			$params[] = $filter;
		} elseif ( '' !== $filter ) {
			$where[]  = 'connection_uuid = %s';
			$params[] = $filter;
		}
		foreach ( array( 'ability', 'status' ) as $column ) {
			if ( ! empty( $args[ $column ] ) ) {
				$where[]  = "{$column} = %s";
				$params[] = (string) $args[ $column ];
			}
		}
		$where = implode( ' AND ', $where );
		$limit = max( 1, min( 100, (int) ( $args['limit'] ?? 100 ) ) );

		// $where joins fixed column names with %s placeholders; every value is in $params.
		$count = "SELECT COUNT(*) FROM %i WHERE {$where}";
		$total = (int) $wpdb->get_var( $wpdb->prepare( $count, $params ) ); // phpcs:ignore WordPress.DB.PreparedSQL.NotPrepared, WordPress.DB.DirectDatabaseQuery, PluginCheck.Security.DirectDB.UnescapedDBParameter -- prepared; own log table
		$sql   = "SELECT id, created_at, user_id, source, connection_uuid, client_label, ability, status, result_summary, input_json, undo_json, approval_json FROM %i WHERE {$where} ORDER BY id DESC LIMIT %d OFFSET %d";
		$rows  = $wpdb->get_results( $wpdb->prepare( $sql, array_merge( $params, array( $limit, max( 0, (int) ( $args['offset'] ?? 0 ) ) ) ) ), ARRAY_A ); // phpcs:ignore WordPress.DB.PreparedSQL.NotPrepared, WordPress.DB.DirectDatabaseQuery, PluginCheck.Security.DirectDB.UnescapedDBParameter -- prepared; own log table

		foreach ( $rows as &$row ) {
			$user        = get_userdata( (int) $row['user_id'] );
			$row['user'] = $user ? $user->user_login : '';
			$row['when'] = sprintf(
				/* translators: %s: human time difference */
				__( '%s ago', 'wp-sites-hq' ),
				human_time_diff( strtotime( $row['created_at'] . ' UTC' ) )
			);
			$row['tool'] = preg_replace( '#^classic-monks/#', '', $row['ability'] );
			// Requests nobody decided in time are shown as expired; the gate treats them that way too.
			$approval = json_decode( (string) $row['approval_json'], true );
			if ( in_array( $row['status'], array( 'pending', 'approved' ), true ) && is_array( $approval ) && $approval['expires'] < time() ) {
				$row['status'] = 'expired';
			}
			if ( 'pending' === $row['status'] && class_exists( 'WPSHQ_MCP_Approvals' ) ) {
				$row['approve_url'] = WPSHQ_MCP_Approvals::approve_url( $row['id'] );
			}
			$row['can_undo'] = ! empty( $row['undo_json'] ) && 'ok' === $row['status'];
			unset( $row['undo_json'], $row['approval_json'] );
		}
		unset( $row );

		return array(
			'total' => $total,
			'rows'  => $rows,
		);
	}
}

WPSHQ_AI_Activity_Log::init();
