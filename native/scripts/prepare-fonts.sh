#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/../.." && pwd)"
force_verify=0
font_dir=""
for arg in "$@"; do
  case "$arg" in
    --verify) force_verify=1 ;;
    *) font_dir="$arg" ;;
  esac
done
font_dir="${font_dir:-$project_dir/.cache/native-migration/fonts}"
font_version=6c1dbe27dcf7d817d4b62cec033ba77fa8e2a5ec
mkdir -p "$font_dir"

manifest_hash="$(shasum -a 256 "$project_dir/native/scripts/fonts.tsv" | awk '{print $1}')"
stamp="$font_dir/.verified-$manifest_hash"

# Fast path: skip hashing 174MB twice when every manifest file exists and matches the verified stamp.
if [[ "$force_verify" == "0" && -f "$stamp" ]]; then
  all_present=1
  while read -r name _checksum _path _license_checksum _license_url; do
    if [[ ! -f "$font_dir/$name.ttf" || ! -f "$font_dir/$name-OFL.txt" ]]; then
      all_present=0
      break
    fi
  done < "$project_dir/native/scripts/fonts.tsv"
  if [[ "$all_present" == "1" ]]; then
    printf '%s\n' "$font_dir"
    exit 0
  fi
fi

staging="$(mktemp -d "$font_dir/.prepare-XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

verify() {
  local file="$1" checksum="$2"
  if [[ -n "$checksum" ]]; then
    printf '%s  %s\n' "$checksum" "$file" | shasum -a 256 -c - >/dev/null
  fi
}

prepare() {
  local name="$1" checksum="$2" url="$3"
  if [[ -e "$font_dir/$name" ]]; then
    verify "$font_dir/$name" "$checksum"
  else
    curl --fail --location --silent --show-error "$url" --output "$staging/$name"
    verify "$staging/$name" "$checksum"
    mv -n "$staging/$name" "$font_dir/$name"
  fi
}

while read -r name checksum path license_checksum license_url; do
  if [[ "$path" == https://* ]]; then
    font_url="$path"
  else
    font_url="https://raw.githubusercontent.com/google/fonts/$font_version/ofl/$path"
    license_url="https://raw.githubusercontent.com/google/fonts/$font_version/ofl/${path%%/*}/OFL.txt"
  fi
  prepare "$name.ttf" "$checksum" "$font_url"
  prepare "$name-OFL.txt" "$license_checksum" "$license_url"
done < "$project_dir/native/scripts/fonts.tsv"

rm -f "$font_dir"/.verified-*
touch "$stamp"
printf '%s\n' "$font_dir"
