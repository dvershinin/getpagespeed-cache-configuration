#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
compose_project="getpagespeed-cache-configuration-e2e-$$"
test_port=${TEST_PORT:-8090}
base_url="http://127.0.0.1:${test_port}"
api_url="${base_url}/wp-json/getpagespeed-cache-configuration-test/v1"
headers_file=$(mktemp /tmp/getpagespeed-cache-configuration-headers.XXXXXX)
body_file=$(mktemp /tmp/getpagespeed-cache-configuration-body.XXXXXX)

compose() {
    TEST_PORT="$test_port" docker compose --project-name "$compose_project" --file "$script_dir/docker-compose.yml" "$@"
}

cleanup() {
    compose down --volumes >/dev/null 2>&1 || true
    rm -f "$headers_file" "$body_file"
}
trap cleanup EXIT INT TERM

fail() {
    echo "FAIL: $1" >&2
    # Show the last exchange: without it a CI failure cannot be diagnosed.
    echo '--- last response headers ---' >&2
    cat "$headers_file" >&2 || true
    echo '--- last response body (first 20 lines) ---' >&2
    head -n 20 "$body_file" >&2 || true
    exit 1
}

post_json() {
    endpoint=$1
    payload=$2
    curl --fail --silent --show-error \
        --header 'Host: nginx' \
        --header 'Accept: application/json' \
        --header 'Content-Type: application/json' \
        --request POST \
        --data "$payload" \
        --output "$body_file" \
        "${api_url}/${endpoint}"
    grep -Eq '"(created|updated)":true' "$body_file" || fail "Test API ${endpoint} did not confirm the requested change"
}

request() {
    curl --silent --show-error \
        --dump-header "$headers_file" \
        --output "$body_file" \
        --header 'Host: nginx' \
        "$@"
}

assert_header() {
    name=$1
    value=$2
    grep -Eiq "^${name}: ${value}([[:space:]]|$)" "$headers_file" || fail "Expected ${name}: ${value}"
}

# The Nginx container reloads when the generated file changes. Wait until the
# probe answers with the token the test API just reported for the file on disk.
wait_for_reload() {
    token=$(sed -n 's/.*"token":"\([^"]*\)".*/\1/p' "$body_file")
    [ -n "$token" ] || fail 'Test API did not report the generated probe token'
    attempt=0
    while [ "$attempt" -lt 20 ]; do
        request "${base_url}/getpagespeed-cache-configuration-probe"
        if grep -Fxq "$token" "$body_file"; then
            return 0
        fi
        attempt=$((attempt + 1))
        sleep 1
    done
    fail "Nginx did not load the regenerated configuration (${token})"
}

assert_body() {
    expected=$1
    grep -Fq "$expected" "$body_file" || fail "Expected body to contain: ${expected}"
}

assert_no_header() {
    name=$1
    message=$2
    if grep -Eiq "^${name}:" "$headers_file"; then
        fail "$message"
    fi
}

# Poll until a request to /brotli-page/ accepting only Brotli does (or does
# not) come back Brotli-encoded; the Nginx container reloads asynchronously.
wait_for_brotli() {
    expected=$1
    attempt=0
    while [ "$attempt" -lt 20 ]; do
        request --header 'Accept: text/html' --header 'Accept-Encoding: br' "${base_url}/brotli-page/"
        if grep -Eiq '^Content-Encoding: br([[:space:]]|$)' "$headers_file"; then
            [ "$expected" = on ] && return 0
        else
            [ "$expected" = off ] && return 0
        fi
        attempt=$((attempt + 1))
        sleep 1
    done
    fail "Nginx did not switch Brotli ${expected}"
}

compose up --detach mysql wordpress
compose run --rm setup
compose up --detach --build --wait nginx

post_json cache '{"path":"/cached-page/","content":"DESKTOP_CACHE_MARKER"}'
request "${base_url}/cached-page/"
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_body DESKTOP_CACHE_MARKER
echo 'PASS desktop cache hit'

post_json cache '{"path":"/tracked/","content":"TRACKING_CACHE_MARKER"}'
request "${base_url}/tracked/?utm_source=e2e"
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_body TRACKING_CACHE_MARKER
echo 'PASS tracking query is ignored'

