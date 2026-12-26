<?php
/**
 * Rollback Plugin and List Plugin Versions Abilities - WordPress Abilities API
 *
 * Fallbacks for sites without Classic Monks Pro, with the same names, input and output as Pro's. They register at
 * priority 30, after the hosts (20), and only when no host has: WordPress refuses a second ability with one name.
 *
 * @package ClassicMonks
 * @subpackage AI/Abilities
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

add_action( 'wp_abilities_api_init', 'wpshq_register_rollback_abilities', 30 );
function wpshq_register_rollback_abilities() {
	$can_update  = function () {
		return current_user_can( 'update_plugins' );
	};
	$plugin_file = array(
		'type'        => 'string',
		'minLength'   => 1,
		'description' => 'Plugin file (folder/main-file.php).',
	);

	if ( ! wp_has_ability( 'classic-monks/list-plugin-versions' ) ) {
		wp_register_ability(
			'classic-monks/list-plugin-versions',
			array(
				'label'               => __( 'List Plugin Versions', 'wp-sites-hq' ),
				'description'         => __(
					"Lists the earlier versions an installed plugin can go back to with rollback-plugin: the copy the site kept at its last update and releases from WordPress.org. \n\n## Parameters\n- **plugin**: Plugin file, e.g. \"akismet/akismet.php\" (see get-plugins).\n\n## Returns\nname, installed, latest (newer version available, or empty), skip_updates, source (wporg or saved), versions (newest first, each with version, source and current) and a notice when there is nothing to pick.",
					'wp-sites-hq'
				),
				'category'            => 'system',
				'input_schema'        => array(
					'type'                 => 'object',
					'properties'           => array( 'plugin' => $plugin_file ),
					'required'             => array( 'plugin' ),
					'additionalProperties' => false,
				),
				'output_schema'       => array(
					'type'       => 'object',
					'properties' => array(
						'plugin'       => array( 'type' => 'string' ),
						'name'         => array( 'type' => 'string' ),
						'installed'    => array( 'type' => 'string' ),
						'latest'       => array( 'type' => 'string' ),
						'skip_updates' => array( 'type' => 'boolean' ),
						'source'       => array(
							'type' => 'string',
							'enum' => array( 'wporg', 'saved' ),
						),
						'versions'     => array(
							'type'  => 'array',
							'items' => array(
								'type'       => 'object',
								'properties' => array(
									'version' => array( 'type' => 'string' ),
									'source'  => array(
										'type' => 'string',
										'enum' => array( 'wporg', 'archive' ),
									),
									'current' => array( 'type' => 'boolean' ),
								),
							),
						),
						'notice'       => array( 'type' => 'string' ),
					),
				),
				'execute_callback'    => 'wpshq_execute_list_plugin_versions',
				'permission_callback' => $can_update,
				'meta'                => array(
					'annotations'  => array(
						'readonly'     => true,
						'destructive'  => false,
						'idempotent'   => true,
						'instructions' => 'Call this before rollback-plugin and only offer versions listed here.',
					),
					'show_in_rest' => true,
				),
			)
		);
	}

	if ( ! wp_has_ability( 'classic-monks/rollback-plugin' ) ) {
		wp_register_ability(
			'classic-monks/rollback-plugin',
			array(
				'label'               => __( 'Rollback Plugin', 'wp-sites-hq' ),
				'description'         => __(
					"Replaces an installed plugin with an earlier version from list-plugin-versions. The plugin stays active, the site is checked before and after, and the current version comes back if the earlier one breaks the site. \n\n## Parameters\n- **plugin**: Plugin file, e.g. \"akismet/akismet.php\".\n- **version**: A version listed by list-plugin-versions, older than the installed one.\n- **note**: Optional reason, saved in the activity log.\n\n## Notes\n- Automatic updates for the plugin are turned off, so it stays on the chosen version.\n- The plugin that runs this connection cannot be rolled back here.\n\n## Returns\nplugin, from, to and a message.",
					'wp-sites-hq'
				),
				'category'            => 'system',
				'input_schema'        => array(
					'type'                 => 'object',
					'properties'           => array(
						'plugin'  => $plugin_file,
						'version' => array(
							'type'        => 'string',
							'minLength'   => 1,
							'description' => 'Target version.',
						),
						'note'    => array(
							'type'        => 'string',
							'maxLength'   => 500,
							'default'     => '',
							'description' => 'Reason, saved in the activity log.',
						),
					),
					'required'             => array( 'plugin', 'version' ),
					'additionalProperties' => false,
				),
				'output_schema'       => array(
					'type'       => 'object',
					'properties' => array(
						'plugin'  => array( 'type' => 'string' ),
						'from'    => array( 'type' => 'string' ),
						'to'      => array( 'type' => 'string' ),
						'message' => array( 'type' => 'string' ),
					),
				),
				'execute_callback'    => 'wpshq_execute_rollback_plugin',
				'permission_callback' => $can_update,
				'meta'                => array(
					'annotations'         => array(
						'readonly'     => false,
						'destructive'  => true,
						'idempotent'   => false,
						'instructions' => 'Call list-plugin-versions first and confirm the plugin and version with the user.',
					),
					'cm_always_approve'   => true,
					'cm_preview_callback' => 'wpshq_preview_rollback_plugin',
					'show_in_rest'        => true,
				),
			)
		);
	}
}

/**
 * Approval preview: the version installed right now.
 */
