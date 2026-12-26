<?php
/**
 * Update Plugin Ability - WordPress Abilities API
 *
 * Updates an installed WordPress plugin when an update is available.
 *
 * @package ClassicMonks
 * @subpackage AI/Abilities
 * @since 1.2.0
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

add_action( 'wp_abilities_api_init', 'wpshq_register_update_plugin_ability' );
function wpshq_register_update_plugin_ability() {
	wp_register_ability(
		'classic-monks/update-plugin',
		array(
			'label'               => __( 'Update Plugin', 'wp-sites-hq' ),
			'description'         => __(
				"Updates an installed WordPress plugin when an update is available. Provide the plugin file, slug, or exact installed plugin name. \n\n## Required Parameters\n- Provide one of: **plugin_file**, **slug**, or **name**\n\n## Optional Parameters\n- **force_update_check**: Refresh WordPress update data before checking (default: true)\n- **safe**: For an active plugin, load the home page, the REST API and check_paths before and after the update (in maintenance mode) and put the previous version back if the update broke one (default: false)\n- **check_paths**: Up to 5 more pages for safe to check, e.g. \"/shop/\"\n- **expect_version**: Update only if exactly this version is offered\n\n## Returns\nThe plugin file, name, previous version, current version, whether an update was applied, whether the previous version was kept on the site for 14 days (kept), and a status message. With safe: checked, rolled_back, reason, status, failed_path and unchecked_paths (pages that did not work before the update or could not be loaded).",
				'wp-sites-hq'
			),
			'category'            => 'system',
			'input_schema'        => array(
				'type'                 => 'object',
				'properties'           => array(
					'plugin_file'        => array(
						'type'        => 'string',
						'description' => 'Installed plugin file path.',
					),
					'slug'               => array(
						'type'        => 'string',
						'description' => 'Installed plugin slug.',
					),
					'name'               => array(
						'type'        => 'string',
						'description' => 'Installed plugin name.',
					),
					'force_update_check' => array(
						'type'        => 'boolean',
						'default'     => true,
						'description' => 'Whether to refresh plugin update information before updating.',
					),
					'safe'               => array(
						'type'        => 'boolean',
						'default'     => false,
						'description' => 'Check the site right after updating an active plugin and put the previous version back if the update broke it.',
					),
					'check_paths'        => wpshq_ai_check_paths_schema(),
					'expect_version'     => wpshq_ai_expect_version_schema(),
				),
				'additionalProperties' => false,
			),
			'output_schema'       => array(
				'type'       => 'object',
				'properties' => array(
					'plugin_file'      => array( 'type' => 'string' ),
					'slug'             => array( 'type' => 'string' ),
					'name'             => array( 'type' => 'string' ),
					'previous_version' => array( 'type' => 'string' ),
					'version'          => array( 'type' => 'string' ),
					'active'           => array( 'type' => 'boolean' ),
					'network_active'   => array( 'type' => 'boolean' ),
					'updated'          => array( 'type' => 'boolean' ),
					'message'          => array( 'type' => 'string' ),
				) + wpshq_ai_safe_output_schema(),
			),
			'execute_callback'    => 'wpshq_execute_update_plugin',
			'permission_callback' => function () {
				return current_user_can( 'update_plugins' );
			},
			'meta'                => array(
				'annotations'  => array(
					'readonly'     => false,
					'destructive'  => true,
					'idempotent'   => false,
					'instructions' => 'Updates an installed plugin only when a WordPress update is available. Use get-plugins first if you need plugin files and version data.',
				),
				'show_in_rest' => true,
			),
		)
	);
}

/**
 * Execute the update-plugin ability.
 *
 * @since 1.2.0
 * @param array $input Ability input.
 * @return array|WP_Error
 */
function wpshq_execute_update_plugin( $input ) {
	wpshq_ai_require_plugin_management_files();

	$paths = wpshq_ai_check_paths( $input );
	if ( is_wp_error( $paths ) ) {
		return $paths;
	}

	$resolved = wpshq_ai_resolve_installed_plugin( $input );
	if ( is_wp_error( $resolved ) ) {
		return $resolved;
	}

	$plugin_file = $resolved['plugin_file'];
	$plugin_data = $resolved['plugin_data'];

	if ( ! empty( $input['force_update_check'] ) ) {
		wp_update_plugins();
	}

	$updates          = get_site_transient( 'update_plugins' );
	$response         = is_object( $updates ) && isset( $updates->response ) && is_array( $updates->response )
		? $updates->response
		: array();
	$previous_version = isset( $plugin_data['Version'] ) ? (string) $plugin_data['Version'] : '';

	// Same-version or older offers would reinstall or downgrade; treat them as no update.
	$offer = $response[ $plugin_file ] ?? null;
	if ( ! wpshq_ai_is_newer_offer( $offer, $previous_version ) ) {
		$state                     = wpshq_ai_get_plugin_state( $plugin_file, $plugin_data );
		$state['previous_version'] = $previous_version;
		$state['updated']          = false;
		$stale                     = wpshq_ai_stale_offer_message( $offer, $state['name'], $previous_version );
		$state['message']          = '' !== $stale ? $stale : __( 'No update is currently available for this plugin.', 'wp-sites-hq' );

		return $state;
	}

	$unexpected = wpshq_ai_unexpected_offer( $input, $offer );
	if ( $unexpected ) {
		return array_merge(
			wpshq_ai_get_plugin_state( $plugin_file, $plugin_data ),
			array(
				'previous_version' => $previous_version,
				'updated'          => false,
			),
			$unexpected
		);
	}

	$safe = ! empty( $input['safe'] );
	$done = wpshq_ai_replace_item(
		'plugin',
		$plugin_file,
		static function ( $upgrader ) use ( $plugin_file ) {
			return $upgrader->upgrade( $plugin_file );
		},
		$safe ? $paths : null,
		array(
			'name'    => (string) ( $plugin_data['Name'] ?? $plugin_file ),
			'version' => $previous_version,
		)
	);
	if ( is_wp_error( $done ) ) {
		return $done;
	}

	$all_plugins = get_plugins();
	$state       = wpshq_ai_get_plugin_state( $done['id'], $all_plugins[ $done['id'] ] ?? $plugin_data );

	$state['previous_version'] = $previous_version;
	$state['updated']          = ! $done['rolled_back'];
	$state['message']          = is_wp_error( $done['reactivated'] )
		/* translators: %s: why the plugin could not be activated. */
		? sprintf( __( 'Plugin updated, but it could not be turned back on: %s', 'wp-sites-hq' ), $done['reactivated']->get_error_message() )
		: __( 'Plugin updated successfully.', 'wp-sites-hq' );

	return array_merge( $state, wpshq_ai_safe_output( $done, $safe ) );
}
