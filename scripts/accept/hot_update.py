"""Exercise the shipped configuration reader and a pinned older release on loopback."""
from __future__ import annotations

from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid
import zipfile

from _common import OUT, ROOT, detail

sys.path.insert(0, str(ROOT / "tests"))
from test_dispatcher import Server, fake_app

APP_ID = "unrevoke-mac"
CLI = Path("Contents/Resources/bin/unrevoke")
CONFIG = Path("Contents/Resources/config.json")
LEGACY_ZIP = "WeChatUnrevoke-1.0.17.zip"
LEGACY_SHA256 = "458aeba22529230c80944165db4573d3c0aaae5414d91e066995289673b76f1e"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def exercise(temp, app, archive):
    # Copy only the packaged readers and data. Neither sandbox contains a GUI
    # executable or the patch engine. All requests go to the fixture server.
    clients = {key: temp / key for key in ("current", "legacy")}
    for directory in clients.values():
        (directory / CLI).parent.mkdir(parents=True)
    for member in (CLI, CONFIG):
        shutil.copy2(app / member, clients["current"] / member)
    with zipfile.ZipFile(archive) as release:
        for member in (CLI, CONFIG):
            (clients["legacy"] / member).write_bytes(release.read(f"WeChatUnrevoke.app/{member}"))
    (clients["legacy"] / CLI).chmod(0o755)
    counts = [len(json.loads((directory / CONFIG).read_bytes())) for directory in clients.values()]
    versions = [f"acceptance-{i}" for i in range(max(counts) + 1)]
    catalog = json.dumps([{"version": version, "targets": []} for version in versions]).encode()
    target = fake_app(temp / "Fixture.app", "com.tencent.xinWeChat", build=versions[-1])
    checks = {}
    observations = {}
    with closing(Server({"/catalog": (200, catalog), "/broken": (200, b'{"truncated":')})) as server:
        for key, directory in clients.items():
            binary = directory / CLI
            support = directory / "profile"
            cache = support / "config.json"
            env = dict(PATH="/usr/bin:/bin", HOME=str(directory), CFFIXED_USER_HOME=str(directory),
                       UNREVOKE_SUPPORT_DIR=str(support), UNREVOKE_DEFAULTS_DOMAIN=f"test.unrevoke.{uuid.uuid4().hex}",
                       NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")

            def call(*args, route="/catalog", expected=0):
                result = subprocess.run([binary, *args, "--json"], capture_output=True, text=True, timeout=25,
                                        env=dict(env, UNREVOKE_CONFIG_URL=server.url + route))
                if result.returncode != expected:
                    raise RuntimeError(f"{key} {args[0]} exited {result.returncode}: {result.stdout} {result.stderr}")
                return json.loads(result.stdout)

            def read():
                response = call("versions", "-a", target)
                return response["config"]["source"], response["supported_builds"]

            baseline_source, baseline = read()
            refreshed = call("config", "refresh")
            active, values = read()
            downloaded_sha = sha(cache)
            good = (baseline_source == "bundled" and versions[-1] not in baseline and refreshed["result"] == "updated"
                    and active == "cache" and values == versions and cache.read_bytes() == catalog)
            checks["override" if key == "current" else "legacy_client"] = good
            observations[key] = {"cli_sha256": sha(binary), "bundled_versions": len(baseline),
                                 "selected": active, "versions": values, "cache_sha256": downloaded_sha}
            if key == "current":
                rejected = call("config", "refresh", route="/broken", expected=1)
                preserved = sha(cache)
                after_rejection = read()
                cache.write_bytes(b"[")
                fallback = read()
                checks["malformed_fallback"] = (rejected["result"] == "rejected" and preserved == downloaded_sha
                                                and after_rejection == (active, values)
                                                and fallback == (baseline_source, baseline))
                observations[key].update(rejected=rejected["result"], preserved_sha256=preserved,
                                         corrupt_cache_source=fallback[0], fallback_versions=len(fallback[1]))
    checks["legacy_client"] &= observations["current"]["cli_sha256"] != observations["legacy"]["cli_sha256"]
    return {"app_id": APP_ID, "method": "real_product", "checks": checks, "observations": observations,
            "legacy_release": LEGACY_ZIP, "legacy_zip_sha256": LEGACY_SHA256}


def main():
    repo = Path(os.environ.get("SOP_SOURCE_REPO", ROOT)).resolve()
    archive = repo / "dist" / LEGACY_ZIP
    if not archive.is_file() or sha(archive) != LEGACY_SHA256:
        detail("hot_update", f"Restore the published {LEGACY_ZIP} to dist/ with SHA-256 {LEGACY_SHA256}")
        return 78
    app = Path(os.environ.get("SOP_INSTALLED_APP") or "/Applications/WeChatUnrevoke.app")
    with tempfile.TemporaryDirectory(prefix="unrevoke-catalog-") as tmp:
        report = exercise(Path(tmp), app, archive)
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / "hot_update.checks.json"
    path.write_text(json.dumps(report, indent=2) + "\n")
    detail("hot_update", str(report["checks"]), app_id=APP_ID, evidence=str(path.resolve().relative_to(repo)),
           evidence_sha256=sha(path))
    return 0 if all(report["checks"].values()) else 1


if __name__ == "__main__":
    raise SystemExit(main())
