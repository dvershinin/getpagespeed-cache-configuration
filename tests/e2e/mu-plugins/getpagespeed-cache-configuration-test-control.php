<?php
/**
 * Plugin Name: GetPageSpeed Cache Configuration E2E Control
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

// WP Super Cache's advanced-cache.php drop-in defines this before plugins load.
if ( file_exists( WP_CONTENT_DIR . '/wp-cache-config.php' ) && ! defined( 'WPCACHEHOME' ) ) {
	define( 'WPCACHEHOME', WP_CONTENT_DIR . '/plugins/wp-super-cache/' );
}

// Model Cache Enabler's active plugin constant on the request after switching.
if ( file_exists( WP_CONTENT_DIR . '/e2e-cache-enabler-active' ) && ! defined( 'CACHE_ENABLER_VERSION' ) ) {
	define( 'CACHE_ENABLER_VERSION', '1.8.17' );
}

add_action(
	'rest_api_init',
	function () {
		register_rest_route(
			'getpagespeed-cache-configuration-test/v1',
			'/integration',
			array(
				'methods'             => 'POST',
				'permission_callback' => '__return_true',
				'callback'            => function ( WP_REST_Request $request ) {
					$marker = WP_CONTENT_DIR . '/e2e-cache-enabler-active';
					$config = WP_CONTENT_DIR . '/wp-cache-config.php';
					if ( file_exists( $config ) && ! unlink( $config ) ) {
						return new WP_Error( 'delete_failed', 'Could not disable WP Super Cache.' );
					}
					if ( 'cache-enabler' === $request->get_param( 'name' ) ) {
						if ( false === file_put_contents( $marker, '1' ) ) {
							return new WP_Error( 'write_failed', 'Could not enable Cache Enabler.' );
						}
					} elseif ( file_exists( $marker ) && ! unlink( $marker ) ) {
						return new WP_Error( 'delete_failed', 'Could not disable Cache Enabler.' );
					}
					return array( 'updated' => true );
				},
			)
		);
		register_rest_route(
			'getpagespeed-cache-configuration-test/v1',
			'/cache-enabler',
			array(
				'methods'             => 'POST',
				'permission_callback' => '__return_true',
				'callback'            => function ( WP_REST_Request $request ) {
					$settings = array_merge(
						array(
							'cache_expires'               => 0,
							'cache_expiry_time'           => 0,
							'compress_cache'              => 0,
							'mobile_cache'                => 0,
							'convert_image_urls_to_webp'   => 0,
							'use_trailing_slashes'        => 1,
							'excluded_post_ids'           => '',
							'excluded_page_paths'         => '',
							'excluded_cookies'            => '',
							'excluded_query_strings'      => '',
						),
						$request->get_json_params()
					);
					update_option( 'cache_enabler', $settings );
					$plugin = GetPageSpeedCacheConfiguration\getpagespeed_cache_configuration();
					$result = $plugin->regenerate_config();
					return is_wp_error( $result ) ? $result : array(
						'updated' => true,
						'token'   => $plugin->get_config_writer()->get_installed_probe_token(),
					);
				},
			)
		);
		register_rest_route(
			'getpagespeed-cache-configuration-test/v1',
			'/wp-super-cache',
			array(
				'methods'             => 'POST',
				'permission_callback' => '__return_true',
				'callback'            => 'getpagespeed_cache_configuration_test_configure_wp_super_cache',
			)
		);

		register_rest_route(
			'getpagespeed-cache-configuration-test/v1',
			'/check',
			array(
				'methods'             => 'POST',
				'permission_callback' => '__return_true',
				'callback'            => function () {
					$plugin          = GetPageSpeedCacheConfiguration\getpagespeed_cache_configuration();
					$writer          = $plugin->get_config_writer();
					$brotli_checker  = new GetPageSpeedCacheConfiguration\Brotli_Checker( $writer );
					$include_checker = new GetPageSpeedCacheConfiguration\Include_Checker( $writer );

					// Same order as Admin_Page::handle_check().
					$brotli_changed = $brotli_checker->refresh();
					$status         = $include_checker->check();

					return array(
						'updated'        => true,
						'status'         => $status,
						'brotli'         => (string) get_option( GetPageSpeedCacheConfiguration\Brotli_Checker::OPTION_NAME, 'unknown' ),
						'brotli_changed' => $brotli_changed,
						'token'          => $writer->get_installed_probe_token(),
					);
				},
			)
		);

		register_rest_route(
			'getpagespeed-cache-configuration-test/v1',
			'/brotli',
			array(
				'methods'             => 'POST',
				'permission_callback' => '__return_true',
				'callback'            => 'getpagespeed_cache_configuration_test_toggle_brotli',
			)
		);

		register_rest_route(
			'getpagespeed-cache-configuration-test/v1',
			'/health',
			array(
				'methods'             => 'GET',
				'permission_callback' => '__return_true',
				'callback'            => function () {
					return array( 'status' => 'ok' );
				},
			)
		);

		register_rest_route(
			'getpagespeed-cache-configuration-test/v1',
			'/settings',
			array(
				'methods'             => 'POST',
				'permission_callback' => '__return_true',
				'callback'            => function ( WP_REST_Request $request ) {
					$settings = $request->get_json_params();
					update_option( 'wp_rocket_settings', is_array( $settings ) ? $settings : array() );
					$result = GetPageSpeedCacheConfiguration\getpagespeed_cache_configuration()->regenerate_config();

					if ( is_wp_error( $result ) ) {
						return $result;
					}

					return array( 'updated' => true );
				},
			)
		);

		register_rest_route(
			'getpagespeed-cache-configuration-test/v1',
			'/cache',
			array(
				'methods'             => 'POST',
				'permission_callback' => '__return_true',
				'callback'            => 'getpagespeed_cache_configuration_test_create_cache',
			)
		);

		register_rest_route(
			'getpagespeed-cache-configuration-test/v1',
			'/asset',
			array(
				'methods'             => 'POST',
				'permission_callback' => '__return_true',
				'callback'            => 'getpagespeed_cache_configuration_test_create_asset',
			)
		);
	}
);

/**
 * Write wp-cache-config.php in WP Super Cache's documented format and regenerate.
 *
 * @param WP_REST_Request $request Request.
 * @return array|WP_Error
 */
