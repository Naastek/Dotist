#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$project_dir"

mode="check"
repo_only=0

usage() {
  cat <<'USAGE'
Usage: native/scripts/hygiene.sh [--check] [--clean] [--repo-only]

Verify repository and host hygiene rules (no leaked candidate apps, test plists,
retired directories, unguarded GlassDebug references, or unconditional /tmp writes).
  --check      Run hygiene checks and exit non-zero on violations (default).
  --clean      Prune safe local leftovers/caches, then run checks.
  --repo-only  Only check repository rules (safe for git hooks and CI).
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) mode="check"; shift ;;
    --clean) mode="clean"; shift ;;
    --repo-only) repo_only=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

clean_safe() {
  rm -rf \
    "$project_dir/.toolchain" \
    "$project_dir/native/.build" \
    "$project_dir/.build" \
    "$project_dir/Claude outputs" \
    "$project_dir/native/Bridge" \
    "$project_dir/native/Sources/DotistNative" \
    "$project_dir/native/Tests/DotistNativeTests" \
    "$project_dir/prototypes" \
    "$project_dir/design-system/mockups" \
    "$project_dir/design-system/v4-exploration" \
    "$project_dir/design-system/_archive-v1" \
    "$project_dir/design-system/_archive-v2" \
    "$project_dir/design-system/previews"

  # Prune old install backups (>3) and old migration temp builds (>2)
  python3 - "$project_dir" <<'PY'
import shutil, sys
from pathlib import Path

root = Path(sys.argv[1])
backups = root / ".cache/install-backups"
if backups.is_dir():
    dirs = sorted([p for p in backups.iterdir() if p.is_dir()], key=lambda p: p.name, reverse=True)
    for old in dirs[3:]:
        shutil.rmtree(old, ignore_errors=True)

mig = root / ".cache/native-migration"
if mig.is_dir():
    for prefix in ("qa-build-", "native-local-", "local-build-", "ui-tests-", "update-tests-"):
        items = sorted(
            [p for p in mig.iterdir() if p.name.startswith(prefix)],
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )
        for old in items[2:]:
            if old.is_dir():
                shutil.rmtree(old, ignore_errors=True)
            else:
                old.unlink(missing_ok=True)
PY

  if [[ "$repo_only" == "0" ]]; then
    rm -rf \
      "$HOME/Library/Caches/DotistInstall" \
      "$HOME/Library/Caches/com.dotist.bench.isolated"
    find "$HOME/Library/Preferences" -maxdepth 1 \( \
      -name 'dotist-toolbar-wIB1-*.plist' -o \
      -name 'dotist-wL1-*.plist' -o \
      -name 'dotist-feedback-*.plist' -o \
      -name 'dotist-filter-manager-*.plist' -o \
      -name 'dotist-filters-*.plist' -o \
      -name 'dotist-date-order-*.plist' -o \
      -name 'dotist-test-*.plist' -o \
      -name 'dotist-pushdown-*.plist' -o \
      -name 'dotist-content-*.plist' -o \
      -name 'dotist-empty-handoff-*.plist' -o \
      -name 'dev.codex.dotist*.plist' -o \
      -name 'dev.dotist.*.plist' -o \
      -name 'com.dotist.bench.isolated.plist' -o \
      -name 'com.dotist.updateacceptance.plist' -o \
      -name 'DotistNative.plist' \
    \) -delete 2>/dev/null || true
  fi
}

if [[ "$mode" == "clean" ]]; then
  clean_safe
fi

python3 - "$project_dir" "$repo_only" <<'PY'
import re
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
repo_only = sys.argv[2] == "1"
errors: list[str] = []

def err(msg: str) -> None:
    errors.append(msg)

# 1. Retired / temporary directories must not exist in repository
retired_dirs = [
    ".toolchain",
    "Claude outputs",
    "prototypes",
    "native/Bridge",
    "native/Sources/DotistNative",
    "native/Tests/DotistNativeTests",
    ".build",
]
if not repo_only:
    retired_dirs.append("native/.build")

for rel in retired_dirs:
    if (root / rel).exists():
        err(f"Retired or redundant directory exists: {rel}")

# 2. Untracked empty directories (excluding .git, .cache, native/.build)
for path in root.rglob("*"):
    if not path.is_dir():
        continue
    rel = path.relative_to(root).as_posix()
    if (
        rel == ".git" or rel.startswith(".git/")
        or rel == ".cache" or rel.startswith(".cache/")
        or rel == "native/.build" or rel.startswith("native/.build/")
        or rel == "native/.swiftpm" or rel.startswith("native/.swiftpm/")
        or ".xcodeproj/" in rel
    ):
        continue
    try:
        if not any(path.iterdir()):
            err(f"Empty directory exists in repository: {rel}")
    except OSError:
        pass

# 3. .gitignore must not retain retired Tauri/Node/temporary rules
gitignore = root / ".gitignore"
if gitignore.is_file():
    lines = {line.strip() for line in gitignore.read_text().splitlines()}
    for obsolete in ("node_modules/", "dist/", "**/target/", "src-tauri/binaries/", "src-tauri/gen/", ".toolchain/", "Claude outputs/"):
        if obsolete in lines:
            err(f".gitignore still contains retired rule: {obsolete}")
else:
    err("Missing .gitignore")