request "${base_url}/cached-page/?unknown=1"
assert_header X-Rocket-Nginx-Serving-Static BYPASS
echo 'PASS unknown query bypasses cache'

request --header 'Cookie: wordpress_logged_in_test=1' "${base_url}/cached-page/"
assert_header X-Rocket-Nginx-Serving-Static BYPASS
echo 'PASS authenticated cookie bypasses cache'

post_json settings '{"cache_mobile":1,"do_caching_mobile_files":1,"cache_query_strings":["amp"]}'
post_json cache '{"path":"/amp-page/","args":"amp=1","content":"AMP_MOBILE_CACHE_MARKER","mobile":true,"mobile_marker":true}'

attempt=0
while [ "$attempt" -lt 20 ]; do
    request --header 'User-Agent: Mozilla/5.0 (iPhone; Mobile)' "${base_url}/amp-page/?amp=1"
    if grep -Eiq '^X-Rocket-Nginx-Serving-Static: HIT' "$headers_file"; then
        break
    fi
    attempt=$((attempt + 1))
    sleep 1
done
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_header X-Rocket-Nginx-Device mobile
assert_body AMP_MOBILE_CACHE_MARKER
grep -Fq 'index-mobile.html' "$headers_file" || fail 'Expected mobile cache filename in diagnostic header.'
echo 'PASS issue 232 query-string mobile cache regression'

post_json settings '{"cache_mobile":1,"do_caching_mobile_files":1,"cache_query_strings":["amp","a"]}'
post_json cache '{"path":"/query-page/","args":"a=1&b=2","content":"QUERY_CACHE_MARKER"}'

attempt=0
while [ "$attempt" -lt 20 ]; do
    request "${base_url}/query-page/?a=1&b=2"
    if grep -Eiq '^X-Rocket-Nginx-Serving-Static: HIT' "$headers_file"; then
        break
    fi
    attempt=$((attempt + 1))
    sleep 1
done
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_body QUERY_CACHE_MARKER

request "${base_url}/query-page/?a=1&b=2&utm_source=x"
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_body QUERY_CACHE_MARKER
echo 'PASS tracking parameter in third position is stripped'

request "${base_url}/query-page/?utm_source=x&a=1&utm_medium=y&b=2"
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_body QUERY_CACHE_MARKER
echo 'PASS two tracking parameters are stripped'

request "${base_url}/cached-page/?xutm_source=1"
assert_header X-Rocket-Nginx-Serving-Static BYPASS
echo 'PASS a parameter that only ends in a tracked name is kept'

compose run --rm gixy || fail 'Gixy reported findings in the generated WP Rocket configuration'
echo 'PASS Gixy finds nothing in the generated WP Rocket configuration'

post_json asset '{"path":"/uploads/e2e.css","content":"body{color:#123}"}'
request "${base_url}/wp-content/uploads/e2e.css"
assert_header Cache-Control 'max-age=7776000'
assert_body 'body{color:#123}'
echo 'PASS Nginx serves static assets directly'

request "${base_url}/wp-content/uploads/getpagespeed-cache-configuration/default.conf"
grep -Eq '^HTTP/[0-9.]+ 403' "$headers_file" || fail 'Generated configuration must return HTTP 403.'
echo 'PASS generated configuration is not web-accessible'

post_json cache '{"path":"/brotli-page/","content":"BROTLI_PLAIN_MARKER padded so that the page is comfortably longer than twenty bytes","gzip_content":"BROTLI_GZIP_MARKER"}'
echo 'PASS pre-compressed WP Rocket cache file is created'

request --header 'Accept-Encoding: gzip, br' "${base_url}/brotli-page/"
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_no_header Content-Encoding 'Before the Brotli check the plain file must be served without Content-Encoding.'
assert_body BROTLI_PLAIN_MARKER
echo 'PASS unknown Brotli status keeps serving the plain file to gzip and br clients'

post_json check '{}'
grep -Fq '"brotli":"inactive"' "$body_file" || fail "Brotli check must report inactive, got: $(cat "$body_file")"
grep -Fq '"brotli_changed":true' "$body_file" || fail "Brotli check must regenerate the configuration, got: $(cat "$body_file")"
wait_for_reload
echo 'PASS Brotli check detects that Nginx does not compress with Brotli'