function getpagespeed_cache_configuration_test_configure_wp_super_cache( WP_REST_Request $request ) {
	$data   = $request->get_json_params();
	$config = "<?php\n\$cache_enabled = true;\n\$super_cache_enabled = true;\n\$cache_path = WP_CONTENT_DIR . '/cache/';\n";

	foreach ( array( 'cache_compression', 'wp_cache_mobile_enabled', 'wp_cache_not_logged_in' ) as $name ) {
		$config .= '$' . $name . ' = ' . ( empty( $data[ $name ] ) ? 0 : 1 ) . ";\n";
	}
	$config .= "\$wp_cache_mobile_browsers = 'Android, iPhone';\n\$wp_cache_mobile_prefixes = '';\n";

	$file = WP_CONTENT_DIR . '/wp-cache-config.php';
	if ( false === file_put_contents( $file, $config ) ) {
		return new WP_Error( 'write_failed', 'Could not write wp-cache-config.php.', array( 'status' => 500 ) );
	}
	if ( function_exists( 'opcache_invalidate' ) ) {
		opcache_invalidate( $file, true );
	}
	if ( ! defined( 'WPCACHEHOME' ) ) {
		define( 'WPCACHEHOME', WP_CONTENT_DIR . '/plugins/wp-super-cache/' );
	}

	// A fresh plugin instance is not available mid-request, so use the admin_init change detection path.
	$writer = GetPageSpeedCacheConfiguration\getpagespeed_cache_configuration()->get_config_writer();
	$writer->maybe_regenerate();

	if ( '' !== $writer->get_last_error() ) {
		return new WP_Error( 'generate_failed', $writer->get_last_error(), array( 'status' => 500 ) );
	}

	return array(
		'updated' => true,
		'token'   => $writer->get_installed_probe_token(),
	);
}

/**
 * Create one deterministic WP Rocket-style or WP Super Cache-style cache file.
 *
 * @param WP_REST_Request $request Request.
 * @return array|WP_Error
 */
