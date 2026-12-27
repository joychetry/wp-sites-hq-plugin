-- Tables that are hard to copy, for backup-rows.sh and backup-proof.sh. MariaDB 11.7 or newer.
SET NAMES utf8mb4; SET SESSION sql_mode='NO_AUTO_VALUE_ON_ZERO,NO_UNSIGNED_SUBTRACTION', time_zone='Europe/Berlin', foreign_key_checks=0;

CREATE TABLE wp_cmbk_types (
  id int NOT NULL AUTO_INCREMENT, ti tinyint, bu bigint unsigned, zf int(8) unsigned zerofill, de decimal(65,30), fl float, fm float(7,2), db double, dm double(10,3),
  b1 bit(1), b64 bit(64), d date, dt datetime(6), ts timestamp(3) NULL, tsd timestamp NOT NULL DEFAULT '1999-06-01 12:00:00', t time(2), y year, c char(10), vc varchar(200), tx longtext, bi binary(8), vb varbinary(300), bl longblob,
  en enum('a','b','',"it's"), se set('x','y','z'), js json, uu uuid, i6 inet6, i4 inet4, pt point, ge geometry, ve vector(3),
  hidden int INVISIBLE DEFAULT 7, gv int GENERATED ALWAYS AS (ti + 1) VIRTUAL, gs varchar(220) GENERATED ALWAYS AS (concat(vc, '!')) STORED, `sel``ect 'q" d.ot` text, ex datetime DEFAULT current_timestamp(),
  PRIMARY KEY (id), KEY gs (gs), FULLTEXT KEY tx (tx), CHECK (ti < 127)
) ENGINE=InnoDB AUTO_INCREMENT=900 DEFAULT CHARSET=utf8mb4 COMMENT='it''s `here`';
INSERT INTO wp_cmbk_types (id, ti, bu, zf, de, fl, fm, db, dm, b1, b64, d, dt, ts, t, y, c, vc, tx, bi, vb, bl, en, se, js, uu, i6, i4, pt, ge, ve, hidden, `sel``ect 'q" d.ot`) VALUES
  (0, -128, 18446744073709551615, 42, 12345678901234567890123456789012345.123456789012345678901234567890, 0.1, 12345.67, 1.7976931348623157e308, 1234567.891, b'1', b'1000000000000000000000000000000000000000000000000000000000000001', '0000-00-00', '0000-00-00 00:00:00', '0000-00-00 00:00:00', '-838:59:59.00', 0, 'pad  ', 'emoji 🎉 日本 trailing  ', CONCAT('line\nbreak\r\n\\ back ''q'' "d" `t` ', CHAR(0), CHAR(26), ' ; -- # /* */ %s \\n'), X'00FF00FF00000000', X'00', X'89504E470D0A1A0A0027225C', 'b', 'x,z', '{"a": [1, 2.50, "ü\\n"], "a": null}', '123e4567-e89b-12d3-a456-426655440000', '2001:db8::ff00:42:8329', '10.0.0.1', ST_GeomFromText('POINT(1.5 -2.25)', 4326), ST_GeomFromText('POLYGON((0 0,0 5,5 5,0 0))'), VEC_FromText('[0.1,2,-3.5]'), 8, 'x'),
  (-5, 1, 0, 0, -0.000000000000000000000000000001, -0e0, -1.10, -0e0, 0.0005, b'0', b'0', '2024-02-29', '1000-01-01 00:00:00.000001', '2023-10-29 02:30:00', '00:00:00.01', 1901, '', '', '', X'', X'', X'', '', '', '[]', NULL, '::', '0.0.0.0', NULL, NULL, NULL, NULL, ''),
  (3, 0, 9223372036854775808, 1, 0, 3.4028235e38, 0, 2.2250738585072014e-308, -1e3, NULL, NULL, '9999-12-31', '9999-12-31 23:59:59.999999', '2023-03-26 03:30:00', '838:59:59', 2155, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL),
  (4, 5, 1, 1, 1, 16777217, 1, 5e-324, 1, 1, 1, '0000-01-00', '2020-00-00 10:00:00', '2038-01-19 04:14:07.999', '12:00:00', 2024, 'ÀÉ', 'é', '\'', 'abc', 'abc', 'plain text', 'it''s', 'y', 'null', NULL, NULL, NULL, NULL, NULL, NULL, 0, NULL);
-- The hour that comes twice when summer time ends: two moments, one local time.
SET time_zone='+00:00';
INSERT INTO wp_cmbk_types (id, ts, fl, db) VALUES (10, '2023-10-29 00:30:00', 1.1754944e-38, 0.1), (11, '2023-10-29 01:30:00', 123456.789, 1/3);