# 4. GlassDebug must be isolated by #if DEBUG
glass_debug = root / "native/Sources/DotistApp/Design/GlassDebug.swift"
if glass_debug.is_file():
    gd_lines = [line.strip() for line in glass_debug.read_text().splitlines() if line.strip()]
    if not gd_lines or gd_lines[0] != "#if DEBUG" or gd_lines[-1] != "#endif":
        err("GlassDebug.swift must be wrapped in #if DEBUG ... #endif")

for swift in (root / "native/Sources").rglob("*.swift"):
    if swift == glass_debug:
        continue
    depth = 0
    debug_depths: list[int] = []
    for lineno, line in enumerate(swift.read_text().splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith("#if "):
            depth += 1
            if "DEBUG" in stripped and "!" not in stripped:
                debug_depths.append(depth)
        elif stripped.startswith("#else") or stripped.startswith("#elseif"):
            if debug_depths and debug_depths[-1] == depth:
                debug_depths.pop()
                if stripped.startswith("#elseif") and "DEBUG" in stripped and "!" not in stripped:
                    debug_depths.append(depth)
        elif stripped.startswith("#endif"):
            if debug_depths and debug_depths[-1] == depth:
                debug_depths.pop()
            depth = max(0, depth - 1)
        elif "GlassDebug" in line or "glassDebug" in line:
            if not debug_depths:
                rel = swift.relative_to(root).as_posix()
                err(f"Unguarded GlassDebug reference outside #if DEBUG: {rel}:{lineno}")

# 5. Tests must use makeTestDefaults instead of raw UserDefaults(suiteName:)
app_tests = root / "native/Tests/DotistAppTests"
for swift in app_tests.rglob("*.swift"):
    if swift.name == "TestSupport.swift":
        continue
    text = swift.read_text()
    for lineno, line in enumerate(text.splitlines(), 1):
        if "UserDefaults(suiteName:" in line:
            rel = swift.relative_to(root).as_posix()
            err(f"Direct UserDefaults(suiteName:) in {rel}:{lineno}; use makeTestDefaults(prefix:)")
        if (
            ("/tmp/dotist-" in line or "/private/tmp/dotist-" in line)
            and ".sock" not in line
            and swift.name != "TaskDragDiagnosticsTests.swift"
        ):
            rel = swift.relative_to(root).as_posix()
            err(f"Hardcoded /tmp/dotist-* path in {rel}:{lineno}; use TestArtifacts.optionalDirectory")

# 6. .cache layout & backup retention
cache_dir = root / ".cache"
if cache_dir.is_dir():
    for entry in cache_dir.iterdir():
        if entry.name.startswith("pre-upgrade-backup-"):
            err(f"Non-standard backup directory in .cache: {entry.name} (use .cache/install-backups/)")
    backups = cache_dir / "install-backups"
    if backups.is_dir():
        count = sum(1 for p in backups.iterdir() if p.is_dir())
        if count > 3:
            err(f"Too many install backups in .cache/install-backups ({count} > 3)")

# 7. Host checks (skip in --repo-only mode)
if not repo_only:
    home = Path.home()
    user_apps = home / "Applications"
    if user_apps.is_dir():
        for entry in user_apps.iterdir():
            if "dotist" in entry.name.lower():
                err(f"Stray Dotist entry in ~/Applications: {entry}")

    ps = subprocess.run(["ps", "-axo", "pid=,command="], capture_output=True, text=True, check=False)
    for line in ps.stdout.splitlines():
        line = line.strip()
        if not line:
            continue
        if re.search(r'/(?:Dotist[^/]*\.app/Contents/MacOS/dotist|DotistNative)(?:\s|$)', line):
            if any(bad in line for bad in (str(home / "Applications"), str(root / ".cache"), "/tmp/dotist", "/private/tmp/dotist")):
                err(f"Stray Dotist process running: {line}")

    prefs = home / "Library/Preferences"
    if prefs.is_dir():
        leaked_patterns = (
            "dotist-toolbar-wIB1-",
            "dotist-wL1-",
            "dotist-feedback-",
            "dotist-filter-manager-",
            "dotist-filters-",
            "dotist-date-order-",
            "dotist-test-",
            "dotist-pushdown-",
            "dotist-content-",
            "dotist-empty-handoff-",
            "dev.codex.dotist",
            "dev.dotist.",
            "com.dotist.bench.isolated.plist",
            "com.dotist.updateacceptance.plist",
            "DotistNative.plist",
        )
        leaked = [p.name for p in prefs.iterdir() if p.name.endswith(".plist") and p.name.startswith(leaked_patterns)]
        if leaked:
            err(f"Leaked Dotist preference plists in ~/Library/Preferences ({len(leaked)}, e.g. {leaked[0]})")

    caches = home / "Library/Caches"
    if caches.is_dir():
        for name in ("DotistInstall", "com.dotist.bench.isolated"):
            if (caches / name).exists():
                err(f"Stray cache directory exists: ~/Library/Caches/{name}")

if errors:
    print("HYGIENE CHECK FAILED:", file=sys.stderr)
    for item in errors:
        print(f"  - {item}", file=sys.stderr)
    print("Hint: run `bash native/scripts/hygiene.sh --clean` to prune safe leftovers.", file=sys.stderr)
    sys.exit(1)

scope = "repo-only" if repo_only else "repo + host"
print(f"HYGIENE CHECK PASSED ({scope})")
PY
