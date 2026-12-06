#!/usr/bin/env python3
"""Нумерация сборок: APP_BUILD = YYYYMMDD.N.

Зачем. Номер сборки существует ровно для одного: отличить одну установленную
сборку от другой. Прежний формат `202612060210` (метка времени до минуты) это
формально выполнял, но человеку не давал ничего: в Feather и в «О приложении»
он читался как случайные цифры, а «какая сборка новее» приходилось выяснять по
дате изменения файла.

Формат `YYYYMMDD.N`:
  * N — порядковый номер сборки ЗА ДЕНЬ, начиная с 1;
  * `20261206.2` читается как «вторая сборка 6 декабря 2026»;
  * значение остаётся монотонно растущим, а значит iOS не считает новую сборку
    откатом, и `CURRENT_PROJECT_VERSION` продолжает работать как версия.

Откуда берётся N: из истории git по этому же файлу — считаются значения
APP_BUILD с сегодняшней датой. Никакого отдельного файла-счётчика нет, поэтому
нечего рассинхронизировать; повторный запуск в тот же день даёт следующее число,
а не то же самое.

Использование:
    python3 scripts/bump-build.py            # поставить следующий номер и записать
    python3 scripts/bump-build.py --dry-run  # показать, что было бы записано
    python3 scripts/bump-build.py --set 20261206.7
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
VERSION_XCCONFIG = ROOT / "Config" / "Version.xcconfig"

BUILD_LINE = re.compile(r"^(APP_BUILD[ \t]*=[ \t]*)(\S+)[ \t]*$", re.MULTILINE)
BUILD_VALUE = re.compile(r"^(\d{8})\.(\d+)$")

TZ = ZoneInfo("Europe/Warsaw")


def read_current(text: str) -> str:
    match = BUILD_LINE.search(text)
    if not match:
        raise SystemExit("APP_BUILD не найден в Config/Version.xcconfig")
    return match.group(2)


def history_values() -> list[str]:
    """Все значения APP_BUILD, которые когда-либо были в этом файле."""
    try:
        log = subprocess.run(
            ["git", "log", "-p", "--follow", "--", str(VERSION_XCCONFIG.relative_to(ROOT))],
            cwd=ROOT, capture_output=True, text=True, check=True,
        ).stdout
    except (subprocess.CalledProcessError, FileNotFoundError):
        return []

    values = []
    for line in log.splitlines():
        if line.startswith("+") and "APP_BUILD" in line:
            match = BUILD_LINE.search(line[1:])
            if match:
                values.append(match.group(2))
    return values


def next_build(today: datetime, history: list[str]) -> str:
    date_prefix = today.strftime("%Y%m%d")
    seen = []
    for value in history:
        match = BUILD_VALUE.match(value)
        if match and match.group(1) == date_prefix:
            seen.append(int(match.group(2)))
    return f"{date_prefix}.{max(seen) + 1 if seen else 1}"


def main() -> int:
    parser = argparse.ArgumentParser(description="Поставить следующий номер сборки")
    parser.add_argument("--dry-run", action="store_true", help="только показать значение")
    parser.add_argument("--set", dest="explicit", help="задать номер вручную (YYYYMMDD.N)")
    args = parser.parse_args()

    text = VERSION_XCCONFIG.read_text(encoding="utf-8")
    current = read_current(text)

    if args.explicit:
        if not BUILD_VALUE.match(args.explicit):
            print(f"Неверный формат: {args.explicit} (ожидается YYYYMMDD.N)", file=sys.stderr)
            return 2
        target = args.explicit
    else:
        target = next_build(datetime.now(TZ), history_values() + [current])

    print(f"APP_BUILD: {current} -> {target}")
    if args.dry_run:
        return 0

    updated = BUILD_LINE.sub(lambda m: f"{m.group(1)}{target}", text, count=1)
    VERSION_XCCONFIG.write_text(updated, encoding="utf-8")
    print(f"Записано в {VERSION_XCCONFIG.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
