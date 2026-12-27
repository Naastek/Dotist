#!/bin/bash
# Unified Dotist macOS app builder (--local default, or --qa for isolated QA bundle).
# Usage: native/scripts/build.sh [--local | --qa] [--version X.Y.Z] [--build X.Y.Z]
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$project_dir"

mode="local"
version=""
build_version=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --local) mode="local"; shift ;;
    --qa) mode="qa"; shift ;;
    --version) version="$2"; shift 2 ;;
    --build) build_version="$2"; shift 2 ;;
    --help|-h)
      echo "Usage: native/scripts/build.sh [--local | --qa] [--version X.Y.Z] [--build X.Y.Z]"
      exit 0
      ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ "$mode" == "local" ]]; then
  if [[ -z "$version" ]]; then
    version="$(python3 -c 'import json; print(json.load(open("native/app.json"))["version"])')"
  fi
  if [[ -z "$build_version" ]]; then
    build_version="$version"
  fi
  python3 native/scripts/package.py validate-version "$version"
  python3 native/scripts/package.py validate-version "$build_version"
fi

for resource in locales.json; do
  if [[ ! -f "native/Sources/DotistApp/Resources/$resource" ]]; then
    printf 'Missing required localization resource: %s\n' "$resource" >&2
    exit 1
  fi
done
for module in appearance general notifications filters menubar toolbar shortcuts mcp data about; do
  if [[ ! -f "native/Sources/DotistApp/Resources/settings-$module.svg" ]]; then
    printf 'Missing required settings sidebar SVG icon: settings-%s.svg\n' "$module" >&2
    exit 1
  fi
done

cache_dir="$project_dir/.cache/native-migration"
scratch_dir="$project_dir/.cache/native-consolidation/swift-build-pkg"
sdk_path="${DOTIST_MACOS_SDK:-$(xcrun --sdk macosx --show-sdk-path)}"
profile="${DOTIST_NATIVE_PROFILE:-release}"
if [[ "$profile" != release && "$profile" != debug ]]; then
  echo 'DOTIST_NATIVE_PROFILE must be release or debug' >&2
  exit 1
fi
minimum="$(python3 -c 'import json; print(json.load(open("native/app.json"))["minimumMacOS"])')"
mkdir -p "$cache_dir/fonts" "$scratch_dir" "$project_dir/.cache/native-consolidation/clang" "$project_dir/.cache/native-consolidation/swift-modules"
export CLANG_MODULE_CACHE_PATH="$project_dir/.cache/native-consolidation/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_dir/.cache/native-consolidation/swift-modules"

bash native/scripts/prepare-assets.sh
sparkle_framework="$cache_dir/deps/Sparkle-2.9.6/Sparkle.xcframework"
export DOTIST_SPARKLE_XCFRAMEWORK='../.cache/native-migration/deps/Sparkle-2.9.6/Sparkle.xcframework'

if [[ ! -d "$scratch_dir/checkouts" ]]; then
  DOTIST_PACKAGED_BUILD=1 swift package resolve --disable-sandbox \
    --package-path native \
    --scratch-path "$scratch_dir"
fi

DOTIST_PACKAGED_BUILD=1 swift build --disable-sandbox --build-system native \
  --triple "arm64-apple-macosx$minimum" \
  --sdk "$sdk_path" \
  --configuration "$profile" \
  --package-path native \
  --scratch-path "$scratch_dir" \
  --disable-automatic-resolution \
  -Xswiftc -debug-prefix-map -Xswiftc "$project_dir=/dotist" \
  -Xswiftc -file-prefix-map -Xswiftc "$project_dir=/dotist" \
  -Xcc "-ffile-prefix-map=$project_dir=/dotist" \
  -Xcxx "-ffile-prefix-map=$project_dir=/dotist" \
  -Xlinker -S

product="$scratch_dir/arm64-apple-macosx/$profile"

if [[ "$mode" == "local" ]]; then
  python3 - "$product/DotistNative" "$project_dir" <<'PY'
import re, sys
from pathlib import Path
binary = Path(sys.argv[1]).read_bytes()
if re.search(rb'/(?:Users|home)/[^/\x00\r\n]+/', binary) or sys.argv[2].encode() in binary:
    raise SystemExit('Production executable contains a local build or home-directory path')
PY
  out_dir="$(mktemp -d "$cache_dir/native-local-XXXXXXXX")"
  app="$out_dir/Dotist.app"
  prefix="native-local-"
else
  out_dir="$(mktemp -d "$cache_dir/qa-build-XXXXXXXX")"
  app="$out_dir/Dotist-Native-QA.app"
  prefix="qa-build-"
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Fonts" "$app/Contents/Resources/Licenses" "$app/Contents/Frameworks"
[[ "$mode" == "qa" ]] && mkdir -p "$out_dir/data"

clone_file() {
  cp -c "$1" "$2" 2>/dev/null || cp "$1" "$2"
}

cp -cR "$sparkle_framework/macos-arm64_x86_64/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework" 2>/dev/null \
  || ditto "$sparkle_framework/macos-arm64_x86_64/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