function getpagespeed_cache_configuration_test_create_cache( WP_REST_Request $request ) {
	$data    = $request->get_json_params();
	$path    = isset( $data['path'] ) ? (string) $data['path'] : '/';
	$args    = isset( $data['args'] ) ? (string) $data['args'] : '';
	$content = isset( $data['content'] ) ? (string) $data['content'] : 'cached';

	if ( ! preg_match( '~^/[A-Za-z0-9/_-]*$~D', $path ) || ( '' !== $args && ! preg_match( '/^[A-Za-z0-9_.~=&-]+$/D', $args ) ) ) {
		return new WP_Error( 'invalid_path', 'Invalid cache path.', array( 'status' => 400 ) );
	}

	$host = (string) wp_parse_url( home_url(), PHP_URL_HOST );

	if ( isset( $data['layout'] ) && 'cache-enabler' === $data['layout'] ) {
		$directory = WP_CONTENT_DIR . '/cache/cache-enabler/' . $host . trailingslashit( $path );
		$filename  = $directory . ( empty( $data['https'] ) ? 'http-' : 'https-' ) . 'index';
		$filename .= empty( $data['mobile'] ) ? '' : '-mobile';
		$filename .= empty( $data['webp'] ) ? '' : '-webp';
		$filename .= '.html';
		$written   = wp_mkdir_p( $directory );
		if ( $written && empty( $data['omit_plain'] ) ) {
			$written = false !== file_put_contents( $filename, $content );
		}
		if ( $written && isset( $data['gzip_content'] ) ) {
			$written = false !== file_put_contents( $filename . '.gz', gzencode( (string) $data['gzip_content'] ) );
		}
		if ( $written && ! empty( $data['brotli'] ) ) {
			// Real Brotli bytes for the fixed CE_BROTLI_MARKER body, requiring no PHP extension.
			$bytes   = base64_decode( 'H0YA8MXaOa2mFf0gpD77J/fKRKLABhxpgJRJQAPwaYjOmdeTOC41BcmWI7HZDVB46Zj/vqNjQPsSLCYC', true );
			$written = false !== file_put_contents( $filename . '.br', $bytes );
		}
		return $written ? array( 'created' => true, 'file' => $filename )
			: new WP_Error( 'write_failed', 'Could not create Cache Enabler fixture.' );
	}

	if ( isset( $data['layout'] ) && 'supercache' === $data['layout'] ) {
		// supercache/<host><path>/index[-https].html, with an optional .gz sibling.
		$directory = WP_CONTENT_DIR . '/cache/supercache/' . $host . trailingslashit( $path );
		$filename  = $directory . ( empty( $data['https'] ) ? 'index.html' : 'index-https.html' );
		$written   = wp_mkdir_p( $directory ) && false !== file_put_contents( $filename, $content );

		if ( $written && isset( $data['gzip_content'] ) ) {
			$written = false !== file_put_contents( $filename . '.gz', gzencode( (string) $data['gzip_content'] ) );
		}

		return $written
			? array(
				'created' => true,
				'file'    => $filename,
			)
			: new WP_Error( 'write_failed', 'Could not create cache file.', array( 'status' => 500 ) );
	}

	$directory = WP_CONTENT_DIR . '/cache/wp-rocket/' . $host . trailingslashit( $path );
	if ( '' !== $args ) {
		$directory .= '#' . $args . '/';
	}

	if ( ! wp_mkdir_p( $directory ) ) {
		return new WP_Error( 'mkdir_failed', 'Could not create cache directory.', array( 'status' => 500 ) );
	}

	$filename = 'index';
	if ( ! empty( $data['mobile'] ) ) {
		$filename .= '-mobile';
	}
	if ( ! empty( $data['https'] ) ) {
		$filename .= '-https';
	}
	$filename .= '.html';

	if ( false === file_put_contents( $directory . $filename, $content ) ) {
		return new WP_Error( 'write_failed', 'Could not create cache file.', array( 'status' => 500 ) );
	}

	if ( isset( $data['gzip_content'] ) && false === file_put_contents( $directory . $filename . '_gzip', gzencode( (string) $data['gzip_content'] ) ) ) {
		return new WP_Error( 'write_failed', 'Could not create pre-compressed cache file.', array( 'status' => 500 ) );
	}

	if ( ! empty( $data['mobile_marker'] ) ) {
		file_put_contents( $directory . '.mobile-active', '' );
	}

	return array(
		'created' => true,
		'file'    => $directory . $filename,
	);
}

/**
 * Create or delete the http-level toggle that turns Brotli on in the Nginx container.
 *
 * @param WP_REST_Request $request Request.
 * @return array|WP_Error
 */
function getpagespeed_cache_configuration_test_toggle_brotli( WP_REST_Request $request ) {
	$data = $request->get_json_params();
	$file = WP_CONTENT_DIR . '/uploads/getpagespeed-cache-configuration/e2e-brotli.http';

	if ( ! empty( $data['enabled'] ) ) {
		if ( false === file_put_contents( $file, "brotli on;\n" ) ) {
			return new WP_Error( 'write_failed', 'Could not create the Brotli toggle.', array( 'status' => 500 ) );
		}
	} elseif ( file_exists( $file ) && ! unlink( $file ) ) {
		return new WP_Error( 'delete_failed', 'Could not delete the Brotli toggle.', array( 'status' => 500 ) );
	}

	return array( 'updated' => true );
}

/**
 * Create a static asset inside wp-content.
 *
 * @param WP_REST_Request $request Request.
 * @return array|WP_Error
 */
function getpagespeed_cache_configuration_test_create_asset( WP_REST_Request $request ) {
	$data    = $request->get_json_params();
	$path    = isset( $data['path'] ) ? (string) $data['path'] : '';
	$content = isset( $data['content'] ) ? (string) $data['content'] : '';

	if ( ! preg_match( '~^/[A-Za-z0-9/_.-]+$~D', $path ) || false !== strpos( $path, '..' ) ) {
		return new WP_Error( 'invalid_path', 'Invalid asset path.', array( 'status' => 400 ) );
	}

	$filename = WP_CONTENT_DIR . $path;
	if ( ! wp_mkdir_p( dirname( $filename ) ) || false === file_put_contents( $filename, $content ) ) {
		return new WP_Error( 'write_failed', 'Could not create asset.', array( 'status' => 500 ) );
	}

	return array( 'created' => true );
}
