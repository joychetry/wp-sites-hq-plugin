<?php
/**
 * WP Sites HQ connector: the running copy.
 *
 * Lets the WP Sites HQ app, or another MCP client that signs in with OAuth,
 * manage this site. Loaded by load.php for the winning copy only. Its tables,
 * options and user meta are the ones Classic Monks has always used, so grants
 * survive when plugins that bundle the connector are added, removed or switched.
 *
 * WPSHQ_Connector is the data and actions the host screens use; the
 * host renders them (WPSHQ_Connector_UI).
 *
 * @package WPSitesHQ\Connector
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

require_once __DIR__ . '/interface-wpshq-connector-ui.php';

/**
 * Boots the running copy and serves the host screens.
 */
final class WPSHQ_Connector {

	// Same option as Classic Monks: on/off for the MCP endpoint and every ability.
	const OPTION = 'cm_mcp_enabled';

	/**
	 * The copy that is running.
	 *
	 * @var array
	 */
	private static $copy = array();

	/**
	 * Load the connector. Runs on plugins_loaded (priority 1).
	 *
	 * @param array $copy The winning copy, as registered.
	 */
	public static function boot( array $copy ) {
		self::$copy = $copy;
		// The guard confines MCP credentials even while the connector is off.
		require_once __DIR__ . '/mcp/mcp-guard.php';
		foreach ( wpshq_connector_copies() as $host ) {
			register_deactivation_hook( $host['file'], array( __CLASS__, 'on_host_deactivated' ) );
		}
		// Kept copies are cleaned up even while the connector is off.
		add_action( 'wpshq_kept_prune', array( __CLASS__, 'prune_kept_versions' ) );
		add_action( 'wpshq_restore_prune', array( __CLASS__, 'prune_restores' ) );
		add_filter( 'automatic_updater_disabled', array( __CLASS__, 'restore_is_open' ) );
		$note = WP_CONTENT_DIR . '/wpshq-restore-done.php';
		if ( file_exists( $note ) && filemtime( $note ) <= time() ) {
			self::load_restore();
			wpshq_restore_first_request();
		}
		$enabled = self::enabled();
		/**
		 * Whether the abilities and the activity log load while the endpoint is off, for a host's own
		 * UI that runs them (Classic Monks Pro's chat). Runs on plugins_loaded at priority 1.
		 */
		if ( ! $enabled && ! ( self::supported() && apply_filters( 'wpshq_load_abilities', false ) ) ) {
			return;
		}
		require_once __DIR__ . '/cm-abilities-categories.php';
		require_once __DIR__ . '/class-ai-activity-log.php';
		require_once __DIR__ . '/cm-abilities-loader.php';
		if ( $enabled ) {
			require_once __DIR__ . '/mcp/class-mcp-server.php';
		}
		add_action( 'wp_abilities_api_init', array( __CLASS__, 'register_host_abilities' ), 20 );
	}

	/**
	 * Daily cleanup of the plugin and theme versions kept after updates.
	 */
	public static function prune_kept_versions() {
		require_once __DIR__ . '/kept-versions.php';
		wpshq_kept_prune();
	}

	/**
	 * Daily cleanup after a restore nobody ended.
	 */
	public static function prune_restores() {
		self::load_restore();
		wpshq_restore_prune();
	}

	/**
	 * Nothing changes the site by itself while a restore can be undone: an undo would leave a new version's files with the
	 * old one's database. A filter for WordPress' automatic updates.
	 *
	 * @param bool $yes What others say.
	 * @return bool
	 */
	public static function restore_is_open( $yes = false ) {
		if ( ! $yes ) {
			self::load_restore();
		}
		return $yes || wpshq_restore_is_open();
	}

	/**
	 * The restore functions, which the connector otherwise only loads with its tools.
	 */
	private static function load_restore() {
		require_once __DIR__ . '/backup/files.php';
		require_once __DIR__ . '/backup/rows.php';
		require_once __DIR__ . '/backup/begin.php';
	}

	/**
	 * Let the plugins that bundle the connector add their abilities, whichever copy runs.
	 * Abilities named classic-monks/* are tools of every connection; others need their namespace allowed.
	 */
	public static function register_host_abilities() {
		do_action( 'wpshq_register_abilities', WPSHQ_CONNECTOR_VERSION );
	}

