#!/usr/bin/env python3
"""Release-gate invariants for .github/workflows/build-ipa.yml.

This is the regression test for the defect that let 4.5.3 ship an IPA while 159
tests were failing: `publish` declared `needs: [guard, build]`, so the suite was
never a gate. A comment claimed otherwise — which is exactly why the check reads
the parsed YAML and not the prose.

Exits 1 (and names the violation) when:
  * `publish` does not depend on the test job;
  * `publish` does not depend on the IPA package job;
  * `publish` does not depend on guard / unit-build;
  * `publish` carries `always()` in its `if` (that would unpin it from needs);
  * the test job is missing entirely;
  * no step in `publish` re-checks the upstream results (skipped would slip through).

Usage: python3 scripts/check-workflow-gates.py [path]
"""

from __future__ import annotations

import sys
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover - guard job has PyYAML via the runner image
    print("PyYAML is required (pip install pyyaml)", file=sys.stderr)
    raise SystemExit(2)

DEFAULT = Path(".github/workflows/build-ipa.yml")
REQUIRED_DEPENDENCIES = ("guard", "unit-build", "test", "build")


def fail(msg: str, violations: list[str]) -> None:
    violations.append(msg)
    print(f"FAIL {msg}")


def main(path: Path) -> int:
    if not path.exists():
        print(f"FAIL workflow not found: {path}")
        return 1

    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    jobs = (data or {}).get("jobs") or {}
    violations: list[str] = []

    if "test" not in jobs:
        fail("no `test` job in the workflow — nothing gates the suite", violations)

    publish = jobs.get("publish")
    if publish is None:
        fail("no `publish` job — cannot verify that a release is gated", violations)
    else:
        needs = publish.get("needs")
        if isinstance(needs, str):
            needs = [needs]
        needs = list(needs or [])
        for dep in REQUIRED_DEPENDENCIES:
            if dep not in needs:
                fail(f"publish does not need `{dep}` (needs={needs})", violations)

        if_expr = str(publish.get("if", ""))
        if "always()" in if_expr:
            fail("publish `if` uses always(), which unpins it from `needs`", violations)

        steps = publish.get("steps") or []
        guards_results = any(
            "needs." in str(step.get("run", "")) or "needs." in str(step.get("env", ""))
            for step in steps
            if isinstance(step, dict)
        )
        if not guards_results:
            fail("no step in publish re-checks upstream results (skipped would pass)", violations)

    if violations:
        print(f"\n{len(violations)} release-gate violation(s)", file=sys.stderr)
        return 1
    print("OK release gate: publish depends on guard, unit-build, test and build, "
          "and re-checks their results")
    return 0


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT
    raise SystemExit(main(target))
