#!/usr/bin/env bash
# A restore behind real servers: php-fpm with Caddy, which reads .user.ini and remembers it, and with Apache, which reads .htaccess.
# The restore file is ruled by both, so these are the files that could shut out the way back. Not in the default run: it needs
# php-fpm (CM_FPM, a path; its version has to match php), caddy, and podman with docker.io/library/httpd:alpine.
# Run: CM_FPM=/usr/bin/php-fpm CM_DB=mariadb bash tests/mcp/ci.sh restore-servers   (ports CM_PORT + 1 to + 3)
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
FPM=${CM_FPM:-$(command -v php-fpm)} P=${SITE##*:} V=$WORK/servers A=''
if [[ ! -x $FPM ]] || ! command -v caddy podman >/dev/null; then echo 'FAIL needs php-fpm (CM_FPM), caddy and podman'; exit 1; fi
mkdir -p "$V"
CADDY=$((P + 1)) APACHE=$((P + 2)) CGI=$((P + 3))
stop_fpm() { [[ -s $V/fpm.pid ]] || return 0; kill -QUIT "$(cat "$V/fpm.pid")"; while kill -0 "$(cat "$V/fpm.pid" 2>/dev/null)" 2>/dev/null; do sleep 0.1; done; rm -f "$V/fpm.pid"; }
stop_all() { stop_fpm; [[ -z ${CADDY_PID:-} ]] || kill "$CADDY_PID" 2>/dev/null; [[ -z $A ]] || podman rm -f "$A" >/dev/null 2>&1; }
trap stop_all EXIT
# fpm TTL [SECONDS]: PHP remembers a .user.ini for TTL seconds, and stops after SECONDS. A new one remembers nothing.
fpm() {
    stop_fpm
    "$FPM" -y "$V/fpm.conf" -d "user_ini.cache_ttl=$1" -d "max_execution_time=${2:-30}" --daemonize 2>>"$V/fpm.log"
    for _ in $(seq 50); do [[ -s $V/fpm.pid && $(code "http://127.0.0.1:$CADDY/wp-login.php") != 502 ]] && return; sleep 0.1; done
}
printf '[global]\npid = %s\nerror_log = %s\n[www]\nlisten = 127.0.0.1:%s\npm = static\npm.max_children = 3\nclear_env = no\n' "$V/fpm.pid" "$V/fpm.log" "$CGI" >"$V/fpm.conf"
printf '{\n admin off\n auto_https off\n storage file_system %s\n}\nhttp://127.0.0.1:%s {\n bind 127.0.0.1\n root * %s\n php_fastcgi 127.0.0.1:%s\n file_server\n}\n' "$V/caddy" "$CADDY" "$SITE_ROOT" "$CGI" >"$V/Caddyfile"
XDG_CONFIG_HOME=$V XDG_DATA_HOME=$V caddy run --config "$V/Caddyfile" --adapter caddyfile >"$V/caddy.log" 2>&1 & CADDY_PID=$!
PORT=$CADDY
open() { rs begin >/dev/null; jq --arg p ":$PORT/" '.url |= sub(":[0-9]+/"; $p)' "$RS_STATE" >"$V/state" && cp "$V/state" "$RS_STATE"; }
page() { code "http://127.0.0.1:$PORT/wp-login.php"; }
state() { ask '{"do":"state"}' | jq -r '.phase // .status // .error' 2>/dev/null || echo cut; }
answers() { echo "$(page) $(state)"; }

# --- The site got a firewall after the backup, and the backup has another one: each .user.ini names a file the other doesn't have
rs_site; fpm 300
check 'php-fpm serves the site' "$(page)" 200
rs backup "$WORK/b" >/dev/null; rs_damage
echo '<?php echo "RAN" . ( 1 + 1 );' >"$CONTENT/plugins/evil/sub/x.php"
fpm 300; page >/dev/null # PHP remembers the .user.ini of today
open; rs send "$WORK/b" >/dev/null
check 'behind php-fpm: it switches' "$(rs switch)" '{"done": true}'
check 'a PHP that still remembers the old .user.ini serves the site and the restore file' "$(answers)" '200 S'
fpm 300; check 'and so does one that reads the new one' "$(answers)" '200 S'
W=$CONTENT/wpshq-restore-$(jq -r .work "$RS_STATE")
ran() { find "$W" -type f -printf '%P\n' | while read -r f; do curl -s "http://127.0.0.1:$PORT/wp-content/${W##*/}/$(jq -rn --arg f "$f" '$f | split("/") | map(@uri) | join("/")')"; done | grep -c RAN2; }
check 'nothing that waits in the working folder runs, even for someone who knows its name' "$(ran) $(find "$W" -type f | wc -l | awk '{print ($1 > 20)}')" '0 1'
check 'undo' "$(rs undo) $(answers)" '{"done": true} 200 U'
fpm 300; check 'and after PHP read the old one again' "$(answers)" '200 U'
check 'what only the new .user.ini named waits until PHP has forgotten it' "$(ask '{"do":"discard"}' | jq -c '[.done, .wait > 200]')" '[false,true]'
fpm 0; sleep 0.2; for _ in $(seq 20); do D=$(ask '{"do":"discard"}' | jq -c .done); [[ $D == false ]] || break; sleep 1; done
check 'then all of it goes' "$D $(ls -d "$W" 2>/dev/null)" 'true '

# --- PHP is killed in the switch and in the undo, however long it remembers
wrong='' in_switch=0
for i in $(seq "${KILLS:-12}"); do
    fpm $((i % 2 * 300)); open; rs send "$WORK/b" >/dev/null; page >/dev/null
    how=switch; ((i % 4 < 2)) || { rs switch >/dev/null; how=undo; }
    python3 "$HERE/restore-client.py" ask "{\"do\":\"$how\"}" >/dev/null 2>&1 & job=$!
    until [[ -e $SITE_ROOT/.maintenance ]] || ! kill -0 "$job" 2>/dev/null; do :; done
    sleep "0.0$((RANDOM % 90 + 10))"; pkill -KILL -P "$(cat "$V/fpm.pid")"; wait "$job"; sleep 0.3
    at=$(state); case $at in F | R) in_switch=$((in_switch + 1)) ;; 0 | S | U) ;; *) wrong+=" $i:$how:$at" ;; esac
    ((i % 3)) && { [[ $(rs switch) == '{"done": true}' && $(answers) == '200 S' ]] || wrong+=" $i:$how:on"; }
    [[ $(rs undo) == '{"done": true}' && $(answers) =~ ^200\ [U0]$ ]] || wrong+=" $i:$how:back"
    fpm 0; rs discard >/dev/null; rm -rf "${W%/*}"/wpshq-restore-*