	/**
	 * Park the MCP passwords when the last plugin that bundles the connector is deactivated:
	 * once no copy runs, nothing confines them any more. They come back when a copy runs again,
	 * unless parked over 30 days ago or the user's login password changed meanwhile.
	 */
	public static function on_host_deactivated() {
		if ( count( wpshq_connector_copies() ) < 2 ) {
			wpshq_mcp_park_passwords();
		}
		// This hook runs before core saves the plugin list: when one request deactivates every host (a bulk action),
		// each still sees the others registered, and a request that loaded the old list can still restore them
		// (wpshq_mcp_restore_passwords()). Park once the list is saved, if no host is left in it.
		add_action( 'update_option_active_plugins', 'wpshq_mcp_park_if_no_host', 10, 0 );
		add_action( 'update_site_option_active_sitewide_plugins', 'wpshq_mcp_park_if_no_host', 10, 0 );
	}

	/**
	 * WordPress 7.1 brings the ability hooks the approval gate and the activity log need.
	 *
	 * @return bool
	 */
	public static function supported() {
		return version_compare( get_bloginfo( 'version' ), '7.1', '>=' ) && function_exists( 'wp_register_ability' );
	}

	/**
	 * Whether the connector serves the MCP endpoint and abilities on this request.
	 *
	 * @return bool
	 */
	public static function enabled() {
		return (bool) get_option( self::OPTION ) && self::supported();
	}

	/**
	 * Whether the endpoint and abilities are loaded on this request (enabled() can turn true mid-request).
	 *
	 * @return bool
	 */
	private static function running() {
		return self::enabled() && class_exists( 'WPSHQ_MCP_Server' );
	}

	/**
	 * The running copy: dir, file, name, version (the host's), ui, connector (the library version).
	 *
	 * @return array
	 */
	public static function host() {
		return self::$copy;
	}

	/**
	 * The running host's screens, or null when its UI class is missing.
	 *
	 * @return WPSHQ_Connector_UI|null
	 */
	public static function ui() {
		static $ui = null;
		$class     = self::$copy['ui'] ?? '';
		if ( null === $ui && is_string( $class ) && class_exists( $class ) && is_subclass_of( $class, 'WPSHQ_Connector_UI' ) ) {
			$ui = new $class();
		}
		return $ui;
	}

	/**
	 * What the connection screen shows at the top.
	 *
	 * @return array
	 */
	public static function state() {
		$enabled = self::enabled();
		return array(
			'version'   => WPSHQ_CONNECTOR_VERSION,
			'host'      => self::$copy['name'] ?? '',
			'hosts'     => array_map(
				function ( $copy ) {
					return array(
						'name'      => $copy['name'],
						'version'   => $copy['version'],
						'connector' => $copy['connector'],
					);
				},
				wpshq_connector_copies()
			),
			'page_url'  => self::ui() ? self::ui()->page_url() : '',
			'supported' => self::supported(),
			'enabled'   => $enabled,
			'site'      => home_url(),
			'endpoint'  => self::running() ? WPSHQ_MCP_Server::endpoint_url() : '',
			'https'     => wp_is_application_passwords_supported(),
		);
	}

	/**
	 * Turn the connector on or off. Takes effect on the next request.
	 *
	 * @param bool $on On or off.
	 * @return true|WP_Error
	 */
	public static function set_enabled( $on ) {
		if ( ! current_user_can( 'manage_options' ) ) {
			return new WP_Error( 'cm_forbidden', __( 'You are not allowed to change this setting.', 'wp-sites-hq' ), array( 'status' => 403 ) );
		}
		if ( $on && ! self::supported() ) {
			return new WP_Error( 'cm_unsupported', __( 'WP Sites HQ needs WordPress 7.1 or newer.', 'wp-sites-hq' ), array( 'status' => 400 ) );
		}
		update_option( self::OPTION, $on ? 1 : 0, false );
		return true;
	}