request --header 'Accept-Encoding: gzip, br' "${base_url}/brotli-page/"
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_header Content-Encoding gzip
gzip --decompress --stdout <"$body_file" | grep -Fq BROTLI_GZIP_MARKER || fail 'Expected the gzip file content for a gzip, br client without Brotli.'
request --header 'Accept-Encoding: identity' "${base_url}/brotli-page/"
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_no_header Content-Encoding 'A client that accepts no compression must receive the plain file.'
assert_body BROTLI_PLAIN_MARKER
echo 'PASS inactive Brotli serves the pre-compressed file only to gzip clients'

post_json check '{}'
grep -Fq '"status":"active"' "$body_file" || fail "Include check must report active, got: $(cat "$body_file")"
grep -Fq '"brotli_changed":false' "$body_file" || fail "A repeated Brotli check must not regenerate, got: $(cat "$body_file")"
echo 'PASS include check confirms Nginx loaded the WP Rocket configuration'

post_json brotli '{"enabled":true}'
wait_for_brotli on
request --header 'Accept-Encoding: gzip, br' "${base_url}/brotli-page/"
assert_header Content-Encoding gzip
echo 'PASS enabling Brotli in Nginx alone does not change the stored status'

post_json check '{}'
grep -Fq '"brotli":"active"' "$body_file" || fail "Brotli check must report active, got: $(cat "$body_file")"
grep -Fq '"brotli_changed":true' "$body_file" || fail "Brotli check must regenerate the configuration, got: $(cat "$body_file")"
wait_for_reload
request --header 'Accept-Encoding: gzip, br' "${base_url}/brotli-page/"
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_header Content-Encoding br
echo 'PASS active Brotli lets Nginx compress the plain file for br clients'

post_json brotli '{"enabled":false}'
wait_for_brotli off
post_json check '{}'
grep -Fq '"brotli":"inactive"' "$body_file" || fail "Brotli check must report inactive again, got: $(cat "$body_file")"
grep -Fq '"brotli_changed":true' "$body_file" || fail "Brotli check must regenerate the configuration, got: $(cat "$body_file")"
wait_for_reload
echo 'PASS Brotli check follows Nginx turning Brotli off again'

# Switch to WP Super Cache: its settings live in wp-cache-config.php, not in an option.
post_json wp-super-cache '{"cache_compression":0}'
wait_for_reload
post_json cache '{"layout":"supercache","path":"/wpsc-page/","content":"WPSC_PLAIN_MARKER"}'
request "${base_url}/wpsc-page/"
assert_header X-GetPageSpeed-Cache HIT
assert_header Cache-Control 'max-age=3, must-revalidate'
assert_header Content-Type 'text/html; charset=UTF-8'
assert_body WPSC_PLAIN_MARKER
grep -Fq 'supercache/nginx/wpsc-page/index.html' "$headers_file" || fail 'Expected the supercache filename in the diagnostic header.'
echo 'PASS WP Super Cache hit'

post_json cache '{"layout":"supercache","path":"/wpsc-page/","content":"WPSC_HTTPS_MARKER","https":true}'
request --header 'X-Forwarded-Proto: https' "${base_url}/wpsc-page/"
assert_header X-GetPageSpeed-Cache HIT
assert_body WPSC_HTTPS_MARKER
echo 'PASS WP Super Cache serves the HTTPS variant'

request --header 'Cookie: wordpress_logged_in_test=1' "${base_url}/wpsc-page/"
assert_header X-GetPageSpeed-Cache BYPASS
request --header 'Cookie: comment_author_abc=me' "${base_url}/wpsc-page/"
assert_header X-GetPageSpeed-Cache BYPASS
echo 'PASS WP Super Cache cookies bypass cache'

request "${base_url}/wpsc-page/?unknown=1"
assert_header X-GetPageSpeed-Cache BYPASS
request --request POST "${base_url}/wpsc-page/"
assert_header X-GetPageSpeed-Cache BYPASS
echo 'PASS WP Super Cache query strings and POST bypass cache'

