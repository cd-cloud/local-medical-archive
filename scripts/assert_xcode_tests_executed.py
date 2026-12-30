#!/usr/bin/env python3
"""Require successful test execution and check every named regression in the result bundle.

Swift Testing method-level -only-testing/-skip-testing filters need a trailing `()`;
without it xcodebuild can match 0 tests and still return exit code 0.
"""
from __future__ import annotations

import argparse
import json
import subprocess


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("xcresult_path")
    parser.add_argument("--min", type=int, default=1)
    parser.add_argument("--require-passed-name", action="append", default=[])
    args = parser.parse_args()

    raw = subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", args.xcresult_path],
        stderr=subprocess.STDOUT, text=True,
    )
    cases: list[tuple[str, str]] = []

    def walk(node: object) -> None:
        if isinstance(node, dict):
            if node.get("nodeType") == "Test Case":
                cases.append((str(node.get("name", "")), str(node.get("result", ""))))
            for v in node.values():
                walk(v)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(json.loads(raw))
    passed = {name.removesuffix("()") for name, result in cases if result == "Passed"}
    executed = [c for c in cases if c[1] != "Skipped"]
    summary = f"total={len(cases)} executed={len(executed)} results={sorted({r for _, r in cases})}"

    failed = [name for name, result in cases if result == "Failed"]
    if failed:
        raise SystemExit(f"::error::Failed tests in {args.xcresult_path}: {failed[:5]}, {summary}")

    if len(executed) < args.min:
        raise SystemExit(f"::error::Expected at least {args.min} executed test(s) in {args.xcresult_path}, got {summary}")

    for needle in args.require_passed_name:
        if needle.removesuffix("()") not in passed:
            matched = [f"{n}={r}" for n, r in cases if needle in n][:5]
            raise SystemExit(
                f"::error::Required test '{needle}' did not pass in {args.xcresult_path}; "
                f"matched={matched}, {summary}"
            )

    print(f"OK: {args.xcresult_path} {summary}")


if __name__ == "__main__":
    main()
