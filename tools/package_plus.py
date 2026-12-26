"""Package the host and a plugin-only friend bundle, never the project or keys."""
from pathlib import Path
import shutil
import subprocess
import sys
import zipfile
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
dist = root / "dist"
out = dist / "UncreatePlus"
out.mkdir(parents=True, exist_ok=True)
plugin = out / "UncreatePlus.rbxmx"
subprocess.run([sys.executable, root / "plugin/build.py", plugin], check=True)
tree = ET.parse(plugin)
scripts = tree.findall(".//Item")
assert len(scripts) == len(list((root / "plugin/src").glob("*.luau")))
for item in scripts:
    props = item.find("Properties")
    name = props.find("string").text
    stem = "init.server" if item.get("class") == "Script" else name
    assert props.find("ProtectedString").text == (root / "plugin/src" / (stem + ".luau")).read_text(encoding="utf-8")
shutil.copyfile(root / "docs/setup.md", out / "README.md")
for src in [root / "LICENSE", root / "start-server.bat", dist / "UncreatePlusServer.exe"]:
    shutil.copyfile(src, out / src.name)
for suffix, names in [
    ("Friend", [plugin.name, "LICENSE", "README.md"]),
    ("Windows", [plugin.name, "LICENSE", "README.md", "start-server.bat", "UncreatePlusServer.exe"]),
]:
    archive = dist / f"UncreatePlus-{suffix}.zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
        for name in names:
            z.write(out / name, "UncreatePlus/" + name)
    with zipfile.ZipFile(archive) as z:
        assert z.testzip() is None
    print(archive)