request "${base_url}/wpsc-page"
assert_header X-GetPageSpeed-Cache BYPASS
request --path-as-is "${base_url}/wpsc-page/x/../"
assert_header X-GetPageSpeed-Cache BYPASS
echo 'PASS WP Super Cache missing trailing slash and dot segments reach PHP'

request "${base_url}/wp-content/cache/supercache/nginx/wpsc-page/index.html"
grep -Eq '^HTTP/[0-9.]+ 404' "$headers_file" || fail 'Cache files must not be directly requestable.'
echo 'PASS WP Super Cache files are internal'

request "${base_url}/missing-page/"
assert_header X-GetPageSpeed-Cache MISS
echo 'PASS WP Super Cache miss reaches PHP'

post_json wp-super-cache '{"cache_compression":1,"wp_cache_mobile_enabled":1}'
wait_for_reload
post_json cache '{"layout":"supercache","path":"/wpsc-gzip/","content":"WPSC_PLAIN_MARKER","gzip_content":"WPSC_GZIP_MARKER"}'
request --compressed "${base_url}/wpsc-gzip/"
assert_header X-GetPageSpeed-Cache HIT
assert_header Content-Encoding gzip
assert_header Content-Type 'text/html; charset=UTF-8'
assert_body WPSC_GZIP_MARKER
# Explicit header: some curl builds advertise gzip by default.
request --header 'Accept-Encoding: identity' "${base_url}/wpsc-gzip/"
assert_header X-GetPageSpeed-Cache HIT
assert_body WPSC_PLAIN_MARKER
grep -Eiq '^Content-Encoding:' "$headers_file" && fail 'A client that does not accept gzip must receive the plain file.'
echo 'PASS WP Super Cache serves the pre-compressed file only to gzip clients'

request --header 'User-Agent: Mozilla/5.0 (iPhone; Mobile)' "${base_url}/wpsc-gzip/"
assert_header X-GetPageSpeed-Cache BYPASS
echo 'PASS WP Super Cache mobile support sends mobile browsers to PHP'

post_json asset '{"path":"/uploads/e2e-wpsc.css","content":"body{color:#456}"}'
request "${base_url}/wp-content/uploads/e2e-wpsc.css"
assert_header Cache-Control 'max-age=7776000'
echo 'PASS static assets keep their rules under WP Super Cache'

post_json check '{}'
grep -Fq '"status":"active"' "$body_file" || fail "Include check must report active, got: $(cat "$body_file")"
echo 'PASS include check confirms Nginx loaded the WP Super Cache configuration'

# Activate Cache Enabler only on the next PHP request, after removing WPSC's
# drop-in settings. No external cache plugin is installed by these fixtures.
post_json integration '{"name":"cache-enabler"}'
post_json cache-enabler '{"use_trailing_slashes":1,"compress_cache":1,"mobile_cache":1,"convert_image_urls_to_webp":1}'
wait_for_reload
compose run --rm gixy || fail 'Gixy reported findings in the Cache Enabler configuration'
echo 'PASS Gixy finds nothing in the generated Cache Enabler configuration'

ce_request() {
    request --header "Accept: text/html" "$@"
}

assert_ce_vary() {
    for vary in Accept-Encoding Accept User-Agent; do
        grep -Ei '^Vary:' "$headers_file" | grep -Eiq "(^|[ ,])${vary}([ ,]|$(printf '\r')?$)" || fail "Expected Vary to include ${vary}"
    done
}

post_json cache '{"layout":"cache-enabler","path":"/brotli-page/","content":"CE_BROTLI_PROBE_MARKER padded plain HTML fixture for dynamic Brotli toggle verification"}'

# Each content representation has a distinguishable decoded body. A double
# compression bug cannot pass these checks by merely setting the right header.
post_json cache '{"layout":"cache-enabler","path":"/ce-page/","content":"CE_PLAIN_MARKER","gzip_content":"CE_GZIP_MARKER","brotli":true}'
post_json cache '{"layout":"cache-enabler","path":"/ce-page/","https":true,"content":"CE_HTTPS_PLAIN_MARKER","gzip_content":"CE_HTTPS_GZIP_MARKER","brotli":true}'
post_json cache '{"layout":"cache-enabler","path":"/ce-page/","https":true,"mobile":true,"webp":true,"content":"CE_MOBILE_WEBP_MARKER"}'

