<?php
/**
 * WP Sites HQ connector: safe updates.
 *
 * Replacing a plugin or theme, loading the site's pages before and after, and putting the previous version back when
 * a page broke. Shared by update-plugin, update-theme, restore-previous-version and rollback-plugin.
 *
 * @package WPSitesHQ\Connector
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

// The app reaches the site through the REST API: an update that breaks it cannot be undone from outside.
define( 'WPSHQ_REST_INDEX_PATH', '/?rest_route=/' );
// Seconds one page gets, and all pages of one round (before, after) together.
define( 'WPSHQ_CHECK_PAGE_SECONDS', 15 );
define( 'WPSHQ_CHECK_ROUND_SECONDS', 30 );

/**
 * Input schema of check_paths, shared by update-plugin and update-theme.
 *
 * @return array
 */
function wpshq_ai_check_paths_schema() {
	return array(
		'type'        => 'array',
		'maxItems'    => 5,
		'items'       => array(
			'type'      => 'string',
			'pattern'   => '^/',
			'maxLength' => 200,
		),
		'description' => 'With safe: pages of this site to check besides the home page, e.g. "/shop/".',
	);
}

/**
 * Input schema of expect_version, shared by update-plugin and update-theme.
 *
 * @return array
 */
function wpshq_ai_expect_version_schema() {
	return array(
		'type'        => 'string',
		'minLength'   => 1,
		'maxLength'   => 100,
		'description' => 'Update only if exactly this version is offered.',
	);
}

/**
 * Output fields the safe updates add, shared by update-plugin and update-theme.
 *
 * @return array
 */
function wpshq_ai_safe_output_schema() {
	return array(
		'offered'         => array(
			'type'        => 'string',
			'description' => 'The version offered, when it is not expect_version.',
		),
		'checked'         => array( 'type' => 'boolean' ),
		'rolled_back'     => array( 'type' => 'boolean' ),
		'status'          => array( 'type' => 'integer' ),
		'reason'          => array( 'type' => 'string' ),
		'failed_path'     => array( 'type' => array( 'string', 'null' ) ),
		'unchecked_paths' => array(
			'type'  => 'array',
			'items' => array( 'type' => 'string' ),
		),
		'kept'            => array(
			'type'        => 'boolean',
			'description' => 'The previous version was kept on the site for 14 days.',
		),
	);
}

/**
 * The extra pages to check, refused before anything changes when one is not a path on this site.
 *
 * @param array $input Ability input.
 * @return string[]|WP_Error
 */
function wpshq_ai_check_paths( $input ) {
	$paths = array_values( (array) ( $input['check_paths'] ?? array() ) );
	foreach ( $paths as $path ) {
		if ( ! wpshq_ai_is_site_path( $path ) ) {
			return wpshq_ai_invalid_path_error();
		}
	}
	return $paths;
}

/**
 * What to answer when another version than expect_version is offered; empty when the update may run.
 *
 * @param array $input Ability input.
 * @param mixed $offer Transient response entry, as for wpshq_ai_is_newer_offer().
 * @return array offered, message.
 */
function wpshq_ai_unexpected_offer( $input, $offer ) {
	$offered = (string) ( ( (array) $offer )['new_version'] ?? '' );
	$expect  = (string) ( $input['expect_version'] ?? $offered );
	if ( $expect === $offered ) {
		return array();
	}
	return array(
		'offered' => $offered,
		/* translators: 1: version offered now, 2: version that was expected. */
		'message' => sprintf( __( 'Version %1$s is offered now, not %2$s, so nothing was changed.', 'wp-sites-hq' ), $offered, $expect ),
	);
}

/**
 * Loads one page for a check.
 *
 * @param string $path     Path on this site.
 * @param float  $deadline When this round has to end (microtime).
 * @return array|null wpshq_ai_http_status() result; null when that says nothing about the page.
 */
