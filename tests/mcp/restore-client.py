#!/usr/bin/env python3
"""Restores a site through restore-begin and the restore file, as the WP Sites HQ app will. Used by the restore*.sh suites.

  restore-client.py backup DIR          a backup of the site in DIR
  restore-client.py ask JSON            one request to the restore file of the last "begin", prints the answer
  restore-client.py begin [WORK]        opens the site's restore file; its address and secret go to $RS_STATE
  restore-client.py hand DIR SITE_ROOT [WORK]   makes the file for a site that is down from the backup in DIR and puts it there
                                        by hand; from then on everything goes through that file alone
  restore-client.py use WHICH DIR [TYPED [replace]]   the database it restores into: site, backup or typed (JSON)
  restore-client.py send DIR [WHAT]     look, compare, send and load; WHAT: everything, files or database
  restore-client.py plan [LINE...]      a plan of only these lines, "EVIL" for each file; then the switch: its error or "switched"
  restore-client.py switch|undo|keep|discard   until it is done
  restore-client.py snapshot SITE_ROOT FILE    every file and table as they are now
  restore-client.py differs FILE FILE          the names of what is not the same in two of them
  restore-client.py kills DIR SITE_ROOT [EVERY [FIRST]]   cuts PHP off at every change of the switch and of the undo
  restore-client.py ends SITE_ROOT      cuts "keep" off at each of its changes; what "undo" says then, and what "keep" leaves

Environment: BK_URL, BK_TOKEN and RS_STATE (a file); for "hand" RS_HAND, JSON that goes over what the file says of the site; for "kills" also DB_BASE, DB_CLIENT and DB_SOCK.
"""
import base64, gzip, hashlib, importlib.util, json, os, random, re, secrets, signal, socket, stat, subprocess, sys, time, urllib.error, urllib.request

spec = importlib.util.spec_from_file_location("bk", os.path.join(os.path.dirname(os.path.abspath(__file__)), "backup-client.py"))
bk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bk)
STATE = os.environ.get("RS_STATE", "")
PIECE = 1024 * 1024
# What a backup leaves out and a restore leaves where it is, also when the folder around it isn't in the backup.
STAYS = ("other_site", "other_backups", "kept_versions", "restore")


class Cut(Exception):
    """The connection ended without an answer."""


def door():
    with open(STATE) as h:
        return json.load(h)


def ask(do, **args):
    d = door()
    if "typed" in d and do not in ("login", "use", "settle", "clear"):
        args["typed"] = d["typed"]  # Written down nowhere, so with every request. But for those that run code of the site.
    body = json.dumps({"do": do, **args}).encode()
    req = urllib.request.Request(d["url"], body, {"X-WPSHQ-Restore": d["secret"], "Content-Type": "application/json", **d.get("headers", {})})
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            raw = r.read()
    except urllib.error.HTTPError as e:
        return {"error": "http", "status": e.code, "body": e.read().decode("utf-8", "replace")}
    except (urllib.error.URLError, ConnectionError, OSError) as e:
        raise Cut(str(e))
    if not raw:
        raise Cut("empty")
    try:
        return json.loads(raw)
    except ValueError:
        return {"error": "http", "status": 200, "body": raw.decode("utf-8", "replace")}


def sure(answer):
    assert "error" not in answer, answer
    return answer


def begin(work=None, hours=1):
    secret = secrets.token_hex(32)
    work = work or secrets.token_hex(16)
    got = bk.call("restore-begin", {"name": f"wpshq-restore-{secrets.token_hex(16)}.php", "secret_sha256": hashlib.sha256(secret.encode()).hexdigest(), "expires_at": int(time.time() + hours * 3600), "work": work})
    with open(STATE, "w") as h:
        json.dump({"url": got["url"], "secret": secret, "work": work}, h)
    return got


HERE = os.path.dirname(os.path.abspath(__file__))


def note(**more):
    d = {**door(), **more}
    with open(STATE, "w") as h:
        json.dump(d, h)


