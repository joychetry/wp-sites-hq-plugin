#!/usr/bin/env bash
# A real Apache must refuse everything in the store of kept versions. Needs podman (docker.io/library/httpd:alpine),
# so ci.sh does not run it. No PHP server needed, only a site's files: run with CM_SITE_ROOT set, port CM_APACHE_PORT.
# Run: CM_SITE_ROOT=/path/to/site bash tests/mcp/kept-apache.sh
. "$(dirname "$0")/lib.sh"
PORT=${CM_APACHE_PORT:-8890}
A=
trap '[[ -z $A ]] || podman stop -t 1 "$A" >/dev/null; wpe "require_once WP_PLUGIN_DIR . \"/wp-sites-hq/connector/kept-versions.php\"; wpshq_kept_uninstall();" >/dev/null; revoke "$MCP_UUID"; revoke "$PLAIN_UUID"' EXIT
K=$(wpe 'echo wpshq_kept_make_root(wpshq_kept_fs());'); K=${K%/}
check 'a store was made' "$([[ -f $K/.htaccess ]] && echo yes)" yes
mkdir -p "$K/plugins/x/assets" "$K/themes/y"
echo '<?php echo 1;' >"$K/plugins/x/x.php"; echo old >"$K/plugins/x/assets/old.txt"; echo x >"$K/themes/y/style.css"; echo x >"$K/plugins/hello"
# The worst case: a kept plugin whose own .htaccess opens its folder.
echo 'Require all granted' >"$K/plugins/x/.htaccess"
A=$(podman run -d --rm --security-opt label=disable -p "127.0.0.1:$PORT:80" -v "$SITE_ROOT:/usr/local/apache2/htdocs:ro" docker.io/library/httpd:alpine sh -c "sed -i -e 's/AllowOverride None/AllowOverride All/' -e 's/^#\(LoadModule rewrite_module\)/\1/' conf/httpd.conf && exec httpd-foreground")
a() { code "http://127.0.0.1:$PORT/$1"; }
for _ in $(seq 40); do [[ $(a readme.html) == 200 ]] && break; sleep 0.25; done
check 'Apache serves the site' "$(a readme.html)" 200
for f in / /index.php /.htaccess /web.config /plugins/ /plugins/hello /plugins/x/ /plugins/x/x.php /plugins/x/assets/old.txt /themes/y/style.css; do
    check "Apache refuses ...$f" "$(a "wp-content/${K##*/}$f")" 403
done
done_checks