function wpshq_ai_check_page( $path, $deadline ) {
	$timeout = min( WPSHQ_CHECK_PAGE_SECONDS, (int) ceil( $deadline - microtime( true ) ) );
	if ( $timeout < 1 ) {
		return null;
	}
	try {
		$page = wpshq_ai_http_status( $path, $timeout );
	} catch ( Throwable $e ) { // Another plugin's HTTP hook threw: the update must not fail over a check.
		return null;
	}
	// Cut short by the shared limit, not by the page. No answer from the REST API alone is no verdict either.
	if ( null !== $page['error'] && ( $timeout < WPSHQ_CHECK_PAGE_SECONDS || WPSHQ_REST_INDEX_PATH === $path ) ) {
		return null;
	}
	return $page;
}

/**
 * Whether a page does not work. 401, 403 and redirects are answers, not breaks.
 *
 * @param string $path Its path.
 * @param array  $page wpshq_ai_http_status() result.
 * @return bool
 */
function wpshq_ai_page_broken( $path, $page ) {
	return null !== $page['error'] || null !== $page['fatal'] || $page['status'] >= 500
		|| ( WPSHQ_REST_INDEX_PATH !== $path && in_array( $page['status'], array( 404, 410 ), true ) );
}

/**
 * Fatal errors the log gained since an offset, without their timestamps.
 *
 * @param int $offset Log size before.
 * @return string[]
 */
function wpshq_ai_logged_fatals( $offset ) {
	$lines = preg_grep( '/PHP (Fatal|Parse) error/', wpshq_ai_error_log_since( $offset )['lines'] );
	return array_values( preg_replace( array( '/^\[[^\]]*\]\s*/', '/\s+/' ), array( '', ' ' ), $lines ) );
}

/**
 * Before the change: finds the pages that work now. Only those can be broken by it.
 *
 * @param string[] $paths Extra pages.
 * @return array pages, unchecked, status, fatals (already logged by these pages), offset.
 */
function wpshq_ai_check_before( $paths ) {
	$offset   = wpshq_ai_error_log_since()['offset'];
	$deadline = microtime( true ) + WPSHQ_CHECK_ROUND_SECONDS;
	$check    = array(
		'pages'     => array(),
		'unchecked' => array(),
		'status'    => 0,
	);
	$reached  = true;
	foreach ( array_unique( array_merge( array( '/', WPSHQ_REST_INDEX_PATH ), $paths ) ) as $path ) {
		$page = $reached ? wpshq_ai_check_page( $path, $deadline ) : null;
		if ( '/' === $path ) {
			$check['status'] = $page['status'] ?? 0;
			$reached         = $page && null === $page['error']; // Else the host blocks loopbacks: do not wait for each page.
		}
		$group             = $page && ! wpshq_ai_page_broken( $path, $page ) ? 'pages' : 'unchecked';
		$check[ $group ][] = $path;
	}
	$check['fatals'] = wpshq_ai_logged_fatals( $offset );
	$check['offset'] = wpshq_ai_error_log_since()['offset'];
	return $check;
}

/**
 * After the change: loads the same pages and stops at the first one that broke.
 *
 * @param array $check wpshq_ai_check_before() result.
 * @return array checked, status, reason ('' when all is well), failed_path, unchecked_paths.
 */
