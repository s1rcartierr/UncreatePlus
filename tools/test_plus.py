"""Run against an ephemeral loopback relay. No real project directory is opened."""
import os, shutil, sys, tempfile, subprocess, threading
from pathlib import Path
base=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(base/"server"))
from plus import Relay, Project, Handler
lune=os.environ.get("LUNE") or shutil.which("lune") or base/".dev/lune.exe"
with tempfile.TemporaryDirectory() as temp, Relay(("127.0.0.1",0),Handler) as server:
    server.project=Project(temp, {"Owner":"test"})
    threading.Thread(target=server.serve_forever,daemon=True).start()
    try:
        for name in ("text_sync","e2e"):
            subprocess.run([lune,"run",name+".luau"],cwd=base/"plugin/test",
              env=dict(os.environ,UNCREATE_KEY="test",UNCREATE_URL="127.0.0.1:"+str(server.server_port)),check=True,timeout=140)
    finally:
        server.shutdown()
        server.project.db.close()
