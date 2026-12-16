#!/bin/bash
# Fast local Dotist release pipeline (< 1 minute, zero GitHub macOS runner queue).
#
# Usage:
#   native/scripts/release.sh [--version X.Y.Z] [--full] [--install] [--dry-run]
#
# Signing key lookup order (never stored in git):
#   1. SPARKLE_SIGNING_PRIVATE_KEY environment variable
#   2. macOS Keychain item: service="com.dotist.sparkle", account="ed25519"
#   3. Sparkle default Keychain item: service="https://sparkle-project.org", account="ed25519"
#
# One-time Keychain setup:
#   security add-generic-password -U -s "com.dotist.sparkle" -a "ed25519" -w "<YOUR_PRIVATE_KEY>"
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$project_dir"

version=""
full_tests=0
also_install=0
dry_run=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) version="$2"; shift 2 ;;
    --full) full_tests=1; shift ;;
    --install) also_install=1; shift ;;
    --dry-run) dry_run=1; shift ;;
    --help|-h) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

# 1. Verify architecture & clean git state
test "$(uname -m)" = "arm64" || { echo "Local release requires Apple Silicon (arm64)" >&2; exit 1; }
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Working tree has uncommitted changes. Commit first before releasing." >&2
  exit 1
fi
branch="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$branch" != "main" ]]; then
  echo "Release must run from main branch (current: $branch)." >&2
  exit 1
fi

# 2. Resolve Sparkle Ed25519 signing key (unless --dry-run)
if [[ "$dry_run" == "0" ]]; then
  if [[ -z "${SPARKLE_SIGNING_PRIVATE_KEY:-}" ]]; then
    SPARKLE_SIGNING_PRIVATE_KEY="$(security find-generic-password -s "com.dotist.sparkle" -a "ed25519" -w 2>/dev/null || security find-generic-password -s "https://sparkle-project.org" -a "ed25519" -w 2>/dev/null || true)"
    export SPARKLE_SIGNING_PRIVATE_KEY
  fi
  if [[ -z "${SPARKLE_SIGNING_PRIVATE_KEY:-}" ]]; then
    cat >&2 <<'MSG'
Missing Sparkle signing private key.
Store it once in macOS Keychain (never in git), then re-run:
  security add-generic-password -U -s "com.dotist.sparkle" -a "ed25519" -w "<YOUR_SPARKLE_PRIVATE_KEY>"
MSG
    exit 1
  fi
fi

# 3. Resolve next release version from GitHub latest tag + native/app.json
if [[ -z "$version" ]]; then
  version="$(python3 - <<'PY'
import json, re, subprocess
from pathlib import Path

base = json.loads(Path("native/app.json").read_text())["version"]
m = re.fullmatch(r"(\d+)\.(\d+)\.\d+", base)
if not m:
    raise SystemExit(f"Invalid native/app.json version: {base}")
major, minor = int(m[1]), int(m[2])
tag_re = re.compile(rf"^v{major}\.{minor}\.(\d+)$")

r = subprocess.run(["gh", "release", "list", "--limit", "20", "--json", "tagName"], capture_output=True, text=True, check=True)
patches = [int(tm[1]) for item in json.loads(r.stdout) if (tm := tag_re.fullmatch(item["tagName"]))]
next_patch = (max(patches) + 1) if patches else 1
print(f"{major}.{minor}.{next_patch}")
PY
)"
fi
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Invalid version: $version" >&2
  exit 2
fi
tag="v$version"
echo "==> Releasing Dotist $tag from $(git rev-parse --short HEAD)"

# 4. Hygiene + tests
bash native/scripts/hygiene.sh --check --repo-only
if [[ "$full_tests" == "1" ]]; then
  bash native/scripts/test.sh --full
else
  bash native/scripts/test.sh
fi

