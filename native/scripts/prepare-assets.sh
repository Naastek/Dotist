#!/bin/bash
# Prepare and verify cached bundled fonts and Sparkle.xcframework.
# Usage: native/scripts/prepare-assets.sh [--fonts] [--sparkle] [--verify]
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
want_fonts=0
want_sparkle=0
force_verify=0

for arg in "$@"; do
  case "$arg" in
    --fonts) want_fonts=1 ;;
    --sparkle) want_sparkle=1 ;;
    --verify) force_verify=1 ;;
    *) echo "Usage: native/scripts/prepare-assets.sh [--fonts] [--sparkle] [--verify]" >&2; exit 2 ;;
  esac
done

if [[ "$want_fonts" == "0" && "$want_sparkle" == "0" ]]; then
  want_fonts=1
  want_sparkle=1
fi

prepare_fonts() {
  local font_dir="$project_dir/.cache/native-migration/fonts"
  local font_version=6c1dbe27dcf7d817d4b62cec033ba77fa8e2a5ec
  mkdir -p "$font_dir"

  local manifest_hash stamp
  manifest_hash="$(shasum -a 256 "$project_dir/native/scripts/fonts.tsv" | awk '{print $1}')"
  stamp="$font_dir/.verified-$manifest_hash"

  if [[ "$force_verify" == "0" && -f "$stamp" ]]; then
    local all_present=1
    while read -r name _checksum _path _license_checksum _license_url; do
      if [[ ! -f "$font_dir/$name.ttf" || ! -f "$font_dir/$name-OFL.txt" ]]; then
        all_present=0
        break
      fi
    done < "$project_dir/native/scripts/fonts.tsv"
    if [[ "$all_present" == "1" ]]; then
      return 0
    fi
  fi

  local staging
  staging="$(mktemp -d "$font_dir/.prepare-XXXXXXXX")"
  trap 'rm -rf "$staging"' RETURN

  verify_sha() {
    local file="$1" checksum="$2"
    if [[ -n "$checksum" ]]; then
      printf '%s  %s\n' "$checksum" "$file" | shasum -a 256 -c - >/dev/null
    fi
  }

  fetch_one() {
    local name="$1" checksum="$2" url="$3"
    if [[ -e "$font_dir/$name" ]]; then
      verify_sha "$font_dir/$name" "$checksum"
    else
      curl --fail --location --silent --show-error "$url" --output "$staging/$name"
      verify_sha "$staging/$name" "$checksum"
      mv -n "$staging/$name" "$font_dir/$name"
    fi
  }

  while read -r name checksum path license_checksum license_url; do
    local font_url
    if [[ "$path" == https://* ]]; then
      font_url="$path"
    else
      font_url="https://raw.githubusercontent.com/google/fonts/$font_version/ofl/$path"
      license_url="https://raw.githubusercontent.com/google/fonts/$font_version/ofl/${path%%/*}/OFL.txt"
    fi
    fetch_one "$name.ttf" "$checksum" "$font_url"
    fetch_one "$name-OFL.txt" "$license_checksum" "$license_url"
  done < "$project_dir/native/scripts/fonts.tsv"

  # Prune retired font files no longer listed in fonts.tsv so local caches stay lean.
  local keep_list
  keep_list="$(awk '{print $1 ".ttf\n" $1 "-OFL.txt"}' "$project_dir/native/scripts/fonts.tsv")"
  for existing in "$font_dir"/*.ttf "$font_dir"/*-OFL.txt; do
    [[ -e "$existing" ]] || continue
    local base
    base="$(basename "$existing")"
    if ! printf '%s\n' "$keep_list" | grep -Fxq "$base"; then
      rm -f "$existing"
    fi
  done

  rm -f "$font_dir"/.verified-*
  touch "$stamp"
}

prepare_sparkle() {
  local cache_dir="$project_dir/.cache/native-migration/deps"
  local archive="$cache_dir/Sparkle-2.9.6.zip"
  local framework="$cache_dir/Sparkle-2.9.6/Sparkle.xcframework"
  local expected_sha='8d5fb41d960b43f4a68aa14126bf62b098544ec8d191cdcc73eb14e63a8e7606'
  local stamp="$cache_dir/Sparkle-2.9.6/.verified-$expected_sha"

  mkdir -p "$cache_dir"
  if [[ "$force_verify" == "0" && -f "$stamp" && -d "$framework/macos-arm64_x86_64/Sparkle.framework" ]]; then
    return 0
  fi

  if [[ ! -f "$archive" ]]; then
    curl --fail --location --silent --show-error \
      'https://github.com/sparkle-project/Sparkle/releases/download/2.9.6/Sparkle-for-Swift-Package-Manager.zip' \
      --output "$archive"
  fi
  printf '%s  %s\n' "$expected_sha" "$archive" | shasum -a 256 -c - >/dev/null
  if [[ ! -d "$framework" ]]; then
    local unpack
    unpack="$(mktemp -d "$cache_dir/sparkle-unpack-XXXXXXXX")"
    ditto -x -k "$archive" "$unpack"
    test -d "$unpack/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
    mv "$unpack" "$cache_dir/Sparkle-2.9.6"
  fi
  touch "$stamp"
}

[[ "$want_fonts" == "1" ]] && prepare_fonts
[[ "$want_sparkle" == "1" ]] && prepare_sparkle
