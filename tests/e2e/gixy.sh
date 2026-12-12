#!/bin/sh
# Static analysis of the generated configuration with Gixy. The generated file
# is a server-level include, so it is wrapped in a minimal nginx.conf.
set -eu

pip install --quiet --disable-pip-version-check --root-user-action=ignore 'gixy-ng>=0.2.70'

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

# Skipped check: add_header_redefinition, because the probe location drops the
# debug headers on purpose.
gixy --skips add_header_redefinition /tmp/gixy/nginx.conf
