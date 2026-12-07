#!/usr/bin/env python3
"""Hermex Plus delivery pipeline — one entry point, fixed stages, stop on first red.

Правило сильнее промпта только когда оно исполняется. Здесь правила — это стадии:
каждая возвращает pass/fail с числом, и падение останавливает конвейер. Обойти можно
только правкой файла, и это видно в git diff — в отличие от абзаца в инструкции.

  python3 scripts/pipeline.py lint              структура репозитория
  python3 scripts/pipeline.py build             последний CI-прогон для HEAD
  python3 scripts/pipeline.py artifact          IPA: расширения на месте, версия совпадает
  python3 scripts/pipeline.py telemetry         бюджеты из телеметрии приложения
  python3 scripts/pipeline.py all               всё подряд, стоп на первом провале

Код возврата: 0 — все выполненные стадии зелёные; 1 — первая красная; 3 — стадия ждёт
внешнего события (сборка в очереди), это не провал и не успех.
"""
from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO = "inboxproc/hermes-plus"
BUDGETS = Path.home() / ".hermes/scripts/hermex_perf_report.py"


def sh(cmd: str, cwd: Path | None = None, timeout: int = 600) -> tuple[int, str]:
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout, cwd=cwd or ROOT)
    return p.returncode, ((p.stdout or "") + (p.stderr or "")).strip()


def version() -> tuple[str, str]:
    text = (ROOT / "Config/Version.xcconfig").read_text()
    app = re.search(r"APP_VERSION\s*=\s*([\w.]+)", text)
    build = re.search(r"APP_BUILD\s*=\s*([\w.]+)", text)
    return (app.group(1) if app else "?"), (build.group(1) if build else "?")


# ---------------------------------------------------------------- стадии

def stage_lint() -> tuple[bool, str, list[str]]:
    notes = []
    rc, out = sh("python3 scripts/preflight_swift.py")
    notes.append(out.splitlines()[-1] if out else "preflight: нет вывода")
    if rc != 0:
        return False, "структура репозитория", notes

    rc, out = sh("python3 scripts/check_dangling_symbols.py")
    notes.append(out.splitlines()[0] if out else "ссылки: нет вывода")
    if rc != 0:
        return False, "висячие ссылки на несуществующие члены", notes

    v, b = version()
    rc, out = sh("python3 scripts/sync-version.py --check")
    notes.append(f"версия {v} build {b}: {'совпадает' if rc == 0 else 'РАСХОДИТСЯ'}")
    if rc != 0:
        return False, "версия и build расходятся по файлам", notes

    return True, "структура, ссылки, версия", notes


def stage_build() -> tuple[bool, str, list[str]]:
    rc, out = sh("git rev-parse HEAD")
    head = out.strip()

    # Проверяем прогон для коммита, который последним изменил собираемый код.
    # HEAD может быть коммитом скриптов — тогда искать его прогон бессмысленно.
    rc, out = sh("git log -1 --format=%H -- '*.swift' 'Config/*.xcconfig' '*.pbxproj'")
    code_head = out.strip() or head

    rc, out = sh(f'gh run list -R {REPO} --workflow unsigned-ipa.yml --limit 8 '
                 f'--json headSha,status,conclusion,databaseId')
    if rc != 0:
        return False, "не удалось прочитать список прогонов", [out[:120]]
    try:
        runs = json.loads(out)
    except json.JSONDecodeError:
        return False, "gh вернул не JSON", [out[:120]]

    mine = [r for r in runs if r.get("headSha") == code_head]
    if not mine:
        return False, "для коммита кода сборки нет", [f"code {code_head[:8]} не собирался"]
    run = mine[0]
    state = f"{run['status']}/{run.get('conclusion') or '-'}"
    if run["status"] != "completed":
        return False, "сборка ещё не завершена", [f"run {run['databaseId']}: {state}"]
    if run.get("conclusion") != "success":
        return False, "сборка упала", [f"run {run['databaseId']}: {state}"]
    return True, "сборка успешна", [f"run {run['databaseId']}: {state}"]


def stage_artifact() -> tuple[bool, str, list[str]]:
    v, b = version()
    tag = f"unsigned-{v}-{b}"
    rc, out = sh(f'gh release view {tag} -R {REPO} --json assets -q ".assets[].name"')
    if rc != 0:
        return False, f"релиза {tag} нет", ["сборка не опубликована или упала"]
    names = [n for n in out.split() if n.endswith(".ipa")]
    if not names:
        return False, f"в релизе {tag} нет IPA", [out[:120]]

    notes = [f"релиз {tag}: {names[0]}"]
    tmp = Path(tempfile.mkdtemp(prefix="hermes-pipe-"))
    try:
        rc, out = sh(f"gh release download {tag} -R {REPO} -p '*.ipa' -D {tmp} --clobber")
        if rc != 0:
            return False, "IPA не скачался", [out[:120]]
        ipa = next(tmp.glob("*.ipa"))
        with zipfile.ZipFile(ipa) as zf:
            entries = zf.namelist()
        appex = sorted({m.group(1) for e in entries if (m := re.search(r"PlugIns/([^/]+\.appex)/", e))})
        notes.append(f"размер {ipa.stat().st_size / 1e6:.1f} МБ, расширений {len(appex)}: {', '.join(appex) or 'нет'}")
        if not appex:
            return False, "в IPA нет ни одного расширения", notes
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return True, "артефакт собран и содержит расширения", notes


def stage_telemetry() -> tuple[bool, str, list[str]]:
    rc, out = sh(f"python3 {BUDGETS} --days 3")
    lines = out.splitlines()
    red = [l for l in lines if l.strip().endswith("MISS")]
    notes = red[:4] or [l for l in lines if "ok" in l][:3]
    if rc != 0:
        return False, f"бюджетов нарушено: {len(red)}", notes
    return True, "все бюджеты в норме", notes


STAGES = {
    "lint": stage_lint,
    "build": stage_build,
    "artifact": stage_artifact,
    "telemetry": stage_telemetry,
}
ORDER = ["lint", "build", "artifact", "telemetry"]


def run(stages: list[str]) -> int:
    print(f"PIPELINE Hermex Plus — версия {version()[0]} build {version()[1]}\n")
    worst = 0
    for name in stages:
        ok, title, notes = STAGES[name]()
        waiting = not ok and "не завершена" in title
        mark = "PASS" if ok else ("WAIT" if waiting else "FAIL")
        print(f"{mark} {name:<10} {title}")
        for n in notes:
            print(f"            {n}")
        if waiting:
            print(f"\nостановлено на «{name}»: ждём внешнего события. Повтори позже — это не провал.")
            return 3
        if not ok:
            print(f"\nостановлено на «{name}». Следующие стадии не запускались.")
            return 1
    print("\nвсе стадии пройдены")
    return worst


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("stage", choices=list(STAGES) + ["all"])
    args = ap.parse_args()
    return run(ORDER if args.stage == "all" else [args.stage])


if __name__ == "__main__":
    sys.exit(main())