function wpshq_preview_rollback_plugin( $input ) {
	wpshq_ai_require_plugin_management_files();
	$plugin = (string) ( $input['plugin'] ?? '' );
	return array(
		'plugin'    => $plugin,
		'installed' => (string) ( get_plugins()[ $plugin ]['Version'] ?? '' ),
	);
}

/**
 * WordPress.org slug of an installed plugin, '' for any other. Read from WordPress' own update data: a premium plugin
 * can share its folder name with somebody else's plugin on WordPress.org.
 *
 * @param string $plugin Plugin file.
 * @return string
 */
function wpshq_ai_wporg_slug( $plugin ) {
	wp_update_plugins(); // Asks WordPress.org only when the data is old.
	$updates = get_site_transient( 'update_plugins' );
	foreach ( array( 'response', 'no_update' ) as $group ) {
		$entry = (array) ( $updates->{$group}[ $plugin ] ?? array() );
		$slug  = (string) ( $entry['slug'] ?? '' );
		if ( 0 === strpos( (string) ( $entry['id'] ?? '' ), 'w.org/plugins/' ) && dirname( $plugin ) === $slug && preg_match( '/^[a-z0-9_-]+$/D', $slug ) ) {
			return $slug;
		}
	}
	return '';
}

/**
 * Stable WordPress.org releases older than the installed version, newest first.
 *
 * @param string $slug      WordPress.org slug.
 * @param string $installed Installed version.
 * @return string[]|WP_Error
 */
function wpshq_ai_wporg_older_versions( $slug, $installed ) {
	$info = plugins_api(
		'plugin_information',
		array(
			'slug'   => $slug,
			'fields' => array(
				'versions' => true,
				'sections' => false,
				'reviews'  => false,
			),
		)
	);
	if ( is_wp_error( $info ) ) {
		return $info;
	}
	$versions = array_filter(
		array_map( 'strval', array_keys( (array) ( $info->versions ?? array() ) ) ),
		function ( $version ) use ( $installed ) {
			return preg_match( '/^\d+(\.\d+)*$/D', $version ) && version_compare( $version, $installed, '<' );
		}
	);
	usort( $versions, 'version_compare' );
	return array_reverse( $versions );
}

/**
 * The installed plugin a rollback tool was asked about: name and version.
 *
 * @param string $plugin Plugin file.
 * @return array|WP_Error
 */
function wpshq_ai_rollback_target( $plugin ) {
	wpshq_ai_require_plugin_management_files();
	$data = get_plugins()[ $plugin ] ?? array();
	if ( '' === (string) ( $data['Version'] ?? '' ) ) {
		return new WP_Error( 'cm_rollback_not_installed', __( 'This plugin is not installed or has no version number.', 'wp-sites-hq' ), array( 'status' => 404 ) );
	}
	return array(
		'name'    => (string) $data['Name'],
		'version' => (string) $data['Version'],
	);
}

function wpshq_execute_list_plugin_versions( $input ) {
	$plugin = $input['plugin'];
	$target = wpshq_ai_rollback_target( $plugin );
	if ( is_wp_error( $target ) ) {
		return $target;
	}

	$sources = array();
	$slug    = wpshq_ai_wporg_slug( $plugin );
	$wporg   = '' !== $slug ? wpshq_ai_wporg_older_versions( $slug, $target['version'] ) : array();
	foreach ( is_wp_error( $wporg ) ? array() : array_slice( $wporg, 0, 20 ) as $version ) {
		$sources[ $version ] = 'wporg';
	}
	$kept = wpshq_kept_get( 'plugin', $plugin );
	if ( $kept && version_compare( $kept['version'], $target['version'], '<' ) ) {
		$sources[ $kept['version'] ] = 'archive';
	}
	uksort(
		$sources,
		function ( $a, $b ) {
			return version_compare( (string) $b, (string) $a );
		}
	);

	$notice = is_wp_error( $wporg ) ? $wporg->get_error_message() : '';
	if ( ! $sources && '' === $notice ) {
		$notice = '' !== $slug
			? __( 'No earlier version is available.', 'wp-sites-hq' )
			: __( 'This plugin is not on WordPress.org, so it can only go back to the copy this site keeps when WP Sites HQ updates it. There is none now.', 'wp-sites-hq' );
	}

	$offer = get_site_transient( 'update_plugins' )->response[ $plugin ] ?? null;
	return array(
		'plugin'       => $plugin,
		'name'         => $target['name'],
		'installed'    => $target['version'],
		'latest'       => wpshq_ai_is_newer_offer( $offer, $target['version'] ) ? (string) ( (array) $offer )['new_version'] : '',
		'skip_updates' => false,
		'source'       => '' !== $slug ? 'wporg' : 'saved',
		'versions'     => array_map(
			function ( $version, $source ) {
				return array(
					'version' => (string) $version,
					'source'  => $source,
					'current' => false,
				);
			},
			array_keys( $sources ),
			$sources
		),
		'notice'       => $notice,
	);
}

