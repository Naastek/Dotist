#!/bin/bash
# Build (unless --app is given), back up live data + previous app via APFS clone,
# and safely replace /Applications/Dotist.app.
# Usage: native/scripts/install.sh [--app PATH] [--version X.Y.Z] [--no-launch]
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$project_dir"
app_arg=""
version_arg=""
launch=1

usage() {
  cat <<'USAGE'
Usage: native/scripts/install.sh [--app PATH] [--version X.Y.Z] [--no-launch]

Back up live Dotist data and previous /Applications/Dotist.app to
.cache/install-backups/<timestamp> (retaining the latest 3 backups),
replace /Applications/Dotist.app via APFS clone, and relaunch unless --no-launch.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      app_arg="$2"; shift 2
      ;;
    --version)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      version_arg="$2"; shift 2
      ;;
    --no-launch) launch=0; shift ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

if [[ -n "$app_arg" && -n "$version_arg" ]]; then
  echo "--version cannot be combined with --app" >&2
  exit 2
fi

clone_dir() {
  cp -cR "$1" "$2" 2>/dev/null || ditto "$1" "$2"
}

resolve_install_version() {
  git fetch --tags --quiet 2>/dev/null || true
  python3 native/scripts/package.py next-version --mode install --source git
}

candidate_dir=""
source_app="$app_arg"
if [[ -z "$source_app" ]]; then
  [[ -z "$version_arg" ]] && version_arg="$(resolve_install_version)"
  printf 'Resolved local install version: %s\n' "$version_arg"
  mkdir -p "$project_dir/.cache/native-migration"
  build_log="$(mktemp "$project_dir/.cache/native-migration/install-build-XXXXXXXX")"
  trap 'rm -f "$build_log"' EXIT
  bash native/scripts/build.sh --local --version "$version_arg" 2>&1 | tee "$build_log"
  source_app="$(sed -n 's/^Local application: //p' "$build_log" | tail -n 1)"
  rm -f "$build_log"
  trap - EXIT
  [[ -n "$source_app" ]] && candidate_dir="$(dirname "$source_app")"
fi

if [[ -z "$source_app" || ! -d "$source_app" ]]; then
  echo "Source application bundle not found: ${source_app:-<empty>}" >&2
  exit 1
fi

bundle_id="$(defaults read "$source_app/Contents/Info.plist" CFBundleIdentifier 2>/dev/null || true)"
if [[ "$bundle_id" != "com.dotist.app" ]]; then
  echo "Refusing to install non-production bundle identifier: ${bundle_id:-<missing>}" >&2
  exit 1
fi

# Stop only the installed /Applications/Dotist.app process if running.
if pgrep -f '^/Applications/Dotist\.app/Contents/MacOS/dotist' >/dev/null 2>&1; then
  pkill -TERM -f '^/Applications/Dotist\.app/Contents/MacOS/dotist' || true
  for _ in {1..50}; do
    pgrep -f '^/Applications/Dotist\.app/Contents/MacOS/dotist' >/dev/null 2>&1 || break
    sleep 0.1
  done
  if pgrep -f '^/Applications/Dotist\.app/Contents/MacOS/dotist' >/dev/null 2>&1; then
    echo "Timed out waiting for /Applications/Dotist.app to quit; aborting install." >&2
    exit 1
  fi
fi

backup_root="$project_dir/.cache/install-backups"
backup_dir="$backup_root/$(date +%Y%m%dT%H%M%S)"
mkdir -p "$backup_dir/data"

live_data="$HOME/Library/Application Support/com.dotist.app"
if [[ -d "$live_data" ]]; then
  for item in settings.json tasks.sqlite tasks.sqlite-wal tasks.sqlite-shm; do
    [[ -f "$live_data/$item" ]] && cp -p "$live_data/$item" "$backup_dir/data/$item"
  done
fi

target_app="/Applications/Dotist.app"
if [[ -d "$target_app" ]]; then
  clone_dir "$target_app" "$backup_dir/Dotist.app"
fi

staging_app="/Applications/.Dotist-install-staging.app"
rm -rf "$staging_app"
clone_dir "$source_app" "$staging_app"
rm -rf "$target_app"
mv "$staging_app" "$target_app"

python3 - "$backup_root" <<'PY'
import shutil, sys
from pathlib import Path
root = Path(sys.argv[1])
if root.is_dir():
    dirs = sorted([p for p in root.iterdir() if p.is_dir()], key=lambda p: p.name, reverse=True)
    for old in dirs[3:]:
        shutil.rmtree(old, ignore_errors=True)
PY

[[ -n "$candidate_dir" && -d "$candidate_dir" ]] && rm -rf "$candidate_dir"

printf 'Installed: %s\nBackup: %s\n' "$target_app" "$backup_dir"
if [[ "$launch" == "1" ]]; then
  open "$target_app"
fi
