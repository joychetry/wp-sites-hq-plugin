#!/usr/bin/env bash
# What a site keeps between requests, after a restore and after its undo, with a real Redis or Valkey: every option, user and
# role is read from the database that is there now, by the first visitor and by twenty at once, whatever that visitor asks for,
# with the plugin active or not, whatever the site's files do while the cache is cleared, and with requests that began before.
# Then kept pages (WP Super Cache) and a network.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh restore-cache
# CACHE_ONLY=site, hand, pages or network runs that part alone.
# Needs redis-server or valkey-server (CM_REDIS: its path; it gets a port of its own, CM_REDIS_PORT) and Redis Object Cache and
# WP Super Cache: from the folder CM_ZIPS (<slug>.zip), else from WordPress.org.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
work() { echo "$CONTENT/wpshq-restore-$(jq -r .work "$RS_STATE")"; }
RPORT=${CM_REDIS_PORT:-$(($(cut -d: -f3 <<<"$SITE") + 90))}
SERVER=${CM_REDIS:-$(command -v valkey-server redis-server | head -1)}
[[ -n $SERVER ]] || { echo 'FAIL no redis-server or valkey-server here (CM_REDIS: its path), so nothing was tested'; exit 1; }
[[ $RPORT != 6379 ]] && ! (: <"/dev/tcp/127.0.0.1/$RPORT") 2>/dev/null || { echo "FAIL port $RPORT is somebody else's (CM_REDIS_PORT)"; exit 1; }
ZIPS=${CM_ZIPS:-$HOME/.cache/monks-test-assets}
for slug in redis-cache wp-super-cache; do
    [[ -f $ZIPS/$slug.zip ]] && zip=$ZIPS/$slug.zip || { zip=$WORK/$slug.zip; curl -sSfL -o "$zip" "https://downloads.wordpress.org/plugin/$slug.zip"; }
    unzip -q -o "$zip" -d "$CONTENT/plugins" || { echo "FAIL no $slug.zip in $ZIPS nor from WordPress.org, so nothing was tested"; exit 1; }
