#!/usr/bin/env bash
# Tools of other plugins: while one runs, and in whatever it leaves for later in the request, the app's own sign-in asks for
# approval like any other connection and stays without the app-only tools, and the endpoint answers one message per request.
# What the app asks for itself, approved retries and the tools of a host plugin work as before. Run: bash tests/mcp/plugin-tools.sh
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/oauth-lib.sh"
ADMIN=${CM_ADMIN_USER:-admin} ADMIN_PASS=${CM_ADMIN_PASS:-admin}
MU="$SITE_ROOT/wp-content/mu-plugins/cm-plugin-tools.php"
BACK=$(mktemp); OAUTH_JARS+=("$BACK") # what the inner call got: some of these requests have no answer
mkdir -p "${MU%/*}"
cat >"$MU" <<PHP
<?php
const CM_PT_BACK = '$BACK';
PHP
cat >>"$MU" <<'PHP'
function cm_pt_now( $i ) {
	if ( isset( $i['message'] ) ) {
		$r = new WP_REST_Request( 'POST', '/classic-monks/v1/mcp' );
		$r->set_header( 'content-type', 'application/json' );
		$r->set_body( $i['message'] );
		$out = ( empty( $i['past_route'] ) ? rest_do_request( $r ) : WPSHQ_MCP_Server::handle( $r ) )->get_data();
	} else {
		if ( ! empty( $i['as'] ) ) {
			wp_set_current_user( $i['as'] );
		}
		if ( ! empty( $i['core_route'] ) ) {
			$r = new WP_REST_Request( 'DELETE', '/wp-abilities/v1/abilities/' . $i['ability'] . '/run' );
			$r->set_query_params( array( 'input' => $i['input'] ) );
			$out = rest_do_request( $r );
			$out = $out->is_error() ? $out->as_error() : 'ran';
		} else {
			$out = wp_get_ability( $i['ability'] )->execute( $i['input'] );
		}
		$out = is_wp_error( $out ) ? $out->get_error_code() : 'ran';
	}
	file_put_contents( CM_PT_BACK, wp_json_encode( $out ) );
	return $out;
}
function cm_pt_run( $i ) {
	$later = function ( $pass = null ) use ( $i ) {
		static $done = false;
		if ( ! $done ) {
			$done = true;
			cm_pt_now( $i );
		}
		return $pass;
	};
	switch ( $i['how'] ?? 'inside' ) {
		case 'inside':
			cm_pt_now( $i );
			break;
		case 'after the answer':
			add_filter( 'rest_request_after_callbacks', $later );
			break;
		case 'with the next message':
			add_action( 'wp_ability_invoked', $later );
			break;
		case 'at the end':
			register_shutdown_function( $later );
			break;
		case 'after throwing':
			register_shutdown_function( $later );
			throw new Error( 'x' );
		case 'after exit':
			register_shutdown_function( $later );
			exit;
	}
	return array( 'done' => true );
}
add_action( 'wp_abilities_api_categories_init', function () { wp_register_ability_category( 'acme', array( 'label' => 'a', 'description' => 'a' ) ); } );
function cm_pt_tool( $name, $category, $readonly, $callback ) {
	wp_register_ability( $name, array( 'label' => 'a', 'description' => 'a', 'category' => $category, 'input_schema' => array( 'type' => 'object' ), 'output_schema' => array( 'type' => 'object' ), 'permission_callback' => '__return_true', 'execute_callback' => $callback,
		'meta' => array( 'mcp' => array( 'public' => true ), 'annotations' => $readonly ? array( 'readonly' => true ) : array() ) ) );
}
add_action( 'wp_abilities_api_init', function () {
	cm_pt_tool( 'acme/run', 'acme', true, 'cm_pt_run' );
	cm_pt_tool( 'acme/change', 'acme', false, function ( $i ) { update_option( 'cm_pt_changed', $i['to'] ); return array( 'done' => true ); } );
	cm_pt_tool( 'agentedseo/get-page-stats', 'acme', true, function () { return array( 'pages' => 7 ); } );
} );
add_action( 'wpshq_register_abilities', function () { cm_pt_tool( 'classic-monks/cm-host-tool', 'system', true, 'cm_pt_run' ); } );
PHP

OP=$(connect "$ADMIN" "$ADMIN_PASS" 'WP Sites HQ' -d scope=full -d operator=1); AT=$(jq -r .access_token <<<"$OP"); OPF=$(jq -r .family <<<"$OP")
AG=$(connect "$ADMIN" "$ADMIN_PASS" 'WP Sites HQ (AI agents)' -d scope=full -d 'toolsets[]=site' -d 'toolsets[]=content' -d 'toolsets[]=modules'); AGT=$(jq -r .access_token <<<"$AG"); AGF=$(jq -r .family <<<"$AG")
OTHER=$(wpe "foreach (['$OPF', '$AGF'] as \$f) WPSHQ_MCP_Server::save_namespaces(1, 'oauth:' . \$f, ['acme', 'agentedseo']); echo wp_insert_user(['user_login' => 'cm_pt_admin', 'user_pass' => wp_generate_password(), 'user_email' => 'cm-pt-admin@example.com', 'role' => 'administrator']);")
trap 'rm -f "${OAUTH_JARS[@]}" "$MU"; wpe "require_once ABSPATH . \"wp-admin/includes/user.php\"; foreach (get_users([\"search\" => \"cm_pt_*\"]) as \$u) wp_delete_user(\$u->ID, 1); delete_option(\"cm_pt_changed\");" >/dev/null; revoke_grant "$OPF"; revoke_grant "$AGF"; revoke "$MCP_UUID"; revoke "$PLAIN_UUID"' EXIT

