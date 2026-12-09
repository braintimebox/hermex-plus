#!/usr/bin/env python3
"""Собирает подписываемый IPA из выхода xtool и ресурсов Xcode-сборки.

ЗАЧЕМ
xtool линкует приложение, но не собирает каталог ассетов и не пишет полный
Info.plist: в его plist нет иконок, URL-схем, app group, keychain service,
описаний разрешений (камера, микрофон, фото, речь), фоновых режимов, Live
Activities и ATS-исключений, а `Assets.car` отсутствует вовсе. Установленная
такая сборка работает, но «вырезанной»: нет картинок и цветов, не работает
share-import, часть функций падает на запросе разрешения.

Поэтому ресурсы берутся из последней Xcode-сборки (CI), а исполняемый файл —
из xtool, то есть с актуальными правками кода.

ИСПОЛЬЗОВАНИЕ
    scripts/pack_ipa.py \
        --xtool-ipa xtool/HermesPlus.ipa \
        --resources-ipa artifacts/ci-reliability/evidence/current/HermexPlus-4.5.4.ipa \
        --build 202612012304 \
        --out ~/workspace/artifacts/hermes-plus/HermesPlus-4.5.4.ipa

Проверки после упаковки выполняются здесь же: бинарь побайтово совпадает с
выходом xtool, `Assets.car` на месте, ключи Info.plist восстановлены.
"""
import argparse
import hashlib
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

# Ресурсы, которые компилирует только actool во время Xcode-сборки.
REQUIRED_RESOURCES = ("Assets.car", "AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png")

# PkgInfo: восемь байт, которые Xcode пишет всегда (`APPL????` — обычное
# приложение без уточнения). Формально необязателен, фактически входит в состав
# эталонной сборки, поэтому пишется нами, а не копируется.
PKGINFO_CONTENT = b"APPL????"

# Ключи, без которых приложение теряет функции. Проверяются после упаковки:
# молчаливая потеря любого из них — это регрессия, а не «мелочь».
CRITICAL_KEYS = (
    "CFBundleIcons",
    "CFBundleURLTypes",
    "HermesAppGroupIdentifier",
    "HermesKeychainService",
    "NSCameraUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSPhotoLibraryUsageDescription",
    "NSSpeechRecognitionUsageDescription",
    "UIBackgroundModes",
)


EXTENSION_KEYS_FROM_APP = (
    "CFBundleSupportedPlatforms",
    "UIDeviceFamily",
    "UIRequiredDeviceCapabilities",
    "MinimumOSVersion",
    "DTCompiler",
    "DTPlatformBuild",
    "DTPlatformName",
    "DTPlatformVersion",
    "DTSDKBuild",
    "DTSDKName",
    "DTXcode",
    "DTXcodeBuild",
    "BuildMachineOSBuild",
)


def sync_extension_versions(app_dir, app_plist):
    """Приводит расширения к тому виду, который iOS готов принять.

    xtool генерирует из нашего minimal-плаща только идентификаторы и версии:
    в .appex остаётся 11 ключей против 24 у расширения, собранного Xcode.
    Без CFBundleSupportedPlatforms, UIDeviceFamily и UIRequiredDeviceCapabilities
    установка такого IPA откатывается молча — приложение остаётся прежним.

    Версии и платформенные ключи берутся из plist приложения, а не пишутся в
    исходник: иначе они разойдутся с SDK при первом же обновлении.
    """
    plugins = os.path.join(app_dir, "PlugIns")
    if not os.path.isdir(plugins):
        return 0
    synced = 0
    for name in sorted(os.listdir(plugins)):
        if not name.endswith(".appex"):
            continue
        path = os.path.join(plugins, name, "Info.plist")
        if not os.path.isfile(path):
            continue
        with open(path, "rb") as handle:
            ext = plistlib.load(handle)
        ext["CFBundleShortVersionString"] = app_plist["CFBundleShortVersionString"]
        ext["CFBundleVersion"] = app_plist["CFBundleVersion"]
        # An extension only loads when its bundle id sits under the app's, exactly.
        # Derive it from the app id (which may carry APP_IDENTIFIER_SUFFIX, or a
        # signer's team suffix) instead of trusting the file: a stale id leaves the
        # extension silently unregistered — the app installs, the widget never appears.
        parent = app_plist.get("CFBundleIdentifier")
        own = ext.get("CFBundleIdentifier") or ""
        leaf = own.rsplit(".", 1)[-1] if "." in own else "HermesWidgets"
        if parent:
            ext["CFBundleIdentifier"] = f"{parent}.{leaf}"
        for key in EXTENSION_KEYS_FROM_APP:
            if key in app_plist:
                ext[key] = app_plist[key]
        with open(path, "wb") as handle:
            plistlib.dump(ext, handle, fmt=plistlib.FMT_BINARY)
        synced += 1
    return synced


def install_pkginfo(app_dir):
    """Пишет PkgInfo в бандл."""
    with open(os.path.join(app_dir, "PkgInfo"), "wb") as handle:
        handle.write(PKGINFO_CONTENT)
    return len(PKGINFO_CONTENT)


