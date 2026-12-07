#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Local preflight for the Hermes Plus Swift targets.

Why this exists: the only iOS compiler lives in CI, seven minutes away, so every
mistake cost a full build. Builds .18-.21 failed on three classes of defect that a
machine can catch in about a second:

  * duplicate top-level declaration  (LauncherEmptyTileIntent in two files)
  * a whole block quietly removed    (widget bundle lost its configuration types)
  * wrong argument type              (String where LocalizedStringResource was required)

This catches the first two. Type inference still needs a real compiler, so the rule
is: preflight clean is necessary, not sufficient.

Checks
  1. Duplicate top-level declarations across the target's files (nested types are
     legal, so only column-zero declarations count).
  2. Required symbols: a widget extension that has lost its configuration intent,
     providers or bundle entries fails here instead of spending a CI run.
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

# PREFLIGHT_ROOT exists so the checker itself can be tested against a fixture tree.
ROOT = Path(os.environ.get("PREFLIGHT_ROOT") or Path(__file__).resolve().parents[1])

TARGETS: dict[str, dict] = {
    "app": {"paths": ["HermesMobile"], "required": []},
    "widget": {
        # The widget target compiles LauncherSnapshot.swift too (shared with the app),
        # which is exactly where .21's duplicate declaration hid.
        "paths": ["HermesLiveActivityWidget", "HermesMobile/Widgets/LauncherSnapshot.swift"],
        "required": [
            "LauncherConfigurationIntent",
            "LauncherConfigProvider",
            "LauncherSmallWidget",
            "LauncherGridWidget",
            "LauncherFullWidget",
            "LauncherWidgetView",
        ],
    },
}

# column-zero type declarations only: `struct Foo`, `final class Foo`, `enum Foo`
TOP_LEVEL = re.compile(
    r"^(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:public |internal |fileprivate |private |final |@objc )*"
    r"(?:struct|class|enum|protocol)\s+([A-Za-z_]\w*)",
    re.M,
)
ANY_DECL = re.compile(r"\b(?:struct|class|enum|protocol)\s+([A-Za-z_]\w*)")


def files_of(paths: list[str]) -> list[Path]:
    out: list[Path] = []
    for rel in paths:
        base = ROOT / rel
        if base.is_dir():
            out.extend(sorted(base.rglob("*.swift")))
        elif base.exists():
            out.append(base)
    return out


def check(target: str, spec: dict) -> list[str]:
    files = files_of(spec["paths"])
    problems: list[str] = []
    where: dict[str, list[str]] = {}
    all_names: set[str] = set()

    for path in files:
        text = path.read_text(encoding="utf-8", errors="replace")
        rel = str(path.relative_to(ROOT))
        all_names.update(ANY_DECL.findall(text))
        for name in TOP_LEVEL.findall(text):
            where.setdefault(name, []).append(rel)

    for name, places in sorted(where.items()):
        unique = sorted(set(places))
        if len(unique) > 1:
            problems.append(f"дубль {name}: {', '.join(unique)}")

    for name in spec.get("required", []):
        if name not in all_names:
            problems.append(f"потерян обязательный тип {name}")

    return problems


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args()

    total = 0
    counts = []
    for target, spec in TARGETS.items():
        found = check(target, spec)
        counts.append(f"{target}: {len(files_of(spec['paths']))} файлов")
        total += len(found)
        for line in found:
            print(f"[{target}] {line}", file=sys.stderr if args.quiet else sys.stdout)
    if total == 0 and not args.quiet:
        pass  # итог печатается ниже, вместе с проверкой ссылок

    # Resolution gate: references to members that do not exist. `.34` and `.35` died on
    # exactly this (`Self.profilesCache` from another file, `Self.pointerFileName` when
    # the constant is `activePointerFileName`) and each cost a seven-minute CI run.
    # A compiler catches it instantly; there is no compiler here, so this does it locally.
    dangling = subprocess.run(
        [sys.executable, str(Path(__file__).with_name("check_dangling_symbols.py"))],
        capture_output=True, text=True,
    )
    output = (dangling.stdout or dangling.stderr).strip()
    if output:
        print(output, file=sys.stderr if args.quiet else sys.stdout)
    if dangling.returncode != 0:
        total += 1

    if total == 0 and not args.quiet:
        print(f"preflight ok ({'; '.join(counts)})")
    return 1 if total else 0

if __name__ == "__main__":
    sys.exit(main())
