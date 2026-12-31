#!/usr/bin/env python3
"""Verify a GitApps Windows zip starts on a clean system:
exe + flutter_windows.dll + MSVC runtime DLLs app-local + data."""
import sys, zipfile
REQUIRED = ["gitapps.exe", "flutter_windows.dll", "msvcp140.dll",
            "vcruntime140.dll", "vcruntime140_1.dll",
            "data/app.so", "data/icudtl.dat"]
def main(path):
    names = [n.replace("\\", "/") for n in zipfile.ZipFile(path).namelist()]
    missing = []
    for req in REQUIRED:
        if not any(n == req or n.endswith("/" + req) for n in names):
            missing.append(req)
    if missing:
        print("MISSING:", ", ".join(missing)); return 1
    print("OK: all runtime dependencies present in", path); return 0
if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
