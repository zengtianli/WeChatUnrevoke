#!/usr/bin/env python3
"""The product's promise, checked on this Mac: anti-revoke is in effect in the WeChat being used.

    scripts/promise.py [--app <WeChat.app>] [--self-test]

Read-only: `unrevoke doctor --json`, `ps` and `lsof`. WeChat is never touched, patched or restarted.

1. The engine's own verdict (`overall`) on the installed WeChat. A WeChat update that replaced the
   patched file, an unsupported build or a half-applied patch all show up here.
2. The running process loaded the file the engine just judged: same inode, started after the last
   write. A patch written under a running WeChat is not in effect until it restarts.

What it cannot see: whether a recalled message really stays. Only receiving one proves that.

Exit 0 kept, 1 not kept, 2 cannot tell. The last line carries counts and times only.
"""
import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

WECHAT = "/Applications/WeChat.app"
UNREVOKE = "/Applications/WeChatUnrevoke.app/Contents/Resources/bin/unrevoke"
PATCHED = "Contents/Resources/wechat.dylib"
KEPT = {"protected": "防撤回和拦截更新都在", "antiRevokeOnly": "防撤回在，这个版本拦不了更新"}
BROKEN = {"unprotected": "防撤回没开", "partial": "防撤回和拦截更新只剩一项", "unsupportedBuild": "微信换了版本，补丁库还没收录",
          "mixed": "补丁点的内容对不上", "brokenBundle": "微信的签名权限坏了"}


def verdict(overall, build, processes):
    """(exit code, sentence). `processes`: one {"stale": True | False | None} per running WeChat;
    None is a process whose loaded file could not be read."""
    tag = f"微信 build {build}" if build else "微信"
    if overall in BROKEN:
        return 1, f"{tag}：{BROKEN[overall]}"
    if overall not in KEPT:
        return 2, "体检没给出能认的结论"
    stale = [p["stale"] for p in processes]
    if any(value is True for value in stale):
        return 1, f"{tag}：补丁在盘上，但正在跑的微信开得比它早，重开微信才生效"
    if any(value is None for value in stale):
        return 2, f"{tag}：{KEPT[overall]}；读不到正在跑的微信装的是哪一份"
    state = "正在跑的就是这一份" if stale else "微信现在没开"
    return 0, f"{tag}：{KEPT[overall]}，{state}"


def is_stale(loaded, inode, written, started):
    """`loaded`: inodes of the patched file this process has mapped; empty when none was listed."""
    if not loaded:
        return None
    return inode not in loaded or started < written


def doctor(app):
    try:
        done = subprocess.run([UNREVOKE, "doctor", "--json", "-a", app], capture_output=True, text=True, timeout=120)
        return json.loads(done.stdout)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return {}


def seconds(etime):
    """ps etime ([[dd-]hh:]mm:ss) in seconds."""
    days, _, clock = etime.rpartition("-")
    total = 0
    for part in clock.split(":"):
        total = total * 60 + int(part)
    return total + int(days or 0) * 86400


def running(app):
    target = Path(app) / PATCHED
    info = target.stat()
    main = f"{app}/Contents/MacOS/WeChat"
    rows = subprocess.run(["ps", "-axo", "pid=,etime=,comm="], capture_output=True, text=True, timeout=30).stdout
    found = []
    for row in rows.splitlines():
        pid, etime, command = row.split(None, 2)
        if command.strip() != main:
            continue
        listed = subprocess.run(["lsof", "-a", "-p", pid, "-d", "txt", "-Fin"], capture_output=True, text=True, timeout=60).stdout
        loaded, inode = set(), None
        for line in listed.splitlines():
            if line[:1] == "i":
                inode = int(line[1:])
            elif line[:1] == "n" and line[1:].split(" (")[0].endswith(PATCHED):
                loaded.add(inode)
        found.append({"stale": is_stale(loaded, info.st_ino, info.st_mtime, time.time() - seconds(etime))})
    return found


def self_test():
    fresh, old, unread = {"stale": False}, {"stale": True}, {"stale": None}
    cases = [("protected", [fresh], 0), ("antiRevokeOnly", [fresh], 0), ("protected", [], 0), ("protected", [old], 1),
             ("protected", [fresh, old], 1), ("protected", [unread], 2), ("antiRevokeOnly", [old], 1), (None, [fresh], 2), ("new", [], 2)]
    cases += [(name, [fresh], 1) for name in BROKEN]
    bad = [case for case in cases if verdict(case[0], "1", case[1])[0] != case[2]]
    times = [(is_stale({7}, 7, 100, 200), False), (is_stale({7}, 7, 200, 100), True), (is_stale({6}, 7, 100, 200), True),
             (is_stale(set(), 7, 100, 200), None), (seconds("01:02"), 62), (seconds("2-03:04:05"), 183845)]
    bad += [pair for pair in times if pair[0] != pair[1]]
    print(f"self-test: {len(cases) + len(times) - len(bad)} of {len(cases) + len(times)} as expected", *bad)
    return 1 if bad else 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", default=WECHAT)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not Path(args.app, PATCHED).exists():
        print("没找到微信，没法核对")
        return 2
    status = doctor(args.app)
    code, sentence = verdict(status.get("overall"), status.get("build"), running(args.app))
    print(sentence)
    return code


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:  # an uncaught error exits 1, which would read as "not kept"
        print(f"检查没跑成（{type(error).__name__}）")
        sys.exit(2)
