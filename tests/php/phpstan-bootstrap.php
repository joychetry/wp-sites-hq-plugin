<?php
/**
 * Constants the main plugin file defines at runtime, for PHPStan.
 *
 * @package WPSitesHQ
 */

define( 'WPSHQ_VERSION', '0.4.2' );
define( 'WPSHQ_FILE', dirname( __DIR__, 2 ) . '/wp-sites-hq.php' );
define( 'WPSHQ_DIR', dirname( __DIR__, 2 ) . '/' );
define( 'WPSHQ_URL', 'https://example.org/wp-content/plugins/wp-sites-hq/' );
define( 'WPSHQ_CONNECTOR_VERSION', '1.0.0' );
define( 'WPSHQ_CONNECTOR_DIR', dirname( __DIR__, 2 ) . '/connector/' );
define( 'WP_MEMORY_LIMIT', '40M' );

foreach ( array( 'DB_NAME', 'DB_USER', 'DB_PASSWORD', 'DB_HOST' ) as $wpshq_name ) {
	define( $wpshq_name, (string) getenv( $wpshq_name ) );
}
