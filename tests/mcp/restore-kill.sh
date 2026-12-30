#!/usr/bin/env bash
# PHP is killed right before every single change the switch and the undo of a restore make. From each of those moments both
# "Continue" and "Put everything back" have to give a whole site: every file, link and folder, every table and row, and no
# maintenance page. Both are pressed twice. Run: CM_DB=mariadb bash tests/mcp/ci.sh restore-kill   (KILL_EVERY=4 KILL_FIRST=2: 2, 6, 10 and so on)
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
rs_site; kept_cache; mkdir -p "$CONTENT/cache"
curl -s "$SITE/" >/dev/null
ENDED=$(connect admin admin 'Ended since' -d scope=full -d 'toolsets[]=site')
rs backup "$WORK/b" >/dev/null
rs_damage
revoke_grant "$(jq -r .family <<<"$ENDED")"; SINCE=$(connect admin admin 'Connected since' -d scope=read -d 'toolsets[]=site')
check 'the restore file is there' "$(rs begin | jq -c 'has("url")')" true
SENT=$(rs send "$WORK/b"); echo "plan: $SENT"
check 'everything is sent and loaded' "$(jq -c '.lines > 12 and .tables > 15' <<<"$SENT")" true
K=$(rs kills "$WORK/b" "$SITE_ROOT" "${KILL_EVERY:-1}" "${KILL_FIRST:-1}"); echo "kills: $(jq -c 'del(.wrong)' <<<"$K" 2>/dev/null || echo "$K")"
check 'the switch and the undo have many moments to die in' "$(jq -c '.points.switch > 60 and .points.undo > 60' <<<"$K" 2>/dev/null)" true
check 'from every one of them the site gets whole again, both ways' "$(jq -c '.wrong' <<<"$K" 2>/dev/null || echo "$K")" '[]'
check 'the object cache is cleared, but for the times PHP dies at it' "$(jq -c .cached <<<"$K" 2>/dev/null)" '["cleared","failed"]'
check 'and nothing keeps the maintenance page' "$(ls "$SITE_ROOT/.maintenance" 2>/dev/null)" ''
check 'then all of it can be thrown away' "$(rs discard)" '{"done": true}'
check 'the site answers' "$(code "$SITE/")" 200 # and clears its caches
check 'and nothing is left' "$(find "$SITE_ROOT" -name 'wpshq-restore-*' ! -name wpshq-restore-done.php; sql 'SHOW TABLES' | grep wpshq)" ''
rm -rf "$CONTENT/object-cache.php" "$CONTENT/cache"; rs_clean; revoke_grant "$(jq -r .family <<<"$SINCE")"; mariadb_sql -e 'DROP DATABASE IF EXISTS wp_loaded'; backup_done