done
mkdir "$WORK/redis"
"$SERVER" --port "$RPORT" --bind 127.0.0.1 --save '' --appendonly no --dir "$WORK/redis" >"$WORK/redis/log" 2>&1 & REDIS=$!
trap 'kill "$REDIS" 2>/dev/null; revoke "$MCP_UUID"; revoke "$PLAIN_UUID"' EXIT
# One command as Redis' protocol has it, and its answer in one line. RDB: of another of its databases.
redis() { local a; exec 9<>"/dev/tcp/127.0.0.1/$RPORT"; { printf '*2\r\n$6\r\nSELECT\r\n$1\r\n%s\r\n' "${RDB:-0}"; printf '*%d\r\n' $#; for a; do printf '$%d\r\n%s\r\n' "${#a}" "$a"; done; printf '*1\r\n$4\r\nQUIT\r\n'; } >&9; tr -d '\r' <&9 | sed '1d;$d' | grep -v '^[*$]' | tr '\n' ' ' | sed 's/ $//'; exec 9>&-; }
for _ in $(seq 50); do [[ $(redis PING 2>/dev/null) == +PONG ]] && break; sleep 0.1; done
[[ $(redis PING) == +PONG ]] || { echo 'FAIL the cache server did not start'; exit 1; }

DROPIN=$CONTENT/object-cache.php CONFIG=$SITE_ROOT/wp-config.php
sed -i "0,/<?php/s##<?php\ndefine( 'WP_REDIS_PORT', $RPORT ); define( 'WP_REDIS_CLIENT', 'predis' ); define( 'WP_REDIS_PREFIX', 'cm:' );\ndefine( 'WP_CACHE', true ); define( 'WPCACHEHOME', __DIR__ . '/wp-content/plugins/wp-super-cache/' );#" "$CONFIG"
sed -E 's/^\$cache_enabled = false;/$cache_enabled = true;/; s/^\$wp_cache_not_logged_in = .*/$wp_cache_not_logged_in = 2;/' "$CONTENT/plugins/wp-super-cache/wp-cache-config-sample.php" >"$CONTENT/wp-cache-config.php"
cp "$CONTENT/plugins/wp-super-cache/advanced-cache.php" "$CONTENT/"; cp "$CONTENT/plugins/redis-cache/includes/object-cache.php" "$DROPIN"
mkdir -p "$CONTENT/mu-plugins" "$WORK/gate"
# X-CM-Test: "end" ends the request before any plugin is loaded; "hold" waits at init until the file $WORK/gate/go is there.
cat >"$CONTENT/mu-plugins/cm-cache-test.php" <<PHP
<?php
\$cm_test = \$_SERVER['HTTP_X_CM_TEST'] ?? '';
if ( 'end' === \$cm_test ) {
	http_response_code( 500 );
	exit( 'ended' );
}
if ( 'hold' === \$cm_test ) {
	add_action( 'init', function () {
		get_option( 'cm_count' );
		touch( '$WORK/gate/at' );
		for ( \$end = time() + 30; ! file_exists( '$WORK/gate/go' ) && time() < \$end; usleep( 5000 ) ) {
			clearstatcache();
		}
		update_option( 'cm_count', get_option( 'cm_auto' ) . '-late' );
	} );
}
PHP
# side.php A|B: the site on the day of the backup, or today. What tells them apart has "sideA" or "sideB" in it.
cat >"$WORK/side.php" <<'PHP'
<?php
$s = $args[0];
$o = 'A' === $s ? 'B' : 'A';
update_option( 'cm_auto', "side$s", true );
update_option( 'cm_plain', "side$s", false );
update_option( 'blogname', "Site side$s" );
update_option( 'cm_count', 0, true );
delete_option( "cm_only_side$o" );
add_option( "cm_only_side$s", 1, '', true );
update_site_option( 'cm_net', "side$s" );
wp_clear_scheduled_hook( "cm_cron_side$o" );
wp_schedule_event( time() + DAY_IN_SECONDS, 'daily', "cm_cron_side$s" );
remove_role( "role_side$o" );
add_role( "role_side$s", $s, array( 'read' => true ) );
require_once ABSPATH . 'wp-admin/includes/user.php';
$person = function ( $login, $role ) {
	$u = get_user_by( 'login', $login );
	$u ? $u->set_role( $role ) : wp_insert_user( array( 'user_login' => $login, 'user_pass' => 'cm-pass', 'user_email' => "$login@example.com", 'role' => $role ) );
};
if ( 'A' === $s ) {
	$person( 'cm_gone', 'administrator' );    // Of the backup, deleted since.
	$person( 'cm_demoted', 'administrator' ); // One of the backup who is a subscriber today.
} else {
	is_multisite() ? wpmu_delete_user( get_user_by( 'login', 'cm_gone' )->ID ) : wp_delete_user( get_user_by( 'login', 'cm_gone' )->ID );
	$person( 'cm_demoted', 'subscriber' );
	$person( 'cm_newcomer', 'administrator' ); // Came since the backup, maybe whoever broke in.
}
PHP
# What WordPress reads against what the database has, in a request that loads no plugin and writes nothing. "right", or what isn't.
cat >"$WORK/probe.php" <<'PHP'
<?php
$_SERVER += array( 'HTTP_HOST' => parse_url( $argv[2], PHP_URL_HOST ) . ':' . parse_url( $argv[2], PHP_URL_PORT ), 'REQUEST_URI' => '/', 'SCRIPT_NAME' => '/index.php', 'PHP_SELF' => '/index.php', 'REQUEST_METHOD' => 'GET' );
foreach ( array( 'enable_maintenance_mode' => false, 'enable_loading_advanced_cache_dropin' => false, 'pre_option_active_plugins' => array(), 'pre_site_option_active_sitewide_plugins' => array() ) as $hook => $value ) {
	$wp_filter[ $hook ][0]['cm'] = array( 'accepted_args' => 0, 'function' => fn() => $value );
}
require $argv[1] . '/wp-load.php';
unset( $wp_filter['pre_option_active_plugins'], $wp_filter['pre_site_option_active_sitewide_plugins'] );
foreach ( preg_grep( '/^(pre_|default_)?(site_)?option_/', array_keys( $wp_filter ) ) as $hook ) {
	unset( $wp_filter[ $hook ] );
}
$bad   = array();
$same  = fn( $v ) => is_scalar( $v ) ? (string) $v : serialize( $v ); // One that was just added is cached as the type it had.
$rows  = array_column( $wpdb->get_results( "SELECT option_name n, option_value v FROM $wpdb->options" ), 'v', 'n' );
foreach ( array_unique( array_merge( array_keys( $rows ), array( 'cm_only_sideA', 'cm_only_sideB' ) ) ) as $n ) {
	if ( ! str_contains( $n, '_transient_' ) && $same( isset( $rows[ $n ] ) ? maybe_unserialize( $rows[ $n ] ) : null ) !== $same( get_option( $n, null ) ) ) {
		$bad[] = $n;
	}
}
foreach ( is_multisite() ? $wpdb->get_results( "SELECT meta_key n, meta_value v FROM $wpdb->sitemeta" ) : array() as $r ) {
	str_contains( $r->n, '_transient_' ) || $same( maybe_unserialize( $r->v ) ) === $same( get_site_option( $r->n ) ) || $bad[] = "network $r->n";
}
foreach ( array( 'admin', 'cm_gone', 'cm_demoted', 'cm_newcomer' ) as $login ) {
	$id   = (int) $wpdb->get_var( $wpdb->prepare( "SELECT ID FROM $wpdb->users WHERE user_login = %s", $login ) );
	$role = $id ? array_keys( (array) maybe_unserialize( $wpdb->get_var( $wpdb->prepare( "SELECT meta_value FROM $wpdb->usermeta WHERE user_id = %d AND meta_key = %s", $id, $wpdb->prefix . 'capabilities' ) ) ) ) : array();
	$user = get_user_by( 'login', $login );
	( $user ? $user->ID : 0 ) === $id && ( $user ? $user->roles : array() ) === $role || $bad[] = "user $login";
}
foreach ( is_multisite() ? array( 2 ) : array() as $id ) {
	(string) $wpdb->get_var( "SELECT option_value FROM {$wpdb->base_prefix}{$id}_options WHERE option_name = 'cm_auto'" ) === get_blog_option( $id, 'cm_auto' ) || $bad[] = "site $id";
}
echo $bad ? implode( ' ', array_slice( $bad, 0, 12 ) ) : 'right';
PHP
reads() { php -d display_errors=0 "$WORK/probe.php" "$SITE_ROOT" "$SITE" 2>/dev/null || echo 'no answer'; }
SQL_MARK="SELECT option_name, option_value FROM wp_options UNION ALL SELECT user_login, '' FROM wp_users UNION ALL SELECT meta_key, meta_value FROM wp_usermeta"
foreign() { sql "$SQL_MARK" | grep "side$([[ $LIVE == A ]] && echo B || echo A)" | cut -f1 | sort -u | xargs | sed 's/^$/none/'; } # rows of the other side in the tables of this one
holds() { for k in $(redis KEYS '*:options:alloptions'); do redis GET "$k"; done | grep -o 'Site side.' | tail -c2 | tr -d '\n'; } # whose options the cache has
u() { echo "?u=$RANDOM$RANDOM"; }
visit() { curl -s -o /dev/null "$SITE/$(u)"; }
# shellcheck disable=SC2046 # one word each
crowd() { curl -s -Z --parallel-immediate --parallel-max 20 $(for _ in $(seq "${1:-20}"); do echo "-o /dev/null $SITE/$(u)"; done); }
flushes() { redis INFO commandstats | grep -oE 'cmdstat_flush(db|all):calls=[0-9]+' | awk -F= '{ n += $2 } END { print n + 0 }'; }
no_note() { rm -f "$CONTENT/wpshq-restore-done.php"; }
LIVE=B
# The cache is full of what the live side has.
warm() { no_note; redis FLUSHALL >/dev/null; visit; reads >/dev/null; [[ $(holds) == "$LIVE" ]] || check 'the cache holds this side' no yes; }
turn() { if [[ $LIVE == B ]]; then rs switch; LIVE=A; else rs undo; LIVE=B; fi >"$WORK/said"; [[ $(cat "$WORK/said") == '{"done": true}' && ! -e $SITE_ROOT/.maintenance ]] || cat "$WORK/said"; }
opens_in() { php -r 'require $argv[1]; $left = $upgrading + 600 - time(); echo $left > 0 && $left <= 60 ? "yes" : "no, $left";' "$SITE_ROOT/.maintenance"; }
said() { jq -r .cache "$RS_STATE"; }
let_in() { [[ $(code -b "$1" "$SITE/wp-admin/profile.php") == 200 ]] && echo in || echo out; }
first() { # the kinds of request that can be the first
    case $1 in
        page) visit ;; ended) curl -s -o /dev/null -H 'X-CM-Test: end' "$SITE/$(u)" ;;
        plugins) curl -s -o /dev/null -b "$WORK/admin" "$SITE/wp-admin/plugins.php" ;; rest) curl -s -o /dev/null "$SITE/wp-json/wp/v2/types$(u)" ;;
        cron) curl -s -o /dev/null "$SITE/wp-cron.php$(u)" ;; ajax) curl -s -o /dev/null "$SITE/wp-admin/admin-ajax.php$(u)&action=heartbeat" ;;
    esac
}
side() { (cd "$SITE_ROOT" && $WP_CMD eval-file "$WORK/side.php" "$1" 2>&1); }
open_hand() { rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; ask '{"do":"open"}' >/dev/null; rs use site "$WORK/b" >/dev/null; }