function wpshq_execute_rollback_plugin( $input ) {
	$plugin  = $input['plugin'];
	$version = $input['version'];
	$target  = wpshq_ai_rollback_target( $plugin );
	if ( is_wp_error( $target ) ) {
		return $target;
	}
	if ( wpshq_ai_is_current_plugin( $plugin ) ) {
		return new WP_Error( 'cm_rollback_self', __( 'The plugin that runs this connection cannot be rolled back here.', 'wp-sites-hq' ) );
	}
	if ( ! version_compare( $version, $target['version'], '<' ) ) {
		return new WP_Error(
			'cm_rollback_version',
			/* translators: 1: version asked for, 2: installed version. */
			sprintf( __( 'Version %1$s is not older than the installed %2$s, so nothing was changed.', 'wp-sites-hq' ), $version, $target['version'] )
		);
	}

	$kept = wpshq_kept_get( 'plugin', $plugin );
	if ( $kept && $version === $kept['version'] ) {
		$install = wpshq_ai_kept_install( 'plugin', $plugin, $kept );
	} else {
		$slug  = wpshq_ai_wporg_slug( $plugin );
		$wporg = '' !== $slug ? wpshq_ai_wporg_older_versions( $slug, $target['version'] ) : array();
		if ( is_wp_error( $wporg ) ) {
			return $wporg;
		}
		if ( ! in_array( $version, $wporg, true ) ) {
			return new WP_Error( 'cm_rollback_version', __( 'That version is not available for this plugin. Use list-plugin-versions.', 'wp-sites-hq' ) );
		}
		$install = wpshq_ai_wporg_install( $plugin, $slug, $version );
	}

	$done = wpshq_ai_replace_item( 'plugin', $plugin, $install, array() );
	if ( is_wp_error( $done ) ) {
		return 'cm_plugin_update_failed' === $done->get_error_code() ? wpshq_ai_put_back_failed( 'plugin', $plugin, $target['name'], $version ) : $done;
	}
	if ( $done['rolled_back'] ) {
		return new WP_Error(
			'cm_rollback_broke_site',
			/* translators: 1: version asked for, 2: version put back, 3: what failed. */
			sprintf( __( 'Version %1$s broke the site, so %2$s was put back. %3$s', 'wp-sites-hq' ), $version, $target['version'], $done['check']['reason'] ),
			array( 'status' => 409 )
		);
	}

	/* translators: 1: plugin name, 2: version. */
	$message = sprintf( __( '%1$s %2$s was put back.', 'wp-sites-hq' ), $target['name'], $version );
	if ( wpshq_ai_stop_auto_updates( 'plugin', array( $plugin, $done['id'] ) ) ) {
		$message .= ' ' . __( 'Automatic updates for it were turned off.', 'wp-sites-hq' );
	}
	return array(
		'plugin'  => $done['id'],
		'from'    => $target['version'],
		'to'      => $version,
		'message' => $message,
	);
}

/**
 * The $install step for wpshq_ai_replace_item() that installs a WordPress.org release.
 *
 * As Plugin_Upgrader::upgrade(), which only installs the version on offer; wpshq_ai_replace_item() keeps the plugin on.
 *
 * @param string $plugin  Plugin file, in a folder.
 * @param string $slug    WordPress.org slug.
 * @param string $version A version WordPress.org lists.
 * @return callable
 */
function wpshq_ai_wporg_install( $plugin, $slug, $version ) {
	return function ( $upgrader ) use ( $plugin, $slug, $version ) {
		$upgrader->init();
		$upgrader->upgrade_strings();
		$result = $upgrader->run(
			array(
				'package'           => 'https://downloads.wordpress.org/plugin/' . $slug . '.' . $version . '.zip',
				'destination'       => WP_PLUGIN_DIR,
				'clear_destination' => true,
				'clear_working'     => true,
				'hook_extra'        => array(
					'plugin'      => $plugin,
					'type'        => 'plugin',
					'action'      => 'update',
					'temp_backup' => array(
						'slug' => dirname( $plugin ),
						'src'  => WP_PLUGIN_DIR,
						'dir'  => 'plugins',
					),
				),
			)
		);
		return is_wp_error( $result ) ? $result : (bool) $result;
	};
}
