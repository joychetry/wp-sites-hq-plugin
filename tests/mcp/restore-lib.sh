#!/usr/bin/env bash
# For the restore*.sh suites: a site worth restoring, and damage. Source after lib.sh and backup-lib.sh.
CONTENT=$SITE_ROOT/wp-content
export RS_STATE=$WORK/door.json
rs() { python3 "$HERE/restore-client.py" "$@" 2>&1; }
ask() { rs ask "$1"; }
[[ $SITE == http://127.0.0.1:* ]] || { echo "refusing to restore a site that isn't on this computer: $SITE"; exit 1; }
(cd "$SITE_ROOT" && $WP_CMD config set DISABLE_WP_CRON true --raw --quiet) # cron writes in any request, not only in these

# A plugin with folders, uploads, tables with foreign keys (their names are the only ones in a database), and one of an engine that can't take rows back.
rs_site() {
    local p=$CONTENT/plugins/cm-shop u=$CONTENT/uploads/cmrs
    mkdir -p "$p/inc/deep" "$u/2026/empty" "$u/turned/in"
    printf '<?php\n/* Plugin Name: CM Shop */\n// v1\n' >"$p/cm-shop.php"; echo '<?php // a' >"$p/inc/a.php"; echo '<?php // b' >"$p/inc/deep/b.php"; : >"$p/inc/zero"
    head -c 1500000 /dev/urandom >"$u/2026/big.bin"; printf x >"$u/ünï \"'&.txt"; printf x >"$u/"$'bad\xff.txt'; printf plain >"$u/turned/in/file.txt"; printf file >"$u/was-file"
    chmod 640 "$u/was-file"; touch -d '2001-02-03 04:05:06' "$u/was-file"; chmod 750 "$u/2026/empty"
    sql "DROP TABLE IF EXISTS wp_cm_line, wp_cm_order, wp_cm_old, wp_cm_later;
        CREATE TABLE wp_cm_order (id INT PRIMARY KEY AUTO_INCREMENT, who VARCHAR(50) NOT NULL, total DECIMAL(9,2)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
        CREATE TABLE wp_cm_line (id INT PRIMARY KEY AUTO_INCREMENT, order_id INT NOT NULL, what TEXT, twice INT GENERATED ALWAYS AS (CHAR_LENGTH(what)) STORED, CONSTRAINT wp_cm_line_ibfk_1 FOREIGN KEY (order_id) REFERENCES wp_cm_order (id) ON DELETE CASCADE) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
        CREATE TABLE wp_cm_old (n INT NOT NULL, t VARCHAR(20)) ENGINE=MyISAM DEFAULT CHARSET=latin1;
        INSERT INTO wp_cm_order (who, total) VALUES ('Ann ''q'' \\\\', 1.50), ('Bob\\n', 2), ('🎉', NULL);
        INSERT INTO wp_cm_line (order_id, what) VALUES (1, 'x'), (1, NULL), (3, 'ü');
        INSERT INTO wp_cm_old VALUES (1, 'é'), (2, NULL)" >/dev/null
    wpe 'activate_plugin("cm-shop/cm-shop.php"); $p = wp_insert_post(["post_title" => "Before the backup", "post_status" => "publish", "post_content" => "good"]); update_option("cm_rs", "before"); update_option("cm_rs_post", $p); wp_insert_comment(["comment_post_ID" => $p, "comment_content" => "before"]);' >/dev/null
}
# What an attacker, a careless person and a week of orders do to it.
rs_damage() {
    local p=$CONTENT/plugins/cm-shop u=$CONTENT/uploads/cmrs
    rm -r "$p"; mkdir -p "$CONTENT/plugins/evil/sub" "$u/new"; echo '<?php // shell' >"$CONTENT/plugins/evil/sub/x.php"; ln -s /etc/passwd "$CONTENT/plugins/evil-link"
    echo '<?php // shell' >"$u/2026/image.php"; echo '<?php // shell' >"$SITE_ROOT/wp-admin/evil.php"; printf 'new' >"$u/new/order.pdf"
    printf '\n// injected\n' >>"$SITE_ROOT/index.php"; cp -p "$SITE_ROOT/wp-includes/version.php" "$WORK/version"; sed -i 's/@since/@SINCE/' "$SITE_ROOT/wp-includes/version.php"; touch -r "$WORK/version" "$SITE_ROOT/wp-includes/version.php" # same size, same time
    printf FILE >"$u/was-file"; touch -d '2001-02-03 04:05:06' "$u/was-file"
    rm -r "$u/turned"; ln -s /tmp "$u/turned"; rm "$u/2026/big.bin"; mkdir "$u/2026/big.bin"; echo in >"$u/2026/big.bin/in"; rmdir "$u/2026/empty"
    sql "DELETE FROM wp_cm_order WHERE id = 1; INSERT INTO wp_cm_order (who) VALUES ('later'); ALTER TABLE wp_cm_old ADD extra INT DEFAULT 5; CREATE TABLE wp_cm_later (id INT PRIMARY KEY, order_id INT, FOREIGN KEY (order_id) REFERENCES wp_cm_order (id)) ENGINE=InnoDB; INSERT INTO wp_cm_later VALUES (1, 4)" >/dev/null
    wpe 'deactivate_plugins("cm-shop/cm-shop.php", true); wp_update_post(["ID" => get_option("cm_rs_post"), "post_content" => "hacked"]); $p = wp_insert_post(["post_title" => "After the backup", "post_status" => "publish"]); wp_insert_comment(["comment_post_ID" => $p, "comment_content" => "after"]); update_option("cm_rs", "after"); update_option("blogname", "Hacked"); wp_insert_user(["user_login" => "later", "user_pass" => "x", "user_email" => "later@example.com"]);' >/dev/null
}
rs_clean() {
    rm -rf "$CONTENT/plugins/cm-shop" "$CONTENT/plugins/evil" "$CONTENT/plugins/evil-link" "$CONTENT/uploads/cmrs" "$SITE_ROOT/wp-admin/evil.php" "${CONTENT:?}"/wpshq-restore-* "${SITE_ROOT:?}"/wpshq-restore-*.php
}