# --- The day of the backup, and today
(cd "$SITE_ROOT" && $WP_CMD plugin activate redis-cache wp-super-cache --quiet) >/dev/null 2>&1
side A; visit; rs backup "$WORK/b" >/dev/null || { echo 'FAIL no backup'; exit 1; }
login "$WORK/admin"; curl -s -o /dev/null -b "$WORK/admin" "$SITE/wp-admin/profile.php" # A plugin that was just switched on may send the first administrator to its own page.
side B; check 'the cache works, and today it holds today' "$(visit; reads) $(holds)" 'right B'

part() { [[ ${CACHE_ONLY:-$1} == "$1" ]]; }
for WAY in site hand; do
    part "$WAY" || continue
    if [[ $WAY == site ]]; then rs begin >/dev/null; else open_hand; fi
    rs send "$WORK/b" >"$WORK/sent"; [[ $(jq .tables "$WORK/sent") -gt 10 ]] || check "$WAY: sent" "$(cat "$WORK/sent")" ok
    for kind in page plugins rest cron ajax ended; do
        for way in switch undo; do
            login "$WORK/admin"; login "$WORK/gone" "$([[ $LIVE == B ]] && echo cm_newcomer || echo cm_gone)" cm-pass; WAS=$(let_in "$WORK/gone")
            warm; turn; HOLDS=$(holds)
            first "$kind"; R="$WAS $(let_in "$WORK/gone") $(said) $([[ $HOLDS == "$LIVE" || -z $HOLDS ]] && echo clear || echo "holds $HOLDS"): $(reads)"; visit; R+=", $(reads)"; crowd; R+=", $(reads), $(foreign)"
            check "$WAY, $way, first $kind: who was removed is out, and what is read is what is there, for the first, the second and twenty at once" "$R" 'in out cleared clear: right, right, right, none'
        done
    done
    # The plugin isn't active in the database that goes, or in the one that comes: nobody but the restore file clears anything.
    ACTIVE=$(sql "SELECT option_value FROM wp_options WHERE option_name = 'active_plugins'")
    for off in goes comes; do
        for way in switch undo; do
            [[ $off == comes ]] && { turn; } # its rows can only be changed while it is live
            sql "UPDATE wp_options SET option_value = 'a:0:{}' WHERE option_name = 'active_plugins'"
            [[ $off == comes ]] && { turn; }
            warm; turn; R="$(said) $(reads)"; visit; crowd; check "$WAY, $way, the plugin isn't active in the database that $off" "$R, $(reads), $(foreign)" 'cleared right, right, none'
            [[ $off == comes ]] || turn
            sql "UPDATE wp_options SET option_value = '$ACTIVE' WHERE option_name = 'active_plugins'"; redis FLUSHALL >/dev/null
            [[ $off == comes ]] || turn
        done
    done
    [[ $LIVE == B ]] || turn

    # --- Requests from before, that write at their end
    for way in switch undo; do
        warm; rm -f "$WORK/gate/"*; curl -s -o /dev/null -H 'X-CM-Test: hold' "$SITE/$(u)" & OLD=$!
        until [[ -e $WORK/gate/at ]]; do sleep 0.05; done
        (until [[ -e $SITE_ROOT/.maintenance ]]; do sleep 0.02; done; sleep 0.7; touch "$WORK/gate/go") & GO=$!
        turn; wait "$OLD" "$GO"
        check "$WAY, $way: an old request is waited for, and what it writes is written into its own database" "$(said) $(foreign) $(reads)" 'cleared none right'
    done
    warm; mariadb_sql wp -e 'SELECT SLEEP(14)' >/dev/null & OLD=$!; sleep 0.2; T=$(date +%s); turn; T=$(($(date +%s) - T))
    check "$WAY: one that doesn't end is waited for ten seconds and no longer" "$((T >= 9 && T <= 13)) $(said) $(reads)" '1 cleared right'; kill "$OLD" 2>/dev/null; wait "$OLD" 2>/dev/null; turn

    # PHP died while it waited, WordPress opened the site, and somebody goes on with the restore later: there are visitors again.
    waits() { rm -f "$(work)/cache"; printf F | dd of="$(work)/journal" conv=notrunc bs=1 status=none; printf %s "$(($(date +%s) + $1))" >"$(work)/wait"; }
    warm; waits -30; rm -f "$WORK/gate/"*; curl -s -o /dev/null -H 'X-CM-Test: hold' "$SITE/$(u)" & OLD=$!
    until [[ -e $WORK/gate/at ]]; do sleep 0.05; done
    (until [[ -e $SITE_ROOT/.maintenance ]]; do sleep 0.02; done; sleep 1.5; touch "$WORK/gate/go") & GO=$!
    turn; wait "$OLD" "$GO"; check "$WAY: a switch that is taken up again waits for old requests once more" "$(said) $(foreign) $(reads)" 'cleared none right'; turn
    warm; mariadb_sql wp -e 'SELECT SLEEP(25)' >/dev/null & OLD=$!; sleep 0.2; waits 3600; T=$(date +%s); ask '{"do":"switch"}' >/dev/null; LIVE=A; T=$(($(date +%s) - T))
    check "$WAY: a clock that was put back doesn't make the wait longer" "$((T <= 13)) $(head -c1 "$(work)/journal")" '1 S'; kill "$OLD" 2>/dev/null; wait "$OLD" 2>/dev/null; ask '{"do":"settle"}' >/dev/null; turn

    # --- What the site's files do meanwhile
    cp "$DROPIN" "$WORK/dropin"; cp "$CONFIG" "$WORK/config"
    in_clearing() { sed -i "0,/<?php/s//<?php if ( defined( 'SHORTINIT' ) \&\& SHORTINIT ) { $2 }/" "$1"; }
    NOISE="echo \"junk\"; header( \"X-Junk: 1\" ); header( \"Content-Type: text\\/plain\" ); http_response_code( 500 ); ini_set( \"display_errors\", \"1\" ); error_reporting( E_ALL ); set_error_handler( function () { echo \"error\"; } ); set_exception_handler( function () { echo \"exception\"; } ); chdir( \"\\/\" ); ob_start( function ( \$b ) { return \"mine\" . \$b; } ); register_shutdown_function( function () { echo \"late\"; } );"
    for file in "$DROPIN" "$CONFIG"; do
        name=$(basename "$file")
        rm -f "$WORK/vars"; warm; in_clearing "$file" "file_put_contents( \"${WORK//\//\\/}\/vars\", serialize( array( \$_SERVER, \$_ENV, \$_REQUEST ) ) ); $NOISE"; ask "{\"do\":\"$([[ $LIVE == B ]] && echo switch || echo undo)\"}" >/dev/null; LIVE=$([[ $LIVE == B ]] && echo A || echo B)
        check "$WAY, $name prints, sends headers and changes settings: the answer is whole" "$(curl -s -i -H "X-WPSHQ-Restore: $(jq -r .secret "$RS_STATE")" -d '{"do":"settle"}' "$(jq -r .url "$RS_STATE")" | tr -d '\r' | grep -v '^Date\|^Host\|^Connection\|^X-Powered' | xargs -d '\n') $(reads)" "HTTP/1.1 200 OK Cache-Control: no-store Content-Type: application/json X-Content-Type-Options: nosniff  {\"done\":true,\"cache\":\"cleared\"} right"
        check "$WAY, $name finds no secret in the request's variables" "$(grep -c REMOTE_ADDR "$WORK/vars") $(grep -c -e X_WPSHQ -e "$(jq -r .secret "$RS_STATE")" "$WORK/vars")" '1 0'
        cp "$WORK/dropin" "$DROPIN"; cp "$WORK/config" "$CONFIG"
        for how in crash:'cm_no_such_function();' exit:'exit( "bye" );'; do
            warm; in_clearing "$file" "${how#*:}"; turn; OPEN=$(ls "$SITE_ROOT/.maintenance" 2>/dev/null; said); WAS=$(reads); visit; R=$(reads)
            check "$WAY, $name: ${how%%:*}. The site opens, that is said, and the plugin clears the cache at the first visit" "$OPEN $([[ $WAS == right ]] && echo 'was right' || echo 'was wrong') $R" 'failed was wrong right'
            cp "$WORK/dropin" "$DROPIN"; cp "$WORK/config" "$CONFIG"
        done
    done
    warm; in_clearing "$DROPIN" 'sleep( 4 );'; DO="{\"do\":\"$([[ $LIVE == B ]] && echo switch || echo undo)\"}"; ask "$DO" >/dev/null; LIVE=$([[ $LIVE == B ]] && echo A || echo B); T=$(opens_in)
    ask "$DO" >"$WORK/hangs" & OLD=$!; sleep 1; T+=" $(opens_in)"; R=$(ask "$DO"); OPEN=$(ls "$SITE_ROOT/.maintenance" 2>/dev/null); wait "$OLD"
    check "$WAY: if nobody asks any more, WordPress opens the site within a minute, before the clearing and in it" "$T" 'yes yes'
    check "$WAY, a cache that hangs: whoever asks again gets the site open, and the one that hung changes nothing any more" "$(jq -c . <<<"$R")$OPEN $(jq -c . "$WORK/hangs") $(ask '{"do":"settle"}' | jq -c .)" '{"done":true,"cache":"failed"} {"done":false} {"done":true,"cache":"failed"}'
    cp "$WORK/dropin" "$DROPIN"
    while IFS='|' read -r -u3 what does; do
        warm; sed -i "s/^function wp_cache_flush() {/&\n\t$does/" "$DROPIN"; turn; check "$WAY, a flush that $what" "$(said)" failed; cp "$WORK/dropin" "$DROPIN"
    done 3<<'FLUSH'
