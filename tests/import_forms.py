"""Import the same settings into a fresh profile for each input form.

    python3 tests/import_forms.py [--app /path/to/WeChatUnrevoke.app]

Uses the shared clean-environment runner and the CLI inside its isolated app
copy. Exercises settings only. Window drop and confirmation need GUI coverage.
"""
from __future__ import annotations

import json
import os
import plistlib
import struct
import subprocess
import sys
import zipfile
import zlib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CONFIG = {
    "name": "unrevoke-import-forms",
    "app": os.environ.get("SOP_INSTALLED_APP", "/Applications/WeChatUnrevoke.app"),
    "commands": [],
}


def stored_rar(target: Path, payload: bytes):
    """One stored RAR4 member. macOS ships a reader but no RAR writer."""
    def header(kind: int, flags: int, fields: bytes):
        body = struct.pack("<BHH", kind, flags, 7 + len(fields)) + fields
        return struct.pack("<H", zlib.crc32(body) & 0xffff) + body

    name = b"settings.json"
    fields = struct.pack("<IIBIIBBHI", len(payload), len(payload), 3, zlib.crc32(payload),
                         0, 20, 0x30, len(name), 0o100644) + name
    target.write_bytes(b"Rar!\x1a\x07\x00" + header(0x73, 0, bytes(6))
                       + header(0x74, 0x8000, fields) + payload + header(0x7b, 0, b""))
    decoded = subprocess.run(["/usr/bin/bsdtar", "-xOf", target, name.decode()],
                             capture_output=True, check=True, timeout=10).stdout
    if decoded != payload:
        raise ValueError("RAR fixture did not round-trip")


def forms(folder: Path, exported: Path):
    payload = exported.read_bytes()
    nested = folder / "同事的设置"
    nested.mkdir()
    (nested / "配置.json").write_bytes(payload)
    (nested / "说明.txt").write_text("这些是这台 Mac 的保护偏好。", encoding="utf-8")
    plain = folder / "settings.zip"
    with zipfile.ZipFile(plain, "w") as archive:
        archive.writestr("settings.json", payload)
    finder = folder / "Finder.zip"
    subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", nested, finder],
                   check=True, timeout=10)
    # Finder includes this metadata when a file has a resource fork.
    with zipfile.ZipFile(finder, "a") as archive:
        member = "__MACOSX/同事的设置/._配置.json"
        if member not in archive.namelist():
            archive.writestr(member, b"metadata")
    windows = folder / "Windows.zip"
    seven = folder / "settings.7z"
    for target, options in ((windows, ["--format", "zip", "--options", "zip:hdrcharset=CP936"]),
                            (seven, ["--format", "7zip"])):
        subprocess.run(["/usr/bin/bsdtar", "-c", *options, "-f", target, nested.name],
                       cwd=folder, check=True, timeout=10)
    rar = folder / "settings.rar"
    stored_rar(rar, payload)
    # Unsorted files from a Mac may include its raw preferences, not an export.
    raw = folder / "raw"
    raw.mkdir()
    (raw / "io.github.zengtianli.unrevoke.plist").write_bytes(plistlib.dumps({"variant": "silent"}))
    (raw / "说明.txt").write_text("微信设置迁移", encoding="utf-8")
    return {"json": exported, "folder": nested, "zip": plain, "finder": finder,
            "gbk_zip": windows, "seven_zip": seven, "rar": rar, "raw_folder": raw}


def steps(ce):
    def run(profile, label, *args, expect):
        return ce.run({"name": label, "run": ["{bin}/unrevoke", *args, "--json"], "expect": expect,
                       "offline": True, "timeout": 15,
                       "env": {"UNREVOKE_DEFAULTS_DOMAIN": "{test_domain}." + profile,
                               "APP_LIFECYCLE_SUPPORT_DIR": "{work}/support-" + profile}})

    downloads = ce.home / "Downloads"
    downloads.mkdir()
    exported = downloads / "settings.json"
    run("sender", "sender.set", "settings", "set", "variant", "silent",
        expect={"ok": True, "value": "silent"})
    run("sender", "sender.export", "config", "export", "-o", str(exported), expect={"ok": True})
    if not exported.is_file():
        return
    source = json.loads(exported.read_bytes())
    if not ce.check("sender.exported_value", source.get("values", {}).get("defaults.variant") == "silent"):
        return
    info = plistlib.loads((ce.app / "Contents/Info.plist").read_bytes())
    ce.notes["tested_build"] = info["CFBundleVersion"]
    for shape, path in forms(downloads, exported).items():
        ce.check(shape + ".fresh", not (ce.work / ("support-" + shape)).exists())
        imported = run(shape, shape + ".import", "config", "import", str(path), "--yes",
                       expect={"ok": True, "imported": True})
        ce.notes.setdefault("import_errors", {})[shape] = imported.get("error", {}).get("code")
        if imported.get("imported"):
            run(shape, shape + ".readback", "settings", expect={"variant": "silent", "variant_saved": True})


if __name__ == "__main__":
    sys.path.insert(0, str(Path.home() / "Dev/tools/dev/lib/tools/macapp"))
    import clean_env
    report = ROOT / "build/import-forms/report.json"
    sys.exit(clean_env.main([__file__, "--report", str(report), *sys.argv[1:]]))