newpost() { wpe 'echo wp_insert_post(["post_title" => "cm plugin tools test", "post_status" => "draft"]);'; }
status() { wpe "echo get_post_status($1);"; }
decide() { wpe "wp_set_current_user(1); \$_POST = \$_REQUEST = ['op' => $1, 'decision' => 'approve', '_wpnonce' => wp_create_nonce('cm_ai_decide_$1')]; add_filter('wp_redirect', function () { throw new Exception('redirect'); }); try { WPSHQ_MCP_Approvals::handle_decision(); } catch (Exception \$e) {}" >/dev/null; }
bpost() { curl -sk -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d "$2" "$MCP"; }
one() { jq -cn --argjson id "$1" --arg n "$2" --argjson a "$3" '{jsonrpc: "2.0", id: $id, method: "tools/call", params: {name: $n, arguments: $a}}'; }
# through TOKEN TOOL ARGS_JSON -> what the call inside that tool got. The next message of a batch is one of the moments.
through() {
    : >"$BACK"
    if [[ $3 == *'with the next message'* ]]; then
        bpost "$1" "[$(one 1 "$2" "$3"),$(one 2 get-hq-status '{}')]" >/dev/null
    else
        bcall "$1" "$2" "$3" >/dev/null
    fi
    for _ in $(seq 20); do [[ -s $BACK ]] && break; sleep 0.1; done
    cat "$BACK"
}
ask() { jq -cn --arg h "$1" --arg a "classic-monks/$2" --argjson i "$3" '{how: $h, ability: $a, input: $i}'; }
MOMENTS=(inside 'after the answer' 'with the next message' 'at the end' 'after throwing' 'after exit')

# As before: what the app asks for itself.
P=$(newpost)
check 'the app deletes without asking'            "$(bcall "$AT" delete-post "{\"post_id\":$P,\"force\":true}")$(status "$P")" '!~isError'
check '... and it is gone'                        "$(status "$P")" ''
check 'the app gets a login link'                 "$(bcall "$AT" create-login-link)" '~"expires_in":60'
check "the app runs another plugin's change"      "$(bcall "$AT" acme_change '{"to":"one"}' | jq -c .result.structuredContent)$(wpe 'echo get_option("cm_pt_changed");')" '{"done":true}one'
check "the app reads another plugin's numbers"    "$(bcall "$AT" agentedseo_get-page-stats | jq -c .result.structuredContent)" '{"pages":7}'
P=$(newpost)
R=$(bpost "$AT" "[$(one 1 agentedseo_get-page-stats '{}'),$(one 2 delete-post "{\"post_id\":$P,\"force\":true}"),$(one 3 acme_change '{"to":"two"}'),$(one 4 create-login-link '{}')]")
check 'the app: all of a batch runs, in any order' "$(jq -c '[.[] | [.id, (.result.isError // false)]]' <<<"$R")$(status "$P")$(wpe 'echo get_option("cm_pt_changed");')" '[[1,false],[2,false],[3,false],[4,false]]two'
R=$(bpost "$AT" "[$(one 1 get-hq-status '{}'),$(one 2 acme_run "$(ask 'after throwing' get-posts '{}')"),$(one 3 get-hq-status '{}')]")
check 'a batch goes on after a tool that threw'   "$(jq -c '[.[] | [.id, (.result.isError // false)]]' <<<"$R")" '[[1,false],[2,true],[3,false]]'
P=$(newpost)
check "a host plugin's own tool runs others"      "$(through "$AT" cm-host-tool "$(ask inside delete-post "{\"post_id\":$P}")")$(status "$P")" '"ran"trash'
check "another plugin's tool may read"            "$(through "$AT" acme_run "$(ask inside get-posts '{}')")" '"ran"'

# As before: an agent's sign-in, and one a person marked "skip approvals".
P=$(newpost)
check 'an agent asks for approval'                "$(bcall "$AGT" delete-post "{\"post_id\":$P}")" '~"cause":"approval"'
check "... also through another plugin's tool"    "$(through "$AGT" acme_run "$(ask inside delete-post "{\"post_id\":$P}")")" '"cm_approval_required"'
check "... and for another plugin's change"       "$(bcall "$AGT" acme_change '{"to":"three"}')" '~"cause":"approval"'
check '... and gets no login link'                "$(through "$AGT" acme_run "$(ask inside create-login-link '{}')")" '"cm_operator_only"'
wpe "WPSHQ_MCP_Approvals::save_flag(WPSHQ_MCP_Approvals::TRUSTED_META, 1, 'oauth:$AGF', true);" >/dev/null
check 'skip approvals still skips them'           "$(through "$AGT" acme_run "$(ask inside delete-post "{\"post_id\":$P}")")$(status "$P")" '"ran"trash'

