#!/usr/bin/env python3
"""Extract actionable failure/crash evidence from xcodebuild test logs and .xcresult bundles.

GitHub Actions only surfaces the first ~10 error annotations per step, so generic
"Test crashed with signal abrt." lines are deprioritized in favor of the root cause.
"""
from __future__ import annotations

import glob
import json
import os
import subprocess
import sys
import time


def main() -> None:
    if len(sys.argv) < 3:
        raise SystemExit("usage: report_xcode_test_failure.py <log_path> <xcresult_path>")
    log_path, xcresult_path = sys.argv[1], sys.argv[2]
    annotations: list[str] = []
    summary_lines: list[str] = []

    def emit(msg: str, priority: bool = False) -> None:
        line = (msg or "").replace("\r", " ").replace("\n", " | ")[:800]
        if not line.strip():
            return
        print("DIAG:", line)
        summary_lines.append(f"- `{line}`")
        if priority or len(annotations) < 8:
            annotations.append(line)

    with open(log_path, errors="replace") as fp:
        lines = fp.readlines()

    priority_keys = (
        "Fatal error", "Assertion failed", "Last Exception", "Application Specific",
        "libc++abi", "malloc:", "Terminating", "Crashed Thread", "Exception Type",
        "Termination Reason", "Exceeded timeout", "timed out", "Simulated",
    )
    secondary_keys = ("✘", "failed", "Killed", "error:")
    noise = ("Test crashed with signal abrt.",)

    for ln in lines:
        s = ln.strip()
        if any(k in s for k in priority_keys) and not any(n in s for n in noise):
            emit(s, priority=True)

    try:
        raw = subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", xcresult_path],
            stderr=subprocess.STDOUT, text=True,
        )
        failed_cases: list[str] = []

        def walk(node: object) -> None:
            if isinstance(node, dict):
                if node.get("result") == "Failed" and node.get("nodeType") == "Test Case":
                    failed_cases.append(str(node.get("name", "")))
                for k in ("message", "summary", "name"):
                    val = node.get(k)
                    if node.get("nodeType") in ("Failure Message", "Issue", "Error", "Crash") and val:
                        text = str(val)
                        if not any(n in text for n in noise):
                            emit(text)
                for v in node.values():
                    walk(v)
            elif isinstance(node, list):
                for item in node:
                    walk(item)

        walk(json.loads(raw))
        if failed_cases:
            emit("Failed/in-flight cases: " + "; ".join(dict.fromkeys(failed_cases))[:700])
    except Exception as exc:
        print("xcresulttool notice:", exc)

    now_ts = time.time()
    ips_files = [
        p for p in glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/**/*.ips"), recursive=True)
        if now_ts - os.path.getmtime(p) < 600
    ]
    ips_files.sort(key=os.path.getmtime, reverse=True)
    if ips_files:
        try:
            with open(ips_files[0], errors="replace") as fp:
                ips_lines = fp.readlines()
            payload = json.loads("".join(ips_lines[1:])) if len(ips_lines) > 1 else {}
            emit(
                f"CRASH IPS {os.path.basename(ips_files[0])}: exception={payload.get('exception')} "
                f"termination={payload.get('termination')} asi={payload.get('asi')}",
                priority=True,
            )
            idx = payload.get("faultingThread", 0)
            threads = payload.get("threads", [])
            if idx < len(threads):
                imgs = payload.get("usedImages", [])
                frames = threads[idx].get("frames", [])[:10]
                desc = [
                    f"{imgs[f['imageIndex']].get('name', '?')}!{f.get('symbol', hex(f.get('imageOffset', 0)))}"
                    for f in frames if "imageIndex" in f
                ]
                emit("CRASH THREAD: " + " -> ".join(desc), priority=True)
        except Exception as ips_exc:
            print("ips parse notice:", ips_exc)

    for ln in lines:
        s = ln.strip()
        if any(k in s for k in secondary_keys) and not any(n in s for n in noise):
            emit(s)

    for i, ln in enumerate(lines):
        if any(k in ln for k in priority_keys):
            print(f"=== Log context around line {i} ===")
            print("".join(lines[max(0, i - 5):i + 30]))
            break
    print("=== Tail of test log ===")
    print("".join(lines[-50:]))

    sim_id = os.environ.get("LMA_SIMULATOR_ID")
    if sim_id:
        try:
            sim_log = subprocess.check_output(
                ["xcrun", "simctl", "spawn", sim_id, "log", "show", "--last", "5m", "--style", "compact",
                 "--predicate", 'process == "MedArchive" AND (messageType == 16 OR eventMessage CONTAINS[c] "fatal" OR eventMessage CONTAINS[c] "crash" OR eventMessage CONTAINS[c] "assertion")'],
                text=True, timeout=30, stderr=subprocess.DEVNULL,
            )
            tail = sim_log.splitlines()[-30:]
            print("=== Simulator MedArchive fault/crash log ===")
            print("\n".join(tail))
            for entry in tail[:5]:
                emit("SIM: " + entry)
        except Exception as sim_exc:
            print("simctl log notice:", sim_exc)

    seen: set[str] = set()
    for ann in annotations:
        if ann not in seen:
            seen.add(ann)
            print(f"::error::{ann}")
            if len(seen) >= 9:
                break

    summary_file = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_file and summary_lines:
        with open(summary_file, "a") as fp:
            fp.write(f"\n### Test failure diagnostics (`{os.path.basename(log_path)}`)\n")
            fp.write("\n".join(summary_lines[:20]) + "\n")


if __name__ == "__main__":
    main()