def install_localizations(app_dir, source_root):
    """Копирует готовые .lproj (из xcstrings_to_lproj.py) в бандл."""
    copied = 0
    languages = 0
    for name in sorted(os.listdir(source_root)):
        if not name.endswith(".lproj"):
            continue
        source_dir = os.path.join(source_root, name)
        if not os.path.isdir(source_dir):
            continue
        target_dir = os.path.join(app_dir, name)
        os.makedirs(target_dir, exist_ok=True)
        languages += 1
        for entry in sorted(os.listdir(source_dir)):
            source_file = os.path.join(source_dir, entry)
            if os.path.isfile(source_file):
                shutil.copyfile(source_file, os.path.join(target_dir, entry))
                copied += 1
    return languages, copied


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--xtool-ipa", required=True, help="IPA собранная xtool (нестиснутая)")
    parser.add_argument("--resources-ipa", required=True, help="IPA Xcode/CI: источник ассетов и plist")
    parser.add_argument("--build", required=True, help="CFBundleVersion для этой сборки")
    parser.add_argument("--out", required=True, help="куда положить готовый IPA")
    parser.add_argument("--version", default=None, help="CFBundleShortVersionString (по умолчанию из resources-ipa)")
    parser.add_argument("--lproj-dir", default=None,
                        help="каталог с готовыми .lproj (выход scripts/xcstrings_to_lproj.py)")
    args = parser.parse_args()

    work = tempfile.mkdtemp(prefix="pack-ipa-")
    try:
        with zipfile.ZipFile(args.xtool_ipa) as archive:
            archive.extractall(work)
        payload = os.path.join(work, "Payload")
        app_dirs = [d for d in os.listdir(payload) if d.endswith(".app")]
        if len(app_dirs) != 1:
            print(f"ожидался один .app в Payload, найдено: {app_dirs}", file=sys.stderr)
            return 1
        app_name = app_dirs[0]
        app_dir = os.path.join(payload, app_name)

        resources = zipfile.ZipFile(args.resources_ipa)
        res_app = next(n for n in resources.namelist() if n.endswith(".app/Info.plist"))
        res_prefix = res_app[: -len("Info.plist")]

        for name in REQUIRED_RESOURCES:
            source = f"{res_prefix}{name}"
            try:
                data = resources.read(source)
            except KeyError:
                print(f"в resources-ipa нет {name}", file=sys.stderr)
                return 1
            with open(os.path.join(app_dir, name), "wb") as handle:
                handle.write(data)
            print(f"добавлен {name}: {len(data) / 1e6:.1f} МБ")

        plist = plistlib.loads(resources.read(res_app))
        executable = next(
            entry for entry in os.listdir(app_dir)
            if os.path.isfile(os.path.join(app_dir, entry))
            and not entry.endswith((".png", ".car", ".plist"))
        )
        plist["CFBundleExecutable"] = executable
        if args.version:
            plist["CFBundleShortVersionString"] = args.version
        plist["CFBundleVersion"] = args.build

        # Проверяем до упаковки: иначе на выходе остаётся IPA, которую нельзя ставить.
        missing = [key for key in CRITICAL_KEYS if key not in plist]
        if missing:
            print(f"в resources-ipa потеряны ключи: {', '.join(missing)}", file=sys.stderr)
            return 1

        with open(os.path.join(app_dir, "Info.plist"), "wb") as handle:
            plistlib.dump(plist, handle, fmt=plistlib.FMT_BINARY)

        install_pkginfo(app_dir)
        print("добавлен PkgInfo: 8 Б")
        synced = sync_extension_versions(app_dir, plist)
        if synced:
            print(f"версия расширений выровнена с приложением: {synced}")
        if args.lproj_dir:
            if not os.path.isdir(args.lproj_dir):
                print(f"нет каталога локализаций: {args.lproj_dir}", file=sys.stderr)
                return 1
            languages, files = install_localizations(app_dir, args.lproj_dir)
            print(f"добавлены локализации: {languages} языков, {files} файлов")

        if os.path.exists(args.out):
            os.remove(args.out)
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        subprocess.run(["zip", "-qry", os.path.abspath(args.out), "Payload"],
                       cwd=work, check=True)

        # --- проверки ---
        packaged = zipfile.ZipFile(args.out)
        exe_path = f"Payload/{app_name}/{executable}"
        same = packaged.read(exe_path) == zipfile.ZipFile(args.xtool_ipa).read(exe_path)
        info = plistlib.loads(packaged.read(f"Payload/{app_name}/Info.plist"))
        has_assets = any(n.endswith("/Assets.car") for n in packaged.namelist())
        has_pkginfo = f"Payload/{app_name}/PkgInfo" in packaged.namelist()
        lproj_files = [n for n in packaged.namelist() if ".lproj/" in n and "/PlugIns/" not in n]

        print(f"\nIPA: {args.out}")
        print(f"размер: {os.path.getsize(args.out) / 1e6:.1f} МБ | файлов: {len(packaged.namelist())}")
        print(f"исполняемый = выход xtool: {same}")
        print(f"Assets.car: {has_assets} | PkgInfo: {has_pkginfo} | файлов локализации: {len(lproj_files)}")
        print(f"версия: {info.get('CFBundleShortVersionString', '—')} ({info.get('CFBundleVersion', '—')})")
        print(f"sha256: {sha256_file(args.out)}")
        if not same or not has_assets or not has_pkginfo:
            print("упаковка не прошла проверку", file=sys.stderr)
            return 1
        return 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
