#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$project_dir"
for resource in locales.json native-locales.json; do
  if [[ ! -f "native/Sources/DotistApp/Resources/$resource" ]]; then
    printf 'Missing required localization resource: %s\n' "$resource" >&2
    exit 1
  fi
done
for module in appearance general filters menubar toolbar shortcuts mcp data about; do
  if [[ ! -f "native/Sources/DotistApp/Resources/settings-$module.svg" ]]; then
    printf 'Missing required settings sidebar SVG icon: settings-%s.svg\n' "$module" >&2
    exit 1
  fi
done
cache_dir="$project_dir/.cache/native-migration"
scratch_dir="$project_dir/.cache/native-consolidation/swift-build"
sdk_path="${DOTIST_MACOS_SDK:-$(xcrun --sdk macosx --show-sdk-path)}"
profile="${DOTIST_NATIVE_PROFILE:-release}"
if [[ "$profile" != release && "$profile" != debug ]]; then echo 'DOTIST_NATIVE_PROFILE must be release or debug' >&2; exit 1; fi
minimum="$(python3 -c 'import json; print(json.load(open("native/app.json"))["minimumMacOS"])')"
mkdir -p "$cache_dir/fonts" "$scratch_dir" "$project_dir/.cache/native-consolidation/clang" "$project_dir/.cache/native-consolidation/swift-modules"
export CLANG_MODULE_CACHE_PATH="$project_dir/.cache/native-consolidation/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_dir/.cache/native-consolidation/swift-modules"
bash native/scripts/prepare-fonts.sh >/dev/null
sparkle_framework="$(bash native/scripts/prepare-sparkle.sh)"
export DOTIST_SPARKLE_XCFRAMEWORK='../.cache/native-migration/deps/Sparkle-2.9.6/Sparkle.xcframework'
# SwiftPM passes these flags to the app and source dependencies. The linker
# otherwise embeds absolute source and object paths in its debug map, even in
# release builds. Keep those entries out of the distributable executable.
bench_flags=()
if [[ "${DOTIST_QA_BENCH:-0}" == 1 ]]; then bench_flags=(-Xswiftc -DDOTIST_BENCH); fi
DOTIST_PACKAGED_BUILD=1 swift build ${bench_flags[@]+"${bench_flags[@]}"} --disable-sandbox --build-system native --triple "arm64-apple-macosx$minimum" --sdk "$sdk_path" --configuration "$profile" --package-path native --scratch-path "$scratch_dir" --disable-automatic-resolution \
  -Xswiftc -debug-prefix-map -Xswiftc "$project_dir=/dotist" \
  -Xswiftc -file-prefix-map -Xswiftc "$project_dir=/dotist" \
  -Xcc "-ffile-prefix-map=$project_dir=/dotist" \
  -Xcxx "-ffile-prefix-map=$project_dir=/dotist" \
  -Xlinker -S
product="$scratch_dir/arm64-apple-macosx/$profile"
qa_dir="$(mktemp -d "$cache_dir/qa-build-XXXXXXXX")"
app="$qa_dir/Dotist-Native-QA.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Fonts" "$app/Contents/Resources/Licenses" "$app/Contents/Frameworks" "$qa_dir/data"
ditto "$sparkle_framework/macos-arm64_x86_64/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp "$cache_dir/deps/Sparkle-2.9.6/LICENSE" "$app/Contents/Resources/Licenses/Sparkle-LICENSE.txt"
cp LICENSE "$app/Contents/Resources/Licenses/Dotist-LICENSE.txt"
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/Licenses/THIRD_PARTY_NOTICES.md"
cp third_party/Tic-LICENSE.txt "$app/Contents/Resources/Licenses/Tic-LICENSE.txt"
cp "$product/DotistNative" "$app/Contents/MacOS/dotist"
cp native/Sources/DotistApp/Resources/locales.json native/Sources/DotistApp/Resources/native-locales.json native/Sources/DotistApp/Resources/settings-*.svg "$app/Contents/Resources/"
cp native/Assets/menubar.png "$app/Contents/Resources/menubar.png"
cp native/Assets/icon.icns "$app/Contents/Resources/icon.icns"
while read -r name checksum path license_checksum license_url; do
  cp "$cache_dir/fonts/$name.ttf" "$app/Contents/Resources/Fonts/"
  cp "$cache_dir/fonts/$name-OFL.txt" "$app/Contents/Resources/Licenses/"
done < native/scripts/fonts.tsv
for dependency in "$scratch_dir"/checkouts/*; do
  for license in "$dependency"/LICENSE "$dependency"/LICENSE.txt "$dependency"/LICENSE.md "$dependency"/NOTICE "$dependency"/NOTICE.txt; do
    if [[ -f "$license" ]]; then cp "$license" "$app/Contents/Resources/Licenses/$(basename "$dependency")-$(basename "$license")"; fi
  done
done
python3 - "$app" "$qa_dir" <<'PY'
import json, plistlib, sys
from pathlib import Path
app, qa = map(Path, sys.argv[1:])
config = json.loads(Path('native/app.json').read_text())
info = {'CFBundleExecutable':'dotist','CFBundleIdentifier':'dev.codex.dotist-native-qa','CFBundleName':'Dotist Native QA','CFBundlePackageType':'APPL','CFBundleIconFile':'icon','CFBundleShortVersionString':config['version'],'CFBundleVersion':'1','LSMinimumSystemVersion':config['minimumMacOS'],'NSHighResolutionCapable':True,'DotistNative':True}
with (app/'Contents/Info.plist').open('wb') as f: plistlib.dump(info, f)
settings = {'theme':'light','language':'zh-CN','show_menubar':False,'toggle_shortcut':'','quick_add_shortcut':'','settings_shortcut':'','views_shortcut':'','auto_check_updates':False,'auto_install_updates':False,'auto_collapse':False,'idle_fade':False,'mcp_enabled':True}
(qa/'data/settings.json').write_text(json.dumps(settings, ensure_ascii=False, indent=2))
PY
xcrun swift-stdlib-tool --copy --scan-executable "$app/Contents/MacOS/dotist" --platform macosx --destination "$app/Contents/Frameworks"
codesign --force --deep --sign - "$app"
python3 - "$cache_dir" "$qa_dir" <<'PY'
import shutil, sys
from pathlib import Path
root, keep = Path(sys.argv[1]), Path(sys.argv[2]).resolve()
items = sorted([p for p in root.iterdir() if p.is_dir() and p.name.startswith("qa-build-")], key=lambda p: p.stat().st_mtime, reverse=True)
kept = [keep] + [p for p in items if p.resolve() != keep][:1]
kept_set = {p.resolve() for p in kept}
for old in items:
    if old.resolve() not in kept_set:
        shutil.rmtree(old, ignore_errors=True)
PY
printf 'QA application: %s\nQA data: %s\n' "$app" "$qa_dir/data"
printf 'Run: open -n --env DOTIST_DATA_DIR=%q %q\n' "$qa_dir/data" "$app"