	/**
	 * Connected apps, each with kind, user_id, uuid (the connection id), name, user, role, created,
	 * last_used, scope, scope_label, trusted, operator (null, or whether it skips the always-ask tools)
	 * last_action and agent_user (revoking it also deletes the host's agent account). Empty while the connector is off.
	 *
	 * @return array[]
	 */
	public static function connections() {
		if ( ! self::running() || ! current_user_can( 'manage_options' ) ) {
			return array();
		}
		$scopes = WPSHQ_MCP_Server::scopes();
		return array_map(
			function ( $row ) use ( $scopes ) {
				return $row + array( 'scope_label' => $scopes[ $row['scope'] ] ?? $row['scope'] );
			},
			WPSHQ_MCP_Server::connections()
		);
	}

	/**
	 * What a connection can be given: scopes (key => label, description), tool groups (key => label),
	 * the groups new connections start with, and other plugins' namespaces. Empty while the connector is off.
	 *
	 * @return array
	 */
	public static function options() {
		if ( ! self::running() ) {
			return array();
		}
		$help = WPSHQ_MCP_Server::scope_descriptions();
		return array(
			'scopes'           => array_map(
				function ( $label, $key ) use ( $help ) {
					return array(
						'key'         => $key,
						'label'       => $label,
						'description' => $help[ $key ] ?? '',
					);
				},
				WPSHQ_MCP_Server::scopes(),
				array_keys( WPSHQ_MCP_Server::scopes() )
			),
			'toolsets'         => WPSHQ_MCP_Server::toolsets(),
			'default_toolsets' => WPSHQ_MCP_Server::default_toolsets(),
			'namespaces'       => WPSHQ_MCP_Server::available_namespaces(),
		);
	}

	/**
	 * Check that a connection exists and the current user may change it.
	 *
	 * @param int    $user_id Owner.
	 * @param string $id      Connection id.
	 * @param string $cap     delete_app_password or edit_app_password.
	 * @return true|WP_Error
	 */
	private static function check_connection( $user_id, $id, $cap ) {
		if ( ! self::running() || ! current_user_can( 'manage_options' ) || ! WPSHQ_MCP_Server::connection_exists( $user_id, $id ) ) {
			return new WP_Error( 'cm_connection_not_found', __( 'That connection no longer exists, or you cannot change it.', 'wp-sites-hq' ), array( 'status' => 404 ) );
		}
		if ( ! current_user_can( $cap, $user_id, $id ) ) {
			return new WP_Error( 'cm_forbidden', __( 'You are not allowed to change this connection.', 'wp-sites-hq' ), array( 'status' => 403 ) );
		}
		return true;
	}

	/**
	 * Revoke a connection: the app is signed out at once.
	 * Revoking the last connection of an agent account the host created (WPSHQ_MCP_Server::AGENT_META) deletes
	 * that account too, its content reassigned to the current user.
	 *
	 * @param int    $user_id Owner.
	 * @param string $id      Connection id.
	 * @return true|WP_Error
	 */
	public static function revoke( $user_id, $id ) {
		$check = self::check_connection( $user_id, $id, 'delete_app_password' );
		if ( is_wp_error( $check ) ) {
			return $check;
		}
		if ( WPSHQ_MCP_OAuth::is_oauth_id( $id ) ) {
			WPSHQ_MCP_OAuth::revoke_family( substr( $id, strlen( WPSHQ_MCP_OAuth::ID_PREFIX ) ) );
		} else {
			// An MCP Application Password left by Classic Monks Pro.
			WP_Application_Passwords::delete_application_password( $user_id, $id );
			WPSHQ_MCP_Server::forget_connection( $user_id, $id );
			if ( WPSHQ_MCP_Server::is_lone_agent( $user_id ) && current_user_can( 'delete_users' ) && get_current_user_id() !== $user_id ) {
				require_once ABSPATH . 'wp-admin/includes/user.php';
				// Its posts go to the admin revoking it; nothing the agent made is lost.
				wp_delete_user( $user_id, get_current_user_id() );
			}
		}
		return true;
	}

	/**
	 * Whether an operator grant also runs the always-ask tools (updates, user changes, deletes) without asking.
	 *
	 * @param int    $user_id Owner.
	 * @param string $id      Connection id.
	 * @param bool   $skip    Skip the always-ask approvals.
	 * @return true|WP_Error
	 */
	public static function set_operator_skip( $user_id, $id, $skip ) {
		$check = self::check_connection( $user_id, $id, 'edit_app_password' );
		if ( is_wp_error( $check ) ) {
			return $check;
		}
		if ( null === WPSHQ_MCP_Approvals::operator( $user_id, $id ) ) {
			return new WP_Error( 'cm_not_operator', __( 'This connection is not an operator grant.', 'wp-sites-hq' ), array( 'status' => 400 ) );
		}
		WPSHQ_MCP_Approvals::save_flag( WPSHQ_MCP_Approvals::OPERATOR_META, $user_id, $id, (bool) $skip );
		return true;
	}

