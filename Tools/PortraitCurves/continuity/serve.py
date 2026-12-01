"""Loopback-only review. Favorites and exact native drawing revisions live in this run's store."""
import argparse
from contextlib import closing
import datetime
import functools
import gzip
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import mimetypes
from pathlib import Path
import re
import sqlite3
import subprocess
import tempfile
from urllib.parse import urlsplit


def pack(value):
    return json.dumps(value,separators=(",",":")).encode()


def native_paths(paths, extent):
    # A bank vertex exactly on a fractional field edge may round outwards when
    # stored in integer micrometres. The native program validates the exact field.
    rounded = [round(mm * 1000) for mm in extent]
    limits = [um - int(um / 1000 > mm) for um, mm in zip(rounded, extent)]
    result = []
    for path in paths:
        corrected = []
        for i, value in enumerate(path):
            axis = i % 2
            if not 0 <= value <= rounded[axis]:
                raise ValueError("Bank vertex lies outside its drawing field")
            corrected.append(min(value, limits[axis]))
        result.append(corrected)
    return result


class Review:
    def __init__(self, root, state, native):
        self.root=root
        self.state=state
        self.native=native
        self.catalog={r["id"]:r for r in json.loads((root/"catalog.json").read_bytes())}
        state.mkdir(parents=True,exist_ok=True)
        self.db=state/"review.sqlite3"
        with closing(sqlite3.connect(self.db)) as db, db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS choices(photo TEXT, profile TEXT, count INTEGER, geometry TEXT,
                    hash TEXT, selected INTEGER, favorite INTEGER, PRIMARY KEY(photo,profile,count));
                CREATE UNIQUE INDEX IF NOT EXISTS one_favorite ON choices(photo) WHERE favorite=1;
                CREATE TABLE IF NOT EXISTS transitions(photo TEXT,profile TEXT,count INTEGER,active INTEGER,
                    beforeHash TEXT,afterHash TEXT, PRIMARY KEY(photo,profile,count));
                CREATE TABLE IF NOT EXISTS events(seq INTEGER PRIMARY KEY,time TEXT,photo TEXT,profile TEXT,
                    count INTEGER, action TEXT,active INTEGER,hash TEXT);
                CREATE TABLE IF NOT EXISTS identity(catalog TEXT PRIMARY KEY);
            """)
            identity=hashlib.sha256((root/"catalog.json").read_bytes()).hexdigest()
            prior=db.execute("SELECT catalog FROM identity").fetchone()
            if prior and prior[0]!=identity:
                raise ValueError("This selection store belongs to another drawing dataset.")
            db.execute("INSERT OR IGNORE INTO identity VALUES (?)",(identity,))

    @functools.lru_cache(maxsize=7)
    def bank(self,pid):
        return self.payload(pid,"bank",self.catalog[pid]["bankHash"])

    @functools.lru_cache(maxsize=4)
    def views(self,pid,profile):
        return self.payload(pid,profile,self.catalog[pid]["profiles"][profile])

    def payload(self,pid,kind,expected):
        raw=gzip.decompress((self.root/"data"/pid/(kind+".json.gz")).read_bytes())
        if hashlib.sha256(raw).hexdigest()!=expected:
            raise ValueError("Cached geometry differs from its catalog.")
        return json.loads(raw)

    def retain(self,pid,profile,n):
        bank=self.bank(pid)
        ids=self.views(pid,profile)[str(n)]
        extent=bank["extent"]
        paths=native_paths([bank["paths"][i] for i in ids],extent)
        geom=hashlib.sha256(pack([extent,paths])).hexdigest()
        root=self.state/"drawings"
        root.mkdir(exist_ok=True)
        dest=root/geom
        if not dest.exists():
            with tempfile.TemporaryDirectory(dir=root) as temp:
                stage=Path(temp)/"native"
                stage.mkdir()
                payload=dict(extent=extent,paths=paths,geometryID=geom)
                (stage/"paths.json").write_bytes(pack(payload))
                out=subprocess.check_output([self.native,stage/"paths.json",stage],text=True,timeout=30)
                program=json.loads((stage/"program.json").read_bytes())
                h=bytes(program["contentHash"]["bytes"]).hex()
                if out.strip()!=h or len(program["strokes"])!=n or not all(s["style"]["nominalLineWidth"]==.4 for s in program["strokes"]):
                    raise ValueError("Native export differs from the selected drawing.")
                (stage/"receipt.json").write_bytes(pack(dict(geometryID=geom,programHash=h,strokeCount=n)))
                stage.rename(dest)
        return geom,json.loads((dest/"receipt.json").read_bytes())["programHash"]

    def state_json(self,db):
        return dict(choices=[dict(v) for v in db.execute("SELECT * FROM choices WHERE selected=1 ORDER BY photo,count,profile")],
                    transitions=[dict(v) for v in db.execute("SELECT * FROM transitions WHERE active=1 ORDER BY photo,count,profile")])

    def get_state(self,export):
        with closing(sqlite3.connect(self.db)) as db:
            db.row_factory=sqlite3.Row
            result=self.state_json(db)
            if export:
                result.update(runs=list(self.catalog.values()),events=[dict(v) for v in db.execute("SELECT * FROM events ORDER BY seq")])
            return result

    def update(self,v):
        pid,profile,n,action,on=[v[k] for k in ("photo","profile","count","action","active")]
        rec=self.catalog[pid]
        if (rec["profiles"][profile]!=v["views"] or type(n) is not int or not 1<=n<=rec["maximum"]
            or action not in ("select","favorite","transition") or type(on) is not bool):
            raise ValueError("Invalid drawing or review action.")
        if action=="transition" and n==1:
            raise ValueError("The first drawing has no predecessor.")
        with closing(sqlite3.connect(self.db,timeout=40)) as db, db:
            db.row_factory=sqlite3.Row
            db.execute("BEGIN IMMEDIATE")
            geom,h=self.retain(pid,profile,n)
            key=(pid,profile,n)
            if action=="transition":
                _,before=self.retain(pid,profile,n-1)
                db.execute("INSERT OR REPLACE INTO transitions VALUES (?,?,?,?,?,?)",(*key,on,before,h))
            else:
                db.execute("INSERT OR IGNORE INTO choices VALUES (?,?,?,?,?,0,0)",(*key,geom,h))
                if action=="favorite":
                    if on:
                        db.execute("UPDATE choices SET favorite=0 WHERE photo=?",(pid,))
                    db.execute("UPDATE choices SET favorite=?, selected=MAX(selected,?) WHERE photo=? AND profile=? AND count=?",(on,on,*key))
                else:
                    db.execute("UPDATE choices SET selected=?,favorite=MIN(favorite,?) WHERE photo=? AND profile=? AND count=?",(on,on,*key))
            now=datetime.datetime.now(datetime.timezone.utc).isoformat()
            db.execute("INSERT INTO events(time,photo,profile,count,action,active,hash) VALUES (?,?,?,?,?,?,?)",(now,*key,action,on,h))
            return self.state_json(db)


class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):
        pass

    def send(self,body,kind,code=200,compressed=False):
        self.send_response(code)
        self.send_header("Content-Type",kind)
        self.send_header("Content-Length",str(len(body)))
        self.send_header("Cache-Control","no-store")
        if compressed:
            self.send_header("Content-Encoding","gzip")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError,ConnectionResetError):
            pass

    def do_GET(self):
        path=urlsplit(self.path).path
        app=self.server.review
        if path in ("/api/state","/api/export"):
            return self.send(pack(app.get_state(path=="/api/export")),"application/json")
        if path=="/catalog.json":
            file=app.root/"catalog.json"
        elif path in ("/","/index.html","/app.js","/style.css"):
            file=Path(__file__).resolve().parent/(path.lstrip("/") or "index.html")
        else:
            match=re.fullmatch(r"/data/(p[0-9]{3})/([a-z-]+)\.(png|json)",path)
            if match and match[1] in app.catalog:
                pid, name, ext = match.groups()
                rec = app.catalog[pid]
                if ext == "json":
                    valid = name == "bank" or name in rec["profiles"] or (name == "allocation" and "allocationHash" in rec)
                    if valid:
                        file = app.root/"data"/pid/(name+".json.gz")
                        return self.send(file.read_bytes(),"application/json",compressed=True)
                if ext != "png" or name not in ("photo", "tone"):
                    return self.send(b"Missing","text/plain",404)
                file = app.root/"data"/pid/(name+".png")
            else:
                match=re.fullmatch(r"/saved/([a-f0-9]{64})/(program.json|preview.png|receipt.json)",path)
                if not match:
                    return self.send(b"Missing","text/plain",404)
                file=app.state/"drawings"/match[1]/match[2]
        if not file.is_file():
            return self.send(b"Missing","text/plain",404)
        self.send(file.read_bytes(),mimetypes.guess_type(str(file))[0] or "application/octet-stream")

    def do_POST(self):
        if (self.path!="/api/review" or self.headers.get("Origin")!="http://"+self.headers.get("Host","")
            or not self.headers.get("Content-Type","").startswith("application/json")):
            return self.send(b"Invalid origin or route","text/plain",403)
        try:
            size=int(self.headers.get("Content-Length",0))
            if not 0<size<=2048:
                raise ValueError("Invalid payload.")
            result=self.server.review.update(json.loads(self.rfile.read(size)))
            self.send(pack(result),"application/json")
        except (KeyError,ValueError,TypeError) as error:
            self.send(str(error).encode(),"text/plain",400)
        except (sqlite3.Error,OSError,subprocess.SubprocessError):
            self.send(b"Native save failed. The previous selection is intact.","text/plain",500)


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("root",type=Path)
    parser.add_argument("--state",type=Path)
    parser.add_argument("--native",type=Path,default=Path.home()/"Documents/Portrait-50-Workshop/tools/NativePreview")
    parser.add_argument("--port",type=int,default=8821)
    args=parser.parse_args()
    server=ThreadingHTTPServer(("127.0.0.1",args.port),Handler)
    server.review=Review(args.root,args.state or args.root/"review",args.native)
    server.serve_forever()