for brotli_mode in off on; do
    if [ "$brotli_mode" = on ]; then
        post_json brotli '{"enabled":true}'
    else
        post_json brotli '{"enabled":false}'
    fi
    wait_for_brotli "$brotli_mode"
    post_json check '{}'
    wait_for_reload

    ce_request --compressed --header 'Accept-Encoding: gzip, br' --header 'X-Forwarded-Proto: https' "${base_url}/ce-page/"
    assert_header X-GetPageSpeed-Cache HIT
    assert_header Content-Encoding br
    assert_ce_vary
    grep -Fxq 'CE_BROTLI_MARKER padded cache fixture for decoded response verification' "$body_file" || fail 'Expected once-decoded Brotli fixture body'
    [ "$(grep -Eic '^Content-Encoding:' "$headers_file")" -eq 1 ] || fail 'Expected one Content-Encoding header'
    ce_request --header 'Accept-Encoding: gzip, br' --header 'X-Forwarded-Proto: https' "${base_url}/ce-page/"
    assert_header Content-Type 'text/html; charset=UTF-8'
    [ "$(base64 < "$body_file" | tr -d '\r\n')" = 'H0YA8MXaOa2mFf0gpD77J/fKRKLABhxpgJRJQAPwaYjOmdeTOC41BcmWI7HZDVB46Zj/vqNjQPsSLCYC' ] || fail 'Nginx changed precompressed Brotli bytes'

    ce_request --compressed --header 'Accept-Encoding: gzip' "${base_url}/ce-page/"
    assert_header X-GetPageSpeed-Cache HIT
    assert_header Content-Encoding gzip
    grep -Fxq CE_GZIP_MARKER "$body_file" || fail 'Expected once-decoded HTTP gzip fixture body'

    ce_request --header 'Accept-Encoding: identity' "${base_url}/ce-page/"
    assert_header X-GetPageSpeed-Cache HIT
    assert_no_header Content-Encoding 'Identity must serve the plain Cache Enabler file'
    assert_body CE_PLAIN_MARKER
    echo "PASS Cache Enabler br, HTTP gzip and plain with Nginx Brotli ${brotli_mode}"
done

# Turn dynamic compression off for negative negotiation checks.
post_json brotli '{"enabled":false}'
wait_for_brotli off
post_json check '{}'
wait_for_reload

ce_request --header 'Accept-Encoding: br;q=0, gzip;q=0' "${base_url}/ce-page/"
assert_header X-GetPageSpeed-Cache HIT
assert_no_header Content-Encoding 'q=0 must exclude both compressed encodings'
assert_body CE_PLAIN_MARKER
ce_request --compressed --header 'Accept-Encoding: br;q=0, gzip' "${base_url}/ce-page/"
assert_header Content-Encoding gzip
assert_body CE_GZIP_MARKER
ce_request --compressed --header 'Accept-Encoding: gzip;q=1' "${base_url}/ce-page/"
assert_header X-GetPageSpeed-Cache HIT
assert_header Content-Encoding gzip
assert_body CE_GZIP_MARKER
for encoding in 'gzip;q=0.8' 'br;q=0.5, gzip' 'identity;q=0' 'gzip, *; q=0'; do
    ce_request --header "Accept-Encoding: $encoding" "${base_url}/ce-page/"
    assert_header X-GetPageSpeed-Cache BYPASS
done
echo 'PASS Cache Enabler excludes q=0 and sends weighted negotiation to PHP'

request --header "Accept: text/html, image/webp" --header 'Accept-Encoding: identity' --header 'X-Forwarded-Proto: https' --header 'User-Agent: Mozilla/5.0 (iPhone; Mobile)' "${base_url}/ce-page/"
assert_header X-GetPageSpeed-Cache HIT
assert_body CE_MOBILE_WEBP_MARKER
ce_request --header 'User-Agent: Mozilla/5.0 (iPhone; Mobile)' "${base_url}/ce-page/"
assert_header X-GetPageSpeed-Cache MISS
ce_request "${base_url}/ce-missing/"
assert_header X-GetPageSpeed-Cache MISS