function wpshq_ai_check_after( $check ) {
	$out = array(
		'checked'         => false,
		'status'          => $check['status'],
		'reason'          => '',
		'failed_path'     => null,
		'unchecked_paths' => $check['unchecked'],
	);
	if ( ! $check['pages'] ) {
		return $out;
	}
	sleep( 2 ); // As core: the loopback may otherwise still run the old code.
	$deadline = microtime( true ) + WPSHQ_CHECK_ROUND_SECONDS;
	foreach ( $check['pages'] as $path ) {
		$page = wpshq_ai_check_page( $path, $deadline );
		if ( $page && null !== $page['error'] ) {
			$page = wpshq_ai_check_page( $path, $deadline ); // The first load after an update can be slow.
		}
		if ( ! $page ) {
			$out['unchecked_paths'][] = $path;
			continue;
		}
		$out['checked'] = true;
		if ( '/' === $path ) {
			$out['status'] = $page['status'];
		}
		if ( wpshq_ai_page_broken( $path, $page ) ) {
			$out['status']      = $page['status'];
			$out['failed_path'] = $path;
			$out['reason']      = wpshq_ai_broken_reason( $path, $page, $check );
			return $out;
		}
	}
	$fatals = array_diff( wpshq_ai_logged_fatals( $check['offset'] ), $check['fatals'] );
	if ( $out['checked'] && $fatals ) {
		/* translators: %s: the log line. */
		$out['reason'] = sprintf( __( 'The error log got a new fatal error after the update: %s', 'wp-sites-hq' ), reset( $fatals ) );
	}
	return $out;
}

/**
 * Why a page counts as broken, in customer words.
 *
 * @param string $path  Its path.
 * @param array  $page  wpshq_ai_http_status() result.
 * @param array  $check wpshq_ai_check_before() result.
 * @return string
 */
function wpshq_ai_broken_reason( $path, $page, $check ) {
	$name = $path;
	if ( '/' === $path ) {
		$name = __( 'The home page', 'wp-sites-hq' );
	} elseif ( WPSHQ_REST_INDEX_PATH === $path ) {
		$name = __( 'The REST API', 'wp-sites-hq' );
	}
	if ( null !== $page['error'] ) {
		/* translators: 1: page, 2: why the request failed. */
		return sprintf( __( '%1$s did not answer after the update: %2$s', 'wp-sites-hq' ), $name, $page['error'] );
	}
	// The scrape can miss the fatal (something cleared it at shutdown); the log line then names it.
	$fatal = $page['fatal'] ?? ( $page['status'] >= 500 ? wpshq_ai_logged_fatals( $check['offset'] )[0] ?? null : null );
	return null !== $fatal
		/* translators: 1: page, 2: HTTP status, 3: the PHP error. */
		? sprintf( __( '%1$s answered %2$d after the update: %3$s', 'wp-sites-hq' ), $name, $page['status'], $fatal )
		/* translators: 1: page, 2: HTTP status. */
		: sprintf( __( '%1$s answered %2$d after the update.', 'wp-sites-hq' ), $name, $page['status'] );
}

/**
 * Turns WordPress' automatic updates off for an item, else it installs the version that was just taken off again.
 *
 * @param string   $type plugin or theme.
 * @param string[] $ids  Plugin files or stylesheets.
 * @return bool Whether they were on.
 */
function wpshq_ai_stop_auto_updates( $type, $ids ) {
	$option = 'auto_update_' . $type . 's';
	$list   = (array) get_site_option( $option, array() );
	$left   = array_values( array_diff( $list, $ids ) );
	if ( count( $left ) === count( $list ) ) {
		return false;
	}
	update_site_option( $option, $left );
	return true;
}

/**
 * Installed version of a plugin or theme, read from disk; '' when it is not there.
 *
 * @param string $type plugin or theme.
 * @param string $id   Plugin file or stylesheet.
 * @return string
 */
function wpshq_ai_version_on_disk( $type, $id ) {
	if ( 'theme' === $type ) {
		wp_clean_themes_cache( false );
		return (string) wp_get_theme( $id )->get( 'Version' );
	}
	$file = WP_PLUGIN_DIR . '/' . $id;
	return is_file( $file ) ? (string) get_plugin_data( $file, false, false )['Version'] : '';
}

/**
 * Reads the plugins or themes and their update list again after files changed. An upgrade empties the list: without
 * this every other item's update is gone until the next check.
 *
 * @param string $type plugin or theme.
 */
function wpshq_ai_refresh_items( $type ) {
	if ( 'theme' === $type ) {
		wp_clean_themes_cache();
		wp_update_themes();
		return;
	}
	wp_clean_plugins_cache( true );
	wp_update_plugins();
}

