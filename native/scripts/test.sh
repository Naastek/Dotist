#!/bin/bash
# Unified Dotist test entrypoint.
#   native/scripts/test.sh                         -> Fast core tests (DotistCoreTests, ~10-20s)
#   native/scripts/test.sh --full                  -> Full suite (DotistCoreTests + DotistAppTests)
#   native/scripts/test.sh --full-matrix           -> Full suite with DOTIST_FULL_VISUAL_MATRIX=1
#   native/scripts/test.sh --filter <Pattern>      -> Targeted Swift test filter
#   native/scripts/test.sh ui <qa-dir> [filters]   -> Isolated Xcode UI tests
#   native/scripts/test.sh updater <qa.app>        -> Isolated Sparkle updater E2E tests
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$project_dir"

prune_keep_two() {
  python3 - "$1" "$2" "$3" <<'PY'
import shutil, sys
from pathlib import Path
root, keep, prefix = Path(sys.argv[1]), Path(sys.argv[2]).resolve(), sys.argv[3]
items = sorted([p for p in root.iterdir() if p.is_dir() and p.name.startswith(prefix)], key=lambda p: p.stat().st_mtime, reverse=True)
kept_set = {keep} | set([p.resolve() for p in items if p.resolve() != keep][:1])
for old in items:
    if old.resolve() not in kept_set:
        shutil.rmtree(old, ignore_errors=True)
PY
}

if [[ "${1:-}" == "ui" ]]; then
  shift
  if [[ $# -lt 1 ]]; then
    echo 'Usage: native/scripts/test.sh ui <fresh QA build directory> [xcodebuild test filters]' >&2
    exit 2
  fi
  qa_dir="$(python3 - "$project_dir" "$1" <<'PY'
import json, plistlib, sys
from pathlib import Path
root = Path(sys.argv[1]).resolve()
qa = Path(sys.argv[2]).resolve(strict=True)
cache = (root / '.cache/native-migration').resolve()
if qa.parent != cache or not qa.name.startswith('qa-build-'):
    raise SystemExit('The UI test requires a fresh qa-build-* directory in .cache/native-migration')
app, data = qa / 'Dotist-Native-QA.app', qa / 'data'
if app.is_symlink() or data.is_symlink() or not data.is_dir() or (data / 'tasks.sqlite').exists():
    raise SystemExit('The QA application and data must be isolated, and the test database must not exist yet')
with (app / 'Contents/Info.plist').open('rb') as f: info = plistlib.load(f)
if info.get('CFBundleIdentifier') != 'dev.codex.dotist-native-qa':
    raise SystemExit('The application is not a Dotist QA bundle')
if info.get('LSMinimumSystemVersion') != json.loads((root / 'native/app.json').read_text())['minimumMacOS']:
    raise SystemExit('The QA minimum macOS is outdated; rebuild the QA application')
print(qa)
PY
)"
  shift
  run_dir="$(mktemp -d "$project_dir/.cache/native-migration/ui-tests-XXXXXXXX")"
  derived="$run_dir/DerivedData"
  xcodebuild build-for-testing -project native/UITests/DotistUI.xcodeproj -scheme DotistUI \
    -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO > "$run_dir/build.log" 2>&1 || { tail -n 80 "$run_dir/build.log"; exit 1; }
  codesign --force --deep --sign - "$derived/Build/Products/Debug/DotistUITests-Runner.app"
  xctestrun="$(python3 - "$derived/Build/Products" "$qa_dir" <<'PY'
import plistlib, sys
from pathlib import Path
products, qa = map(Path, sys.argv[1:])
files = list(products.glob('*.xctestrun'))
if len(files) != 1: raise SystemExit('Expected one generated xctestrun file')
with files[0].open('rb') as f: run = plistlib.load(f)
test = run['DotistUITests']
test['UITargetAppPath'] = str(qa / 'Dotist-Native-QA.app')
test.setdefault('UITargetAppEnvironmentVariables', {})['DOTIST_DATA_DIR'] = str(qa / 'data')
test.setdefault('EnvironmentVariables', {})['DOTIST_UI_DATA'] = str(qa / 'data')
path = products / 'Dotist-isolated.xctestrun'
with path.open('wb') as f: plistlib.dump(run, f)
print(path)
PY
)"
  xcodebuild test-without-building -xctestrun "$xctestrun" -destination 'platform=macOS,arch=arm64' \
    -resultBundlePath "$run_dir/results.xcresult" "$@" > "$run_dir/test.log" 2>&1 || { tail -n 100 "$run_dir/test.log"; exit 1; }
  tail -n 25 "$run_dir/test.log"
  prune_keep_two "$project_dir/.cache/native-migration" "$run_dir" "ui-tests-"
  printf 'UI test results: %s\nQA sample data: %s\n' "$run_dir/results.xcresult" "$qa_dir/data"
  exit 0
fi

