#!/usr/bin/env python3
"""Собрать устанавливаемый IPA из `.app`, который сделал xtool на Linux.

Зачем: xtool компилирует и линкует приложение, но упаковку бандла делает лишь
частично — не рендерит наш Info.plist из xcconfig и не компилирует Asset Catalog
(actool есть только в macOS). Оба пробела закрываются здесь:

  1. Info.plist рендерится из `HermesMobile/Resources/Info.plist` подстановкой
     переменных из `Config/*.xcconfig` — тот же источник, что и у Xcode.
  2. Каталог ассетов компилируется `accord` (чистая реализация actool, Rust),
     `Assets.car` и loose-иконки кладутся в бандл, ключи из `partial.plist`
     вливаются в Info.plist.

Расширения сюда не входят: их линковка в xtool пока ломается (issue #313),
поэтому локальная сборка — приложение без виджетов и share-расширения. Это
осознанное ограничение, а не забытый шаг: релиз по-прежнему собирает CI.

Использование:
    python3 scripts/linux_pack_ipa.py --app xtool/HermesPlus.app --out .
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONFIG_DIR = ROOT / "Config"
INFO_TEMPLATE = ROOT / "HermesMobile/Resources/Info.plist"
ASSETS = ROOT / "HermesMobile/Resources/Assets.xcassets"
DEFAULT_ACCORD = Path.home() / ".hermes/_dev/asset-compilers/dine-accord/target/release/accord"

PLACEHOLDER = re.compile(r"\$\(([A-Z0-9_]+)\)")


def read_xcconfig() -> dict[str, str]:
    """Собрать переменные сборки из Config/*.xcconfig.

    Формат простой: `KEY = value`, `//` — комментарий. Порядок файлов задаёт
    приоритет: последнее присваивание выигрывает, как в Xcode.
    """
    # Только основная цепочка конфигурации. `BranchTestFlight.xcconfig` — отдельный
    # профиль для side-by-side сборки (суффиксы `.branch`/`-branch`), его подмешивать
    # нельзя: схема и bundle id поедут, и deep link перестанет открывать приложение.
    order = ["Shared.xcconfig", "Version.xcconfig", "Identity.xcconfig"]
    values: dict[str, str] = {}
    for path in [CONFIG_DIR / name for name in order if (CONFIG_DIR / name).exists()]:
        for raw in path.read_text().splitlines():
            line = raw.split("//", 1)[0].strip()
            if not line or "=" not in line:
                continue
            key, _, value = line.partition("=")
            values[key.strip()] = value.strip()
    # Переменные ссылаются друг на друга (`APP_BUNDLE_IDENTIFIER` содержит
    # `$(APP_IDENTIFIER_SUFFIX)`), поэтому разворачиваем до устойчивого состояния.
    for _ in range(5):
        changed = False
        for key, value in list(values.items()):
            expanded = PLACEHOLDER.sub(lambda m: values.get(m.group(1), ""), value)
            if expanded != value:
                values[key] = expanded
                changed = True
        if not changed:
            break

    # Значения, которые Xcode выводит из других переменных (project.pbxproj:2922–3013).
    # Дублируем правила здесь, чтобы локальная упаковка не расходилась с CI.
    values.setdefault("MARKETING_VERSION", values.get("APP_VERSION", "0"))
    values.setdefault("CURRENT_PROJECT_VERSION", values.get("APP_BUILD", "0"))
    values.setdefault("PRODUCT_BUNDLE_IDENTIFIER", values.get("APP_BUNDLE_IDENTIFIER", ""))
    values.setdefault(
        "HERMES_URL_SCHEME",
        values.get("APP_URL_SCHEME_NAME", "") + values.get("APP_URL_SCHEME_SUFFIX", ""),
    )
    values.setdefault("KEYCHAIN_SERVICE", values.get("APP_BUNDLE_IDENTIFIER", ""))
    values.setdefault("EXECUTABLE_NAME", values.get("APP_PRODUCT_NAME", "HermexPlus"))
    values.setdefault("DEVELOPMENT_LANGUAGE", "en")
    return values


def render_plist(values: dict[str, str]) -> dict:
    """Подставить `$(VAR)` в шаблон Info.plist и вернуть словарь."""
    text = INFO_TEMPLATE.read_text()

    missing: set[str] = set()

    def substitute(match: re.Match[str]) -> str:
        key = match.group(1)
        if key not in values:
            missing.add(key)
            return match.group(0)
        return values[key]

    rendered = PLACEHOLDER.sub(substitute, text)
    if missing:
        raise SystemExit(f"нет значений для плейсхолдеров: {', '.join(sorted(missing))}")
    if "$(" in rendered:
        raise SystemExit("в Info.plist остались неразвёрнутые плейсхолдеры")
    return plistlib.loads(rendered.encode())


def compile_assets(app: Path, accord: Path, deployment_target: str):
    """Скомпилировать каталог ассетов и положить результат в бандл."""
    if not ASSETS.is_dir():
        return None
    if not accord.exists():
        raise SystemExit(f"accord не найден: {accord}")
    with tempfile.TemporaryDirectory(prefix="accord-") as tmp:
        out = Path(tmp)
        partial = out / "partial.plist"
        proc = subprocess.run(
            [
                str(accord), "--compile", str(out),
                "--platform", "iphoneos",
                "--minimum-deployment-target", deployment_target,
                "--app-icon", "AppIcon",
                "--target-device", "iphone",
                "--output-partial-info-plist", str(partial),
                str(ASSETS),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        car = out / "Assets.car"
        if not car.exists():
            raise SystemExit(f"accord не создал Assets.car: {proc.returncode}\n{proc.stdout[-800:]}\n{proc.stderr[-800:]}")
        shutil.copy2(car, app / "Assets.car")
        # SpringBoard рисует иконку из loose-PNG, если кар не отдал её сам.
        for loose in sorted(out.glob("*.png")):
            shutil.copy2(loose, app / loose.name)
        extra: dict = {}
        if partial.exists():
            extra = plistlib.loads(partial.read_bytes())
        # Размер снимаем внутри временного каталога: после выхода из `with` его нет.
        return extra, car.stat().st_size


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, help="путь к собранному .app")
    parser.add_argument("--out", default=str(ROOT), help="куда положить .ipa")
    parser.add_argument("--accord", default=str(DEFAULT_ACCORD))
    parser.add_argument("--skip-assets", action="store_true")
    args = parser.parse_args()

    app = Path(args.app).expanduser().resolve()
    if not app.is_dir() or not (app / app.stem).exists():
        raise SystemExit(f"это не собранный бандл: {app}")

    values = read_xcconfig()
    plist = render_plist(values)
    version = values.get("APP_VERSION", "0")
    build = values.get("APP_BUILD", "0")
    plist["CFBundleShortVersionString"] = version
    plist["CFBundleVersion"] = build
    plist["CFBundleExecutable"] = app.stem

    asset_extra = None
    car_size = 0
    if not args.skip_assets:
        asset_extra, car_size = compile_assets(app, Path(args.accord).expanduser(), "18.0")
        if asset_extra:
            # CFBundleIcons и прочие ключи иконок принадлежат partial.plist.
            for key, value in asset_extra.items():
                plist.setdefault(key, value)

    (app / "Info.plist").write_bytes(plistlib.dumps(plist))

    out_dir = Path(args.out).expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    ipa = out_dir / f"{values.get('APP_PRODUCT_NAME', 'HermexPlus')}-{version}-linux.ipa"
    with tempfile.TemporaryDirectory(prefix="ipa-") as tmp:
        payload = Path(tmp) / "Payload"
        payload.mkdir()
        shutil.copytree(app, payload / app.name, symlinks=True)
        with zipfile.ZipFile(ipa, "w", zipfile.ZIP_DEFLATED) as zf:
            for path in sorted(payload.rglob("*")):
                zf.write(path, path.relative_to(payload.parent))

    digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
    print(json.dumps({
        "ipa": str(ipa),
        "size": ipa.stat().st_size,
        "sha256": digest,
        "version": version,
        "build": build,
        "assets_car_bytes": car_size,
        "extensions": sorted(p.name for p in (app / "PlugIns").glob("*.appex")) if (app / "PlugIns").exists() else [],
    }, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