-- Every byte, in tables that are not UTF-8.
CREATE TABLE wp_cmbk_latin1 (c char(1) CHARACTER SET latin1 COLLATE latin1_bin NOT NULL, t text CHARACTER SET latin1, PRIMARY KEY (c)) ENGINE=InnoDB DEFAULT CHARSET=latin1;
INSERT INTO wp_cmbk_latin1 SELECT CONVERT(UNHEX(LPAD(HEX(seq), 2, '0')) USING latin1), CONVERT(CONCAT('x', UNHEX(LPAD(HEX(seq), 2, '0')), 'é') USING latin1) FROM seq_0_to_255 WHERE seq <> 32;
CREATE TABLE wp_cmbk_charsets (id int PRIMARY KEY, sj varchar(50) CHARACTER SET cp932, gb varchar(50) CHARACTER SET gbk, u16 varchar(50) CHARACTER SET utf16, u2 varchar(50) CHARACTER SET ucs2, u3 varchar(50) CHARACTER SET utf8mb3, cy varchar(50) CHARACTER SET cp1251, sw varchar(50) CHARACTER SET swe7, as7 varchar(50) CHARACTER SET ascii, en enum('ж','я') CHARACTER SET cp1251);
INSERT INTO wp_cmbk_charsets VALUES (1, _cp932 X'8790', _gbk X'D6D05C', _utf16 X'D83CDF89000A', _ucs2 X'00270041', '日本''', 'жя', _swe7 X'5B5C5D', 'a\\\'\n', 'я'), (2, _cp932 X'81E0', '', '', '', '', '', '', '', NULL), (3, _cp932 X'815C5C', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'ж');

