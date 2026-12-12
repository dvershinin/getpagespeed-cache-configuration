#!/bin/sh
# Static analysis of the generated configuration with Gixy. The generated file
# is a server-level include, so it is wrapped in a minimal nginx.conf.
set -eu

pip install --quiet --disable-pip-version-check --root-user-action=ignore 'gixy-ng>=0.2.68'

mkdir -p /tmp/gixy
cat >/tmp/gixy/nginx.conf <<'CONF'
events {}
http {
    server {
        listen 80;
        server_tokens off;
        root /var/www/html;
        include /var/www/html/wp-content/uploads/getpagespeed-cache-configuration/default.conf;
    }
}
CONF

# Skipped checks are false positives on this file:
# - http_splitting: $rocket_url is built from $request_uri, $args and $http_host, which
#   cannot hold CR or LF, and it only feeds an internal "rewrite ... last".
# - add_header_redefinition: the probe location drops the debug headers on purpose.
gixy --skips http_splitting,add_header_redefinition /tmp/gixy/nginx.conf