	/**
	 * Change what a connection may do. Each key is optional: scope (a key of options()['scopes']),
	 * toolsets and namespaces (lists; unknown entries are dropped), trusted (skips approvals).
	 *
	 * @param int    $user_id Owner.
	 * @param string $id      Connection id.
	 * @param array  $changes What to change.
	 * @return true|WP_Error
	 */
	public static function set_permissions( $user_id, $id, array $changes ) {
		$check = self::check_connection( $user_id, $id, 'edit_app_password' );
		if ( is_wp_error( $check ) ) {
			return $check;
		}
		if ( isset( $changes['scope'] ) && ! isset( WPSHQ_MCP_Server::scopes()[ $changes['scope'] ] ) ) {
			return new WP_Error( 'cm_invalid_scope', __( 'Pick one of the access levels.', 'wp-sites-hq' ), array( 'status' => 400 ) );
		}
		if ( isset( $changes['scope'] ) ) {
			WPSHQ_MCP_Server::save_scope( $user_id, $id, $changes['scope'] );
		}
		if ( isset( $changes['toolsets'] ) ) {
			WPSHQ_MCP_Server::save_toolsets( $user_id, $id, WPSHQ_MCP_Server::sanitize_toolsets( $changes['toolsets'] ) );
		}
		if ( isset( $changes['namespaces'] ) ) {
			WPSHQ_MCP_Server::save_namespaces( $user_id, $id, WPSHQ_MCP_Server::sanitize_namespaces( $changes['namespaces'] ) );
		}
		if ( isset( $changes['trusted'] ) ) {
			WPSHQ_MCP_Approvals::save_flag( WPSHQ_MCP_Approvals::TRUSTED_META, $user_id, $id, $changes['trusted'] ? true : null );
		}
		return true;
	}

	/**
	 * Approval requests the current user may decide: id, tool, client, user, created_at, approve_url.
	 *
	 * @return array[]
	 */
	public static function pending() {
		if ( ! self::running() ) {
			return array();
		}
		$out = array();
		foreach ( WPSHQ_MCP_Approvals::pending_for_current_user() as $row ) {
			$user  = get_userdata( (int) $row['user_id'] );
			$out[] = array(
				'id'          => (int) $row['id'],
				'tool'        => preg_replace( '#^classic-monks/#', '', $row['ability'] ),
				'client'      => $row['client_label'],
				'user'        => $user ? $user->user_login : '',
				'created_at'  => $row['created_at'],
				'approve_url' => WPSHQ_MCP_Approvals::approve_url( $row['id'] ),
			);
		}
		return $out;
	}

	/**
	 * Activity log rows, newest first. Admins only.
	 *
	 * @param array $args filter ('' = all, or a connection id), ability, status, limit (max 100), offset.
	 * @return array{rows: array[], total: int}
	 */
	public static function activity( array $args = array() ) {
		// The log also runs with the endpoint off when a host loads the abilities for its own UI.
		if ( ! class_exists( 'WPSHQ_AI_Activity_Log' ) || ! current_user_can( 'manage_options' ) ) {
			return array(
				'rows'  => array(),
				'total' => 0,
			);
		}
		return WPSHQ_AI_Activity_Log::list_rows( $args );
	}

	/**
	 * Undo one logged change (rows with can_undo). Needs the permissions of the original change.
	 *
	 * @param int $id Log row id.
	 * @return true|WP_Error
	 */
	public static function undo( $id ) {
		if ( ! class_exists( 'WPSHQ_AI_Activity_Log' ) || ! current_user_can( 'manage_options' ) ) {
			return new WP_Error( 'cm_forbidden', __( 'You are not allowed to undo changes.', 'wp-sites-hq' ), array( 'status' => 403 ) );
		}
		return WPSHQ_AI_Activity_Log::undo( $id );
	}
}