clone_file "$cache_dir/deps/Sparkle-2.9.6/LICENSE" "$app/Contents/Resources/Licenses/Sparkle-LICENSE.txt"
clone_file LICENSE "$app/Contents/Resources/Licenses/Dotist-LICENSE.txt"
clone_file THIRD_PARTY_NOTICES.md "$app/Contents/Resources/Licenses/THIRD_PARTY_NOTICES.md"
clone_file third_party/Tic-LICENSE.txt "$app/Contents/Resources/Licenses/Tic-LICENSE.txt"
clone_file "$product/DotistNative" "$app/Contents/MacOS/dotist"
chmod +x "$app/Contents/MacOS/dotist"
for f in native/Sources/DotistApp/Resources/locales.json native/Sources/DotistApp/Resources/settings-*.svg; do
  clone_file "$f" "$app/Contents/Resources/$(basename "$f")"
done
clone_file native/Assets/menubar.png "$app/Contents/Resources/menubar.png"
clone_file native/Assets/icon.icns "$app/Contents/Resources/icon.icns"

while read -r name _checksum _path _license_checksum _license_url; do
  clone_file "$cache_dir/fonts/$name.ttf" "$app/Contents/Resources/Fonts/$name.ttf"
  clone_file "$cache_dir/fonts/$name-OFL.txt" "$app/Contents/Resources/Licenses/$name-OFL.txt"
done < native/scripts/fonts.tsv

for dependency in "$scratch_dir"/checkouts/*; do
  for license in "$dependency"/LICENSE "$dependency"/LICENSE.txt "$dependency"/LICENSE.md "$dependency"/NOTICE "$dependency"/NOTICE.txt; do
    if [[ -f "$license" ]]; then
      clone_file "$license" "$app/Contents/Resources/Licenses/$(basename "$dependency")-$(basename "$license")"
    fi
  done
done

python3 - "$mode" "$app" "$out_dir" "$version" "$build_version" <<'PY'
import datetime, json, plistlib, sys
from pathlib import Path
sys.path.insert(0, "native/scripts")
from package import update_config

mode, app, out_dir, version, build_version = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4], sys.argv[5]
config = json.loads(Path("native/app.json").read_text())

if mode == "qa":
    info = {
        "CFBundleExecutable": "dotist",
        "CFBundleIdentifier": "dev.codex.dotist-native-qa",
        "CFBundleName": "Dotist Native QA",
        "CFBundlePackageType": "APPL",
        "CFBundleIconFile": "icon",
        "CFBundleShortVersionString": config["version"],
        "CFBundleVersion": "1",
        "LSMinimumSystemVersion": config["minimumMacOS"],
        "NSHighResolutionCapable": True,
        "DotistNative": True,
    }
    settings = {
        "theme": "light", "language": "zh-CN", "show_menubar": False,
        "toggle_shortcut": "", "quick_add_shortcut": "", "settings_shortcut": "", "views_shortcut": "",
        "auto_check_updates": False, "auto_install_updates": False, "auto_collapse": False, "idle_fade": False,
        "mcp_enabled": True,
    }
    (out_dir / "data/settings.json").write_text(json.dumps(settings, ensure_ascii=False, indent=2))
else:
    info = {
        "CFBundleIdentifier": "com.dotist.app",
        "CFBundleName": "Dotist",
        "CFBundleDisplayName": "Dotist",
        "CFBundleExecutable": "dotist",
        "CFBundlePackageType": "APPL",
        "CFBundleIconFile": "icon.icns",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build_version,
        "LSMinimumSystemVersion": config["minimumMacOS"],
        "NSHighResolutionCapable": True,
        "DotistNative": True,
        "DotistBuildLabel": "native-local-" + datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ"),
    }
    info.update(update_config())

with (app / "Contents/Info.plist").open("wb") as f:
    plistlib.dump(info, f)
PY

codesign --force --deep --sign - "$app"
if [[ "$mode" == "local" ]]; then
  codesign --verify --deep --strict "$app"
fi

python3 - "$cache_dir" "$out_dir" "$prefix" <<'PY'
import shutil, sys
from pathlib import Path
root, keep, prefix = Path(sys.argv[1]), Path(sys.argv[2]).resolve(), sys.argv[3]
items = sorted([p for p in root.iterdir() if p.is_dir() and p.name.startswith(prefix)], key=lambda p: p.stat().st_mtime, reverse=True)
kept_set = {keep} | set([p.resolve() for p in items if p.resolve() != keep][:1])
for old in items:
    if old.resolve() not in kept_set:
        shutil.rmtree(old, ignore_errors=True)
PY

if [[ "$mode" == "qa" ]]; then
  printf 'QA application: %s\nQA data: %s\n' "$app" "$out_dir/data"
  printf 'Run: open -n --env DOTIST_DATA_DIR=%q %q\n' "$out_dir/data" "$app"
else
  printf 'Local application: %s\nVersion: %s (build %s)\n' "$app" "$version" "$build_version"
fi
