#!/usr/bin/env python3
"""Package an unsigned Inky app for developer signing."""
import argparse
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--app", type=Path, default=root / ".build/DerivedData/Build/Products/Debug-iphoneos/CellUseDemo.app")
parser.add_argument("--output", type=Path, default=root / ".build/Inky-unsigned.ipa")
parser.add_argument("--omit-cellular", action="store_true", help="Exclude the app's top-level cellular/ shortcut folder")
args = parser.parse_args()
app, output = args.app.resolve(), args.output
if not app.is_dir() or not (app / "CellUseDemo").is_file():
    raise SystemExit("Compiled CellUseDemo.app not found; run the macOS build first.")
if output.is_symlink() or output.suffix.lower() != ".ipa" or app in output.resolve().parents:
    raise SystemExit("Choose an IPA output file outside the app bundle.")
cellular = app / "cellular"
files = sorted(path for path in app.rglob("*") if not args.omit_cellular or cellular not in path.parents)
for path in files:
    if path.is_symlink() or path.name == "_CodeSignature" or path.suffix.lower() in (".mobileprovision", ".shortcut"):
        raise SystemExit(f"Exclude signing material, shortcuts and symlinks before packaging: {path.name}")
# DeviceHub used dlopen, so checking only linked frameworks misses regressions.
# Xcode may put the app code in a debug dylib instead of the main executable.
for binary in [app / "CellUseDemo", *app.glob("*.dylib")]:
    data = binary.read_bytes()
    if b"AVConference.framework/" in data or b"DHAVConferenceReceiver" in data:
        raise SystemExit(f"Unexpected private AVConference receiver in {binary.name}")
output.parent.mkdir(parents=True, exist_ok=True)
with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    for path in files:
        if path.is_file():
            archive.write(path, "Payload/CellUseDemo.app/" + path.relative_to(app).as_posix())
print(f"Unsigned Inky archive created at {output}. Sign it before installation.")