if [[ "${1:-}" == "updater" ]]; then
  shift
  if [[ $# != 1 ]]; then
    echo 'Usage: native/scripts/test.sh updater <isolated QA.app>' >&2
    exit 2
  fi
  run_dir="$(mktemp -d "$project_dir/.cache/native-migration/update-tests-XXXXXXXX")"
  mkdir -p "$run_dir/update-server/www"
  python3 -u native/UITests/update-fixture-server.py "$run_dir/update-server" > "$run_dir/server.log" 2>&1 &
  server_pid=$!
  printf '%s\n' "$server_pid" > "$run_dir/server.pid"
  cleanup_updater() {
    kill -TERM "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
    rm -f "$run_dir/test-signing.key"
    prune_keep_two "$project_dir/.cache/native-migration" "$run_dir" "update-tests-"
    echo "Update test results retained: $run_dir"
  }
  trap cleanup_updater EXIT
  for _ in {1..100}; do
    [[ -f "$run_dir/update-server/port.txt" ]] && break
    kill -0 "$server_pid"
    sleep 0.1
  done
  if [[ ! -s "$run_dir/update-server/port.txt" ]]; then
    cat "$run_dir/server.log" >&2
    echo 'The isolated update server did not become ready.' >&2
    exit 1
  fi
  xcodebuild build-for-testing -project native/UITests/DotistUI.xcodeproj -scheme DotistUI -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$run_dir/DerivedData" CODE_SIGNING_ALLOWED=NO > "$run_dir/build.log" 2>&1
  codesign --force --deep --sign - "$run_dir/DerivedData/Build/Products/Debug/DotistUITests-Runner.app"
  swift native/UITests/create-update-test-key.swift "$run_dir/test-signing.key" "$run_dir/test-signing-public.txt"
  python3 native/UITests/prepare-update-fixtures.py "$1" "$run_dir" > "$run_dir/fixtures.log" 2>&1
  rm "$run_dir/test-signing.key"
  for name in check manual tampered automatic cancel skip; do
    case "$name" in
      check) method=testSignedUpdaterCheck ;;
      manual) method=testInstallSignedUpdate ;;
      tampered) method=testRejectTamperedUpdate ;;
      automatic) method=testAutomaticUpdateOnQuit ;;
      cancel) method=testDisableStagedAutomaticUpdate ;;
      skip) method=testSkipStagedUpdatePersistsAndAllowsManualCheck ;;
    esac
    xcodebuild test-without-building -xctestrun "$run_dir/update-$name/run.xctestrun" \
      -destination 'platform=macOS,arch=arm64' -only-testing:"DotistUITests/DotistUITests/$method" \
      -resultBundlePath "$run_dir/update-$name/results.xcresult" > "$run_dir/update-$name/test.log" 2>&1
  done
  exit 0
fi

mkdir -p .cache/native-consolidation/clang .cache/native-consolidation/swift-modules
export CLANG_MODULE_CACHE_PATH="$project_dir/.cache/native-consolidation/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_dir/.cache/native-consolidation/swift-modules"

if [[ -z "${DOTIST_DATA_DIR:-}" ]]; then
  test_data_dir="$(mktemp -d "$project_dir/.cache/native-consolidation/test-data-XXXXXXXX")"
  export DOTIST_DATA_DIR="$test_data_dir"
  trap 'rm -rf "$test_data_dir"' EXIT
fi

parallel=1
mode="core"
has_filter=0
extra_args=()
for arg in "$@"; do
  case "$arg" in
    --core)
      mode="core"
      ;;
    --full)
      mode="full"
      ;;
    --full-matrix)
      mode="full"
      export DOTIST_FULL_VISUAL_MATRIX=1
      ;;
    --no-parallel)
      parallel=0
      ;;
    --filter|--filter=*)
      has_filter=1
      mode="custom"
      extra_args+=("$arg")
      ;;
    --help|-h)
      sed -n '2,8p' "$0"
      exit 0
      ;;
    *)
      extra_args+=("$arg")
      ;;
  esac
done

bash native/scripts/prepare-assets.sh
export DOTIST_SPARKLE_XCFRAMEWORK='../.cache/native-migration/deps/Sparkle-2.9.6/Sparkle.xcframework'

if [[ "$mode" == "core" && "$has_filter" == "0" ]]; then
  extra_args+=(--filter DotistCoreTests)
fi

parallel_args=()
if [[ "$parallel" == "1" && "$mode" == "full" && "$has_filter" == "0" ]]; then
  workers="${DOTIST_TEST_WORKERS:-}"
  if [[ -z "$workers" ]]; then
    if [[ "${CI:-}" == "true" ]]; then
      workers=3
    else
      pcores="$(sysctl -n hw.physicalcpu 2>/dev/null || echo 4)"
      if [[ "$pcores" -gt 6 ]]; then
        workers="$(( pcores - 2 ))"
        [[ "$workers" -gt 12 ]] && workers=12
      else
        workers=4
      fi
    fi
  fi
  parallel_args=(--parallel --num-workers "$workers")
fi

swift test --disable-sandbox --build-system native \
  --package-path native \
  --scratch-path "$project_dir/.cache/native-consolidation/swift-build" \
  ${parallel_args[@]+"${parallel_args[@]}"} \
  ${extra_args[@]+"${extra_args[@]}"}