def hand(d, root, work=None, hours=1):
    """The file as the app makes it: the plugin's own copy with four values filled in and without its guard."""
    with open(d + "/backup.json") as h:
        start = json.load(h)["start"]
    layout = start["layout"]
    known = {"url": layout["address"], "https": layout["address"].startswith("https"), "prefix": start["prefix"], "users": layout["users"], "usermeta": layout["usermeta"], "multisite": start["multisite"], "layout": layout}
    known.update(json.loads(os.environ.get("RS_HAND", "{}")))
    secret, work, name = secrets.token_hex(32), work or secrets.token_hex(16), f"wpshq-restore-{secrets.token_hex(16)}.php"
    with open(HERE + "/../../connector/backup/restore.php") as h:
        code = h.read()
    guard = "if ( ! defined( 'ABSPATH' ) ) {\n\theader( 'Cache-Control: no-store' );\n\theader_remove( 'X-Powered-By' );\n\thttp_response_code( 404 );\n\texit;\n}\n"
    assert code.count(guard) == 1, "guard"
    code = code.replace(guard, "")
    for const, empty, value in (("SECRET ", "''", f"'{hashlib.sha256(secret.encode()).hexdigest()}'"), ("EXPIRES", "0", str(int(time.time() + hours * 3600))), ("WORK   ", "''", f"'{work}'"), ("HAND", "''", f"'{base64.b64encode(json.dumps(known).encode()).decode()}'")):
        assert code.count(f"const WPSHQ_RESTORE_{const} = {empty};") == 1, const
        code = code.replace(f"const WPSHQ_RESTORE_{const} = {empty};", f"const WPSHQ_RESTORE_{const} = {value};")
    with open(f"{root}/{name}", "w") as h:
        h.write(code)
    with open(STATE, "w") as h:
        json.dump({"url": bk.URL.split("/wp-json/")[0] + "/" + name, "secret": secret, "work": work, "hand": True}, h)
    return {"name": name, "work": work}


def use(which, d, typed=None, replace=False):
    """Tells which database, with the backup's wp-config.php and maybe a login somebody typed in."""
    with open(d + "/backup.json") as h:
        lists = json.load(h)["lists"]
    root = next((r for r in ("wordpress", "config") if any(f["path"] == "wp-config.php" for f in lists.get(r, {"files": []})["files"])), None)
    more = {}
    if root:
        with open(f"{d}/files/{root}/wp-config.php", "rb") as h:
            more["config"] = pack(h.read())
    if typed:
        more["typed"] = typed
    said = ask("login", **more)
    if "error" not in said:
        chosen = ask("use", which=which, **more, **({"replace": True} if replace else {}))
        note(config=chosen.get("config"), **({"typed": typed} if which == "typed" else {}))
        said = {**said, "use": chosen}
    return said


def seen(tool, args):
    """What the tools of the connector answer, from the file alone."""
    if tool == "restore-begin" or not os.path.exists(STATE) or "hand" not in door():
        return CALL(tool, args)
    if tool == "backup-list-files":
        return sure(ask("files", **args))
    assert tool == "backup-start", tool
    return sure(ask("tables"))


CALL, bk.call = bk.call, seen


def pack(data):
    zipped = gzip.compress(data, 6)
    use = len(zipped) < len(data)
    return {"sha256": hashlib.sha256(data).hexdigest(), "data": base64.b64encode(zipped if use else data).decode(), "gz": use}


def put(id, data, piece=PIECE):
    at = 0
    while True:
        part = data[at:at + piece]
        sure(ask("put", items=[{"id": id, "at": at, "size": len(data), **pack(part)}]))
        at += len(part)
        if at >= len(data):
            return


