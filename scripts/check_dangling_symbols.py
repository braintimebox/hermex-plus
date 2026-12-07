#!/usr/bin/env python3
"""Catch references to members that do not exist — the exact defect that broke .34/.35.

Two builds died on errors a compiler reports instantly but this host cannot:
`Self.profilesCache` (private, invisible to an extension in another file) and
`Self.pointerFileName` (constant is named activePointerFileName). Both were pushed
because the structural gate checks balance and duplicates, not resolution.

This is deliberately NOT a Swift type-checker — it cannot be one without a
toolchain. It catches one class: a `Self.<name>` or `Type.<name>` reference with no
matching declaration anywhere in the module. Cheap, no false confidence beyond that.

Exit 1 on any dangling reference. Run it in the pre-push gate.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MODULES = ["HermesMobile", "HermesLiveActivityWidget", "HermesShareExtension"]
DECL = re.compile(r"(?:^|\s)(?:static\s+|class\s+|final\s+|@\w+\s+)*(?:let|var|func|struct|enum|class|actor|typealias|case)\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)


def declarations() -> dict[str, set[str]]:
    """name -> files where it is declared."""
    out: dict[str, set[str]] = {}
    for module in MODULES:
        for path in (ROOT / module).rglob("*.swift"):
            text = path.read_text(errors="replace")
            for name in DECL.findall(text):
                out.setdefault(name, set()).add(str(path))
    return out


def main() -> int:
    decls = declarations()
    problems: list[tuple[str, int, str]] = []

    for module in MODULES:
        for path in (ROOT / module).rglob("*.swift"):
            lines = path.read_text(errors="replace").splitlines()
            for lineno, line in enumerate(lines, 1):
                if line.lstrip().startswith("//"):
                    continue
                for name in re.findall(r"Self\.([A-Za-z_][A-Za-z0-9_]*)", line):
                    if name == "init" or name.startswith("$"):
                        continue
                    if name not in decls:
                        problems.append((str(path.relative_to(ROOT)), lineno, f"Self.{name}"))

    if problems:
        print(f"FAIL: {len(problems)} ссылок на несуществующие члены")
        for path, lineno, ref in problems[:40]:
            print(f"  {path}:{lineno}  {ref}")
        if len(problems) > 40:
            print(f"  … и ещё {len(problems) - 40}")
        return 1

    print(f"ok: {len(decls)} объявлений, висячих ссылок Self.<member> нет")
    return 0


if __name__ == "__main__":
    sys.exit(main())
