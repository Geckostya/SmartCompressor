"""Package CI builds for private testing, with complete Windows runtime files."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil


def package(app: Path, output: Path, target: str, source: str, tested: str):
    for revision in (source, tested):
        if not re.fullmatch(r"[0-9a-f]{40}", revision):
            raise ValueError("A full commit SHA is required")
    if output.exists():
        raise FileExistsError("Use a fresh output directory")
    if target == "android":
        root = app / "build/app/outputs/flutter-apk"
        required = ["app-debug.apk"]
    elif target == "windows":
        root = app / "build/windows/x64/runner/Release"
        required = ["smart_compressor.exe", "sc_media_worker.exe", "flutter_windows.dll",
                    "data/icudtl.dat", "data/app.so", "data/flutter_assets/NOTICES.Z"]
    else:
        raise ValueError("Unsupported target")
    for name in required:
        if not (root / name).is_file() or (root / name).stat().st_size == 0:
            raise FileNotFoundError(f"Missing or empty build component: {name}")
    # Never follow links out of the build tree when preparing an upload.
    for path in root.rglob("*"):
        if path.is_symlink():
            raise ValueError(f"Unexpected build symlink: {path.name}")
    output.mkdir(parents=True)
    if target == "android":
        shutil.copy2(root / required[0], output / "SmartCompressor-preview.apk")
    else:
        shutil.copytree(root, output / "Windows")
    instructions = (
        "SmartCompressor: сборка для закрытой проверки, не публичный релиз.\n\n"
        f"Исходная ветка/commit: {source}\nПроверенная CI-ревизия: {tested}\n\n"
        "Используйте копии тестовых файлов, сохраняйте оригиналы и резервную копию. "
        "Сборка и автотесты не заменяют проверку на вашем устройстве.\n\n"
    )
    if target == "android":
        instructions += (
            "Android 10+: установите SmartCompressor-preview.apk. Это debug APK. "
            "Ключ CI может отличаться от установленной версии. Если Android запрещает "
            "обновление из-за подписи, НЕ удаляйте прежнее приложение: это может стереть "
            "его журнал и настройки. Для проверки используйте отдельное устройство "
            "или сначала согласуйте сохранение данных.\n"
        )
    else:
        instructions += (
            "Windows x64: распакуйте весь архив, запустите Windows/smart_compressor.exe. "
            "Не переносите EXE отдельно от DLL, data и sc_media_worker.exe. "
            "Это Release-сборка для тестирования, не подписанный установщик. "
            "Может потребоваться Microsoft Visual C++ Redistributable x64: "
            "https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist . "
            "Если Windows блокирует запуск, не отключайте защиту системы.\n"
        )
    (output / "README.txt").write_text(instructions, encoding="utf-8")
    files = []
    for path in sorted(output.rglob("*")):
        if path.is_file():
            hasher = hashlib.sha256()
            with path.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    hasher.update(chunk)
            digest = hasher.hexdigest()
            files.append({"path": path.relative_to(output).as_posix(),
                          "bytes": path.stat().st_size, "sha256": digest})
    (output / "manifest.json").write_text(json.dumps({
        "target": target, "source_commit": source, "tested_commit": tested,
        "files": files,
    }, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", choices=["android", "windows"], required=True)
    parser.add_argument("--source", required=True)
    parser.add_argument("--tested", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    package(Path(__file__).resolve().parents[1], args.output.resolve(),
            args.target, args.source, args.tested)
