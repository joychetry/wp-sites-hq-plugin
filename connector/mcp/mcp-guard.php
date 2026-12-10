<?php
/**
 * WP Sites HQ connector: MCP credential guard
 *
 * Always loaded by the running copy, even when the connector is off: an MCP Application
 * Password minted earlier (by Classic Monks Pro) still exists and core would
 * otherwise accept it on every REST route and over XML-RPC.
 *
 * @package ClassicMonks
 * @subpackage WPSitesHQ
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

// Tags the Application Passwords Classic Monks Pro mints for MCP. Shared with WPSHQ_MCP_Server and uninstall.php.
const WPSHQ_MCP_APP_ID = '285c2739-211b-4f6f-98fb-121e7d24d97b';

const WPSHQ_MCP_ROUTE = '/classic-monks/v1/mcp';

/**
 * Whether the current request authenticated with an MCP Application Password or an MCP OAuth token.
 */
function wpshq_mcp_is_mcp_credential() {
	if ( class_exists( 'WPSHQ_MCP_OAuth' ) && WPSHQ_MCP_OAuth::current() ) {
		return true;
	}
	$uuid = rest_get_authenticated_app_password();
	if ( ! $uuid ) {
		return false;
	}
	$item = WP_Application_Passwords::get_user_application_password( get_current_user_id(), $uuid );
	return $item && WPSHQ_MCP_APP_ID === ( $item['app_id'] ?? '' );
}

/**
 * MCP passwords and OAuth tokens open the MCP endpoint only, and only while MCP is on.
 * Runs after auth and route matching, before any handler.
 */
function wpshq_mcp_confine_credentials( $response, $handler, $request ) {
	if ( null !== $response || ! wpshq_mcp_is_mcp_credential() ) {
		return $response;
	}
	// The route only exists while the module is on, so turning it off locks these credentials out everywhere.
	if ( WPSHQ_MCP_ROUTE === $request->get_route() ) {
		return $response;
	}
	return new WP_Error(
		'cm_mcp_scope',
		__( 'This MCP connection only works on the MCP endpoint. The rest of the REST API is off limits to it.', 'wp-sites-hq' ),
		array( 'status' => 403 )
	);
}
add_filter( 'rest_request_before_callbacks', 'wpshq_mcp_confine_credentials', 10, 3 );

/**
 * Core also opens Application Passwords to XML-RPC, and plugins can add more surfaces through
 * `application_password_is_api_request`. MCP passwords work on REST only, where the filter above confines them.
 */
function wpshq_mcp_block_xmlrpc( $error, $user, $item ) {
	if ( ! ( defined( 'REST_REQUEST' ) && REST_REQUEST ) && WPSHQ_MCP_APP_ID === ( $item['app_id'] ?? '' ) ) {
		$error->add( 'cm_mcp_scope', __( 'MCP connections only work on the MCP endpoint.', 'wp-sites-hq' ) );
	}
}
add_action( 'wp_authenticate_application_password_errors', 'wpshq_mcp_block_xmlrpc', 10, 3 );

/**
 * MCP credentials never get unfiltered_html. Otherwise a tool that needs no approval (create-posts,
 * create-comment) could store a script that runs in an admin's browser and approves the agent's own requests.
 * Skipped before init: auth can resolve before $wp_rewrite exists and the OAuth check builds a REST URL.
 * kses_init() runs again on init, before any tool, so the cap is still denied where it matters.
 */
function wpshq_mcp_deny_unfiltered_html( $caps, $cap ) {
	return 'unfiltered_html' === $cap && did_action( 'init' ) && wpshq_mcp_is_mcp_credential() ? array( 'do_not_allow' ) : $caps;
}
add_filter( 'map_meta_cap', 'wpshq_mcp_deny_unfiltered_html', 10, 2 );

/**
 * On a REST request, X-CM-Authorization is the WordPress credential whenever it is sent: some hosts strip
 * Authorization, and a folder password (HTTP Basic Auth in front of WordPress) occupies it. Its Basic value
 * replaces PHP_AUTH_USER/PW for core's Application Password check (20) on any route; anything else clears them,
 * so folder credentials are never tried as an Application Password. Bearer tokens: WPSHQ_MCP_OAuth (30), MCP route only.
 * MCP passwords stay confined by wpshq_mcp_confine_credentials(). Outside REST the header does nothing.
 */