-- Keys of every kind, 300 rows each, so pages end everywhere.
CREATE TABLE wp_cmbk_key_bin (k varbinary(20) PRIMARY KEY, v int) SELECT IF(seq = 1, '', UNHEX(CONCAT(LPAD(HEX(seq % 256), 2, '0'), '00', LPAD(HEX(seq), 4, '0')))) k, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_neg (k bigint PRIMARY KEY, v int) SELECT (CAST(seq AS signed) - 150) * 61489146912365000 k, seq v FROM seq_0_to_300;
CREATE TABLE wp_cmbk_key_big (k bigint unsigned PRIMARY KEY, v int) SELECT 18446744073709551315 + seq k, seq v FROM seq_0_to_300;
CREATE TABLE wp_cmbk_key_date (k date PRIMARY KEY, v int) SELECT IF(seq = 1, '0000-00-00', '2020-01-01' + INTERVAL seq DAY) k, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_ts (k timestamp(6) NOT NULL PRIMARY KEY, v int) SELECT '2023-10-28 20:00:00.000001' + INTERVAL seq * 2 MINUTE k, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_time (k time NOT NULL PRIMARY KEY, v int) SELECT SEC_TO_TIME(seq * 7000 - 1000000) k, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_float (k float NOT NULL PRIMARY KEY, v int) SELECT (seq - 150) / 7 k, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_double (k double NOT NULL PRIMARY KEY, v int) SELECT (seq - 150) / 7e0 * POW(10, seq % 30) k, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_dec (k decimal(30,10) NOT NULL PRIMARY KEY, v int) SELECT (seq - 150) / 7 k, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_two (a int NOT NULL, b varchar(20) NOT NULL, v int, PRIMARY KEY (a, b)) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci SELECT seq % 4 a, CONCAT(ELT(seq % 5 + 1, 'é', 'E', '🎉', 'ß', ''''), seq) b, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_three (a varchar(5) CHARACTER SET latin1 NOT NULL, b float NOT NULL, c date NOT NULL, v int, PRIMARY KEY (a, b, c)) SELECT ELT(seq % 3 + 1, 'ä', 'Z', '') a, (seq % 7) / 3 b, '2020-01-01' + INTERVAL seq DAY c, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_enum (k enum('z','y','x','a') NOT NULL, n int NOT NULL, PRIMARY KEY (k, n)) SELECT ELT(seq % 4 + 1, 'z', 'y', 'x', 'a') k, seq n FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_prefix (k text NOT NULL, v int, PRIMARY KEY (k(12))) DEFAULT CHARSET=utf8mb4 SELECT CONCAT(LPAD(seq * 7919 % 1000, 4, '0'), ' ', REPEAT('é', 20)) k, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_u16 (k varchar(20) CHARACTER SET utf16 NOT NULL PRIMARY KEY, v int) SELECT CONCAT(CHAR(65 + seq % 26), '🎉', seq) k, seq v FROM seq_1_to_300;
-- Unique keys that hold only part of a value: rows that differ after the first kilobyte, or after the indexed part.
CREATE TABLE wp_cmbk_key_long (k varchar(2000) NOT NULL, v int, UNIQUE KEY k (k)) DEFAULT CHARSET=utf8mb4 SELECT CONCAT(REPEAT('a', 1100), LPAD(seq * 7919 % 300, 6, '0')) k, seq v FROM seq_1_to_300; -- MariaDB only
CREATE TABLE wp_cmbk_key_part (k varchar(3000) NOT NULL, v int, UNIQUE KEY k (k(768))) DEFAULT CHARSET=utf8mb4 SELECT CONCAT(REPEAT('a', 740), LPAD(seq * 7919 % 300, 6, '0'), REPEAT('b', 600)) k, seq v FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_down (a varchar(700) NOT NULL, b int NOT NULL, PRIMARY KEY (a, b DESC)) DEFAULT CHARSET=utf8mb4 SELECT REPEAT('é', 600 + seq % 2) a, seq b FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_hash (k varchar(20) NOT NULL, v int, UNIQUE KEY k (k) USING HASH) ENGINE=MEMORY SELECT CONCAT('k', seq) k, seq v FROM seq_1_to_300;
-- Days no calendar has, as some plugins store them.
SET sql_mode = 'ALLOW_INVALID_DATES';
CREATE TABLE wp_cmbk_key_noday (k date NOT NULL PRIMARY KEY, dt datetime DEFAULT '2023-02-29 01:02:03', v int); INSERT INTO wp_cmbk_key_noday VALUES ('2024-01-01', '2024-02-31 10:00:00', 1), ('2024-02-31', NULL, 2), ('2024-03-01', '2023-04-31 23:59:59', 3), ('2024-04-31', '0000-00-00', 4);
SET sql_mode = 'NO_AUTO_VALUE_ON_ZERO,NO_UNSIGNED_SUBTRACTION';
-- NULL in part of a unique key: the same pair can be there twice.
CREATE TABLE wp_cmbk_key_null (a int NOT NULL, b int NULL, v int, UNIQUE KEY ab (a, b)) SELECT seq % 10 a, IF(seq % 3, seq, NULL) b, seq v FROM seq_1_to_300;
-- The first unique key can hold NULL, the second can't.
CREATE TABLE wp_cmbk_key_second (a int NULL, `b.``c'"` int NOT NULL, UNIQUE KEY a (a), UNIQUE KEY `b``x` (`b.``c'"`)) SELECT NULL a, 1000 - seq `b.``c'"` FROM seq_1_to_300;
CREATE TABLE wp_cmbk_key_ignored (a int NOT NULL, b int NOT NULL, UNIQUE KEY b (b), UNIQUE KEY a (a) IGNORED) SELECT seq a, 1000 - seq b FROM seq_1_to_300;
CREATE TABLE wp_cmbk_nokey (a int, b varchar(20), KEY ba (b, a)) SELECT seq % 5 a, REPEAT('x', seq % 3) b FROM seq_1_to_300;
CREATE TABLE wp_cmbk_nokey_myisam (a int, b varchar(20)) ENGINE=MyISAM SELECT seq % 5 a, REPEAT('x', seq % 3) b FROM seq_1_to_300;
CREATE TABLE wp_cmbk_aria (id int PRIMARY KEY, b blob) ENGINE=Aria SELECT seq id, UNHEX(SHA2(seq, 512)) b FROM seq_1_to_300;
CREATE TABLE wp_cmbk_empty (id int PRIMARY KEY);
CREATE TABLE wp_cmbk_parts (id int NOT NULL, y int NOT NULL, PRIMARY KEY (id, y)) PARTITION BY HASH (y) PARTITIONS 3 SELECT seq id, seq % 4 y FROM seq_1_to_300;
CREATE TABLE wp_cmbk_child (id int PRIMARY KEY, two int, CONSTRAINT wp_cmbk_fk FOREIGN KEY (two) REFERENCES wp_cmbk_parent (id) ON DELETE CASCADE);
CREATE TABLE wp_cmbk_parent (id int PRIMARY KEY); INSERT INTO wp_cmbk_parent VALUES (1); INSERT INTO wp_cmbk_child VALUES (1, 1), (2, NULL);
-- Names from hell.
CREATE TABLE `wp_cmbk_a``b'c"d.e f;--` (`x``'".y` int PRIMARY KEY, `select` text); INSERT INTO `wp_cmbk_a``b'c"d.e f;--` VALUES (1, 'one'), (2, NULL);
CREATE TABLE `wp_cmbk_日本é` (`ключ` int PRIMARY KEY); INSERT INTO `wp_cmbk_日本é` VALUES (7);
CREATE TABLE `wp_cmbk_Case` (id int PRIMARY KEY); INSERT INTO `wp_cmbk_Case` VALUES (1);
CREATE TABLE `wp_cmbk_case` (id int PRIMARY KEY, b int); INSERT INTO `wp_cmbk_case` VALUES (2, 3);
CREATE TABLE `wp_cmbk_123` (id int PRIMARY KEY); INSERT INTO `wp_cmbk_123` VALUES (1);
-- A megabyte in one row.
CREATE TABLE wp_cmbk_wide (id int PRIMARY KEY, t longtext, b longblob); INSERT INTO wp_cmbk_wide VALUES (1, REPEAT('wide é\n', 100000), UNHEX(REPEAT('00FF27', 200000))), (2, 'a', 'b');