/**
 * Replaces the files of a plugin or theme. With $paths, checks the site before and after (only when the item is in
 * use: nothing loads it otherwise) and puts the previous version back when a page broke.
 *
 * @param string        $type    plugin or theme.
 * @param string        $id      Plugin file or stylesheet installed now.
 * @param callable      $install Gets the WP_Upgrader and puts the new files in place, leaving the old ones in
 *                               wp-content/upgrade-temp-backup as WP_Upgrader does. Returns true, the new plugin
 *                               file or stylesheet, or what upgrade() returns on failure.
 * @param string[]|null $paths   Extra pages to check; null for no checks.
 * @param array|null    $keep    name and version of the old files, to keep them afterwards.
 * @param bool          $quiet   Maintenance mode even without checks, and never load the new files here.
 * @return array|WP_Error id (the item now), kept, rolled_back, auto_update_turned_off, reactivated (true or WP_Error)
 *                        and check (wpshq_ai_check_after(), null when nothing was to be checked).
 */
function wpshq_ai_replace_item( $type, $id, $install, $paths = null, $keep = null, $quiet = false ) {
	$is_plugin  = 'plugin' === $type;
	$upgrader   = $is_plugin ? new Plugin_Upgrader( new Automatic_Upgrader_Skin() ) : new Theme_Upgrader( new Automatic_Upgrader_Skin() );
	$stylesheet = get_stylesheet();
	$active     = $is_plugin ? is_plugin_active( $id ) : in_array( $id, array( $stylesheet, get_template() ), true );
	$network    = $is_plugin && is_plugin_active_for_network( $id );
	$single     = $is_plugin && '.' === dirname( $id );
	$safe       = null !== $paths && $active;
	$quiet      = $quiet || $safe;
	$check      = $safe ? wpshq_ai_check_before( $paths ) : null;
	$theme_ok   = $is_plugin || ! wp_get_theme()->errors();

	$hold = function ( $response ) use ( $upgrader ) {
		$upgrader->maintenance_mode( true );
		return $response;
	};
	if ( $quiet ) {
		// As WP_Automatic_Updater: visitors wait while the new code is checked, and the check gets past the wait.
		$upgrader->maintenance_mode( true );
		register_shutdown_function( array( $upgrader, 'maintenance_mode' ), false ); // Off even if this request dies.
		// Theme_Upgrader ends it right after copying the active theme, before the check.
		add_filter( 'upgrader_post_install', $hold, 11 );
	}
	// WordPress backs up "." for a plugin outside a folder: nothing is saved, and undoing a failed update would then
	// empty the whole plugins folder. Save the one file instead.
	$no_dot = function ( $options ) {
		unset( $options['hook_extra']['temp_backup'] );
		return $options;
	};
	if ( $single ) {
		add_filter( 'upgrader_package_options', $no_dot );
		$fs = wpshq_kept_fs();
		if ( $fs ) {
			$fs->copy( trailingslashit( $fs->find_folder( WP_PLUGIN_DIR ) ) . $id, wpshq_kept_temp_dir( $fs, $type ) . $id, true, FS_CHMOD_FILE );
		}
	}
	$result = $install( $upgrader );
	if ( ! $result && is_wp_error( $upgrader->skin->result ) ) {
		$result = $upgrader->skin->result; // upgrade() returns null; the reason is on the skin.
	}
	remove_filter( 'upgrader_package_options', $no_dot );
	remove_filter( 'upgrader_post_install', $hold, 11 );

	$fs     = wpshq_kept_fs();
	$backup = $fs ? wpshq_kept_temp_dir( $fs, $type ) . wpshq_kept_slug( $type, $id ) : '';

	if ( is_wp_error( $result ) || ! $result ) {
		// WordPress puts the old files back at shutdown; do it before visitors are let in again.
		if ( ! $single ) {
			$upgrader->restore_temp_backup();
		} elseif ( $fs && ! file_exists( WP_PLUGIN_DIR . '/' . $id ) ) {
			wpshq_kept_swap( $fs, $type, $backup, $id, $id );
		} elseif ( $fs ) {
			wpshq_kept_delete( $fs, $backup );
		}
		// upgrade() may have turned it off already.
		if ( $is_plugin && $active ) {
			wpshq_ai_mark_plugin_active( $id, $network );
		}
		if ( $quiet ) {
			$upgrader->maintenance_mode( false );
		}
		return is_wp_error( $result ) ? $result : new WP_Error(
			'cm_' . $type . '_update_failed',
			$is_plugin ? __( 'Plugin update failed.', 'wp-sites-hq' ) : __( 'Theme update failed.', 'wp-sites-hq' ),
			array( 'status' => 500 )
		);
	}

	if ( $safe && $fs ) {
		$backup = wpshq_kept_hold( $fs, $backup );
	}

	// A package can use another folder than the installed copy ("hello.php" becomes "hello-dolly/hello.php").
	$now = is_string( $result ) ? $result : $id;
	clearstatcache( true );
	if ( $is_plugin ) {
		wp_clean_plugins_cache( true );
		if ( ! file_exists( WP_PLUGIN_DIR . '/' . $now ) ) {
			$info = $upgrader->plugin_info();
			$now  = $info ? $info : $now;
		}
	} else {
		wp_clean_themes_cache();
		if ( ! wp_get_theme( $now )->exists() && ! empty( $upgrader->result['destination_name'] ) ) {
			$now = $upgrader->result['destination_name'];
		}
	}

	$out = array(
		'id'                     => $now,
		'kept'                   => false,
		'rolled_back'            => false,
		'auto_update_turned_off' => false,
		'reactivated'            => true,
		'check'                  => null,
	);
	if ( $is_plugin && $active ) {
		if ( $now !== $id ) {
			deactivate_plugins( $id, true );
		}
		if ( $quiet ) {
			// Never load the new file here: if it fatals, this request dies before it can roll back.
			wpshq_ai_mark_plugin_active( $now, $network );
		} else {
			// Silent, like core's reactivation after an update: the plugin was already active.
			$reactivated        = activate_plugin( $now, '', $network, true );
			$out['reactivated'] = is_wp_error( $reactivated ) ? $reactivated : true;
		}
	} elseif ( ! $is_plugin && $now !== $id && get_stylesheet() === $id ) {
		switch_theme( $now );
	}

	if ( $safe ) {
		if ( function_exists( 'set_time_limit' ) ) {
			set_time_limit( 300 ); // phpcs:ignore Squiz.PHP.DiscouragedFunctions.Discouraged -- as install_package(): a fresh window for the checks
		}
		$out['check'] = wpshq_ai_check_after( $check );
		$errors       = $theme_ok && ! $is_plugin ? wp_get_theme()->errors() : false;
		if ( '' === $out['check']['reason'] && $errors ) {
			/* translators: %s: what is wrong with the theme. */
			$out['check']['reason'] = sprintf( __( 'WordPress can no longer use the active theme after the update: %s', 'wp-sites-hq' ), $errors->get_error_message() );
		}
		if ( '' !== $out['check']['reason'] ) {
			$aside = $fs ? wpshq_kept_swap( $fs, $type, $backup, $id, $now ) : false;
			if ( false === $aside ) {
				if ( $is_plugin ) {
					deactivate_plugins( $now, true ); // So the site works.
				}
				$upgrader->maintenance_mode( false );
				$kept = $fs && $keep && wpshq_kept_keep( $fs, $type, $now, $id, $keep['name'], $keep['version'], $backup );
				return new WP_Error(
					'cm_rollback_failed',
					$is_plugin
						/* translators: %s: what failed after the update. */
						? sprintf( __( 'The update broke the site and the previous version could not be put back, so the plugin was turned off. %s', 'wp-sites-hq' ), $out['check']['reason'] )
						/* translators: %s: what failed after the update. */
						: sprintf( __( 'The update broke the site and the previous version of the theme could not be put back. %s', 'wp-sites-hq' ), $out['check']['reason'] ),
					array(
						'status'  => 500,
						'on_disk' => wpshq_ai_version_on_disk( $type, $now ),
						'kept'    => $kept,
					)
				);
			}
			if ( $is_plugin && $now !== $id ) {
				deactivate_plugins( $now, true );
				wpshq_ai_mark_plugin_active( $id, $network );
			} elseif ( ! $is_plugin && get_stylesheet() !== $stylesheet ) {
				wp_clean_themes_cache( false );
				switch_theme( $stylesheet );
			}
			$upgrader->maintenance_mode( false );
			if ( '' !== $aside ) {
				wpshq_kept_delete( $fs, $aside );
			}
			$out['id']                     = $id;
			$out['rolled_back']            = true;
			$out['auto_update_turned_off'] = wpshq_ai_stop_auto_updates( $type, array( $id, $now ) );
			wpshq_ai_refresh_items( $type );
			return $out;
		}
	}

	if ( $quiet ) {
		$upgrader->maintenance_mode( false );
	}
	if ( $fs ) {
		try {
			$out['kept'] = $keep && wpshq_kept_keep( $fs, $type, $now, $id, $keep['name'], $keep['version'], $backup );
		} catch ( Throwable $e ) {
			$out['kept'] = false; // The update is done and works; only the copy is missing.
		}
		if ( ! $out['kept'] ) {
			wpshq_kept_delete( $fs, $backup );
		}
	}
	wpshq_ai_refresh_items( $type );
	return $out;
}

