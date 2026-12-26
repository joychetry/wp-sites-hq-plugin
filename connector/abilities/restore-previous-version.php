<?php
/**
 * Restore Previous Version Ability - WordPress Abilities API
 *
 * Puts the version a plugin or theme had before its last update back, from the copy kept on the site
 * (../kept-versions.php). The WP Sites HQ app calls it when a check from outside finds a page broken.
 *
 * @package ClassicMonks
 * @subpackage AI/Abilities
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

add_action( 'wp_abilities_api_init', 'wpshq_register_restore_previous_version_ability' );
function wpshq_register_restore_previous_version_ability() {
	wp_register_ability(
		'classic-monks/restore-previous-version',
		array(
			'label'               => __( 'Restore Previous Version', 'wp-sites-hq' ),
			'description'         => __( 'Puts a plugin or theme back to the version it had before its last update, from the copy the site keeps for 14 days (kept_version in get-site-snapshot). It stays active if it was, and automatic updates for it are turned off so WordPress does not install the newer version again. Settings and content stay as they are.', 'wp-sites-hq' ),
			'category'            => 'system',
			'input_schema'        => array(
				'type'                 => 'object',
				'required'             => array( 'type', 'id', 'version' ),
				'properties'           => array(
					'type'    => array(
						'type' => 'string',
						'enum' => array( 'plugin', 'theme' ),
					),
					'id'      => array(
						'type'        => 'string',
						'minLength'   => 1,
						'description' => 'Plugin file (folder/main-file.php) or theme stylesheet.',
					),
					'version' => array(
						'type'        => 'string',
						'minLength'   => 1,
						'description' => 'The kept version.',
					),
					'reason'  => array(
						'type'        => 'string',
						'maxLength'   => 500,
						'description' => 'Why, for the activity log.',
					),
				),
				'additionalProperties' => false,
			),
			'output_schema'       => array(
				'type'       => 'object',
				'properties' => array(
					'type'                   => array( 'type' => 'string' ),
					'id'                     => array( 'type' => 'string' ),
					'from'                   => array( 'type' => 'string' ),
					'to'                     => array( 'type' => 'string' ),
					'auto_update_turned_off' => array( 'type' => 'boolean' ),
					'message'                => array( 'type' => 'string' ),
				),
			),
			'execute_callback'    => 'wpshq_execute_restore_previous_version',
			'permission_callback' => function ( $input ) {
				// On multisite WordPress gives both to super admins only.
				return current_user_can( 'theme' === ( $input['type'] ?? '' ) ? 'update_themes' : 'update_plugins' );
			},
			'meta'                => array(
				// WP Sites HQ only, after a person started the job there.
				'cm_operator_only' => true,
				'annotations'      => array(
					'readonly'    => false,
					'destructive' => true,
					'idempotent'  => false,
				),
				// Not in the REST list: the wp-admin chat loads its tools from there.
			),
		)
	);
}

function wpshq_execute_restore_previous_version( $input ) {
	// WP Sites HQ's own connection only: it replaces code for the whole site.
	if ( ! wpshq_is_operator_request() ) {
		return new WP_Error( 'cm_operator_only', __( 'Only the WP Sites HQ app can use this tool.', 'wp-sites-hq' ), array( 'status' => 403 ) );
	}
	wpshq_ai_require_plugin_management_files();

	$type = $input['type'];
	$id   = $input['id'];
	// The input only picks an entry of the site's own index; no path is ever made from it.
	$entry = wpshq_kept_get( $type, $id );
	if ( ! $entry || $input['version'] !== $entry['version'] ) {
		return new WP_Error(
			'cm_no_kept_version',
			/* translators: %s: plugin or theme name. */
			sprintf( __( 'This site has no earlier copy of %s.', 'wp-sites-hq' ), $entry['name'] ?? $id ),
			array( 'status' => 404 )
		);
	}
	if ( ! wpshq_kept_fs() ) {
		return new WP_Error( 'cm_filesystem_credentials', __( 'WordPress needs FTP or SSH details to write files on this site, so nothing can be put back from here. Ask the host to let WordPress write files directly, or add the FTP details to wp-config.php.', 'wp-sites-hq' ) );
	}

	$from = wpshq_ai_version_on_disk( $type, $id );
	$done = wpshq_ai_replace_item( $type, $id, wpshq_ai_kept_install( $type, $id, $entry ), null, null, true );
	if ( is_wp_error( $done ) ) {
		return wpshq_ai_put_back_failed( $type, $id, $entry['name'], $entry['version'] );
	}

	$turned_off = wpshq_ai_stop_auto_updates( $type, array( $id, $done['id'] ) );
	/* translators: 1: plugin or theme name, 2: version. */
	$message = sprintf( __( '%1$s %2$s was put back.', 'wp-sites-hq' ), $entry['name'], $entry['version'] );
	if ( $turned_off ) {
		$message .= ' ' . __( 'Automatic updates for it were turned off.', 'wp-sites-hq' );
	}
	return array(
		'type'                   => $type,
		'id'                     => $done['id'],
		'from'                   => $from,
		'to'                     => $entry['version'],
		'auto_update_turned_off' => $turned_off,
		'message'                => $message,
	);
}

/**
 * The files could not be moved: says what is installed now.
 *
 * @param string $type    plugin or theme.
 * @param string $id      Plugin file or stylesheet.
 * @param string $name    Its name.
 * @param string $version The version that should have come back.
 * @return WP_Error
 */
function wpshq_ai_put_back_failed( $type, $id, $name, $version ) {
	$on_disk = wpshq_ai_version_on_disk( $type, $id );
	return new WP_Error(
		'cm_rollback_failed',
		'' !== $on_disk
			/* translators: 1: plugin or theme name, 2: version that should have come back, 3: version installed now. */
			? sprintf( __( '%1$s %2$s could not be put back: WordPress could not move the files. Version %3$s is still installed.', 'wp-sites-hq' ), $name, $version, $on_disk )
			/* translators: 1: plugin or theme name, 2: version that should have come back. */
			: sprintf( __( '%1$s %2$s could not be put back: WordPress could not move the files. No version of it is installed now.', 'wp-sites-hq' ), $name, $version ),
		array(
			'status'  => 500,
			'on_disk' => $on_disk,
		)
	);
}
