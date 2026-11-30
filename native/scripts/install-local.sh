#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$project_dir"
app_arg=""
version_arg=""
launch=1

usage() {
  cat <<'USAGE'
Usage: native/scripts/install-local.sh [--app PATH] [--version X.Y.Z] [--no-launch]

Back up the live Dotist data and previous /Applications/Dotist.app to
.cache/install-backups/<timestamp> (retaining the latest 3 backups), replace
/Applications/Dotist.app safely, and relaunch it unless --no-launch is passed.
Without --app, builds a fresh candidate via native/scripts/build-local.sh and
cleans up the temporary candidate folder after installation succeeds.
When --version is omitted, resolves the next local patch version from the
latest matching git tag and currently installed /Applications/Dotist.app so
Sparkle never downgrades a freshly installed build to an older release.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      if [[ $# -lt 2 || -z "$2" ]]; then usage >&2; exit 2; fi
      app_arg="$2"
      shift 2
      ;;
    --version)
      if [[ $# -lt 2 || -z "$2" ]]; then usage >&2; exit 2; fi
      version_arg="$2"
      shift 2
      ;;
    --no-launch)
      launch=0
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -n "$app_arg" && -n "$version_arg" ]]; then
  echo "--version cannot be combined with --app" >&2
  exit 2
fi

resolve_install_version() {
  python3 - "$project_dir" <<'PY'
import json, plistlib, re, subprocess, sys
from pathlib import Path

project = Path(sys.argv[1])
base = json.loads((project / "native/app.json").read_text())["version"]
match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", base)
if not match:
    raise SystemExit(f"Invalid native/app.json version: {base}")
major, minor, base_patch = int(match[1]), int(match[2]), int(match[3])
prefix = f"{major}.{minor}."
tag_re = re.compile(rf"^v{major}\.{minor}\.(\d+)$")

def git(*args):
    result = subprocess.run(["git", *args], cwd=project, capture_output=True, text=True)
    return result.stdout.splitlines() if result.returncode == 0 else []

all_tag_patches = [int(m[1]) for t in git("tag", "--list", f"v{major}.{minor}.*") if (m := tag_re.fullmatch(t.strip()))]
latest_tag_patch = max(all_tag_patches) if all_tag_patches else None

dirty = bool(git("status", "--porcelain"))
head_tag_patches = [int(m[1]) for t in git("tag", "--points-at", "HEAD") if (m := tag_re.fullmatch(t.strip()))]
head_tag_patch = max(head_tag_patches) if (head_tag_patches and not dirty) else None

installed_patch = None
installed_plist = Path("/Applications/Dotist.app/Contents/Info.plist")
if installed_plist.is_file():
    try:
        with installed_plist.open("rb") as fh:
            installed_ver = str(plistlib.load(fh).get("CFBundleShortVersionString", ""))
        if installed_ver.startswith(prefix):
            tail = installed_ver[len(prefix):]
            if tail.isdigit():
                installed_patch = int(tail)
    except Exception:
        pass

if head_tag_patch is not None:
    patch = max(head_tag_patch, installed_patch or 0)
elif latest_tag_patch is not None:
    patch = max(latest_tag_patch + 1, installed_patch or 0)
elif installed_patch is not None:
    patch = installed_patch
else:
    patch = base_patch

print(f"{major}.{minor}.{patch}")
PY
}

prune_install_backups() {
  local backup_root="$1"
  [[ -d "$backup_root" ]] || return 0
  python3 - "$backup_root" <<'PY'
import shutil, sys
from pathlib import Path
root = Path(sys.argv[1])
dirs = sorted([p for p in root.iterdir() if p.is_dir()], key=lambda p: p.name, reverse=True)
for old in dirs[3:]:
    shutil.rmtree(old, ignore_errors=True)
PY
}

candidate_dir=""
cleanup_candidate() {
  if [[ -n "$candidate_dir" && -d "$candidate_dir" ]]; then
    rm -rf "$candidate_dir"
  fi
}

source_app="$app_arg"
if [[ -z "$source_app" ]]; then
  if [[ -z "$version_arg" ]]; then
    version_arg="$(resolve_install_version)"
  fi
  printf 'Resolved local install version: %s\n' "$version_arg"
  build_log="$(mktemp "$project_dir/.cache/native-migration/install-build-XXXXXXXX")"
  trap 'rm -f "$build_log"' EXIT
  mkdir -p "$project_dir/.cache/native-migration"
  bash native/scripts/build-local.sh --version "$version_arg" 2>&1 | tee "$build_log"
  source_app="$(sed -n 's/^Local application: //p' "$build_log" | tail -n 1)"
  rm -f "$build_log"
  trap - EXIT
  if [[ -n "$source_app" ]]; then
    candidate_dir="$(dirname "$source_app")"
  fi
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
codesign --verify --deep --strict "$source_app"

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
    if [[ -f "$live_data/$item" ]]; then
      cp -p "$live_data/$item" "$backup_dir/data/$item"
    fi
  done
fi

target_app="/Applications/Dotist.app"
if [[ -d "$target_app" ]]; then
  ditto "$target_app" "$backup_dir/Dotist.app"
fi

staging_app="/Applications/.Dotist-install-staging.app"
rm -rf "$staging_app"
ditto "$source_app" "$staging_app"
codesign --verify --deep --strict "$staging_app"
rm -rf "$target_app"
mv "$staging_app" "$target_app"
codesign --verify --deep --strict "$target_app"

prune_install_backups "$backup_root"
cleanup_candidate

printf 'Installed: %s\nBackup: %s\n' "$target_app" "$backup_dir"
if [[ "$launch" == "1" ]]; then
  open "$target_app"
fi