def backup(target):
    os.makedirs(target, exist_ok=True)
    start = bk.call("backup-start", {"note": "restore test"})
    lists = {r["id"]: bk.listing(r["id"]) for r in start["roots"]}
    files = bk.rebuild_files(target + "/files")
    tables, todo = [], [{"name": t["name"], "after": None} for t in start["tables"]]
    while todo:
        for part in bk.call("backup-read-rows", {"tables": todo[:500]})["parts"]:
            want = todo.pop(0)
            assert part["error"] is None, part
            if want["after"] is None:
                tables.append({"name": want["name"], "structure": part["structure"], "rows": 0})
            with open(f"{target}/t{len(tables)}.sql", "ab" if want["after"] else "wb") as h:
                h.write(bk.unpack(part))
            tables[-1]["rows"] += part["rows"]
            if not part["done"]:
                todo.insert(0, {"name": want["name"], "after": part["next"]})
    with open(target + "/backup.json", "w") as h:
        json.dump({"start": start, "lists": lists, "tables": tables}, h)
    return files


def make_plan(d, b):
    """Every line of the plan: what differs between the backup and the site, folders before what is in them."""
    plan, compare = [], []
    for root, had in b["lists"].items():
        now = bk.listing(root)
        there = {f["path"]: f for f in now["files"]}
        folders = {f["path"] for f in now["folders"]}
        left = [p["path"] for p in now["problems"] if p["why"] in STAYS]
        known = {p["path"] for p in had["problems"]}
        want = {f["path"]: f for f in had["files"]}
        want_folders = {f["path"]: f["mode"] for f in had["folders"]}
        whole = {p["path"] for p in now["problems"] if p["path"] in want_folders and p["path"].startswith("wp-content/")}
        inside = lambda p, folders: any(p == f or p.startswith(f + "/") for f in folders)
        # What isn't in the backup goes: a folder at once, unless something in it was left out.
        extra = sorted(p for p in folders - set(want_folders) if not any(l.startswith(p + "/") for l in left))
        gone = [p for p in extra if not inside(os.path.dirname(p), extra)]
        gone += [p for p in there if p not in want and not inside(p, gone)]
        gone += [p["path"] for p in now["problems"] if p["why"] == "link" and p["path"] not in known | set(want) | set(want_folders) and not inside(p["path"], gone)]
        plan += [{"k": "gone", "r": root, "p": p} for p in gone]
        for p, mode in sorted(want_folders.items()):
            if p not in folders:
                plan.append({"k": "swap" if p in whole else "dir", "r": root, "p": p, "o": mode})
        for p, f in want.items():
            if re.search(r"(^|/)\.ht\.object-cache[^/]*\.sqlite[^/]*$", p):
                continue  # Of a backup from before these were left out.
            if p == "wp-config.php":
                if door().get("config", "keep") == "keep":
                    continue
                there.pop(p, None)  # The file decided that it comes in.
            line = {"k": "file", "r": root, "p": p, "s": f["size"], "m": f["mtime"], "o": f["mode"]}
            if p in there and (there[p]["size"], there[p]["mode"]) == (f["size"], f["mode"]) and not inside(p, whole):
                compare.append(line)
            else:
                plan.append(line)
    parts = []
    for line in compare:
        for at in range(0, max(1, line["s"]), 4 * PIECE):
            with open(path_of(d, line), "rb") as h:
                h.seek(at)
                data = h.read(4 * PIECE)
            parts.append((line, {"r": line["r"], "p": line["p"], "at": at, "len": len(data), "size": line["s"], "sha256": hashlib.sha256(data).hexdigest()}))
    changed = set()
    while parts:
        same = sure(ask("compare", items=[p for _, p in parts[:2000]]))["same"]
        done = sum(s is not None for s in same)
        assert done
        for (line, _), s in zip(parts[:done], same):
            if not s and id(line) not in changed:
                changed.add(id(line))
                plan.append(line)
        parts = parts[done:]
    return plan


def path_of(d, line):
    return os.path.join(d.encode(), b"files", line["r"].encode(), bk.name_bytes(line["p"]))


