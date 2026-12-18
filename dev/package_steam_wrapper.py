#!/usr/bin/env python3
"""Assemble the native Steam-import wrapper from validated private build outputs."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

PORT = Path(__file__).resolve().parent


def call(*args):
    subprocess.run([str(arg) for arg in args], check=True)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", required=True, type=Path)
    parser.add_argument("--frameworks", required=True, type=Path)
    parser.add_argument("--runtime-input", required=True, type=Path)
    parser.add_argument("--map-editor", required=True, type=Path)
    parser.add_argument("--licenses", required=True, type=Path)
    parser.add_argument("--icon", required=True, type=Path, help="Collection app icon (.icns)")
    parser.add_argument("--app", required=True, type=Path)
    args = parser.parse_args()
    app = args.app.absolute()
    if app.exists():
        raise ValueError(f"Choose a new assembly path: {app}")
    if digest(args.icon) != "42fc1af2c7c06f920d551cd5b263d0d6e188c45670eec1fe249a01ee8e5c1ff4":
        raise ValueError(f"Unexpected collection app icon: {args.icon}")
    contents = app / "Contents"
    macos = contents / "MacOS"
    resources = contents / "Resources"
    frameworks = contents / "Frameworks"
    for path in (macos, resources / "Runtime", frameworks):
        path.mkdir(parents=True)
    for name in ("steam-profile.json", "runtime-profile.json", "steam-data.json", "launcher_assets.json"):
        shutil.copy2(PORT / name, resources / name)
    shutil.copy2(PORT / "steam-wrapper-info.plist", contents / "Info.plist")
    shutil.copy2(args.icon, resources / "AppIcon.icns")
    for row in json.loads((PORT / "runtime-profile.json").read_text())["images"]:
        source = args.runtime_input / row["name"]
        if digest(source) != row["sha256"]:
            raise ValueError(f"Unexpected runtime module {source}")
        shutil.copy2(source, resources / "Runtime" / source.name)
    for source in sorted(args.frameworks.glob("*.dylib")):
        shutil.copy2(source, frameworks / source.name)
    shutil.copytree(args.map_editor, resources / "MapEditor")
    shutil.copytree(args.licenses, resources / "Licenses")
    for source, name in ((args.build / "cnc-remastered-bootstrap", "Client"),
                         (args.build / "server-host/cnc-remastered-bootstrap", "InstanceServer")):
        shutil.copy2(source, macos / name)
        load_commands = subprocess.check_output(["otool", "-l", str(source)], text=True)
        for line in load_commands.splitlines():
            if line.strip().startswith("path "):
                rpath = line.strip()[5:].rsplit(" (offset ", 1)[0]
                if rpath.startswith("/"):
                    call("install_name_tool", "-delete_rpath", rpath, macos / name)
        call("install_name_tool", "-add_rpath", "@executable_path/../Frameworks", macos / name)
        dependencies = subprocess.check_output(["otool", "-L", str(source)], text=True)
        for line in dependencies.splitlines()[1:]:
            path = line.strip().rsplit(" (compatibility", 1)[0]
            if path.startswith("/") and not path.startswith(("/usr/lib/", "/System/Library/")):
                if not (frameworks / Path(path).name).is_file():
                    raise ValueError(f"Missing native dependency {path}")
                call("install_name_tool", "-change", path, "@rpath/" + Path(path).name, macos / name)
    common = ["xcrun", "clang", "-target", "arm64-apple-macos26.6", "-fobjc-arc", "-Wno-deprecated-declarations"]
    call(*common, "-framework", "AppKit", PORT / "app_launcher.m",
         PORT / "launcher_ui.m", "-o", macos / "Launcher")
    call(*common, "-framework", "Foundation", "-DPCN_SESSION_HOST=1",
         PORT / "app_launcher.m", "-o", macos / "Session")
    call("xcrun", "swiftc", "-swift-version", "5", "-target", "arm64-apple-macos26.6",
         "-module-cache-path", args.build / "clang-module-cache",
         PORT / "steam_import.swift", "-o", macos / "Importer")
    # Keep the already verified backend libraries byte-for-byte identical. The
    # outer ad-hoc signature seals them as resources; host binaries sign first.
    for executable in macos.iterdir():
        call("codesign", "--force", "--sign", "-", executable)
    call("codesign", "--force", "--sign", "-", app)
    call("codesign", "--verify", "--deep", "--strict", app)
    print(app)


if __name__ == "__main__":
    main()