does nothing and says it did|return true;
clears it and says it didn't|$GLOBALS["wp_object_cache"]->flush(); return false;
clears a part|return wp_cache_delete( "alloptions", "options" );
puts the old list back|$old = wp_cache_get( "alloptions", "options", true ); $GLOBALS["wp_object_cache"]->flush(); return wp_cache_set( "alloptions", $old, "options" );
FLUSH
    warm; echo "<?php require_once ABSPATH . WPINC . '/cache.php';" >"$DROPIN"; turn; check "$WAY, a drop-in that gives up in this request" "$(said)" failed; cp "$WORK/dropin" "$DROPIN"
    # One like W3 Total Cache's, which needs files that nobody has loaded yet.
    mkdir "$CONTENT/plugins/w3-total-cache"; echo '<?php namespace W3TC; class Dispatcher {}' >"$CONTENT/plugins/w3-total-cache/w3-total-cache-api.php"
    warm; { echo "<?php // W3TC_DIR"; echo "if ( ! class_exists( 'W3TC\\Dispatcher' ) ) { require_once ABSPATH . WPINC . '/cache.php'; } else { require_once '$WORK/dropin.php'; }"; } >"$DROPIN"; cp "$WORK/dropin" "$WORK/dropin.php"
    turn; check "$WAY, a drop-in that needs W3 Total Cache's files" "$(said) $(ask '{"do":"clear"}' | jq -r .cache)" 'cleared cleared'; cp "$WORK/dropin" "$DROPIN"; check "$WAY: and it is really clear" "$(reads)" right; rm -r "$CONTENT/plugins/w3-total-cache"
    warm; kill -STOP "$REDIS"; T=$(date +%s); turn; T=$(($(date +%s) - T)); kill -CONT "$REDIS"; check "$WAY, a server that doesn't answer" "$(said) $((T < 40)) $(ls "$SITE_ROOT/.maintenance" 2>/dev/null)" 'failed 1 '

    # --- The note: a second chance, once more some minutes later, and not for whoever likes to ask
    [[ $LIVE == B ]] || turn
    warm; KEY=$(redis KEYS '*:options:alloptions'); redis COPY "$KEY" cm_old DB 1 >/dev/null; F=$(flushes); turn
    [[ $LIVE == A ]] || check 'the switch' "$(cat "$WORK/said")" 'done'
    crowd; R="$(($(flushes) - F))"; sleep 1.1; crowd; crowd; R+=", $(note_step) $(($(flushes) - F))"; RDB=1 redis COPY cm_old "$KEY" DB 0 REPLACE >/dev/null; OLD=$(reads); crowd
    check "$WAY: twenty first visitors clear it once, and not again before some minutes went by" "$R, $(note_step) $(($(flushes) - F))" '2, 3 2, 3 2'
    later; wpe 'echo 1;' >/dev/null; check "$WAY: the command line doesn't reach every cache, so it leaves the note to a visit" "$(note_step) $(($(flushes) - F))" '3 3'
    RDB=1 redis COPY cm_old "$KEY" DB 0 REPLACE >/dev/null; crowd; visit; check "$WAY: then once more, for a request from before that put the old list back, and never again" "$([[ $OLD == *blogname* ]] && echo old) $(reads) $(note_step) $(($(flushes) - F))" 'old right gone 4'
    RDB=1 redis COPY cm_old "$KEY" DB 0 REPLACE >/dev/null; check "$WAY: the app has it cleared again before the restore ends" "$(ask '{"do":"clear"}' | jq -c .) $(reads)" '{"done":true,"cache":"cleared"} right'

    # --- Thrown away at once
    turn; warm; turn; warm; turn; check "$WAY: thrown away before anybody came" "$(rs discard | jq -r .done) $(said) $(reads) $(note_step)" 'true cleared right 1'
    visit; R=$(note_step); sleep 1.1; visit; later; visit; check "$WAY: the note is left for the plugin, and goes" "$R $(note_step) $(reads)" '2 gone right'