def send(d, what="everything"):
    with open(d + "/backup.json") as h:
        b = json.load(h)
    look = sure(ask("look"))
    assert look["rename"] and not look["not_writable"] and not look["other_disk"], look
    plan = make_plan(d, b) if what != "database" else []
    small, room = [], PIECE
    for n, line in enumerate(plan, 1):
        if line["k"] != "file":
            continue
        with open(path_of(d, line), "rb") as h:
            data = h.read()
        if len(data) > PIECE // 4:
            put(n, data)
            continue
        small.append({"id": n, "at": 0, "size": len(data), **pack(data)})
        room -= len(data)
        if room <= 0 or len(small) == 200:
            sure(ask("put", items=small))
            small, room = [], PIECE
    if small:
        sure(ask("put", items=small))
    tables = []
    if what != "files":
        names = [t["name"] for t in b["tables"]]
        now = [t["name"] for t in bk.call("backup-start", {})["tables"]]
        tables = [{"name": n} for n in names] + [{"name": n, "gone": True} for n in now if n not in names]
    put("tables", json.dumps(tables).encode())
    if what != "files":
        load(d, b)
    put("files", b"".join(json.dumps(line).encode() + b"\n" for line in plan))
    return {"lines": len(plan), "kinds": {k: sum(l["k"] == k for l in plan) for k in ("file", "dir", "swap", "gone")}, "tables": len(tables), "plan": plan}


def load(d, b, only=None):
    segment = 0
    for i, t in enumerate(b["tables"], 1):
        if only and t["name"] not in only:
            continue
        seq = sure(ask("rows", table=i, seq=0, structure=t["structure"], session=b["start"]["database"]["session"]))["next"]
        assert seq == 1
        batch = b""
        with open(f"{d}/t{i}.sql", "rb") as h:
            for line in list(h) + [b""]:
                if batch and (not line or len(batch) + len(line) > PIECE):
                    if len(batch) > PIECE:
                        segment += 1
                        put(f"s{segment}", batch)
                        seq = sure(ask("rows", table=i, seq=seq, part=segment))["next"]
                    else:
                        seq = sure(ask("rows", table=i, seq=seq, **pack(batch)))["next"]
                    batch = b""
                batch += line
        assert sure(ask("rows", table=i, seq=seq, count=t["rows"]))["done"]


def finish(do):
    """Asks until it is done, like the app: an answer of the server or of a site that crashed is no answer."""
    bad, phase = 0, None
    while True:
        try:
            a = ask("settle" if phase in ("S", "U") else do)
        except Cut as e:
            if str(e) != "empty":
                raise
            a = {"error": "http", "status": 200}  # What a site says that ends the request.
        if a.get("error") == "http" and a["status"] in (403, 404) and phase in ("S", "U"):
            a = {"done": True, "cache": "shut out"}  # By rules that came in with the backup. Everything is in its place.
        if a.get("error") == "http" and a["status"] in (200, 500, 502, 503, 504) and bad < 5:
            bad += 1
            continue
        phase = sure(a).get("phase", phase)
        if a["done"]:
            if "cache" in a:
                note(cache=a.pop("cache"))
            if do == "discard" and "config" in door():
                note(config=None)  # The site has its own wp-config.php again, and a snapshot compares its time too.
            return a


# --- Cutting PHP off

def mysql(sql, db="wp"):
    out = subprocess.run([os.environ["DB_BASE"] + "/bin/" + os.environ["DB_CLIENT"], "--no-defaults", "--default-character-set=utf8mb4", "--socket=" + os.environ["DB_SOCK"], "-uroot", "-N", "-B", "-r", db], input=sql.encode(), capture_output=True)
    assert out.returncode == 0, out.stderr
    return out.stdout


hashes = {}


