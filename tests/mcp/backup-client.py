#!/usr/bin/env python3
"""Reads a site through the four backup tools alone, as the WP Sites HQ app will. Used by the backup-*.sh suites.

  backup-client.py call TOOL JSON         one call, prints the structured answer (or the error)
  backup-client.py list ROOT [LIMIT]      every page of a root, prints {"files": [...], "folders": [...], "problems": [...], "pages": n}
  backup-client.py files DIR              rebuilds every root in DIR/<root id>
  backup-client.py rows FILE [BYTES] [PREFIX]   writes the database as one SQL file; BYTES per request; only tables PREFIX*

Environment: BK_URL (the MCP endpoint), BK_TOKEN. Python's standard library only.
"""
import base64, gzip, hashlib, json, os, sys, time, urllib.error, urllib.request

URL, TOKEN = os.environ["BK_URL"], os.environ["BK_TOKEN"]
CHUNK = 4 * 1024 * 1024
LEAST = 256 * 1024
GAVE_UP = (urllib.error.HTTPError, TimeoutError, json.JSONDecodeError)
stats = {"requests": 0, "raw": 0, "sent": 0, "slowest": 0.0, "largest": 0, "halved": 0}


class Refused(Exception):
    pass


def call(tool, args):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool, "arguments": args}}).encode()
    req = urllib.request.Request(URL, body, {"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    began = time.monotonic()
    with urllib.request.urlopen(req, timeout=120) as r:
        raw = r.read()
    stats["requests"] += 1
    stats["slowest"] = max(stats["slowest"], time.monotonic() - began)
    stats["sent"] += len(raw)
    stats["largest"] = max(stats["largest"], len(raw))
    reply = json.loads(raw)
    result = reply.get("result")
    if result is None or result.get("isError"):
        raise Refused(json.dumps(result["structuredContent"] if result else reply))
    assert result["content"] == [], "the data was sent twice"
    return result["structuredContent"]


def halve(size):
    """As the app does after a timeout or a server error: ask for less, down to 256 KB."""
    assert size > LEAST, "the site gives no answer"
    stats["halved"] += 1
    return size // 2


def name_bytes(path):
    return base64.b64decode(path[4:]) if path.startswith("b64:") else path.encode()


def unpack(part):
    data = base64.b64decode(part["data"])
    data = gzip.decompress(data) if part["gz"] else data
    assert hashlib.sha256(data).hexdigest() == part["sha256"], "a part arrived damaged"
    stats["raw"] += len(data)
    return data


def listing(root, limit=2000):
    after, files, folders, problems, pages = None, [], [], [], 0
    while True:
        page = call("backup-list-files", {"root": root, "after": after, "limit": limit})
        files += page["files"]
        folders += page["folders"]
        problems += page["problems"]
        assert abs(page["time"] - time.time()) < 60, "the server's time"
        pages += 1
        if page["next"] is None:
            return {"files": files, "folders": folders, "problems": problems, "pages": pages}
        assert page["next"] != after, "the list does not get on"
        after = page["next"]


def rebuild_files(target):
    todo, folders, size, count = [], [], CHUNK, 0  # todo: [root, file, bytes already here], next one last
    for root in call("backup-start", {"note": "rebuild test"})["roots"]:
        page = listing(root["id"])
        todo += [[root["id"], f, 0] for f in page["files"]]
        folders += [(os.path.join(target.encode(), root["id"].encode(), name_bytes(f["path"])), f["mode"]) for f in page["folders"]]
    for path, _ in folders:
        os.makedirs(path, exist_ok=True)
    todo.reverse()
    while todo:
        batch, room = [], size
        for entry in reversed(todo[-500:]):
            length = min(entry[1]["size"] - entry[2], room)
            batch.append((entry, length))
            room -= length
            if room <= 0:
                break
        try:
            parts = call("backup-read-files", {"items": [{"root": r, "path": f["path"], "offset": o, "length": n} for (r, f, o), n in batch]})["parts"]
        except GAVE_UP:
            size = halve(size)
            continue
        assert parts
        # Answers come in the order asked. One that is missing or shorter is asked for again.
        for (entry, length), part in zip(batch, parts):
            root, f, offset = entry
            assert part["error"] is None, (f["path"], part["error"])
            assert (part["root"], part["path"], part["offset"]) == (root, f["path"], offset)
            assert (part["size"], part["mtime"], part["ctime"]) == (f["size"], f["mtime"], f["ctime"]), "changed meanwhile: " + f["path"]
            data = unpack(part)
            assert len(data) == part["length"] <= length
            to = os.path.join(target.encode(), root.encode(), name_bytes(f["path"]))
            os.makedirs(os.path.dirname(to), exist_ok=True)
            with open(to, "ab" if offset else "wb") as h:
                h.write(data)
            entry[2] += len(data)
            if entry[2] < f["size"]:
                break
            os.chmod(to, f["mode"])
            os.utime(to, (f["mtime"], f["mtime"]))
            assert todo.pop() is entry
            count += 1
    for path, mode in folders:
        os.chmod(path, mode)
    return {"files": count, "folders": len(folders), "size": size}


def rebuild_rows(target, size=CHUNK, prefix=""):
    start = call("backup-start", {"note": "rebuild test"})
    todo = [{"name": t["name"], "after": None} for t in start["tables"] if t["name"].startswith(prefix)]
    rows, pages, errors, shapes, again = {}, 0, {}, {}, 0
    with open(target, "wb") as out:
        for statement in start["database"]["session"]:
            out.write(statement.encode() + b";\n")
        while todo:
            try:
                parts = call("backup-read-rows", {"tables": todo[:500], "bytes": size})["parts"]
            except GAVE_UP:
                size = halve(size)
                continue
            pages += 1
            assert parts
            if pages == 1 and os.environ.get("BK_BETWEEN"):  # what happens on the site between two pages
                assert os.system(os.environ["BK_BETWEEN"]) == 0
            for part in parts:
                want = todo.pop(0)
                assert part["table"] == want["name"]
                data = unpack(part)
                shapes.setdefault(want["name"], part["structure_hash"])
                if part["structure_hash"] != shapes[want["name"]] and part["structure_hash"]:
                    # Its structure changed since its first page: what is here of it is of no use.
                    out.write(b"DROP TABLE `" + want["name"].replace("`", "``").encode() + b"`;\n")
                    todo.insert(0, {"name": want["name"], "after": None})
                    del shapes[want["name"]], rows[want["name"]]
                    again += 1
                    break
                assert data.count(b"\n") == data.count(b";\n"), "a line break inside a row"
                if part["structure"] is not None:
                    out.write(part["structure"].encode() + b";\n")
                out.write(data)
                rows[want["name"]] = rows.get(want["name"], 0) + part["rows"]
                if part["error"]:
                    errors[want["name"]] = part["error"]
                elif not part["done"]:
                    assert part is parts[-1], "an unfinished table that is not the last"
                    assert part["next"] != want["after"], "the rows do not get on"
                    todo.insert(0, {"name": want["name"], "after": part["next"]})
    return {"rows": rows, "pages": pages, "again": again, "errors": errors, "left_out": start["left_out"], "size": size}


def main():
    what, args = sys.argv[1], sys.argv[2:]
    began = time.monotonic()
    try:
        if what == "call":
            print(json.dumps(call(args[0], json.loads(args[1] if len(args) > 1 else "{}"))))
            return
        if what == "list":
            print(json.dumps(listing(args[0], *map(int, args[1:]))))
            return
        out = rebuild_files(args[0]) if what == "files" else rebuild_rows(args[0], *map(int, args[1:2]), *args[2:])
    except Refused as e:
        print(e)
        sys.exit(1)
    stats["seconds"] = round(time.monotonic() - began, 1)
    stats["slowest"] = round(stats["slowest"], 2)
    print(json.dumps({**out, **stats}))


if __name__ == "__main__":
    main()
