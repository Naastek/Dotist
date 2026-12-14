#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$project_dir"
mkdir -p .cache/native-consolidation/clang .cache/native-consolidation/swift-modules
export CLANG_MODULE_CACHE_PATH="$project_dir/.cache/native-consolidation/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_dir/.cache/native-consolidation/swift-modules"

# Tests that construct a default store must never open the user's application data.
if [[ -z "${DOTIST_DATA_DIR:-}" ]]; then
  test_data_dir="$(mktemp -d "$project_dir/.cache/native-consolidation/test-data-XXXXXXXX")"
  export DOTIST_DATA_DIR="$test_data_dir"
  trap 'rm -rf "$test_data_dir"' EXIT
fi

parallel=1
has_filter=0
extra_args=()
for arg in "$@"; do
  case "$arg" in
    --core)
      has_filter=1
      extra_args+=(--filter DotistCoreTests)
      ;;
    --full-matrix)
      export DOTIST_FULL_VISUAL_MATRIX=1
      ;;
    --no-parallel)
      parallel=0
      ;;
    --filter|--filter=*)
      has_filter=1
      extra_args+=("$arg")
      ;;
    *)
      extra_args+=("$arg")
      ;;
  esac
done

bash native/scripts/prepare-fonts.sh >/dev/null
bash native/scripts/prepare-sparkle.sh >/dev/null
export DOTIST_SPARKLE_XCFRAMEWORK='../.cache/native-migration/deps/Sparkle-2.9.6/Sparkle.xcframework'

parallel_args=()
if [[ "$parallel" == "1" && "$has_filter" == "0" ]]; then
  workers="${DOTIST_TEST_WORKERS:-}"
  if [[ -z "$workers" ]]; then
    if [[ "${CI:-}" == "true" ]]; then
      workers=3
    else
      workers=4
    fi
  fi
  parallel_args=(--parallel --num-workers "$workers")
fi

swift test --disable-sandbox --build-system native \
  --package-path native \
  --scratch-path "$project_dir/.cache/native-consolidation/swift-build" \
  ${parallel_args[@]+"${parallel_args[@]}"} \
  ${extra_args[@]+"${extra_args[@]}"}
