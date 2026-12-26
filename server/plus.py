"""Uncreate+ single-project relay. All project writes are serialized SQLite transactions."""
from __future__ import annotations

import argparse
import base64
import collections
import hmac
import json
import math
import os
import re
import secrets
import sqlite3
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

ROLES = ("Owner", "Developer", "Builder", "Viewer")
GEOMETRY = set("CFrame Position Orientation Size Color BrickColor Material MaterialVariant Transparency Reflectance Anchored CanCollide CanQuery CanTouch CastShadow PivotOffset WorldPivot Shape".split())
MAX_REQUEST = 64 * 1024 * 1024
TTL = 65


def packed(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


class Refused(Exception):
    def __init__(self, code, message):
        self.code = code
        super().__init__(message)


def need(ok, reason="Invalid request", code=400):
    if not ok:
        raise Refused(code, reason)


def exclusions(value):
    items = sorted(set(x.strip() for x in value.split(",") if x.strip()))
    need(len(items) <= 128 and all(re.fullmatch(r"[A-Za-z]+/[^/,]{1,160}", x) for x in items),
         "Use Root/TopLevelName, separated by commas")
    return ",".join(items)


class Project:
    def __init__(self, directory, keys, interval=300, keep=24):
        self.home = Path(directory)
        self.home.mkdir(parents=True, exist_ok=True)
        self.keys = keys
        self.backups = self.home / "backups"
        self.backups.mkdir(exist_ok=True)
        self.interval, self.keep = interval, keep
        self.next_save = time.monotonic() + interval
        self.clients, self.locks, self.staging = {}, {}, {}
        self.cv = threading.Condition()
        self.db = sqlite3.connect(self.home / "project.sqlite", check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.executescript("""
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=FULL;
        CREATE TABLE IF NOT EXISTS state (rev INTEGER, snap INTEGER, epoch TEXT, manifest TEXT, rules TEXT);
        CREATE TABLE IF NOT EXISTS identities (id INTEGER PRIMARY KEY AUTOINCREMENT, sid TEXT UNIQUE, role TEXT);
        CREATE TABLE IF NOT EXISTS chunks (id INTEGER PRIMARY KEY, payload BLOB);
        CREATE TABLE IF NOT EXISTS batches (rev INTEGER PRIMARY KEY, client INTEGER, payload TEXT);
        CREATE TABLE IF NOT EXISTS receipts (client INTEGER, seq INTEGER, rev INTEGER, PRIMARY KEY(client,seq));
        CREATE TABLE IF NOT EXISTS events (at INTEGER, actor TEXT, role TEXT, action TEXT, path TEXT, rev INTEGER);
        CREATE TABLE IF NOT EXISTS nodes (id TEXT PRIMARY KEY, parent TEXT, name TEXT, kind TEXT);
        CREATE INDEX IF NOT EXISTS parents ON nodes(parent);
        """)
        if not self.state():
            self.db.execute("INSERT INTO state VALUES(0,-1,?,NULL,'')", (secrets.token_hex(16),))
        self.db.commit()
        self.saved = None

    def state(self):
        return self.db.execute("SELECT * FROM state").fetchone()

    def event(self, c, action, path, rev):
        self.db.execute("INSERT INTO events VALUES(?,?,?,?,?,?)",
                        (int(time.time()), c["name"], c["role"], action, path[:480], rev))

    def expire(self):
        for cid, c in list(self.clients.items()):
            if time.monotonic() - c["last"] > TTL:
                self.bye(cid)
        for token, upload in list(self.staging.items()):
            if time.monotonic() - upload["time"] > 180:
                del self.staging[token]

    def bye(self, cid):
        self.clients.pop(cid, None)
        self.locks = {k:v for k,v in self.locks.items() if v != cid}
        self.staging = {k:v for k,v in self.staging.items() if v["id"] != cid}
        self.cv.notify_all()

    def peers(self):
        return [dict(id=i, name=c["name"], role=c["role"], cam=c.get("cam")) for i,c in self.clients.items()]

    def files(self):
        return sorted(self.backups.glob("*-r*.sqlite"), reverse=True)

    def save(self, reason):
        state = self.state()
        need(state["snap"] >= 0, "Upload a snapshot first")
        self.db.commit()
        path = self.backups / f"{time.time_ns()}-{reason}-r{state['rev']}.sqlite"
        tmp = path.with_suffix(".partial")
        target = sqlite3.connect(tmp)
        try:
            self.db.backup(target)
            target.execute("PRAGMA journal_mode=DELETE")
        finally:
            target.close()
        os.replace(tmp, path)
        self.saved = (state["epoch"], state["rev"])
        for old in self.files()[self.keep:]:
            old.unlink(missing_ok=True)
        return path.name

    def tick(self):
        with self.cv:
            self.expire()
            if time.monotonic() >= self.next_save:
                row = self.state()
                if row["snap"] >= 0 and self.saved != (row["epoch"],row["rev"]):
                    self.save("auto")
                self.next_save = time.monotonic() + self.interval

    def restore(self, client, data, state):
        need(len(self.clients) == 1, "Ask other users to disconnect first", 423)
        need(data.get("rev") == state["rev"], "Project changed. Refresh History.", 412)
        path = next((p for p in self.files() if p.name == data.get("file")), None)
        need(path, "Backup unavailable", 404)
        source = sqlite3.connect(path)
        try:
            need(source.execute("PRAGMA quick_check").fetchone()[0]=="ok", "Bad backup")
            # Protect even the oldest selected file from retention during restore.
            self.keep += 1
            try:
                self.save("before")
            finally:
                self.keep -= 1
            source.backup(self.db)
        finally:
            source.close()
        self.db.execute("UPDATE state SET epoch=?", (secrets.token_hex(16),))
        self.event(client, "Restored", path.name, self.state()["rev"])
        self.clients.clear()
        self.staging.clear()
        self.locks.clear()
        self.cv.notify_all()
        return dict(ok=True)

    def chain(self, node):
        ids, names = set(), []
        while node and not node.startswith("@"):
            need(node not in ids, "Cyclic parent")
            ids.add(node)
            row = self.db.execute("SELECT name,parent FROM nodes WHERE id=?", (node,)).fetchone()
            if not row:
                names.append(node)
                break
            names.append(row[0])
            node = row[1]
        if node and node.startswith("@"):
            names.append(node[1:])
        return ids, ".".join(reversed(names))

    def check_lock(self, cid, obj, subtree=False):
        if not self.locks:
            return
        ids, _ = self.chain(obj)
        for k, owner in self.locks.items():
            if owner != cid and (k in ids or (subtree and obj in self.chain(k)[0])):
                raise Refused(423, "Locked by " + self.clients[owner]["name"])

    def update_index(self, rows):
        for row in rows:
            need(isinstance(row,list) and len(row)==4 and all(isinstance(s,str) for s in row))
            need(row[0] and not row[0].startswith("@"))
        self.db.executemany("INSERT INTO nodes VALUES(?,?,?,?)", rows)

    def edits(self, cid, client, body, seq, state):
        need(client["role"] != "Viewer", "Viewer is read only", 403)
        need(state["snap"] >= 0, "Host first", 412)
        need(seq > 0)
        known = self.db.execute("SELECT rev FROM receipts WHERE client=? AND seq=?", (cid,seq)).fetchone()
        if known:
            return dict(rev=known[0], replay=True)
        ops = json.loads(body)
        need(isinstance(ops,list) and 0<len(ops)<=100000)
        rev = state["rev"] + 1
        for op in ops:
            need(isinstance(op,dict))
            kind, node, key = op["t"], op.get("id",""), op.get("k","")
            need(kind in ("set","attr","tag","text","terrain","del","new"))
            need(isinstance(node,str) and (node or kind=="terrain") and isinstance(key,str))
            if client["role"] == "Builder":
                need(kind=="set" and key in GEOMETRY and not node.startswith("@"),
                     "Builder can only adjust existing geometry",403)
            if kind in ("set","attr","tag"):
                need(key and "v" in op and not (kind=="attr" and key=="UncreateId"))
            if kind=="tag":
                need(isinstance(op["v"],bool))
            if kind=="terrain":
                need(all(type(op[f]) is int for f in ("tx","ty","tz","sx","sy","sz")) and isinstance(op["b"],str))
            if kind=="text":
                need(isinstance(op.get("s",""),str))
            self.check_lock(cid,node,True)
            _, path = self.chain(node)
            action = {"new":"Created","del":"Deleted","set":"Changed","tag":"Tag","attr":"Attribute","text":"Script","terrain":"Terrain"}[kind]
            if kind=="new":
                self.check_lock(cid,op["p"])
                rows = op["index"]
                need(rows and rows[0][0]==node and rows[0][1]==op["p"] and isinstance(op["b"],str))
                self.update_index(rows)
                _,path = self.chain(node)
            elif kind=="del":
                need(not node.startswith("@"))
                self.db.execute("""WITH RECURSIVE tree(id) AS (SELECT ? UNION SELECT n.id FROM nodes n JOIN tree t ON n.parent=t.id)
                                   DELETE FROM nodes WHERE id IN (SELECT id FROM tree)""", (node,))
            elif kind=="set" and key=="Parent":
                parent = op["v"][1]
                self.check_lock(cid,parent)
                need(node not in self.chain(parent)[0])
                self.db.execute("UPDATE nodes SET parent=? WHERE id=?", (parent,node))
                action = "Moved"
                path += " -> " + self.chain(parent)[1]
            elif kind=="set" and key=="Name" and isinstance(op["v"],str):
                self.db.execute("UPDATE nodes SET name=? WHERE id=?", (op["v"],node))
                path += " -> " + op["v"]
            elif key:
                path += "."+key
            self.event(client,action,path or "Workspace.Terrain",rev)
        self.db.execute("INSERT INTO batches VALUES(?,?,?)",(rev,cid,body.decode()))
        self.db.execute("INSERT INTO receipts VALUES(?,?,?)",(cid,seq,rev))
        self.db.execute("UPDATE state SET rev=?", (rev,))
        self.db.execute("DELETE FROM events WHERE rowid <= (SELECT max(rowid) FROM events)-20000")
        self.cv.notify_all()
        return dict(rev=rev)

    def request(self, route, q, body, key, sid, epoch):
        role = next((role for role,secret in self.keys.items() if hmac.compare_digest(key,secret)), None)
        need(role, "Invalid access key", 401)
        with self.cv, self.db:
            self.expire()
            state = self.state()
            rev, snap = state["rev"], state["snap"]
            if route=="GET /status":
                return dict(rev=rev, snapRev=snap, peers=self.peers())
            need(re.fullmatch(r"[a-zA-Z0-9-]{16,80}",sid), "Requires Uncreate+", 400)
            if route=="POST /hello":
                need(not epoch or epoch==state["epoch"],"Project was replaced. Save locally and rejoin.",412)
                self.db.execute("INSERT OR IGNORE INTO identities(sid,role) VALUES(?,?)",(sid,role))
                cid,original = self.db.execute("SELECT id,role FROM identities WHERE sid=?",(sid,)).fetchone()
                need(role==original, "Role changed",403)
                name=" ".join(q.get("name","Developer").split())[:42] or "Developer"
                self.clients[cid] = dict(name=name, role=role, sid=sid, last=time.monotonic())
                return dict(proto=3,client=cid,epoch=state["epoch"],rev=rev,logStart=max(snap,0),
                            snapRev=snap,hasSnap=snap>=0,project=self.home.name,role=role,
                            rules=state["rules"],count=self.db.execute("SELECT count(*) FROM nodes").fetchone()[0])
            need(epoch==state["epoch"],"Stale project. Reconnect.",412)
            cid = int(q.get("client",0))
            client = self.clients.get(cid)
            need(client and client["sid"]==sid and client["role"]==role,"Reconnect",409)
            client["last"] = time.monotonic()
            if route=="POST /bye":
                self.bye(cid)
                return dict(ok=True)
            if route=="POST /presence":
                if body:
                    cam = json.loads(body)
                    need(isinstance(cam,list) and len(cam)==6 and all(math.isfinite(x) for x in cam))
                    client["cam"]=cam
                return dict(peers=self.peers(), locks=self.locks)
            if route=="POST /ops":
                return self.edits(cid,client,body,int(q["seq"]),state)
            if route=="GET /poll":
                since=int(q["since"])
                if since==rev:
                    self.cv.wait_for(lambda: cid not in self.clients or self.state()["rev"]!=since,
                                     max(0,min(18,int(q.get("wait",0)))))
                    need(cid in self.clients,"Reconnect",409)
                    state=self.state()
                    rev,snap=state["rev"],state["snap"]
                if since<snap or since>rev:
                    return dict(resync=True,rev=rev)
                upto, size, batches = since,0,[]
                for r,author,payload in self.db.execute("SELECT * FROM batches WHERE rev>? ORDER BY rev LIMIT 100",(since,)):
                    if author!=cid:
                        batches.append(dict(r=r,c=author,o=json.loads(payload)))
                        size+=len(payload)
                    upto=r
                    if size>2_000_000:
                        break
                return dict(upto=upto,b=batches,peers=self.peers(),want=role=="Owner" and since==rev and rev-snap>=1000)
            if route=="GET /snap/manifest":
                need(snap>=0,"No snapshot",404)
                return dict(snapRev=snap,manifest=json.loads(state["manifest"]))
            if route=="GET /snap/chunk":
                need(int(q["rev"])==snap,"Snapshot changed",409)
                row=self.db.execute("SELECT payload FROM chunks WHERE id=?", (int(q["i"]),)).fetchone()
                need(row,"Missing chunk",404)
                return row[0]
            if route=="GET /history":
                before=int(q.get("before",2**63-1))
                rows=self.db.execute("SELECT rowid AS num,* FROM events WHERE rowid<? ORDER BY rowid DESC LIMIT 50",(before,))
                backups=[dict(file=p.name,size=p.stat().st_size,at=int(p.stat().st_mtime)) for p in self.files()]
                return dict(events=[dict(r) for r in rows], backups=backups, rev=rev,
                            locks=[dict(id=k,path=self.chain(k)[1],name=self.clients[v]["name"]) for k,v in self.locks.items()])
            if route=="POST /lock":
                need(role!="Viewer","Read only",403)
                x=json.loads(body)
                obj=x["id"]
                need(self.db.execute("SELECT 1 FROM nodes WHERE id=?", (obj,)).fetchone(),"Select a synced object")
                if x["lock"]:
                    self.check_lock(cid,obj,True)
                    self.locks[obj]=cid
                else:
                    need(self.locks.get(obj)==cid or role=="Owner","Locked by another user",403)
                    self.locks.pop(obj,None)
                self.event(client,"Locked" if x["lock"] else "Unlocked",self.chain(obj)[1],rev)
                return dict(ok=True)
            need(role=="Owner","Owner key required",403)
            if route=="POST /backup":
                return dict(file=self.save("manual"))
            if route=="POST /restore":
                return self.restore(client,json.loads(body),state)
            if route=="POST /snap/begin":
                base=int(q["base"])
                need(base==rev,"Changes in progress. Try again.",412)
                need(snap<rev,"snapshot is already current",409)
                token=secrets.randbelow(2**30)
                self.staging={k:v for k,v in self.staging.items() if v["id"]!=cid}
                self.staging[token]=dict(id=cid,base=base,parts={},time=time.monotonic())
                return dict(token=token)
            if route in ("POST /snap/part","POST /snap/commit"):
                token=int(q["token"])
                u=self.staging.get(token)
                need(u and u["id"]==cid,"Invalid upload")
                u["time"]=time.monotonic()
                parts=u["parts"]
                if route=="POST /snap/part":
                    i=int(q["i"])
                    need(0<=i<4096 and 0<len(body)<=4*1024*1024)
                    parts[i]=body
                    return dict(ok=True)
                need(u["base"]==rev and rev>snap,"Snapshot race. Retry.",412)
                n=int(q["chunks"])
                need(len(parts)==n and all(i in parts for i in range(n)),"Incomplete snapshot")
                manifest=json.loads(body)
                need(manifest["v"]==2)
                blobs=list(manifest["chunks"])+list(manifest.get("terrain",{}).get("chunks",[]))
                texts=manifest.get("texts") or {}
                blobs+=list(texts.values())
                covered=set()
                for b in blobs:
                    first,count=b["first"],b["n"]
                    need(first>=0 and count>=1 and first+count<=n,"Invalid chunk range")
                    covered.update(range(first,first+count))
                need(len(covered)==n)
                rules=exclusions(manifest.get("rules",""))
                need(snap<0 or rules==state["rules"],"Exclusions must match the project",412)
                self.db.execute("DELETE FROM nodes")
                self.update_index(manifest.pop("index"))
                self.db.execute("DELETE FROM chunks")
                self.db.executemany("INSERT INTO chunks VALUES(?,?)",parts.items())
                self.db.execute("UPDATE state SET snap=?,manifest=?,rules=?", (rev,packed(manifest),rules))
                self.db.execute("DELETE FROM batches WHERE rev<=?", (rev,))
                self.event(client,"Snapshot",self.home.name,rev)
                del self.staging[token]
                self.db.commit()
                try:
                    self.save("snapshot")
                except (OSError, sqlite3.Error) as err:
                    print("Backup failed:",err,flush=True)
                return dict(ok=True)
            raise Refused(404,"Unknown route")


class Handler(BaseHTTPRequestHandler):
    def handle(self):
        self.connection.settimeout(35)
        try:
            super().handle()
        except (ConnectionError, TimeoutError):
            pass

    def log_message(self,*args):
        pass

    def serve(self):
        try:
            self.connection.settimeout(35)
            p=urlsplit(self.path)
            q={k:v[0] for k,v in parse_qs(p.query, max_num_fields=16).items()}
            size=int(self.headers.get("Content-Length","0"))
            need(0<=size<=MAX_REQUEST,"Batch too large",413)
            data=self.rfile.read(size)
            need(len(data)==size)
            result=self.server.project.request(self.command+" "+p.path,q,data,
                self.headers.get("X-Key",""),self.headers.get("X-Session",""),self.headers.get("X-Epoch",""))
            code=200
            raw=result if isinstance(result,bytes) else packed(result).encode()
        except Refused as e:
            code,raw=e.code,packed(dict(error=str(e))).encode()
        except sqlite3.IntegrityError:
            code,raw=422,b'{"error":"Duplicate object ID. Sync paused."}'
        except (ValueError,TypeError,KeyError,IndexError,AttributeError,OverflowError,RecursionError):
            code,raw=400,b'{"error":"Malformed request"}'
        except (sqlite3.Error,OSError) as exc:
            print("Storage error:",exc,flush=True)
            code,raw=503,b'{"error":"Storage unavailable"}'
        try:
            self.send_response(code)
            self.send_header("Content-Type","text/plain; charset=utf-8")
            self.send_header("Content-Length",str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)
        except OSError:
            pass

    do_GET=do_POST=serve


class Relay(ThreadingHTTPServer):
    request_queue_size=64

    def service_actions(self):
        try:
            self.project.tick()
        except (OSError,sqlite3.Error) as exc:
            self.project.next_save=time.monotonic()+30
            print("Backup failed:",exc,flush=True)


def main():
    parser=argparse.ArgumentParser(description="Uncreate+ project server")
    parser.add_argument("--data",type=Path,default=Path("data/Studio"))
    parser.add_argument("--port",type=int,default=7888)
    parser.add_argument("--bind",default="127.0.0.1")
    parser.add_argument("--minutes",type=int,choices=range(5,11),default=5)
    parser.add_argument("--keep",type=int,default=24)
    args=parser.parse_args()
    args.data.mkdir(parents=True,exist_ok=True)
    file=args.data/"keys.local.json"
    if not file.exists():
        with file.open("x", encoding="utf-8") as f:
            json.dump({role:secrets.token_urlsafe(24) for role in ROLES},f,indent=2)
    keys=json.loads(file.read_text(encoding="utf-8-sig"))
    need(set(keys)==set(ROLES) and len(set(keys.values()))==4 and all(re.fullmatch("[a-zA-Z0-9_-]{20,100}",k) for k in keys.values()), "Invalid keys")
    need(args.keep>=3)
    with Relay((args.bind,args.port),Handler) as server:
        server.project=Project(args.data,keys,60*args.minutes,args.keep)
        print(f"Uncreate+ | {args.data.name} | {args.bind}:{server.server_port}\nKeys: {file.resolve()}\n"
              f"Auto backup every {args.minutes} minutes when changed. Keep this window open.",flush=True)
        if args.bind!="127.0.0.1":
            print("Plain HTTP: use only on a trusted private network or behind TLS.",flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass

if __name__=="__main__":
    main()