post_json cache '{"layout":"cache-enabler","path":"/ce-gzip-only/","omit_plain":true,"gzip_content":"CE_ONLY_GZIP"}'
ce_request --compressed --header 'Accept-Encoding: br, gzip' "${base_url}/ce-gzip-only/"
assert_header X-GetPageSpeed-Cache HIT
assert_header Content-Encoding gzip
assert_body CE_ONLY_GZIP
ce_request --header 'Accept-Encoding: br' "${base_url}/ce-gzip-only/"
assert_header X-GetPageSpeed-Cache MISS
post_json cache '{"layout":"cache-enabler","path":"/ce-plain-only/","content":"CE_ONLY_PLAIN"}'
ce_request --header 'Accept-Encoding: br, gzip' "${base_url}/ce-plain-only/"
assert_header X-GetPageSpeed-Cache HIT
assert_no_header Content-Encoding 'Missing compressed variants must fall back to the plain file'
assert_body CE_ONLY_PLAIN
echo 'PASS Cache Enabler variant selection and missing-file fallbacks'

for cookie in 'wordpress_logged_in_test=1' 'comment_author_abc=me'; do
    ce_request --header "Cookie: $cookie" "${base_url}/ce-page/"
    assert_header X-GetPageSpeed-Cache BYPASS
done
ce_request "${base_url}/ce-page/?unknown=1"
assert_header X-GetPageSpeed-Cache BYPASS
ce_request --request POST "${base_url}/ce-page/"
assert_header X-GetPageSpeed-Cache BYPASS
ce_request "${base_url}/ce-page"
assert_header X-GetPageSpeed-Cache BYPASS
ce_request --path-as-is "${base_url}/ce-page/x/../"
assert_header X-GetPageSpeed-Cache BYPASS

echo 'PASS Cache Enabler cookies, queries, method and unsafe paths bypass'
post_json cache-enabler '{"use_trailing_slashes":1,"excluded_page_paths":"#^/ce-page/#i","excluded_cookies":"/^session_/","excluded_query_strings":"/(^|&)secret=/"}'
wait_for_reload
ce_request "${base_url}/ce-page/"
assert_header X-GetPageSpeed-Cache BYPASS
ce_request --header 'Cookie: session_private=1' "${base_url}/ce-plain-only/"
assert_header X-GetPageSpeed-Cache BYPASS
ce_request "${base_url}/ce-plain-only/?secret=1"
assert_header X-GetPageSpeed-Cache BYPASS
ce_request --header 'Accept-Encoding: identity' "${base_url}/ce-plain-only/"
assert_header X-GetPageSpeed-Cache HIT
assert_body CE_ONLY_PLAIN
echo 'PASS Cache Enabler configured exclusions bypass and unrelated pages still hit'

post_json cache-enabler '{"use_trailing_slashes":1,"cache_expires":1,"cache_expiry_time":1}'
wait_for_reload
ce_request "${base_url}/ce-page/"
assert_header X-GetPageSpeed-Cache BYPASS
echo 'PASS Cache Enabler expiry conservatively reaches PHP'

request "${base_url}/wp-content/cache/cache-enabler/nginx/ce-page/http-index.html"
grep -Eq '^HTTP/[0-9.]+ 404' "$headers_file" || fail 'Cache Enabler files must not be directly requestable'
post_json check '{}'
grep -Fq '"status":"active"' "$body_file" || fail 'Include check must recognize Cache Enabler'

# Removing the simulated active constant must select WP Rocket again, rather
# than keeping the Cache Enabler configuration from the previous request.
post_json integration '{"name":"wp-rocket"}'
post_json settings '{"cache_mobile":0}'
post_json check '{}'
wait_for_reload
request "${base_url}/cached-page/"
assert_header X-Rocket-Nginx-Serving-Static HIT
assert_body DESKTOP_CACHE_MARKER
echo 'PASS Cache Enabler switching restores WP Rocket'
post_json wp-super-cache '{"cache_compression":0}'
wait_for_reload
request "${base_url}/wpsc-page/"
assert_header X-GetPageSpeed-Cache HIT
assert_body WPSC_PLAIN_MARKER
echo 'PASS switching restores WP Super Cache after Cache Enabler'
echo 'E2E tests completed, 0 failures'
