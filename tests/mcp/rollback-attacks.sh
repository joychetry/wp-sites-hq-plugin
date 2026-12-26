#!/usr/bin/env bash
# Safe updates under attack and under bad luck: version drift, check paths that lead elsewhere, a site that cannot load
# its own pages, a request that dies during the check, links in plugins, no room for a copy.
# Run: bash tests/mcp/rollback-attacks.sh
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/oauth-lib.sh"
. "$(dirname "$0")/rollback-lib.sh"

# --- expect_version
reset_fixtures; state "$(offer_php plugins $PF plugin-good) $(offer_php themes cm-rb-child cm-rb-child-good)"
R=$(plugin_up ',"expect_version":"1.05"')
check 'expect_version mismatch: said so' "$(sc "$R" '[.updated, .offered, .version, .message]')" '[false,"1.1","1.0","Version 1.1 is offered now, not 1.05, so nothing was changed."]'
R=$(op update-theme '{"stylesheet":"cm-rb-child","expect_version":"2"}')
check 'theme expect_version mismatch: said so' "$(sc "$R" '[.updated, .offered, .version, .message]')" '[false,"1.1","1.0","Version 1.1 is offered now, not 2, so nothing was changed."]'
check 'expect_version mismatch: nothing changed' "$(ver plugins/$PF) $(ver themes/cm-rb-child/style.css)" '1.0 1.0'

# --- Attacks on the check paths: refused before anything runs, and no request leaves
: >"$UP/requests.log"
for p in '//evil.example/' 'http://evil.example/' '/\evil.example' '/a b' $'/shop/\n' $'/shop/\r\nHost: evil.example' $'/a\tb' '/x?u=http://evil.example' '/../other-site/' '/a/..' '/%2e%2e/x' '/a%2f..%2fx' 'shop' '' "/$(printf 'a%.0s' {1..200})"; do
    A=$(jq -nc --arg p "$p" --arg f $PF '{plugin_file: $f, safe: true, check_paths: [$p]}')
    check "check path $(jq -nc --arg p "${p:0:30}" '$p') is refused" "$(op update-plugin "$A" | jq -r .result.isError)" true
done
check 'six check paths are refused' "$(op update-plugin "{\"plugin_file\":\"$PF\",\"check_paths\":[\"/a\",\"/b\",\"/c\",\"/d\",\"/e\",\"/f\"]}" | jq -r .result.isError)" true
check 'a bad path is refused for themes, and without safe' "$(op update-theme '{"stylesheet":"cm-rb-child","check_paths":["//evil.example/"]}')" '~must start with a single'
check 'nothing was requested or changed' "$(wc -c <"$UP/requests.log" | tr -d ' ') $(ver plugins/$PF)" '0 1.0'

# --- The site cannot load its own pages: the update goes ahead, unchecked
state "update_option('cm_rb_http', 'blocked');"
R=$(plugin_up '')
check 'loopback blocked: updated, and says nothing was checked' "$(sc "$R" '[.updated, .checked, .rolled_back, .status, .unchecked_paths, .version]')" '[true,false,false,0,["/","/?rest_route=/","/shop/"],"1.1"]'
reset_fixtures; state "update_option('cm_rb_http', 'throw');"
check 'a throwing HTTP hook does not stop the update' "$(sc "$(plugin_up '')" '[.updated, .checked, .version]')" '[true,false,"1.1"]'

# --- WordPress empties its temporary backup folder while the site is checked: the old version still comes back
reset_fixtures; offer plugins $PF plugin-shop; state "update_option('cm_rb_http', 'cleanup');"
check 'WordPress cleans up during the check: still put back' "$(sc "$(plugin_up '')" '[.rolled_back, .failed_path, .version, .active]') $(ver plugins/$PF) $(leftovers)" '[true,"/shop/","1.0",true] 1.0 0'
reset_fixtures; offer plugins $PF plugin-good; state "update_option('cm_rb_http', 'cleanup');"
check '... and a good update still keeps it' "$(sc "$(plugin_up '')" '[.updated, .checked, .kept]') $(leftovers)" '[true,true,true] 0'

# --- The request dies while it checks: maintenance mode ends anyway
for m in fatal timeout; do
    reset_fixtures; state "update_option('cm_rb_http', '$m');"
    R=$(plugin_up '')
    check "$m during the check: the request dies" "$([[ $R == *structuredContent* ]] && echo answered || echo died)" died
    no_maintenance "$m during the check"
done

# --- No copy can be kept: the update still counts
reset_fixtures
K=$(kept_dir)
chmod 555 "$K/plugins"
R=$(plugin_up '')
check 'the kept folder is read-only: updated, not kept' "$(sc "$R" '[.updated, .checked, .kept, .version]')" '[true,true,false,"1.1"]'
check 'and no copy is offered' "$(kept_version plugin $PF)" null
chmod 755 "$K/plugins"
mv "$K" "$UP/kept-aside"; echo full >"$K"; reset_fixtures
check 'the kept folder cannot be made: updated, not kept' "$(sc "$(plugin_up '')" '[.updated, .kept, .version]')" '[true,false,"1.1"]'
rm -f "${K:?}"
check 'nothing left in the temporary backup' "$(leftovers)" 0

# --- Links: WordPress deletes through them, so an update must not take what they point to along
reset_fixtures
VICTIM="$UP/victim"; mkdir -p "$VICTIM"; echo safe >"$VICTIM/file.txt"
ln -s "$VICTIM" "$PLUGINS/cm-rb-plugin/link"
check 'a plugin with a link inside: updated and kept' "$(sc "$(plugin_up '')" '[.updated, .kept]')" '[true,true]'
wpe '$i = get_site_option("wpshq_kept"); foreach ($i as &$e) $e["at"] = time() - 15 * DAY_IN_SECONDS; update_site_option("wpshq_kept", $i); do_action("wpshq_kept_prune");' >/dev/null
check 'its copy expires, the linked folder stays' "$(ls "$(kept_dir)/plugins" | wc -l | tr -d ' ') $(cat "$VICTIM/file.txt")" '0 safe'
reset_fixtures
mv "$PLUGINS/cm-rb-plugin" "$UP/linked"; ln -s "$UP/linked" "$PLUGINS/cm-rb-plugin"
check 'a linked plugin folder: updated, not kept' "$(sc "$(plugin_up '')" '[.updated, .kept, .version]')" '[true,false,"1.1"]'
check 'and the folder it pointed to is untouched' "$(sed -n 's/^ \* Version: //p' "$UP/linked/cm-rb-plugin.php") $(ls "$UP/linked/assets")" '1.0 old.txt'
# A store swapped for a link is not followed.
K=$(kept_dir); mv "$K" "$UP/kept-aside2"; ln -s "$VICTIM" "$K"; reset_fixtures
check 'a store that is a link is not used' "$(sc "$(plugin_up '')" '[.updated, .kept]') $(ls "$VICTIM")" '[true,true] file.txt'
check 'a new one is' "$([[ $(kept_dir) != "$K" && -d $(kept_dir) ]] && echo new)" new
rm -f "${K:?}"

done_checks
