<?php

/**
 * Load services definition file.
 */
$settings['container_yamls'][] = __DIR__ . '/services.yml';

/**
 * Include the Pantheon-specific settings file.
 *
 * n.b. The settings.pantheon.php file makes some changes
 *      that affect all envrionments that this site
 *      exists in.  Always include this file, even in
 *      a local development environment, to ensure that
 *      the site settings remain consistent.
 */
include __DIR__ . "/settings.pantheon.php";

/**
 * Place the config directory outside of the Drupal root.
 */

$settings['config_sync_directory'] = dirname(DRUPAL_ROOT) . '/config';

/**
 * Environment-driven settings (Kubernetes ConfigMap / Secret, Docker, CI).
 *
 * Every value falls back to a default that matches the local DDEV database,
 * so nothing changes for DDEV. settings.local.php (included below) still
 * wins locally.
 *
 * Variables:
 *   DB_DRIVER, DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD, DB_PREFIX
 *   DRUPAL_HASH_SALT               random string, required in production
 *   DRUPAL_TRUSTED_HOST_PATTERNS   comma-separated regexes, e.g. ^www\.example\.com$
 *   DRUPAL_FILE_PRIVATE_PATH       defaults to sites/default/files/private
 *   DRUPAL_FILE_TEMP_PATH          defaults to /tmp
 *   DRUPAL_REVERSE_PROXY           "true" behind an ingress / load balancer
 *   DRUPAL_REVERSE_PROXY_ADDRESSES comma-separated proxy IPs or CIDRs
 */
$env = static function (string $name, $default = NULL) {
  $value = getenv($name);
  return ($value === FALSE || $value === '') ? $default : $value;
};
$env_list = static function (string $name) use ($env): array {
  return array_values(array_filter(array_map('trim', explode(',', (string) $env($name, '')))));
};

$databases['default']['default'] = [
  'driver' => $env('DB_DRIVER', 'mysql'),
  'host' => $env('DB_HOST', 'db'),
  'port' => (int) $env('DB_PORT', 3306),
  'database' => $env('DB_NAME', 'db'),
  'username' => $env('DB_USER', 'db'),
  'password' => $env('DB_PASSWORD', 'db'),
  'prefix' => $env('DB_PREFIX', ''),
];

if ($hash_salt = $env('DRUPAL_HASH_SALT')) {
  $settings['hash_salt'] = $hash_salt;
}
if ($trusted_hosts = $env_list('DRUPAL_TRUSTED_HOST_PATTERNS')) {
  $settings['trusted_host_patterns'] = $trusted_hosts;
}
$settings['file_private_path'] = $env('DRUPAL_FILE_PRIVATE_PATH', 'sites/default/files/private');
$settings['file_temp_path'] = $env('DRUPAL_FILE_TEMP_PATH', '/tmp');
if (filter_var($env('DRUPAL_REVERSE_PROXY', 'false'), FILTER_VALIDATE_BOOLEAN)) {
  $settings['reverse_proxy'] = TRUE;
  $settings['reverse_proxy_addresses'] = $env_list('DRUPAL_REVERSE_PROXY_ADDRESSES');
  $settings['reverse_proxy_trusted_headers'] = \Symfony\Component\HttpFoundation\Request::HEADER_X_FORWARDED_FOR
    | \Symfony\Component\HttpFoundation\Request::HEADER_X_FORWARDED_HOST
    | \Symfony\Component\HttpFoundation\Request::HEADER_X_FORWARDED_PORT
    | \Symfony\Component\HttpFoundation\Request::HEADER_X_FORWARDED_PROTO;
}
unset($env, $env_list, $hash_salt, $trusted_hosts);

/**
 * If there is a local settings file, then include it
 */
$local_settings = __DIR__ . "/settings.local.php";
if (file_exists($local_settings)) {
  include $local_settings;
}

/**
 * Always install the 'standard' profile to stop the installer from
 * modifying settings.php.
 */
$settings['install_profile'] = 'standard';
