<?php
/**
 * Cache Enabler integration.
 *
 * @package GetPageSpeedCacheConfiguration
 */

namespace GetPageSpeedCacheConfiguration\Integrations;

use GetPageSpeedCacheConfiguration\Integration;
use GetPageSpeedCacheConfiguration\Nginx_Syntax;
use GetPageSpeedCacheConfiguration\Settings_Reader;

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

/** Mirror Cache Enabler's disk keys and request exclusions. */
final class Cache_Enabler implements Integration {

	/** @var Settings_Reader */
	private $reader;

	public function __construct( Settings_Reader $reader ) {
		$this->reader = $reader;
	}

	public function get_id() {
		return 'cache-enabler';
	}

	public function get_label() {
		return 'Cache Enabler';
	}

	public function is_active() {
		// Older releases only define the short CE_* constants.
		return defined( 'CACHE_ENABLER_VERSION' ) || defined( 'CACHE_ENABLER_FILE' ) || defined( 'CE_FILE' );
	}

	public function get_template_file() {
		return GETPAGESPEED_CACHE_CONFIGURATION_PLUGIN_DIR . 'templates/cache-enabler.conf';
	}

	public function get_status_header() {
		return 'X-GetPageSpeed-Cache';
	}

	public function get_regenerate_hooks() {
		return array( 'add_option_cache_enabler', 'update_option_cache_enabler', 'delete_option_cache_enabler', 'update_option_permalink_structure' );
	}

	private function version() {
		return defined( 'CACHE_ENABLER_VERSION' ) ? (string) CACHE_ENABLER_VERSION : ( defined( 'CE_VERSION' ) ? (string) CE_VERSION : '' );
	}

	public function get_change_token() {
		return md5( wp_json_encode( array( $this->version(), $this->get_template_values() ) ) );
	}

	/**
	 * Accept ordinary delimited PCREs with optional case folding. Keep the
	 * original matching scope and reject Nginx escapes that change the PCRE.
	 */
	private function pattern( $value ) {
		if ( ! is_string( $value ) || ! preg_match( '~^([/#%!@\\~])(.+)\1(i?)$~D', $value, $matches ) ) {
			return null;
		}
		$body = str_replace( '\\' . $matches[1], $matches[1], $matches[2] );
		if ( false === @preg_match( $value, '' ) || preg_match( '/\\\\[nrt\\\\]|\(\?P?</', $body ) || ! Nginx_Syntax::regex_fragments( array( $body ) ) ) {
			return null;
		}
		return array( 'i' === $matches[3] ? '~*' : '~', $body );
	}

	/** A failure to translate an exclusion must never silently drop it. */
	public function get_notices() {
		$settings = get_option( 'cache_enabler' );
		if ( ! preg_match( '/^\d+\.\d+\.\d+$/D', $this->version() ) || version_compare( $this->version(), '1.8.17', '<' ) ) {
			return array( __( 'Cache Enabler 1.8.17 or later is required. Update Cache Enabler and reload Nginx. Until then, the generated rules leave page requests to PHP.', 'getpagespeed-cache-configuration' ) );
		}
		if ( ! is_array( $settings ) || ! isset( $settings['compress_cache'], $settings['mobile_cache'], $settings['convert_image_urls_to_webp'], $settings['cache_expires'] )
			|| ( defined( 'CACHE_ENABLER_CACHE_DIR' ) && WP_CONTENT_DIR . '/cache/cache-enabler' !== CACHE_ENABLER_CACHE_DIR ) ) {
			return array( __( 'Cache Enabler settings or its cache directory could not be verified. PHP will handle page requests.', 'getpagespeed-cache-configuration' ) );
		}
		$notices = array();
		if ( ! empty( $settings['cache_expires'] ) && ( ! isset( $settings['cache_expiry_time'] ) || 0 !== (int) $settings['cache_expiry_time'] ) ) {
			$notices[] = __( 'Cache Enabler checks file age in PHP. While cache expiry is enabled, PHP will handle page requests.', 'getpagespeed-cache-configuration' );
		}
		if ( ! empty( $settings['excluded_post_ids'] ) || has_filter( 'cache_enabler_bypass_cache' ) || has_filter( 'bypass_cache' ) ) {
			$notices[] = __( 'Cache Enabler post exclusions or custom bypass filters require WordPress. PHP will handle page requests.', 'getpagespeed-cache-configuration' );
		}
		foreach ( array( 'excluded_page_paths', 'excluded_query_strings', 'excluded_cookies' ) as $key ) {
			if ( empty( $settings[ $key ] ) ) {
				continue;
			}
			$pattern = $this->pattern( $settings[ $key ] );
			// PHP checks individual cookie names. Only prefix and exact-name
			// patterns can be safely lifted to the complete Cookie header.
			if ( null === $pattern || ( 'excluded_cookies' === $key && ! preg_match( '/^\^[a-zA-Z0-9_-]+\$?$/D', $pattern[1] ) ) ) {
				$notices[] = __( 'A Cache Enabler exclusion cannot be translated safely to Nginx. PHP will handle page requests.', 'getpagespeed-cache-configuration' );
				break;
			}
		}
		return $notices;
	}

