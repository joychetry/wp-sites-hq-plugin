#!/usr/bin/env bash
# Who may call the backup tools and restore-begin: only the WP Sites HQ app's own sign-in of an administrator, by name, on the main site of
# a network. They read wp-config.php and the whole database, and
# restore-begin opens the site for writing. Every tool x every other caller, over MCP, core's REST routes
# and directly in PHP; what the tool lists show; and that a site on SQLite says it can't.
# CM_MULTISITE=1 adds the network checks. Run: bash tests/mcp/backup-refused.sh
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/oauth-lib.sh"
ADMIN=${CM_ADMIN_USER:-admin} ADMIN_PASS=${CM_ADMIN_PASS:-admin}
NET=$(wpe 'echo is_multisite() ? 1 : "";')
MYSQL=$(wpe 'global $wpdb; echo $wpdb->dbh instanceof mysqli ? 1 : "";')
TOOLS=(backup-start backup-list-files backup-read-files backup-read-rows restore-begin)
declare -A ARGS=(
    [backup-start]='{}'
    [backup-list-files]='{"root":"wordpress"}'
    [backup-read-files]='{"items":[{"root":"wordpress","path":"wp-config.php","offset":0,"length":100000}]}'
    [backup-read-rows]='{"tables":[{"name":"wp_users"}]}'
    [restore-begin]="{\"name\":\"wpshq-restore-0123456789abcdef0123456789abcdef.php\",\"secret_sha256\":\"$(printf x | sha256sum | cut -d' ' -f1)\",\"expires_at\":$(($(date +%s) + 3600)),\"work\":\"0123456789abcdef0123456789abcdef\"}"
)
OP=$(connect "$ADMIN" "$ADMIN_PASS" 'WP Sites HQ' -d scope=full -d operator=1); AT=$(jq -r .access_token <<<"$OP")
AG=$(connect "$ADMIN" "$ADMIN_PASS" 'WP Sites HQ (AI agents)' -d scope=full -d 'toolsets[]=site' -d 'toolsets[]=content' -d 'toolsets[]=media' -d 'toolsets[]=modules' -d trusted=1); AGT=$(jq -r .access_token <<<"$AG")
RO=$(connect "$ADMIN" "$ADMIN_PASS" 'Reader' -d scope=read -d 'toolsets[]=site'); ROT=$(jq -r .access_token <<<"$RO")
wpe "require_once ABSPATH . 'wp-admin/includes/user.php'; if (\$u = get_user_by('login', 'cm_bk')) wp_delete_user(\$u->ID); \$id = wp_insert_user(['user_login' => 'cm_bk', 'user_pass' => 'cm-bk-pass', 'user_email' => 'cm_bk@example.com', 'role' => 'administrator']); is_multisite() && grant_super_admin(\$id);" >/dev/null
DEMOTED=$(connect cm_bk cm-bk-pass 'WP Sites HQ' -d scope=full -d operator=1); DT=$(jq -r .access_token <<<"$DEMOTED")
JAR=$(mktemp); OAUTH_JARS+=("$JAR"); login "$JAR"
NONCE=$(curl -sk -b "$JAR" "$SITE/wp-admin/admin-ajax.php?action=rest-nonce")

# What must never be in an answer: the tool ran.
ran() { # RESPONSE -> yes when any of it came from the tool
    [[ $1 == *'"structuredContent"'* && $1 != *'"isError":true'* || $1 == *leaked* || $1 == *DB_PASSWORD* || $1 == *'"parts"'* || $1 == *'"roots"'* || $1 == *'"work_ready"'* ]] || compgen -G "$SITE_ROOT/wpshq-restore-*" >/dev/null && echo ran || echo refused
}

names() { grep -oE '"(backup-[a-z-]+|restore-begin)"' <<<"$1" | sort -u | tr '\n' ' '; }
L=$(brpc "$AT" tools/list)
check "the app's own sign-in sees all five" "$(jq -c '[.result.tools[].name | select(startswith("backup-") or . == "restore-begin")]' <<<"$L")" '["backup-list-files","backup-read-files","backup-read-rows","backup-start","restore-begin"]'
# An app may run a read-only tool without asking anybody, so none of these is marked so.
check 'none is marked read-only' "$(jq -c '[.result.tools[] | select(.annotations.readOnlyHint == true) | .name | select(startswith("backup-") or . == "restore-begin")]' <<<"$L")" '[]'