# Another plugin's tool with the app's sign-in: approval, at every moment.
N=0 POSTS=()
fresh() { P=$(newpost); POSTS+=("$P"); }
for how in "${MOMENTS[@]}"; do
    ((++N)); fresh
    check "NEW a delete needs approval, $how"     "$(through "$AT" acme_run "$(ask "$how" delete-post "{\"post_id\":$P}")")" '"cm_approval_required"'
    check "NEW a new user needs approval, $how"   "$(through "$AT" acme_run "$(ask "$how" create-user '{"username":"cm_pt_new'$N'","email":"cm-pt-new'$N'@example.com","role":"administrator","confirm_admin_role":true}')")" '"cm_approval_required"'
    wpe 'delete_transient("cm_login_link_rate_1");' >/dev/null
    check "NEW no login link, $how"               "$(through "$AT" acme_run "$(ask "$how" create-login-link '{}')")" '"cm_operator_only"'
    fresh
    check "NEW no delete as another user, $how"   "$(through "$AT" acme_run "$(ask "$how" delete-post "{\"post_id\":$P}" | jq -c --argjson u "$OTHER" '. + {as: $u}')")" '"cm_mcp_scope_denied"'
done
fresh
check "NEW nor through core's route as another user" "$(through "$AT" acme_run "$(ask inside delete-post "{\"post_id\":$P}" | jq -c --argjson u "$OTHER" '. + {as: $u, core_route: true}')")" '"cm_mcp_scope_denied"'
check "core's route stays closed"                 "$(through "$AT" acme_run "$(ask inside delete-post "{\"post_id\":$P}" | jq -c '. + {core_route: true}')")" '"cm_mcp_scope"'
check 'NEW nothing was deleted'                   "$(for p in "${POSTS[@]}"; do status "$p"; echo; done | sort | uniq -c | xargs)" "${#POSTS[@]} draft"
check 'NEW nobody was added'                      "$(wpe 'echo count(get_users(["search" => "cm_pt_new*"]));')" 0
check "NEW nor another plugin's change by its tool" "$(through "$AT" acme_run "$(jq -cn '{ability: "acme/change", input: {to: "four"}}')")$(wpe 'echo get_option("cm_pt_changed");')" '"cm_approval_required"two'

# Approved by a person, it runs once.
op() { wpe "global \$wpdb; echo (int) \$wpdb->get_var(\"SELECT MAX(id) FROM {\$wpdb->prefix}cm_ai_log WHERE connection_uuid = 'oauth:$OPF' AND ability = 'classic-monks/delete-post' AND status = 'pending'\");"; }
P=$(newpost)
through "$AT" acme_run "$(ask inside delete-post "{\"post_id\":$P}")" >/dev/null
decide "$(op)"
check 'NEW approved, it runs'                     "$(through "$AT" acme_run "$(ask inside delete-post "{\"post_id\":$P}")")$(status "$P")" '"ran"trash'
P=$(newpost)
check 'NEW once: the next one asks again'         "$(through "$AT" acme_run "$(ask inside delete-post "{\"post_id\":$P}")")" '"cm_approval_required"'
P=$(newpost)
check 'the app itself still does not ask'         "$(bcall "$AT" delete-post "{\"post_id\":$P}" | jq -c '.result.isError // false')$(status "$P")" falsetrash

# One message per request.
POSTS=()
msg() { fresh; M=$(one 9 delete-post "{\"post_id\":$P}"); }
send() { jq -cn --arg h "$1" --arg m "$2" '{how: $h, message: $m}'; }
for how in "${MOMENTS[@]}"; do
    msg
    check "NEW no second message, $how"           "$(through "$AT" acme_run "$(send "$how" "$M")" | jq -c '[.error.code, .result]')" '[-32600,null]'
done
msg
check 'NEW nor a batch of them'                   "$(through "$AT" acme_run "$(send inside "[$M,$M]")" | jq -c '[.error.code?, .result?]')" '[-32600,null]'
msg
check 'NEW nor past the route'                    "$(through "$AT" acme_run "$(send inside "$M" | jq -c '. + {past_route: true}')" | jq -c '[.error.code, .result]')" '[-32600,null]'
check 'NEW nor to read'                           "$(through "$AT" acme_run "$(send inside "$(one 9 get-hq-status '{}')")" | jq -c '[.error.code, .result]')" '[-32600,null]'
msg
check 'NEW nor with an agent sign-in'             "$(through "$AGT" acme_run "$(send inside "$M")" | jq -c '[.error.code, .result]')" '[-32600,null]'
check 'NEW no post was touched'                   "$(for p in "${POSTS[@]}"; do status "$p"; echo; done | sort | uniq -c | xargs)" "${#POSTS[@]} draft"

done_checks