	private function exclusions( $settings ) {
		if ( $this->get_notices() ) {
			return 'set $gpscc_bypass "Cache Enabler requires PHP";';
		}

		$rules = array();
		if ( ! empty( $settings['excluded_page_paths'] ) ) {
			list( $operator, $pattern ) = $this->pattern( $settings['excluded_page_paths'] );
			$rules[] = 'if ($gpscc_path ' . $operator . ' "' . $pattern . '") { set $gpscc_bypass "Page path"; }';
		}
		if ( ! empty( $settings['excluded_query_strings'] ) ) {
			list( $operator, $pattern ) = $this->pattern( $settings['excluded_query_strings'] );
			$rules[] = 'if ($args ' . $operator . ' "' . $pattern . '") { set $gpscc_bypass "Query string"; }';
		} else {
			// Require every key to be a tracking parameter, including mixed queries.
			$tracking = 'fbclid|ref|mc_(cid|eid)|utm_(source|medium|campaign|term|content|expid)|gclid|fb_(action_ids|action_types|source)|age-verified|usqp|cn-reloaded|_ga|_ke';
			$rules[]  = 'if ($args ~ "(?:^|&)(?!(?:' . $tracking . ')(?:=|&|$))[^&]") { set $gpscc_bypass "Query string"; }';
		}
		if ( ! empty( $settings['excluded_cookies'] ) ) {
			list( $operator, $pattern ) = $this->pattern( $settings['excluded_cookies'] );
			$name    = str_replace( '$', '=', substr( $pattern, 1 ) );
			$rules[] = 'if ($http_cookie ' . $operator . ' "(?:^|;)\s*' . $name . '") { set $gpscc_bypass "Cookie"; }';
		}
		return implode( "\n", $rules );
	}

	public function get_template_values() {
		$settings = (array) get_option( 'cache_enabler', array() );
		$uri      = $this->reader->get_wp_content_folder() . '/cache/cache-enabler';
		$slash    = isset( $settings['use_trailing_slashes'] ) ? $settings['use_trailing_slashes'] : '/' === substr( (string) get_option( 'permalink_structure' ), -1 );
		$vary     = array( 'Accept-Encoding', 'Cookie', 'Accept' );
		if ( ! empty( $settings['mobile_cache'] ) ) {
			$vary[] = 'User-Agent';
		}
		$charset = (string) get_option( 'blog_charset', 'UTF-8' );
		return array(
			'cache_uri'          => $uri,
			'cache_uri_regex'    => preg_quote( $uri ),
			'charset'            => preg_match( '/^[A-Za-z0-9._-]+$/D', $charset ) ? $charset : 'UTF-8',
			'html_cache_control' => $this->reader->get_html_cache_control( 'no-cache' ),
			'html_vary'          => implode( ', ', $vary ),
			'compress'           => empty( $settings['compress_cache'] ) ? '0' : '1',
			'mobile'             => empty( $settings['mobile_cache'] ) ? '' : '-mobile',
			'webp'               => empty( $settings['convert_image_urls_to_webp'] ) ? '' : '-webp',
			'wrong_slash'        => $slash ? '/[^./]+$' : '/[^./]+/$',
			'exclusions'         => $this->exclusions( $settings ),
		);
	}
}