done

if part pages; then
# --- Without the drop-in
open_hand; rs send "$WORK/b" >/dev/null; mv "$DROPIN" "$WORK/away"; turn; check 'no drop-in: there is nothing to clear' "$(said) $(ask '{"do":"clear"}' | jq -c .)" 'nothing {"done":true,"cache":"nothing"}'; turn; mv "$WORK/away" "$DROPIN"

# --- Kept pages
page() { curl -s "$SITE/" | grep -o '<title>Site side.' | tail -c2 | tr -d '\n'; }
kept() { grep -rl 'Site side' "$CONTENT/cache" 2>/dev/null | wc -l; }
rm -rf "$CONTENT/cache"
for way in switch undo; do
    WAS=$(page; page; echo " $(($(kept) > 0))"); touch "$CONTENT/cache/cm-mark"; MODE=$(stat -c %a "$CONTENT/cache"); turn
    R="$(ls -A "$CONTENT/cache" | wc -l) $([[ $(stat -c %a "$CONTENT/cache") == "$MODE" ]] && echo same) $(page)"; sleep 1.1; page >/dev/null; page >/dev/null
    check "$way: kept pages are put away, and new ones are kept" "$WAS, $R $(page) $(($(kept) > 0))" "$([[ $LIVE == A ]] && echo 'BB 1, 0 same A A 1' || echo 'AA 1, 0 same B B 1')"