# 5. Build production arm64 .app
release_dir="$project_dir/.cache/native-release"
rm -rf "$release_dir"
mkdir -p "$release_dir"
build_log="$release_dir/build.log"
bash native/scripts/build.sh --local --version "$version" 2>&1 | tee "$build_log"
app_path="$(sed -n 's/^Local application: //p' "$build_log" | tail -n 1)"
if [[ -z "$app_path" || ! -d "$app_path" ]]; then
  echo "Failed to locate built Dotist.app" >&2
  exit 1
fi

if [[ "$dry_run" == "1" ]]; then
  python3 native/scripts/package.py dmg "$app_path" --output "$release_dir" --version "$version"
  python3 native/scripts/package.py verify-notes
  echo "==> Dry run succeeded for $tag (artifacts in $release_dir)"
  exit 0
fi

# 6. Package & verify Sparkle update + DMG in parallel
python3 native/scripts/package.py update "$app_path" --output "$release_dir" &
pid_sparkle=$!
python3 native/scripts/package.py dmg "$app_path" --output "$release_dir" --version "$version" &
pid_dmg=$!
wait "$pid_sparkle"
wait "$pid_dmg"

# 7. Ensure HEAD is pushed to origin/main before tagging release
git push origin main
head_sha="$(git rev-parse HEAD)"

# 8. Upload draft release, verify all 4 remote assets & SHA-256 digests, and publish as Latest
gh release create "$tag" --draft --target "$head_sha" --title "Dotist $tag" --notes-file docs/release-notes.md \
  "$release_dir/Dotist_darwin_aarch64.app.tar.gz" \
  "$release_dir/appcast.xml" \
  "$release_dir/Dotist-arm64.dmg" \
  "$release_dir/Dotist-arm64.dmg.sha256"

repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
release_json=""
for _ in $(seq 1 10); do
  candidate="$(gh api "repos/$repo/releases?per_page=15" --jq "first(.[] | select(.tag_name == \"$tag\" and .draft == true))")"
  if [[ -n "$candidate" ]]; then
    count="$(printf '%s' "$candidate" | python3 -c 'import json, sys; print(len(json.load(sys.stdin).get("assets", [])))')"
    if [[ "$count" -ge 4 ]]; then
      release_json="$candidate"
      break
    fi
  fi
  sleep 2
done
if [[ -z "$release_json" ]]; then
  echo "Timed out waiting for draft release $tag in GitHub API" >&2
  exit 1
fi

release_id="$(RELEASE_JSON="$release_json" python3 -c 'import json, os; print(json.loads(os.environ["RELEASE_JSON"])["id"])')"
RELEASE_JSON="$release_json" python3 - "$release_dir" <<'PY'
import hashlib, json, os, sys
from pathlib import Path
release_dir = Path(sys.argv[1])
remote = {a["name"]: a for a in json.loads(os.environ["RELEASE_JSON"])["assets"]}
for name in ("Dotist_darwin_aarch64.app.tar.gz", "appcast.xml", "Dotist-arm64.dmg", "Dotist-arm64.dmg.sha256"):
    local = release_dir / name
    asset = remote.get(name)
    if not asset:
        raise SystemExit(f"Missing uploaded asset: {name}")
    if asset["size"] != local.stat().st_size:
        raise SystemExit(f"Size mismatch for {name}")
    local_sha = "sha256:" + hashlib.sha256(local.read_bytes()).hexdigest()
    if asset.get("digest") != local_sha:
        raise SystemExit(f"SHA-256 mismatch for {name}")
print("Verified all 4 uploaded assets (size + SHA-256).")
PY

gh api -X PATCH "repos/$repo/releases/$release_id" -F draft=false -f make_latest=true >/dev/null
gh release edit "$tag" --latest >/dev/null

if [[ "$also_install" == "1" ]]; then
  bash native/scripts/install.sh --app "$app_path"
fi

rm -rf "$release_dir"
echo "==> Published Dotist $tag as Latest: https://github.com/$repo/releases/tag/$tag"
