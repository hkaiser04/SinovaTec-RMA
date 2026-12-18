#!/usr/bin/env python3
"""Richtet das Flutter-Projekt ein: erzeugt die Plattform-Ordner (flutter create) und
spielt die mitgelieferten Android-Teile ein (Kotlin-Dienste, Manifest-Einträge).

Aufruf (im Ordner fernwartung/):   python3 tools/setup_app.py [--org com.beispiel]
Voraussetzung: Flutter >= 3.22 im PATH.
"""
import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "app"
FILES = APP / "platform_files" / "android"

PERMISSIONS = [
    "android.permission.INTERNET",
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.WRITE_SECURE_SETTINGS",  # nur per adb/Device Owner vergebbar, siehe tools/android_managed_setup.sh
]

SERVICES = """
        <receiver
            android:name=".FernwartungAdminReceiver"
            android:exported="true"
            android:permission="android.permission.BIND_DEVICE_ADMIN">
            <meta-data
                android:name="android.app.device_admin"
                android:resource="@xml/device_admin" />
            <intent-filter>
                <action android:name="android.app.action.DEVICE_ADMIN_ENABLED" />
            </intent-filter>
        </receiver>

        <service
            android:name=".CaptureService"
            android:exported="false"
            android:foregroundServiceType="mediaProjection" />

        <service
            android:name=".RemoteControlService"
            android:exported="true"
            android:label="Fernwartung (Fernsteuerung)"
            android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">
            <intent-filter>
                <action android:name="android.accessibilityservice.AccessibilityService" />
            </intent-filter>
            <meta-data
                android:name="android.accessibilityservice"
                android:resource="@xml/accessibility_service_config" />
        </service>
"""


def run(cmd, cwd):
    print("$", " ".join(cmd))
    subprocess.run(cmd, cwd=cwd, check=True)


def patch_manifest(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if "RemoteControlService" in text:
        print("Manifest ist bereits angepasst.")
        return
    perms = "".join(
        f'    <uses-permission android:name="{p}" />\n'
        for p in PERMISSIONS
        if p not in text
    )
    text, n = re.subn(r"(<manifest[^>]*>\s*\n)", lambda m: m.group(1) + perms, text, count=1)
    if n != 1:
        sys.exit("Manifest: <manifest>-Tag nicht gefunden.")
    text, n = re.subn(r"(\s*</application>)", SERVICES.rstrip("\n") + r"\1", text, count=1)
    if n != 1:
        sys.exit("Manifest: </application> nicht gefunden.")
    path.write_text(text, encoding="utf-8")
    print("Manifest angepasst.")


def package_name(manifest: Path, gradle_dir: Path) -> str:
    for name in ("build.gradle.kts", "build.gradle"):
        g = gradle_dir / name
        if g.exists():
            m = re.search(r'applicationId\s*=?\s*"([^"]+)"', g.read_text(encoding="utf-8"))
            if m:
                return m.group(1)
    sys.exit("applicationId nicht gefunden.")


def snapshot_own_files() -> dict:
    """Merkt sich unseren Dart-Code, damit `flutter create` ihn garantiert nicht verändert."""
    keep = {}
    for pattern in ("lib/**/*", "pubspec.yaml", "analysis_options.yaml"):
        for f in APP.glob(pattern):
            if f.is_file():
                keep[f] = f.read_bytes()
    return keep


def restore_own_files(keep: dict) -> None:
    for f, data in keep.items():
        if not f.exists() or f.read_bytes() != data:
            f.write_bytes(data)
            print("Wiederhergestellt:", f.relative_to(APP))


def set_min_sdk(android_app: Path, value: int = 24) -> bool:
    """Setzt minSdk in build.gradle(.kts), falls es noch auf flutter.minSdkVersion steht."""
    for name in ("build.gradle.kts", "build.gradle"):
        g = android_app / name
        if not g.exists():
            continue
        text = g.read_text(encoding="utf-8")
        new = re.sub(r"minSdk(Version)?(\s*=\s*|\s+)flutter\.minSdkVersion",
                     lambda m: f"minSdk{m.group(1) or ''}{m.group(2)}{value}", text)
        if new != text:
            g.write_text(new, encoding="utf-8")
            return True
        return bool(re.search(rf"minSdk(Version)?\s*=?\s*{value}\b", text))
    return False


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--org", default="org.fernwartung", help="Organisations-ID für flutter create")
    args = ap.parse_args()

    if shutil.which("flutter") is None:
        sys.exit("Flutter wurde nicht gefunden. Bitte installieren: https://docs.flutter.dev/get-started/install")

    keep = snapshot_own_files()
    run(
        ["flutter", "create", ".", "--project-name", "fernwartung", "--org", args.org,
         "--platforms", "windows,linux,android"],
        APP,
    )
    restore_own_files(keep)
    # Die generierte Beispiel-Testdatei verweist auf eine App-Klasse, die es hier nicht gibt
    sample_test = APP / "test" / "widget_test.dart"
    if sample_test.exists():
        sample_test.unlink()

    android = APP / "android"
    pkg = package_name(android / "app/src/main/AndroidManifest.xml", android / "app")
    print("Paketname:", pkg)

    # Kotlin-Dateien einspielen (vorhandene MainActivity wird ersetzt)
    kotlin_dir = android / "app/src/main/kotlin" / Path(*pkg.split("."))
    kotlin_dir.mkdir(parents=True, exist_ok=True)
    for old in (android / "app/src/main/kotlin").rglob("MainActivity.kt"):
        old.unlink()
    for src in (FILES / "kotlin").glob("*.kt"):
        (kotlin_dir / src.name).write_text(
            src.read_text(encoding="utf-8").replace("__PKG__", pkg), encoding="utf-8"
        )

    res = android / "app/src/main/res"
    for src in (FILES / "res").rglob("*.xml"):
        dst = res / src.relative_to(FILES / "res")
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)

    patch_manifest(android / "app/src/main/AndroidManifest.xml")
    sdk_ok = set_min_sdk(android / "app")

    manual = []
    if not sdk_ok:
        manual.append("In android/app/build.gradle(.kts): minSdk auf 24 setzen (flutter_webrtc).")
    manual += ["cd app && flutter pub get", "Server-Adresse in der App unter Einstellungen eintragen."]
    print("\nFertig." + ("" if not sdk_ok else " minSdk steht auf 24.") + " Noch zu tun:")
    for i, step in enumerate(manual, 1):
        print(f"  {i}. {step}")


if __name__ == "__main__":
    main()
