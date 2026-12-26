#!/bin/sh
# Build the Windows bundle from a Windows Python environment (for example Git Bash).
set -eu
cd "$(dirname "$0")/.."
py=${PYTHON:-python}
"$py" -c 'import sys; sys.exit("Use Windows Python for the EXE") if sys.platform != "win32" else None'
"$py" -m PyInstaller --clean -y --onefile -n UncreatePlusServer server/plus.py
"$py" tools/package_plus.py