done
check 'no server runs what was put away' "$(stat -c %a "$CONTENT/wpshq-restore-$(jq -r .work "$RS_STATE")"/pages[0-9]* | sort -u)" 0
# More of them than PHP has memory for: their names alone are 18 MB.
mkdir -p "$WORK/many/cache" "$WORK/many/work"; python3 -c "
import os, sys
for i in range(150000): os.close(os.open('%s/wp-cache-%032x.html' % (sys.argv[1], i), os.O_CREAT))" "$WORK/many/cache"
check 'very many kept pages in one folder are put away and deleted' "$(php -d memory_limit=16M -d display_errors=0 -r '
	define( "ABSPATH", "/" ); require $argv[1];
	$c = wpshq_restore_context( $argv[2] . "/work", array( "places" => array( "left_out" => array( $argv[2] . "/cache" => "cache" ) ) ) );
	wpshq_restore_page_cache( $c ); echo count( scandir( $argv[2] . "/cache" ) ) - 2, " ";
	do { $c["deadline"] = microtime( true ) + 20; } while ( ! wpshq_restore_remove_work( $c ) ); echo file_exists( $argv[2] . "/work" ) ? "left" : "gone";' "$CONTENT/plugins/wp-sites-hq/connector/backup/restore.php" "$(realpath "$WORK/many")")" '0 gone'