check 'an agent sign-in does not see them'    "$(names "$(brpc "$AGT" tools/list)")" ''
check 'a read-only sign-in does not see them' "$(names "$(brpc "$ROT" tools/list)")" ''
check 'an MCP password does not see them'     "$(names "$(rpc tools/list)")" ''
check "core's ability list does not show them" "$(names "$(curl -sk -u "$PLAIN" "$SITE/wp-json/wp-abilities/v1/abilities?per_page=100")$(curl -sk -u "$PLAIN" "$SITE/wp-json/wp-abilities/v1/abilities?per_page=100&page=2")")" ''
DL=$(brpc "$DT" tools/list)
check 'the second administrator sees them'    "$DL" '~"name":"backup-start"'
wpe "is_multisite() && revoke_super_admin(get_user_by('login', 'cm_bk')->ID); (new WP_User(0, 'cm_bk'))->set_role('editor');" >/dev/null
check 'and no longer as an editor'            "$(names "$(brpc "$DT" tools/list)")" ''

for t in "${TOOLS[@]}"; do
    a=${ARGS[$t]}
    RUN="$SITE/wp-json/wp-abilities/v1/abilities/classic-monks/$t/run"
    check "$t: an agent sign-in" "$(ran "$(bcall "$AGT" "$t" "$a")") $(bcall "$AGT" "$t" "$a" | jq -r .error.message)" "refused Unknown tool: $t"
    check "$t: a read-only sign-in"         "$(ran "$(bcall "$ROT" "$t" "$a")")" refused
    check "$t: an MCP password"             "$(ran "$(call "$t" "$a")")" refused
    check "$t: an administrator made editor" "$(ran "$(bcall "$DT" "$t" "$a")")" refused
    check "$t: an app password, MCP"        "$(ran "$(curl -sk -u "$PLAIN" -H 'Content-Type: application/json' -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$t\",\"arguments\":$a}}" "$MCP")")" refused
    check "$t: an app password, REST POST"  "$(code -u "$PLAIN" -H 'Content-Type: application/json' -d "{\"input\":$a}" "$RUN")" 404
    check "$t: an app password, REST GET"   "$(code -u "$PLAIN" "$RUN")" 404
    check "$t: a browser session, REST"     "$(code -b "$JAR" -H "X-WP-Nonce: $NONCE" -H 'Content-Type: application/json' -d "{\"input\":$a}" "$RUN")" 404
    check "$t: a browser session, MCP"      "$(ran "$(curl -sk -b "$JAR" -H "X-WP-Nonce: $NONCE" -H 'Content-Type: application/json' -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$t\",\"arguments\":$a}}" "$MCP")")" refused
    check "$t: nobody signed in"            "$(ran "$(curl -sk -H 'Content-Type: application/json' -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$t\",\"arguments\":$a}}" "$MCP")")" refused
    check "$t: the app's token on core REST" "$(code -H "Authorization: Bearer $AT" -H 'Content-Type: application/json' -d "{\"input\":$a}" "$RUN")" '!200'
    check "$t: PHP code as an administrator" "$(wpe "wp_set_current_user(1); \$r = wp_get_ability('classic-monks/$t')->execute(json_decode('$a', true)); echo is_wp_error(\$r) ? \$r->get_error_code() : 'ran';")" ability_invalid_permissions
    check "$t: its function called directly" "$(wpe "wp_set_current_user(1); \$r = wpshq_execute_${t//-/_}(json_decode('$a', true)); echo is_wp_error(\$r) ? \$r->get_error_code() : 'ran';")" cm_operator_only
done

# Only the tool the app's message names runs, not one that another tool asks for.
mkdir -p "$SITE_ROOT/wp-content/mu-plugins"
cat >"$SITE_ROOT/wp-content/mu-plugins/cm-bk-proxy.php" <<'PHP'
<?php
add_action( 'wp_abilities_api_init', function () {
	wp_register_ability( 'classic-monks/cm-proxy', array( 'label' => 'p', 'description' => 'p', 'category' => 'system', 'input_schema' => array( 'type' => 'object' ), 'output_schema' => array( 'type' => 'object' ), 'permission_callback' => '__return_true', 'meta' => array( 'annotations' => array( 'readonly' => true ) ),
		'execute_callback' => function ( $i ) {
			$r = wp_get_ability( $i['ability'] )->execute( $i['input'] );
			$d = is_callable( $i['fn'] ) ? $i['fn']( $i['input'] ) : null;
			return array( 'one' => is_wp_error( $r ) ? $r->get_error_code() : 'ran', 'two' => is_wp_error( $d ) ? $d->get_error_code() : 'ran' );
		} ) );
}, 5 );
PHP
for t in "${TOOLS[@]}"; do
    check "$t: through another tool of the app's sign-in" "$(bcall "$AT" cm-proxy "{\"ability\":\"classic-monks/$t\",\"fn\":\"wpshq_execute_${t//-/_}\",\"input\":${ARGS[$t]}}" | jq -c .result.structuredContent)" '{"one":"ability_invalid_permissions","two":"cm_operator_only"}'
done
rm "$SITE_ROOT/wp-content/mu-plugins/cm-bk-proxy.php"

# The endpoint answers one message per request, also when another plugin's tool sends a second one, at any moment.
# What came back goes to a file, because two of these have no answer.
BACK=$(mktemp); OAUTH_JARS+=("$BACK")
cat >"$SITE_ROOT/wp-content/mu-plugins/cm-bk-nested.php" <<PHP
<?php
add_action( 'wp_abilities_api_categories_init', function () { wp_register_ability_category( 'acme', array( 'label' => 'a', 'description' => 'a' ) ); } );
add_action( 'wp_abilities_api_init', function () {
	wp_register_ability( 'acme/send', array( 'label' => 's', 'description' => 's', 'category' => 'acme', 'input_schema' => array( 'type' => 'object' ), 'output_schema' => array( 'type' => 'object' ), 'permission_callback' => '__return_true', 'meta' => array( 'mcp' => array( 'public' => true ), 'annotations' => array( 'readonly' => true ) ),
		'execute_callback' => function ( \$i ) {
			\$send = function () use ( \$i ) {
				\$r = new WP_REST_Request( 'POST', '/classic-monks/v1/mcp' );
				\$r->set_header( 'content-type', 'application/json' );
				\$r->set_body( base64_decode( \$i['body'] ) );
				\$a = 'past the route' === \$i['how'] ? WPSHQ_MCP_Server::handle( \$r ) : rest_do_request( \$r );
				file_put_contents( '$BACK', wp_json_encode( \$a->get_data() ) );
			};
			if ( in_array( \$i['how'], array( 'inside', 'past the route' ), true ) ) {
				\$send();
				return array( 'sent' => true );
			}
			'after the answer' === \$i['how'] ? add_filter( 'rest_request_after_callbacks', function ( \$r ) use ( \$send ) { remove_all_filters( 'rest_request_after_callbacks' ); \$send(); return \$r; } ) : register_shutdown_function( \$send );
			if ( 'after throwing' === \$i['how'] ) { throw new Error( 'x' ); }
			if ( 'after exit' === \$i['how'] ) { exit; }
			return array( 'sent' => true );
		} ) );
} );
PHP
wpe "foreach (['$(jq -r .family <<<"$OP")', '$(jq -r .family <<<"$AG")'] as \$f) WPSHQ_MCP_Server::save_namespaces(1, 'oauth:' . \$f, ['acme']);" >/dev/null
nested() { # TOKEN HOW MESSAGE_JSON -> what the inner request got
    : >"$BACK"
    bcall "$1" acme_send "$(jq -cn --arg h "$2" --arg b "$(printf %s "$3" | base64 -w0)" '{how: $h, body: $b}')" >/dev/null
    cat "$BACK"
}
for t in "${TOOLS[@]}"; do
    M="{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"$t\",\"arguments\":${ARGS[$t]}}}"
    for how in inside 'past the route' 'after the answer' 'at the end' 'after throwing' 'after exit'; do
        check "$t: sent on by another plugin's tool, $how" "$(nested "$AT" "$how" "$M" | jq -c '[.id, .error.code, .result]')" '[null,-32600,null]'
    done
    check "$t: sent on in a batch" "$(nested "$AT" inside "[$M,$M]" | jq -c '[.error.code, .result]')" '[-32600,null]'
done
check 'nor any other tool' "$(nested "$AT" inside '{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"get-hq-status","arguments":{}}}' | jq -c .error.code)" -32600
bpost() { curl -sk -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d "$2" "$MCP"; }
one() { echo "{\"jsonrpc\":\"2.0\",\"id\":$1,\"method\":\"tools/call\",\"params\":{\"name\":\"$2\",\"arguments\":$3}}"; }
THROWS=$(jq -cn '{how: "after throwing", body: ""}')
check 'a batch goes on after a tool that threw' "$(bpost "$AT" "[$(one 1 get-hq-status '{}'),$(one 2 acme_send "$THROWS"),$(one 3 get-hq-status '{}')]" | jq -c '[.[] | [.id, (.result.isError // false), (.result.structuredContent.wordpress != null)]]')" '[[1,false,true],[2,true,false],[3,false,true]]'
rm "$SITE_ROOT/wp-content/mu-plugins/cm-bk-nested.php"
for t in "${TOOLS[@]}"; do
    check "$t: not in a batch, and the rest of it is answered" "$(bpost "$AT" "[$(one 1 "$t" "${ARGS[$t]}"),$(one 2 get-hq-status '{}')]" | jq -c '[.[] | [.id, .error.code, (.result != null)]]')" '[[1,-32600,false],[2,null,true]]'
done

check 'a refused try is in the activity log' "$(wpe 'global $wpdb; echo $wpdb->get_var("SELECT COUNT(*) > 0 FROM {$wpdb->prefix}cm_ai_log WHERE ability = \"classic-monks/backup-read-files\" AND status <> \"ok\"");')" 1
# Losing "operator" (the admin's screen, or a new grant) ends it at once.
F=$(jq -r .family <<<"$OP")
wpe "WPSHQ_MCP_Approvals::save_flag(WPSHQ_MCP_Approvals::OPERATOR_META, 1, 'oauth:$F', null);" >/dev/null
check 'no longer the app: refused' "$(bcall "$AT" backup-start)" '~Unknown tool'
wpe "WPSHQ_MCP_Approvals::save_flag(WPSHQ_MCP_Approvals::OPERATOR_META, 1, 'oauth:$F', true);" >/dev/null