def snapshot(root):
    """Every file, folder and link with its bytes, mode and time, and every table with its structure and rows."""
    files, changed = {}, os.path.exists(STATE) and door().get("config") == "changed"
    for at, names, here in os.walk(root.encode()):
        names[:] = [n for n in names if not n.startswith(b"wpshq-restore-")]
        if at == root.encode() + b"/wp-content/cache":
            names[:], here = [], []  # What is kept there goes with every switch. The folder stays.
        for n in names + here:
            p = os.path.join(at, n)
            rel, s = os.path.relpath(p, root.encode()).decode("utf-8", "backslashreplace"), os.lstat(p)
            if stat.S_ISLNK(s.st_mode):
                files[rel] = "-> " + os.readlink(p).decode()
            elif stat.S_ISDIR(s.st_mode):
                files[rel] = s.st_mode & 0o7777
            elif not stat.S_ISREG(s.st_mode):
                files[rel] = "no file"
            elif not n.startswith(b"wpshq-restore-") and n != b"debug.log":
                key = (s.st_ino, s.st_size, s.st_mtime_ns)
                if key not in hashes:
                    with open(p, "rb") as h:
                        hashes[key] = hashlib.file_digest(h, "sha256").hexdigest()
                # One that is written at the switch is as old as the switch.
                files[rel] = (hashes[key], s.st_mode & 0o7777, 0 if rel == "wp-config.php" and changed else s.st_mtime_ns)
    names = [n for n in mysql("SHOW TABLES").decode().split("\n") if n and not n.startswith("wpshq")]
    quoted = ["`" + n.replace("`", "``") + "`" for n in names]
    shape = mysql("".join(f"SHOW CREATE TABLE {q};" for q in quoted)).decode()
    shape = "\n" + shape.replace("\tCREATE TABLE ", "\nCREATE TABLE ")
    sums = mysql("CHECKSUM TABLE " + ",".join(quoted) + " EXTENDED").decode().split("\n") if names else []
    return files, dict(zip(names, sums)), shape.split("\nCREATE TABLE ")


def differs(a, b):
    if os.environ.get("RS_DEBUG"):
        print(*(x for x in set("\n".join(a[2]).split("\n")) ^ set("\n".join(b[2]).split("\n"))), sep="\n", file=open(os.environ["RS_DEBUG"], "a"))
    out = [k for i in (0, 1) for k in set(a[i]) | set(b[i]) if a[i].get(k) != b[i].get(k)]
    return sorted(out) + (["structure: " + ", ".join(sorted({x[:60].split("`")[1] for x in set(a[2]) ^ set(b[2]) if "`" in x[:60]}))] if a[2] != b[2] else [])