/**
 * The $install step for wpshq_ai_replace_item() that puts the kept copy back.
 *
 * @param string $type  plugin or theme.
 * @param string $id    Plugin file or stylesheet installed now.
 * @param array  $entry wpshq_kept_get() result.
 * @return callable
 */
function wpshq_ai_kept_install( $type, $id, $entry ) {
	return function () use ( $type, $id, $entry ) {
		$fs    = wpshq_kept_fs();
		$aside = $fs ? wpshq_kept_swap( $fs, $type, $fs->wp_content_dir() . wpshq_kept_dir_name() . '/' . $entry['key'], $entry['file'], $id ) : false;
		if ( false === $aside ) {
			return false;
		}
		wpshq_kept_forget( $entry['key'] );
		if ( '' !== $aside ) {
			// Where an update leaves the files it replaced.
			$backup = wpshq_kept_temp_dir( $fs, $type ) . wpshq_kept_slug( $type, $id );
			wpshq_kept_delete( $fs, $backup );
			$fs->move( $aside, $backup );
		}
		return $entry['file'];
	};
}

/**
 * The fields of a safe update's result that update-plugin and update-theme answer with.
 *
 * @param array $done wpshq_ai_replace_item() result.
 * @param bool  $safe Whether the caller asked for safe mode.
 * @return array
 */
function wpshq_ai_safe_output( $done, $safe ) {
	$out   = array( 'kept' => $done['kept'] );
	$check = $done['check'];
	if ( $safe ) {
		$out += array(
			'checked'         => (bool) ( $check['checked'] ?? false ),
			'rolled_back'     => $done['rolled_back'],
			'failed_path'     => $check['failed_path'] ?? null,
			'unchecked_paths' => $check['unchecked_paths'] ?? array(),
		);
	}
	if ( $check ) {
		$out['status'] = $check['status'];
	}
	if ( $done['rolled_back'] ) {
		$out['reason'] = $check['reason'];
		/* translators: %s: what failed after the update. */
		$out['message'] = sprintf( __( 'The update broke the site, so the previous version was put back. %s', 'wp-sites-hq' ), $check['reason'] );
		if ( $done['auto_update_turned_off'] ) {
			$out['message'] .= ' ' . __( 'Automatic updates for it were turned off.', 'wp-sites-hq' );
		}
	}
	return $out;
}