rm -rf "$CONTENT/cache"; mkdir "$WORK/elsewhere"; touch "$WORK/elsewhere/x"; ln -s "$WORK/elsewhere" "$CONTENT/cache"; turn
check 'a link in its place is left alone' "$(readlink "$CONTENT/cache") $(ls "$WORK/elsewhere") $(cat "$WORK/said")" "$WORK/elsewhere x {\"done\": true}"; rm "$CONTENT/cache"; turn
page >/dev/null; page >/dev/null; rs discard >/dev/null
rs begin >/dev/null; rs send "$WORK/b" files >/dev/null; touch "$CONTENT/cache/cm-mark"; rs switch >/dev/null; check 'only files: kept pages stay, no table changed' "$(ls "$CONTENT/cache/cm-mark" | wc -l)" 1; rs undo >/dev/null; rs discard >/dev/null
check 'nothing is left' "$(find "$SITE_ROOT" -name 'wpshq-restore-*' ! -name wpshq-restore-done.php; sql 'SHOW TABLES' | grep wpshq)" ''

# Pages that another user of the server made: PHP can put their folder away but not delete them.
as_root() { if ((EUID)); then unshare --map-auto --map-root-user "$@"; else "$@"; fi; }
if as_root true 2>/dev/null; then
    for end in keep discard; do
        side B >/dev/null; LIVE=B; rs begin >/dev/null; rs send "$WORK/b" >/dev/null
        mkdir -p "$CONTENT/cache/theirs"; echo x >"$CONTENT/cache/theirs/page.html"; as_root chown -R 33:33 "$CONTENT/cache/theirs"; turn; [[ $end == keep ]] || turn
        R=$(for _ in 1 2 3; do ask "{\"do\":\"$end\"}"; done | jq -r 'select(.done) | .done' | head -1)
        check "$end ends, though PHP can't delete some of the kept pages, and nobody gets to see them" "$R $(find "$SITE_ROOT" -name 'wpshq-restore-*' ! -name wpshq-restore-done.php | wc -l) $(stat -c %a "$CONTENT/cache"/wpshq-* | xargs)" 'true 0 0'
        as_root rm -rf "$CONTENT/cache"
    done
    side B >/dev/null; LIVE=B