class Server:
    """A web server of one process for the restore file, which comes back after it was killed."""

    def __init__(self, root, port):
        self.args, self.port, self.run = ["php", "-d", "opcache.enable_cli=0", *os.environ.get("CM_PHP_INI", "").split(), "-S", f"127.0.0.1:{port}", "-t", root], port, None
        self.start()

    def start(self):
        self.run = subprocess.Popen(self.args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(200):
            try:
                socket.create_connection(("127.0.0.1", self.port), 1).close()
                return
            except OSError:
                time.sleep(0.01)
        raise SystemExit("the second web server does not start")

    def again(self):
        self.run.wait(5)
        self.start()


# Every function through which the switch changes anything.
CHANGES = ["keep_note", "page_cache", "tell_connector", "is_quiet", "clears", "cleared", "config_in_place", "config_back", "touch", "write", "phase", "mark", "rename", "change", "maintenance", "make_folder", "second_name", "names_of", "delete"]


def arm(root, ctl):
    """Tells the file on the site to end PHP right before the change whose number is in the file ctl. Gives a server for it."""
    s = door()
    file = os.path.join(root, os.path.basename(s["url"]))
    with open(file) as h:
        code = h.read()
    cut = f"function cm_point() {{ $n = 1 + (int) @file_get_contents( '{ctl}.n' ); file_put_contents( '{ctl}.n', $n ); if ( (int) @file_get_contents( '{ctl}' ) === $n ) {{ posix_kill( getmypid(), 9 ); }} }}\n"
    for name in CHANGES:
        at = code.index("{\n", code.index(f"function wpshq_restore_{name}(")) + 2
        code = code[:at] + "\tcm_point();\n" + code[at:]
    at = code.index("function wpshq_restore_page_cache(")
    end = code.index("\n}\n", at)
    code = code[:at] + code[at:end].replace("@rename(", "cm_rename(").replace("@mkdir(", "cm_mkdir(") + code[end:]
    cut += "function cm_rename( $a, $b ) { cm_point(); return @rename( $a, $b ); }\nfunction cm_mkdir( $a ) { cm_point(); return @mkdir( $a ); }\n"
    assert code.count("usleep( 100000 )") == 1, "the wait for old requests"
    code = code.replace("usleep( 100000 )", "usleep( 1000 )")  # There are none here, and thousands of switches.
    port = int(s["url"].split(":")[2].split("/")[0]) + 60
    code = re.sub(r"(const WPSHQ_RESTORE_HAND = ')([^']+)", lambda m: m[1] + base64.b64encode(base64.b64decode(m[2]).replace(f":{port - 60}".encode(), f":{port}".encode())).decode(), code)  # It answers at one address.
    with open(file, "w") as h:
        h.write(code.replace("// Asked for by its own address", cut + "// Asked for by its own address"))
    with open(STATE, "w") as h:
        json.dump({**s, "url": s["url"].replace(f":{port - 60}/", f":{port}/")}, h)
    return s, port


def ends(root):
    ctl, at, out, server = STATE + ".kill", 1, {"undo": [], "left": []}, None
    while True:
        begin()
        put(1, b"EVIL")
        put("files", json.dumps({"k": "file", "r": "wordpress", "p": "new.txt", "s": 4, "m": 1, "o": 420}).encode() + b"\n")
        _, port = arm(root, ctl)
        server = server or Server(root, port)
        with open(ctl, "w") as h:
            h.write("0")
        finish("switch")
        with open(ctl, "w") as h:
            h.write(str(at))
        os.path.exists(ctl + ".n") and os.unlink(ctl + ".n")
        try:
            finish("keep")
            whole = True
        except Cut:
            server.again()
            whole = False
        with open(ctl, "w") as h:
            h.write("0")
        journal = f"{root}/wp-content/wpshq-restore-{door()['work']}/journal"
        with open(journal if os.path.exists(journal) else os.devnull) as h:
            begun = h.read(1) != "S"
        if not whole and begun:
            said = ask("undo")
            out["undo"].append(said.get("error") or said)
        if not whole:
            finish("keep")
        out["left"] += [n for n in os.listdir(root) + os.listdir(root + "/wp-content") if n.startswith("wpshq-restore-") and n != "wpshq-restore-done.php"]
        os.unlink(root + "/new.txt")
        if whole:
            server.run.send_signal(signal.SIGKILL)
            return {**out, "undo": sorted(set(map(str, out["undo"]))), "points": at - 1}
        at += 1


def kills(d, root, every=1, first=1):
    out, ctl = {}, d + "/kill"
    with open(os.path.join(root, os.path.basename(door()["url"]))) as h:
        unarmed = h.read()
    s, port = arm(root, ctl)
    server = Server(root, port)
    checks, runs, work = [0], {}, f"{root}/wp-content/wpshq-restore-{s['work']}"
    kept, cached = root + "/wp-content/cache/page.html", set()  # A page that a page cache kept.

    def phase():
        with open(work + "/journal") as h:
            return h.read(1)

    def step(do, at=0):
        """One press of a button, with PHP cut off before the change number "at"; whether it was."""
        os.path.exists(ctl + ".n") and os.unlink(ctl + ".n")  # It counts through all the requests of this press.
        if at and phase() != {"switch": "S", "undo": "U"}[do] and os.path.isdir(os.path.dirname(kept)):
            open(kept, "w").close()
        with open(ctl, "w") as h:
            h.write(str(at))
        try:
            while True:
                a = ask(do)
                assert "error" not in a, (do, at, a)
                if a["done"]:
                    return False
        except Cut:
            server.again()
            named(do, at)
            if phase() not in ("F", "R") and os.path.exists(kept):
                os.unlink(kept)  # Cut off before it began, so there was no switch it had to go with.
            return True

    # What the files that rule PHP name. PHP remembers a .user.ini, so a file one of them names has to be there at every
    # moment, one of the old ones the whole time, and one of the new ones as soon as they count.
    names = lambda text: set(re.findall(rb"auto_(?:prepend|append)_file[ =]+['\"]?([^'\"\s;]+)", text))

    def ruled():
        out = set()
        for n in (".user.ini", ".htaccess"):
            if os.path.exists(f"{root}/{n}"):
                with open(f"{root}/{n}", "rb") as h:
                    out |= names(h.read())
        return out

    old, seen = ruled(), set()
    assert len(old) == (3 if os.path.exists(root + "/.user.ini") else 0), old

    def named(do, at):
        seen.update(ruled())
        missing = [n.decode() for n in old | seen if not os.path.exists(n)]
        if missing:
            out.setdefault("wrong", []).append(["a file PHP runs is away", do, at, missing])

    def check(want, name, at, how):
        named(name, at)
        now = snapshot(root)
        with open(work + "/cache") as h:
            said = h.read()
        if said not in ("cleared", "failed", "nothing") or os.path.exists(kept):
            out.setdefault("wrong", []).append(["caches", name, at, how, said, os.path.exists(kept)])
        cached.add(said)
        waits = [n for at_, _, here in os.walk(work) if at_ != work for n in here if "." in n]
        if waits:
            out.setdefault("wrong", []).append(["a server could run these", name, at, waits[:5]])
        if want is before:  # It stays until "discard".
            for n in seen - old:
                now[0].pop(os.path.relpath(n.decode(), root), None)
        bad = differs(now, want)
        if bad:
            bad += sorted(set("\n".join(now[2]).split("\n")) ^ set("\n".join(want[2]).split("\n")))[:6]
            out.setdefault("wrong", []).append([name, at, how, bad[:12]])
        checks[0] += 1

    # The connections are carried over into the new tables only once, so each switch gets them as they were loaded.
    loaded = [n for n in mysql("SHOW TABLES").decode().split("\n") if n.startswith("wpshqn_") and not n.endswith("_0")]
    loaded = [n for n in loaded if any(c in mysql(f"SHOW CREATE TABLE {n}").decode() for c in ("`umeta_id`", "`option_name`", "`approval_json`", "`token_hash`"))]
    mysql("DROP DATABASE IF EXISTS wp_loaded; CREATE DATABASE wp_loaded;" + "".join(f"CREATE TABLE wp_loaded.{n} LIKE {n}; INSERT INTO wp_loaded.{n} SELECT * FROM {n};" for n in loaded))

    def as_loaded():
        mysql("SET sql_mode='';" + "".join(f"DROP TABLE {n}; CREATE TABLE {n} LIKE wp_loaded.{n}; INSERT INTO {n} SELECT * FROM wp_loaded.{n};" for n in loaded))

    before = None
    try:
        assert len(loaded) == 4, loaded
        if b"wp_usermeta" in mysql("SHOW TABLES"):
            mysql("DELETE FROM wp_usermeta WHERE meta_key = 'session_tokens'")  # An undo signs everybody out.
        before = snapshot(root)
        as_loaded()
        step("switch")
        named("switch", 0)
        after = snapshot(root)
        assert differs(before, after), "the switch changed nothing"
        out["changed"] = len(differs(before, after))
        step("undo")
        with open(ctl + ".n") as h:
            back = int(h.read())
        check(before, "a whole undo", 0, "")
        as_loaded()  # The first switch also makes the journal, so the second one is counted.
        step("switch")
        with open(ctl + ".n") as h:
            forward = int(h.read())
        check(after, "a second switch", 0, "")
        step("undo")
        out["points"] = {"switch": forward, "undo": back}
        # (which way it was going, how it is taken up again, what the site has to be then)
        for way, points, press, want in (("switch", forward, "switch", after), ("switch", forward, "undo", before), ("undo", back, "undo", before), ("undo", back, "switch", after)):
            for at in sorted({*range(first, points + 1, every), *range(points - 7, points + 1)}):  # The last ones are about the object cache.
                if way == "switch":
                    step("undo")
                    as_loaded()
                else:
                    step("switch")
                assert step(way, at), f"{way} was not cut off at {at}"
                step(press)
                check(want, f"{way} then {press}", at, "once")
                step(press)
                check(want, f"{way} then {press}", at, "twice")
                runs[f"{way} then {press}"] = runs.get(f"{way} then {press}", 0) + 1
        # Cut off again and again, in any direction, before it gets through once.
        dice = random.Random(int(os.environ.get("KILL_SEED", first)))
        for n in range(60 // every):
            for _ in range(dice.randint(2, 5)):
                step(dice.choice(("switch", "undo")), dice.randint(1, max(forward, back)))
            press = dice.choice(("switch", "undo"))
            step(press)
            check(after if press == "switch" else before, "many cuts", n, press)
            runs["many cuts"] = runs.get("many cuts", 0) + 1
        step("undo")
        check(before, "the end", 0, "")
    finally:
        server.run.send_signal(signal.SIGKILL)
        with open(STATE, "w") as h:
            json.dump(s, h)
        if "hand" in s:
            with open(os.path.join(root, os.path.basename(s["url"])), "w") as h:
                h.write(unarmed)
    out.update(runs=runs, checks=checks[0], cached=sorted(cached), wrong=out.get("wrong", []))
    return out


def main():
    what, args = sys.argv[1], sys.argv[2:]
    try:
        if what == "backup":
            out = backup(args[0])
        elif what == "begin":
            out = begin(*args[:1])
        elif what == "hand":
            out = hand(*args)
        elif what == "use":
            out = use(args[0], args[1], json.loads(args[2]) if args[2:] and args[2] else None, args[3:] == ["replace"])
        elif what == "ask":
            q = json.loads(args[0])
            out = ask(q.pop("do", None), **q)
        elif what == "send":
            out = send(*args)
            out.pop("plan")
        elif what == "plan":
            sure(ask("put", items=[{"id": n, "at": 0, "size": 4, **pack(b"EVIL")} for n, a in enumerate(args, 1) if '"file"' in a]))
            put("files", "".join(a + "\n" for a in args).encode())
            out = {"done": False}
            while out.get("done") is False:
                out = ask("switch")
            out = out.get("error") or "switched"
        elif what == "load":
            with open(args[0] + "/backup.json") as h:
                load(args[0], json.load(h), args[1:])
            out = {}
        elif what == "snapshot":
            files, sums, shapes = snapshot(args[0])
            if os.environ["DB_CLIENT"] == "mysql":
                # MySQL writes out an inherited character set once a table was made from SQL, and a foreign key gets a new name.
                shapes = [re.sub(r"( CHARACTER SET \w+)?( COLLATE \w+)?( NOT NULL| NULL| DEFAULT|,?$)", r"\3", re.sub("CONSTRAINT `[^`]+` FOREIGN", "FOREIGN", t), flags=re.M) for t in shapes]
            # A backup knows the time of a file to the second.
            with open(args[1], "w") as h:
                json.dump([{k: (*v[:2], v[2] // 10**9) if isinstance(v, tuple) else v for k, v in files.items()}, sums, shapes], h)
            out = {}
        elif what == "differs":
            out = differs(*(json.load(open(a)) for a in args))
        elif what == "ends":
            out = ends(args[0])
        elif what == "kills":
            out = kills(args[0], args[1], *map(int, args[2:]))
        else:
            out = finish(what)
    except bk.Refused as e:
        print(e)
        sys.exit(1)
    except AssertionError as e:
        print("stopped:", e)
        sys.exit(1)
    print(json.dumps(out))


if __name__ == "__main__":
    main()
