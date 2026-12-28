#!/usr/bin/env bash
# As restore-kill.sh, for the restore file a person puts there: PHP is killed right before every single change. First on a
# damaged site whose wp-config.php is written anew with another login, then on one with nothing there at all: no file, no table.
# Run: CM_DB=mariadb bash tests/mcp/ci.sh restore-hand-kill   (KILL_EVERY=4 KILL_FIRST=2: 2, 6, 10 and so on; KILL_ONLY=empty: the second)
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/backup-lib.sh"
. "$(dirname "$0")/restore-lib.sh"
. "$(dirname "$0")/restore-hand-lib.sh"
hand_backup
# A backup of only some files: PHP dies a few times for each, and a WordPress has thousands.
python3 - "$WORK/b/backup.json" <<'PY'
import json, re, sys
j = json.load(open(sys.argv[1])); w = j["lists"]["wordpress"]
few = lambda p: p.startswith("b64:") or re.match(r"(index\.php|wp-config\.php|\.user\.ini|\.htaccess|cm-.*|wp-content/(plugins/cm-shop|uploads/cmrs)(/.*)?)$", p)
w["files"] = [f for f in w["files"] if few(f["path"])]
w["folders"] = [f for f in w["folders"] if few(f["path"]) or f["path"] in ("wp-content", "wp-content/plugins", "wp-content/uploads")]
json.dump(j, open(sys.argv[1], "w"))
PY
killed() { # LABEL WHERE-THE-LOGIN-COMES-FROM [TYPED]
    ask '{"do":"open"}' >/dev/null; check "$1: the database is chosen" "$(rs use "$2" "$WORK/b" "${3:-}" | jq -r .use.config)" "$([[ $2 == typed ]] && echo changed || echo backup)"
    SENT=$(rs send "$WORK/b"); echo "plan: $SENT"
    K=$(rs kills "$WORK/b" "$SITE_ROOT" "${KILL_EVERY:-1}" "${KILL_FIRST:-1}"); echo "kills: $(jq -c 'del(.wrong)' <<<"$K" 2>/dev/null || echo "$K")"
    check "$1: many moments to die in" "$(jq -c '.points.switch > 50 and .points.undo > 50' <<<"$K" 2>/dev/null)" true
    check "$1: from every one of them it gets whole again, both ways" "$(jq -c '.wrong' <<<"$K" 2>/dev/null || echo "$K")" '[]'
    check "$1: then all of it can be thrown away" "$(rs discard | jq -c .)" '{"done":true,"file_left":false}'
    check "$1: and nothing is left" "$(find "$SITE_ROOT" -name 'wpshq-restore-*' -o -name .maintenance; sql 'SHOW TABLES' | grep wpshq)" ''
}
if [[ ${KILL_ONLY:-damaged} == damaged ]]; then
    mariadb_sql -e "DROP USER IF EXISTS cm_typed@'127.0.0.1'; CREATE USER cm_typed@'127.0.0.1' IDENTIFIED BY 'hush'; GRANT ALL ON wp.* TO cm_typed@'127.0.0.1'"
    rs_damage; find "$SITE_ROOT/wp-admin" "$SITE_ROOT/wp-includes" "$CONTENT/plugins/wp-sites-hq" "$CONTENT/themes" "$CONTENT/plugins/akismet" -delete 2>/dev/null; printf '<?php\n// half a fi' >"$SITE_ROOT/wp-config.php"
    rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; killed damaged typed "{\"DB_NAME\":\"wp\",\"DB_USER\":\"cm_typed\",\"DB_PASSWORD\":\"hush\",\"DB_HOST\":\"127.0.0.1:$DB_PORT\"}"
    check 'damaged: the password is nowhere' "$(grep -rlF "hush" "$SITE_ROOT" | wc -l) $(cat "$SITE_ROOT/wp-config.php")" $'0 <?php\n// half a fi'
fi
if [[ ${KILL_ONLY:-empty} == empty ]]; then
    dead; rs hand "$WORK/b" "$SITE_ROOT" >/dev/null; killed empty backup
    check 'empty: it is empty again' "$(ls -A "$SITE_ROOT") $(sql 'SHOW TABLES' | wc -l)" ' 0'
fi
mariadb_sql -e "DROP DATABASE IF EXISTS wp_loaded; DROP USER IF EXISTS cm_typed@'127.0.0.1'"
hand_done