if [[ -z $MYSQL ]]; then
    for t in "${TOOLS[@]}"; do
        R=$(bcall "$AT" "$t" "${ARGS[$t]}")
        check "$t: SQLite is said plainly" "$(jq -c '.result | [.isError, .structuredContent.code, .structuredContent.error]' <<<"$R")" '[true,"cm_backup_database","This site doesn'"'"'t keep its data in MySQL or MariaDB the usual way, so it can'"'"'t be backed up from here."]'
        check "$t: and nothing else came along" "$(ran "$R")" refused
    done
else
    # Reading without backup-start leaves one line per tool, without what was read; after backup-start none.
    LOG='global $wpdb; echo json_encode($wpdb->get_results("SELECT ability a, status s, result_summary r FROM {$wpdb->prefix}cm_ai_log WHERE client_label LIKE \"WP Sites HQ%\" ORDER BY id", ARRAY_N));'
    EMPTY='global $wpdb; $wpdb->query("DELETE FROM {$wpdb->prefix}cm_ai_log");'
    quiet() { for _ in 1 2; do for t in backup-read-files backup-read-rows; do bcall "$AT" "$t" "${ARGS[$t]}" >/dev/null; done; done; wpe "$LOG" | jq -c '[.[] | [.[0][14:], .[1], (.[2] | test("DB_|sha256"))]]'; }
    wpe "$EMPTY" >/dev/null
    check 'reading without starting a backup is in the log' "$(quiet)" '[["backup-read-files","ok",false],["backup-read-rows","ok",false]]'
    wpe 'global $wpdb; $wpdb->query("UPDATE {$wpdb->prefix}cm_ai_log SET created_at = created_at - INTERVAL 7 HOUR");' >/dev/null
    check 'and again hours later' "$(quiet | jq length)" 4
    wpe "$EMPTY" >/dev/null; bcall "$AT" backup-start >/dev/null
    check 'after a start only the start is' "$(quiet | jq -c 'map(.[0])')" '["backup-start"]'
    # A host that turns chdir() off: a second server on the same site.
    php -d disable_functions=chdir -S "127.0.0.1:$((${SITE##*:} + 50))" -t "$SITE_ROOT" "$(dirname "$0")/router.php" >/dev/null 2>&1 & NOCHDIR=$!
    for _ in $(seq 50); do curl -s -o /dev/null "127.0.0.1:$((${SITE##*:} + 50))/" && break; sleep 0.1; done
    for t in "${TOOLS[@]}"; do
        check "$t: a host without chdir() is told so" "$(curl -s -H "Host: ${SITE#*://}" -H "Authorization: Bearer $AT" -H 'Content-Type: application/json' -d "$(one 1 "$t" "${ARGS[$t]}")" "http://127.0.0.1:$((${SITE##*:} + 50))/wp-json/classic-monks/v1/mcp" | jq -r .result.structuredContent.code)" cm_backup_chdir
    done
    kill "$NOCHDIR"
    check "the app's own sign-in may" "$(bcall "$AT" backup-start | jq -c '.result | [(.isError // false), (.structuredContent.roots | length > 0)]')" '[false,true]'
fi

if [[ -n $NET ]]; then
    # The app's sign-in of a network administrator, but on another site of the network.
    SUB=$SITE/cmsub
    (cd "$SITE_ROOT" && $WP_CMD site create --slug=cmsub --quiet >/dev/null 2>&1)
    sube() { (cd "$SITE_ROOT" && $WP_CMD --url="$SUB" eval "$1" 2>/dev/null); }
    sube 'update_option("cm_mcp_enabled", 1); update_option("permalink_structure", "/%postname%/"); flush_rewrite_rules();' >/dev/null
    ST=$(sube 'global $wpdb; $t = "cmat_" . bin2hex(random_bytes(32)); $f = bin2hex(random_bytes(16)); $wpdb->insert($wpdb->prefix . "cm_mcp_oauth_tokens", ["token_hash" => hash("sha256", $t), "type" => "access", "family" => $f, "user_id" => 1, "client_key" => "x", "client_name" => "WP Sites HQ", "resource" => WPSHQ_MCP_Server::endpoint_url(), "created_at" => time(), "expires_at" => time() + 3600]); WPSHQ_MCP_Server::save_connection_settings(1, "oauth:$f", "full", array_keys(WPSHQ_MCP_Server::toolsets())); WPSHQ_MCP_Approvals::make_operator(1, "oauth:$f"); echo $t;')
    srpc() { curl -sk -H "Authorization: Bearer $ST" -H 'Content-Type: application/json' -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":$2}" "$SUB/wp-json/classic-monks/v1/mcp"; }
    check 'sub-site: the sign-in works'       "$(srpc tools/list '{}')" '~"name":"create-login-link"'
    check 'sub-site: it does not see them'    "$(names "$(srpc tools/list '{}')")" ''
    for t in "${TOOLS[@]}"; do
        what='Back it up'; [[ $t == restore-begin ]] && what='Restore it'
        check "$t: on a sub-site" "$(srpc tools/call "{\"name\":\"$t\",\"arguments\":${ARGS[$t]}}" | jq -c '.result.structuredContent | [.code, .error]')" "[\"cm_network_site\",\"This is one site in a network. $what from ${SITE#*://}.\"]"
    done
    # Administrator of the main site, but not of the network.
    wpe "(new WP_User(0, 'cm_bk'))->set_role('administrator');" >/dev/null
    check 'a site administrator of a network does not see them' "$(names "$(brpc "$DT" tools/list)")" ''
    for t in "${TOOLS[@]}"; do check "$t: a site administrator of a network" "$(ran "$(bcall "$DT" "$t" "${ARGS[$t]}")")" refused; done
fi

wpe "require_once ABSPATH . 'wp-admin/includes/user.php'; wp_delete_user(get_user_by('login', 'cm_bk')->ID, 1);" >/dev/null
for g in "$OP" "$AG" "$RO" "$DEMOTED"; do revoke_grant "$(jq -r .family <<<"$g")"; done
rm -f "${OAUTH_JARS[@]}"
done_checks