else
    echo 'SKIP kept pages of another user: neither root nor somebody who may have others (/etc/subuid)'
fi

# --- Files of an object cache in an older backup
mkdir -p "$WORK/b/files/wordpress/wp-content"; echo old >"$WORK/b/files/wordpress/wp-content/.ht.object-cache.sqlite"
python3 - "$WORK/b/backup.json" <<'PY'
import json, sys
j = json.load(open(sys.argv[1])); j["lists"]["wordpress"]["files"].append({"path": "wp-content/.ht.object-cache.sqlite", "size": 4, "mtime": 1000000000, "mode": 420}); json.dump(j, open(sys.argv[1], "w"))
PY
echo today >"$CONTENT/.ht.object-cache.sqlite"; rs begin >/dev/null; rs send "$WORK/b" >/dev/null; turn; R=$(cat "$CONTENT/.ht.object-cache.sqlite"); rm "$CONTENT/.ht.object-cache.sqlite"; turn; echo new >"$CONTENT/.ht.object-cache.sqlite"; turn
touch "$CONTENT/.ht.object-cache.php" "$CONTENT/.ht.object-cache.x-1.sqlite-wal"; L=$(bk list wordpress | jq -c '[(.problems[] | select(.why == "cache" and (.path | test("ht.object"))) | .path), (.files[].path | select(test("ht.object")) | "kept " + .)] | sort'); rm "$CONTENT"/.ht.object-cache.{php,x-1.sqlite-wal}
check 'files of a cache are left out of a backup, and nothing that is only called like one' "$L" '["kept wp-content/.ht.object-cache.php","wp-content/.ht.object-cache.sqlite","wp-content/.ht.object-cache.x-1.sqlite-wal"]'
check 'one stays what it is, and a second switch misses nothing' "$R $(cat "$WORK/said")" 'today {"done": true}'
turn; rs discard >/dev/null; rm -f "$CONTENT/.ht.object-cache.sqlite"

fi
if part network; then
# --- A network, and then the site as it was
"$DB_BASE/bin/$DB_CLIENT-dump" --no-defaults --socket="$DB_SOCK" -uroot wp >"$WORK/single.sql"; cp -p "$CONFIG" "$WORK/single.php"
wpe 'delete_option("cm_net");' >/dev/null; redis FLUSHALL >/dev/null; no_note; mv "$CONTENT/advanced-cache.php" "$WORK/"
(cd "$SITE_ROOT" && $WP_CMD core multisite-convert --quiet && $WP_CMD plugin activate wp-sites-hq --network --quiet && $WP_CMD site create --slug=two --quiet) >/dev/null 2>&1
both() { side "$1"; (cd "$SITE_ROOT" && $WP_CMD --url="$SITE/two/" option update cm_auto "side$1" --quiet 2>/dev/null); }
wpe "wpmu_create_user('cm_gone', 'cm-pass', 'cm_gone@example.com');" >/dev/null; both A; rm -rf "$WORK/b"; visit; rs backup "$WORK/b" >/dev/null; both B
for WAY in site hand; do
    LIVE=B; if [[ $WAY == site ]]; then rs begin >/dev/null; else open_hand; fi; rs send "$WORK/b" >/dev/null
    for way in switch undo; do
        warm; curl -s -o /dev/null "$SITE/two/$(u)"; turn; R=$(reads); curl -s -o /dev/null "$SITE/two/$(u)"; crowd
        check "network, $WAY, $way: every site and the network read what is there" "$(said) $R, $(reads), $(foreign)" 'cleared right, right, none'
    done
    rs discard >/dev/null
done
mariadb_sql -e 'DROP DATABASE wp; CREATE DATABASE wp CHARACTER SET utf8mb4'; sed "s/SQL_MODE='NO_AUTO_VALUE_ON_ZERO'/SQL_MODE='NO_AUTO_VALUE_ON_ZERO,ALLOW_INVALID_DATES'/" "$WORK/single.sql" | mariadb_sql wp; cp -p "$WORK/single.php" "$CONFIG"
check "the site is there again for the next suite" "$(wpe 'echo count(get_users(["login" => "admin"]));')" 1
fi

kill "$REDIS"; wait "$REDIS" 2>/dev/null
rm -rf "$DROPIN" "$CONTENT/wp-cache-config.php" "$CONTENT/mu-plugins/cm-cache-test.php" "$CONTENT/plugins/redis-cache" "$CONTENT/plugins/wp-super-cache" "$CONTENT/cache"; no_note
backup_done