function wpshq_mcp_auth_header_fallback( $user_id ) {
	if ( $user_id || empty( $_SERVER['HTTP_X_CM_AUTHORIZATION'] ) || ! ( defined( 'REST_REQUEST' ) && REST_REQUEST ) ) {
		return $user_id;
	}
	if ( defined( 'CM_MCP_DISABLE_AUTH_FALLBACK' ) && CM_MCP_DISABLE_AUTH_FALLBACK ) {
		return $user_id;
	}
	unset( $_SERVER['PHP_AUTH_USER'], $_SERVER['PHP_AUTH_PW'] );
	if ( ! preg_match( '#^Basic ([A-Za-z0-9+/]+={0,2})$#', trim( sanitize_text_field( wp_unslash( $_SERVER['HTTP_X_CM_AUTHORIZATION'] ) ) ), $m ) ) {
		return $user_id;
	}
	$decoded = base64_decode( $m[1], true ); // phpcs:ignore WordPress.PHP.DiscouragedPHPFunctions.obfuscation_base64_decode -- HTTP Basic credentials
	if ( false === $decoded || false === strpos( $decoded, ':' ) ) {
		return $user_id;
	}
	list( $_SERVER['PHP_AUTH_USER'], $_SERVER['PHP_AUTH_PW'] ) = explode( ':', $decoded, 2 ); // phpcs:ignore WordPress.Security.ValidatedSanitizedInput -- writes the decoded credentials for core's Application Password check, reads nothing
	return $user_id;
}
add_filter( 'determine_current_user', 'wpshq_mcp_auth_header_fallback', 19 );

/**
 * A tool that echoes (notices, debug output) would corrupt the JSON-RPC body.
 */
function wpshq_mcp_buffer_start( $result, $server, $request ) {
	if ( WPSHQ_MCP_ROUTE === $request->get_route() ) {
		ob_start();
		$GLOBALS['wpshq_mcp_buffer_level'] = ob_get_level();
	}
	return $result;
}
add_filter( 'rest_pre_dispatch', 'wpshq_mcp_buffer_start', 10, 3 );

function wpshq_mcp_buffer_end( $response, $server, $request ) {
	if ( WPSHQ_MCP_ROUTE === $request->get_route() && ! empty( $GLOBALS['wpshq_mcp_buffer_level'] ) ) {
		// Unwind to below our own buffer, so one a tool left open can't leave ours (and its output) behind.
		$stray = '';
		while ( ob_get_level() >= $GLOBALS['wpshq_mcp_buffer_level'] ) {
			$chunk = ob_get_clean();
			if ( false === $chunk ) {
				break; // A buffer that can't be removed; leave it rather than loop forever.
			}
			$stray = $chunk . $stray;
		}
		$GLOBALS['wpshq_mcp_buffer_level'] = 0;
		if ( '' !== $stray && defined( 'WP_DEBUG_LOG' ) && WP_DEBUG_LOG ) {
			error_log( 'Classic Monks MCP: discarded stray output: ' . substr( $stray, 0, 500 ) ); // phpcs:ignore WordPress.PHP.DevelopmentFunctions.error_log_error_log
		}
	}
	return $response;
}
add_filter( 'rest_post_dispatch', 'wpshq_mcp_buffer_end', 10, 3 );

// Where the MCP Application Passwords wait while no plugin that bundles the connector is active. Also in uninstall.php.
const WPSHQ_MCP_PARKED = 'wpshq_mcp_parked';
// Parked passwords older than this are not given back.
const WPSHQ_MCP_PARK_TTL = 30 * DAY_IN_SECONDS;

/**
 * Once deactivated, this guard stops confining MCP passwords, so move them out of core's reach:
 * a parked password works nowhere. OAuth tokens and per-connection settings stay as they are,
 * only the connector reads them. Multisite: passwords are network-wide user meta, so is the parking.
 * Per user: 'passwords', 'at' (when parked) and 'pass' (a keyed hash of the login password, to spot a change).
 */
function wpshq_mcp_park_passwords() {
	$key    = WP_Application_Passwords::USERMETA_KEY_APPLICATION_PASSWORDS;
	$parked = (array) get_site_option( WPSHQ_MCP_PARKED, array() );
	foreach ( get_users(
		array(
			'meta_key'     => $key, // phpcs:ignore WordPress.DB.SlowDBQuery.slow_db_query_meta_key -- deactivation only; core has no index of users with Application Passwords
			'meta_compare' => 'EXISTS',
			'fields'       => 'ID',
			'blog_id'      => 0,
		)
	) as $user_id ) {
		// A concurrent restore may have written them since this request cached the meta.
		wp_cache_delete( $user_id, 'user_meta' );
		$mine = array();
		$rest = array();
		foreach ( WP_Application_Passwords::get_user_application_passwords( $user_id ) as $item ) {
			if ( WPSHQ_MCP_APP_ID === ( $item['app_id'] ?? '' ) ) {
				$mine[] = $item;
			} else {
				$rest[] = $item;
			}
		}
		if ( $mine ) {
			$was                = $parked[ $user_id ] ?? array();
			$parked[ $user_id ] = array(
				'passwords' => wpshq_mcp_merge_passwords( $was['passwords'] ?? array(), $mine ),
				'at'        => $was['at'] ?? time(),
				'pass'      => $was['pass'] ?? wpshq_mcp_pass_fingerprint( $user_id ),
			);
			update_user_meta( $user_id, $key, $rest );
		}
	}
	if ( $parked ) {
		update_site_option( WPSHQ_MCP_PARKED, $parked );
	}
}