done
echo "killed on the way: $in_switch"
check 'killed at any moment the way on and the way back stay open' "$wrong" ''
check 'and it was cut off on the way often enough' "$((in_switch >= 3))" 1
rs_clean

# --- Apache: the backup has rules that let only WordPress' own files answer
cat >"$V/httpd.conf" <<C
ServerRoot "/usr/local/apache2"
Listen 127.0.0.1:$APACHE
ServerName 127.0.0.1
$(for m in mpm_event authz_core unixd dir mime alias rewrite proxy proxy_fcgi setenvif; do echo "LoadModule ${m}_module modules/mod_$m.so"; done)
ErrorLog /proc/self/fd/2
DocumentRoot "$SITE_ROOT"
<Directory "$SITE_ROOT">
 AllowOverride All
 Require all granted
 DirectoryIndex index.php
</Directory>
<FilesMatch "\.php$">
 SetHandler "proxy:fcgi://127.0.0.1:$CGI"
</FilesMatch>
C
A=$(podman run -d --pull=never --network host --security-opt label=disable -v "$V/httpd.conf:/usr/local/apache2/conf/httpd.conf:ro" -v "$SITE_ROOT:$SITE_ROOT:ro" docker.io/library/httpd:alpine) || echo 'FAIL no Apache'
PORT=$APACHE; for _ in $(seq 40); do [[ $(page) == 200 ]] && break; sleep 0.25; done
rs_site
printf '%s\n' '<FilesMatch "\.php$">' 'Require all denied' '</FilesMatch>' '<FilesMatch "^(index|wp-.*[a-z]|x[a-z]+)\.php$">' 'Require all granted' '</FilesMatch>' >"$SITE_ROOT/.htaccess"
rm -rf "$WORK/b"; rs backup "$WORK/b" >/dev/null; rm "$SITE_ROOT/.htaccess"; rs_damage; : >"$SITE_ROOT/.htaccess"
open; rs send "$WORK/b" >/dev/null
check 'behind Apache: it switches, also with rules that shut its own file' "$(rs switch)" '{"done": true}'
check 'then the site works and the restore file does not, which the app sees' "$(answers)" '200 403'
W=$CONTENT/wpshq-restore-$(jq -r .work "$RS_STATE")
check 'visitors get nothing out of the working folder' "$(find "$W" -type f -printf '%P\n' | head -50 | while read -r f; do code "http://127.0.0.1:$PORT/wp-content/${W##*/}/$(jq -rn --arg f "$f" '$f | split("/") | map(@uri) | join("/")')"; echo; done | sort -u | tr '\n' ' ')" '403 '
mv "$SITE_ROOT/.htaccess" "$SITE_ROOT/htaccess-away"
check 'with that file renamed, as the app says, it answers again and undo works' "$(state) $(rs undo) $(page)" 'S {"done": true} 200'
check 'the .htaccess of before is back' "$(wc -c <"$SITE_ROOT/.htaccess")" 0
rm -f "$SITE_ROOT/htaccess-away"; fpm 0; rs discard >/dev/null
rs_clean; stop_all; CADDY_PID='' A=''; backup_done