/**
 * A keyed hash of the user's login password hash: changes when the password does, reveals nothing.
 */
function wpshq_mcp_pass_fingerprint( $user_id ) {
	$user = get_userdata( $user_id );
	return $user ? wp_hash( $user->user_pass ) : '';
}

/**
 * End the user's OAuth grants on every site, without the OAuth class: it is not loaded while MCP is off.
 */
function wpshq_mcp_revoke_oauth_user( $user_id ) {
	global $wpdb;
	$sites = is_multisite() ? get_sites(
		array(
			'fields' => 'ids',
			'number' => 0,
		)
	) : array( 0 );
	foreach ( $sites as $site_id ) {
		$table = $wpdb->get_blog_prefix( $site_id ) . 'cm_mcp_oauth_tokens';
		if ( $wpdb->get_var( $wpdb->prepare( 'SHOW TABLES LIKE %s', $wpdb->esc_like( $table ) ) ) ) { // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- the connector's own table
			$wpdb->delete( $table, array( 'user_id' => $user_id ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- own token table; tokens must never be read from a cache
		}
	}
}

/**
 * Two password lists as one, one entry per uuid ($b wins): a duplicate would outlive a revoke.
 */
function wpshq_mcp_merge_passwords( array $a, array $b ) {
	return array_values( array_column( array_merge( $a, $b ), null, 'uuid' ) );
}

/**
 * Whether a plugin that bundles the connector is active, read from the database rather than this request's
 * snapshot: a request that loaded its plugins before a deactivation was saved still runs the guard.
 * Multisite: network-active only, or restored passwords would work unconfined on the sites where it is off.
 *
 * @phpstan-impure
 */
function wpshq_mcp_host_active() {
	global $wpdb;
	$hosts  = array_map( 'plugin_basename', array_column( wpshq_connector_copies(), 'file' ) );
	$active = is_multisite()
		? array_keys( (array) maybe_unserialize( $wpdb->get_var( $wpdb->prepare( "SELECT meta_value FROM {$wpdb->sitemeta} WHERE meta_key = 'active_sitewide_plugins' AND site_id = %d", get_current_network_id() ) ) ) ) // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- must bypass the option caches
		: (array) maybe_unserialize( $wpdb->get_var( "SELECT option_value FROM {$wpdb->options} WHERE option_name = 'active_plugins'" ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery -- must bypass the option caches
	return (bool) array_intersect( $hosts, $active );
}

/**
 * Park the MCP passwords if the saved plugin list has no host left. Runs after core saves the list on a
 * deactivation; safe to run more than once (parking merges by uuid).
 */
function wpshq_mcp_park_if_no_host() {
	if ( ! wpshq_mcp_host_active() ) {
		wpshq_mcp_park_passwords();
	}
}

/**
 * Give parked passwords back once a copy runs again, so connections survive a deactivation.
 */
function wpshq_mcp_restore_passwords() {
	// Only an admin screen, WP-CLI or a request that presents a password needs them: no lookup on front-end views.
	if ( ! is_admin() && empty( $_SERVER['PHP_AUTH_USER'] ) && empty( $_SERVER['HTTP_X_CM_AUTHORIZATION'] ) && ! ( defined( 'WP_CLI' ) && WP_CLI ) ) {
		return;
	}
	$parked = get_site_option( WPSHQ_MCP_PARKED );
	if ( ! $parked || ! is_array( $parked ) || ! wpshq_mcp_host_active() ) {
		return;
	}
	// Whoever deletes the option restores: two requests at once must not both add the passwords.
	if ( ! delete_site_option( WPSHQ_MCP_PARKED ) ) {
		return;
	}
	foreach ( $parked as $user_id => $entry ) {
		if ( ! get_userdata( $user_id ) || empty( $entry['passwords'] ) || (int) ( $entry['at'] ?? 0 ) < time() - WPSHQ_MCP_PARK_TTL ) {
			continue;
		}
		// The password changed while the plugin was off, so core's sign-out hooks never reached the connector:
		// do it now. No fingerprint (an earlier build) counts as changed.
		if ( ! hash_equals( wpshq_mcp_pass_fingerprint( $user_id ), (string) ( $entry['pass'] ?? '' ) ) ) {
			wpshq_mcp_revoke_oauth_user( $user_id );
			continue;
		}
		wp_cache_delete( $user_id, 'user_meta' );
		update_user_meta( $user_id, WP_Application_Passwords::USERMETA_KEY_APPLICATION_PASSWORDS, wpshq_mcp_merge_passwords( $entry['passwords'], WP_Application_Passwords::get_user_application_passwords( $user_id ) ) );
	}
	// The last host was deactivated meanwhile: park them again. on_host_deactivated() parks once more after
	// saving the plugin list, so whichever runs last sees the other's writes.
	if ( ! wpshq_mcp_host_active() ) {
		wpshq_mcp_park_passwords();
	}
}
wpshq_mcp_restore_passwords();
