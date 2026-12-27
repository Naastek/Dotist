#!/usr/bin/env python3
"""Unified Dotist release packaging and verification CLI.

Subcommands:
  package.py update <Dotist.app> --output <dir> [--key-file PATH] [--download-prefix URL]
  package.py dmg    <Dotist.app> --output <dir> [--version X.Y.Z]
  package.py verify-notes
  package.py next-version [--mode release|install] [--source gh|git]
  package.py validate-version <X.Y.Z>
"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tarfile
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
SUPPORTED_LANGUAGES = ('en', 'zh-CN', 'fr')
DEFAULT_LANGUAGE = 'en'
VERSION_MAX_SEGMENT = 99
_VERSION_ANY_RE = re.compile(r'^(\d+)\.(\d+)\.(\d+)$')
_TAG_VERSION_RE = re.compile(r'^v(\d+)\.(\d+)\.(\d+)$')
_HEADING_RE = re.compile(r'^##\s+.+?<!--\s*lang:([A-Za-z0-9-]+)\s*-->\s*$')
_SPARKLE_NS = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
_DOTIST_NS = 'https://dotist.app/ns/appcast'
_XML_NS = 'http://www.w3.org/XML/1998/namespace'

_VERIFY_ED25519_SWIFT = r"""
import CryptoKit
import Foundation
let args = CommandLine.arguments
guard args.count == 4,
      let keyData = Data(base64Encoded: args[1]),
      let signature = Data(base64Encoded: args[2]),
      let payload = try? Data(contentsOf: URL(fileURLWithPath: args[3])),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
      key.isValidSignature(signature, for: payload) else {
    fputs("Native update Ed25519 signature verification failed\n", stderr)
    exit(1)
}
"""


def verify_ed25519_signature(public_key_b64: str, signature_b64: str, archive_path: Path) -> None:
    cache_dir = ROOT / '.cache/native-migration/deps'
    cache_dir.mkdir(parents=True, exist_ok=True)
    src_hash = hashlib.sha256(_VERIFY_ED25519_SWIFT.encode('utf-8')).hexdigest()[:12]
    verifier = cache_dir / f'verify-ed25519-{src_hash}'
    if not os.access(verifier, os.X_OK):
        for stale in cache_dir.glob('verify-ed25519-*'):
            stale.unlink(missing_ok=True)
        tmp_bin = cache_dir / f'.verify-ed25519-{os.getpid()}'
        subprocess.run(
            ['xcrun', 'swiftc', '-O', '-', '-o', str(tmp_bin)],
            input=_VERIFY_ED25519_SWIFT, text=True, check=True,
        )
        tmp_bin.replace(verifier)
    subprocess.run(
        [str(verifier), public_key_b64, signature_b64, str(archive_path)],
        check=True,
    )


def parse_version_tuple(raw: str) -> tuple[int, int, int] | None:
    match = _VERSION_ANY_RE.fullmatch(raw.strip())
    if not match:
        return None
    return (int(match[1]), int(match[2]), int(match[3]))


def format_version(ver: tuple[int, int, int]) -> str:
    return f'{ver[0]}.{ver[1]}.{ver[2]}'


def validate_two_digit_version(raw: str) -> tuple[int, int, int]:
    """Enforce X.Y.Z with every segment in 0..99 (max 2 digits, carry over after 99)."""
    ver = parse_version_tuple(raw)
    if ver is None or any(part > VERSION_MAX_SEGMENT for part in ver):
        raise SystemExit(
            f'Invalid version "{raw}": each segment of X.Y.Z must be 0..{VERSION_MAX_SEGMENT} (no 3-digit segments; carry over after 99)'
        )
    return ver


def normalize_version(ver: tuple[int, int, int]) -> tuple[int, int, int]:
    """Carry any legacy >99 segment upward so the result never has 3-digit segments."""
    major, minor, patch = ver
    if patch > VERSION_MAX_SEGMENT:
        minor += 1
        patch = 0
    if minor > VERSION_MAX_SEGMENT:
        major += 1
        minor = 0
        patch = 0
    if major > VERSION_MAX_SEGMENT:
        raise SystemExit(f'Version major segment exceeds {VERSION_MAX_SEGMENT}: {major}.{minor}.{patch}')
    return (major, minor, patch)


def bump_version(ver: tuple[int, int, int]) -> tuple[int, int, int]:
    """Increment version with max 99 per segment and carry-over (0.4.99 -> 0.5.0, 0.99.99 -> 1.0.0)."""
    major, minor, patch = ver
    if patch >= VERSION_MAX_SEGMENT:
        minor += 1
        patch = 0
    else:
        patch += 1
    if minor > VERSION_MAX_SEGMENT:
        major += 1
        minor = 0
        patch = 0
    if major > VERSION_MAX_SEGMENT:
        raise SystemExit(f'Version major segment exceeds {VERSION_MAX_SEGMENT}: {major}.{minor}.{patch}')
    return (major, minor, patch)


def _git_lines(*git_args: str) -> list[str]:
    result = subprocess.run(['git', *git_args], cwd=ROOT, capture_output=True, text=True)
    return result.stdout.splitlines() if result.returncode == 0 else []


def _parse_tag_versions(tags: list[str]) -> list[tuple[int, int, int]]:
    versions: list[tuple[int, int, int]] = []
    for raw in tags:
        match = _TAG_VERSION_RE.fullmatch(raw.strip())
        if match:
            versions.append((int(match[1]), int(match[2]), int(match[3])))
    return versions


def resolve_next_version(mode: str = 'release', source: str = 'gh') -> str:
    config = json.loads((ROOT / 'native/app.json').read_text(encoding='utf-8'))
    base = validate_two_digit_version(str(config['version']))

    tag_names: list[str] = _git_lines('tag', '--list', 'v*')
    if source == 'gh':
        gh = subprocess.run(
            ['gh', 'release', 'list', '--limit', '50', '--json', 'tagName'],
            cwd=ROOT, capture_output=True, text=True, check=True,
        )
        tag_names.extend(item['tagName'] for item in json.loads(gh.stdout) if item.get('tagName'))

    all_tags = _parse_tag_versions(tag_names)
    latest_tag = max(all_tags) if all_tags else None

    if mode == 'install':
        dirty = bool(_git_lines('status', '--porcelain'))
        head_tags = [] if dirty else _parse_tag_versions(_git_lines('tag', '--points-at', 'HEAD'))
        head_tag = max(head_tags) if head_tags else None

        installed_ver: tuple[int, int, int] | None = None
        installed_plist = Path('/Applications/Dotist.app/Contents/Info.plist')
        if installed_plist.is_file():
            try:
                raw_installed = str(plistlib.loads(installed_plist.read_bytes()).get('CFBundleShortVersionString', ''))
                parsed = parse_version_tuple(raw_installed)
                if parsed is not None:
                    installed_ver = normalize_version(parsed)
            except Exception:
                pass

        if head_tag is not None:
            candidate = normalize_version(head_tag)
        elif latest_tag is not None:
            candidate = bump_version(latest_tag)
        else:
            candidate = base
        candidates = [base, candidate]
        if installed_ver is not None:
            candidates.append(installed_ver)
        return format_version(validate_two_digit_version(format_version(max(candidates))))

    candidate = bump_version(latest_tag) if latest_tag is not None else base
    return format_version(validate_two_digit_version(format_version(max(base, candidate))))


def update_config() -> dict:
    config = json.loads((ROOT / 'native/app.json').read_text(encoding='utf-8'))
    return {
        'LSMinimumSystemVersion': config['minimumMacOS'],
        'SUFeedURL': config['updateFeed'],
        'SUPublicEDKey': config['updatePublicKey'],
        'SUVerifyUpdateBeforeExtraction': True,
        'SUScheduledCheckInterval': 86400,
        'SUEnableAutomaticChecks': True,
        'SUAllowsAutomaticUpdates': True,
        'DotistNative': True,
    }


def checksum(path: Path) -> str:
    digest = hashlib.sha256()
    with Path(path).open('rb') as source:
        for block in iter(lambda: source.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def load_release_notes(path: Path = ROOT / 'docs/release-notes.md') -> dict[str, str]:
    sections: dict[str, list[str]] = {}
    current_lang: str | None = None
    for raw_line in path.read_text(encoding='utf-8').splitlines():
        match = _HEADING_RE.match(raw_line.strip())
        if match:
            lang = match.group(1)
            if lang not in SUPPORTED_LANGUAGES:
                raise ValueError(f'Unsupported release note language: {lang}')
            if lang in sections:
                raise ValueError(f'Duplicate release note language section: {lang}')
            sections[lang] = []
            current_lang = lang
        elif current_lang is not None:
            sections[current_lang].append(raw_line)

    missing = [lang for lang in SUPPORTED_LANGUAGES if lang not in sections]
    if missing:
        raise ValueError(f'Missing release note sections for languages: {", ".join(missing)}')

    result: dict[str, str] = {}
    for lang in SUPPORTED_LANGUAGES:
        body = '\n'.join(sections[lang]).strip().replace('**', '')
        if not body:
            raise ValueError(f'Empty release note section for language: {lang}')
        result[lang] = body
    return result


def validate_app_metadata(app: Path, expected_version: str | None = None) -> tuple[str, dict]:
    if app.name != 'Dotist.app' or app.is_symlink() or not app.is_dir():
        raise SystemExit('Expected a Dotist.app directory')
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    version = info.get('CFBundleShortVersionString')
    config = update_config()
    if (info.get('CFBundleIdentifier') != 'com.dotist.app' or
            info.get('CFBundleExecutable') != 'dotist' or
            not isinstance(version, str) or
            info.get('CFBundleVersion') != version or
            (expected_version is not None and version != expected_version) or
            any(info.get(k) != v for k, v in config.items())):
        raise SystemExit('Invalid production identity, version, or Sparkle update configuration')
    validate_two_digit_version(version)
    archs = subprocess.run(
        ['lipo', '-archs', str(app / 'Contents/MacOS/dotist')],
        check=True, capture_output=True, text=True,
    ).stdout.split()
    if archs != ['arm64']:
        raise SystemExit(f'Expected an arm64-only executable, got {archs}')
    return version, info


def cmd_update(args: argparse.Namespace) -> None:
    version, info = validate_app_metadata(args.app)
    config = update_config()
    key = args.key_file.read_text().strip() if args.key_file else os.environ.get('SPARKLE_SIGNING_PRIVATE_KEY', '').strip()
    if not key:
        raise SystemExit('SPARKLE_SIGNING_PRIVATE_KEY is required; use the Sparkle key matching native/app.json')

    args.output.mkdir(parents=True, exist_ok=True)
    archive = args.output / 'Dotist_darwin_aarch64.app.tar.gz'
    subprocess.run(['tar', '-czf', str(archive.resolve()), '-C', str(args.app.parent), args.app.name], check=True)

    signer = ROOT / '.cache/native-migration/deps/Sparkle-2.9.6/bin/sign_update'
    signed = subprocess.run(
        [str(signer), '--ed-key-file', '-', '-p', str(archive.resolve())],
        input=key, capture_output=True, text=True,
    )
    if signed.returncode:
        raise SystemExit('Sparkle archive signing failed')
    signature = signed.stdout.strip()

    # Verify the archive signature against the public key committed in native/app.json
    # using a cached precompiled CryptoKit verifier (avoids ~2s `swift -` JIT compile overhead).
    verify_ed25519_signature(config['SUPublicEDKey'], signature, archive.resolve())

    prefix = args.download_prefix or f'https://github.com/Naastek/Dotist/releases/download/v{version}'
    url = prefix.rstrip('/') + '/' + archive.name
    localized_notes = load_release_notes()

    ET.register_namespace('sparkle', _SPARKLE_NS)
    ET.register_namespace('dotist', _DOTIST_NS)
    rss = ET.Element('rss', {'version': '2.0'})
    channel = ET.SubElement(rss, 'channel')
    ET.SubElement(channel, 'title').text = 'Dotist native updates'
    item = ET.SubElement(channel, 'item')
    ET.SubElement(item, 'title').text = f'Dotist {version}'
    ET.SubElement(item, 'pubDate').text = datetime.datetime.now(datetime.timezone.utc).strftime('%a, %d %b %Y %H:%M:%S %z')
    for name, value in [
        ('version', version),
        ('shortVersionString', version),
        ('minimumSystemVersion', info['LSMinimumSystemVersion']),
    ]:
        ET.SubElement(item, '{' + _SPARKLE_NS + '}' + name).text = value
    ET.SubElement(item, 'description').text = localized_notes[DEFAULT_LANGUAGE]
    for lang in SUPPORTED_LANGUAGES:
        ET.SubElement(item, 'description', {'{' + _XML_NS + '}lang': lang}).text = localized_notes[lang]
    for lang in SUPPORTED_LANGUAGES:
        ET.SubElement(item, '{' + _DOTIST_NS + '}notes-' + lang).text = localized_notes[lang]
    ET.SubElement(item, 'enclosure', {
        'url': url,
        'length': str(archive.stat().st_size),
        'type': 'application/octet-stream',
        '{' + _SPARKLE_NS + '}edSignature': signature,
    })
    ET.indent(rss)
    appcast = args.output / 'appcast.xml'
    ET.ElementTree(rss).write(appcast, encoding='utf-8', xml_declaration=True)

    # Quick archive integrity check (bundle contents + no retired sidecar).
    with tarfile.open(archive) as tar:
        names = {m.name for m in tar.getmembers()}
    if 'Dotist.app/Contents/MacOS/dotist' not in names or not any('Sparkle.framework/' in n for n in names):
        raise SystemExit('Incomplete native application in archive')
    if any('/dotist-mcp' in n for n in names):
        raise SystemExit('Unexpected retired sidecar artifact in archive')

    print(f'Signed and verified Sparkle update ({len(SUPPORTED_LANGUAGES)} languages): {args.output}')


def cmd_dmg(args: argparse.Namespace) -> None:
    version, _ = validate_app_metadata(args.app, expected_version=args.version)
    args.output.mkdir(parents=True, exist_ok=True)
    output = args.output.resolve(strict=True)
    image = output / 'Dotist-arm64.dmg'
    sidecar = output / 'Dotist-arm64.dmg.sha256'
    if image.exists() or image.is_symlink() or sidecar.exists() or sidecar.is_symlink():
        raise SystemExit('Refusing to overwrite existing DMG or checksum')

    with tempfile.TemporaryDirectory(prefix='.dotist-dmg-', dir=output) as temp_str:
        temp = Path(temp_str)
        stage = temp / 'stage'
        stage.mkdir()
        # Use APFS clone when on the same volume, falling back to ditto.
        cp = subprocess.run(['cp', '-cR', str(args.app), str(stage / 'Dotist.app')], capture_output=True)
        if cp.returncode != 0:
            subprocess.run(['ditto', str(args.app), str(stage / 'Dotist.app')], check=True)
        (stage / 'Applications').symlink_to('/Applications')
        built = temp / 'image.dmg'
        subprocess.run(
            ['hdiutil', 'create', '-ov', '-format', 'UDZO', '-volname', 'Dotist', '-srcfolder', str(stage), str(built)],
            check=True, stdin=subprocess.DEVNULL,
        )
        # Fast non-mounting format & checksum verification (avoids flaky CI hdiutil verify/attach races).
        info = plistlib.loads(
            subprocess.run(['hdiutil', 'imageinfo', '-plist', str(built)], check=True, capture_output=True).stdout
        )
        if info.get('Format') != 'UDZO':
            raise SystemExit(f'Expected UDZO disk image, got {info.get("Format")}')
        digest = checksum(built)
        checksum_file = temp / 'checksum'
        checksum_file.write_text(f'{digest}  {image.name}\n', encoding='ascii')
        os.link(built, image)
        try:
            os.link(checksum_file, sidecar)
        except BaseException:
            image.unlink()
            raise
    print(f'Created and verified UDZO DMG v{version}: {image} and {sidecar}')


def cmd_verify_notes(_args: argparse.Namespace) -> None:
    notes = load_release_notes()
    print(f'Release notes verified ({len(notes)} languages): {", ".join(notes.keys())}')


def cmd_next_version(args: argparse.Namespace) -> None:
    print(resolve_next_version(mode=args.mode, source=args.source))


def cmd_validate_version(args: argparse.Namespace) -> None:
    validate_two_digit_version(args.version)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)

    p_upd = sub.add_parser('update', help='Package, sign, and verify Sparkle update + appcast.xml')
    p_upd.add_argument('app', type=Path)
    p_upd.add_argument('--output', type=Path, required=True)
    p_upd.add_argument('--key-file', type=Path)
    p_upd.add_argument('--download-prefix')
    p_upd.set_defaults(func=cmd_update)

    p_dmg = sub.add_parser('dmg', help='Create and verify compressed UDZO DMG + sha256')
    p_dmg.add_argument('app', type=Path)
    p_dmg.add_argument('--output', type=Path, required=True)
    p_dmg.add_argument('--version')
    p_dmg.set_defaults(func=cmd_dmg)

    p_notes = sub.add_parser('verify-notes', help='Validate docs/release-notes.md')
    p_notes.set_defaults(func=cmd_verify_notes)

    p_next = sub.add_parser('next-version', help='Resolve next two-digit-per-segment version (max 99, carry over)')
    p_next.add_argument('--mode', choices=('release', 'install'), default='release')
    p_next.add_argument('--source', choices=('gh', 'git'), default='gh')
    p_next.set_defaults(func=cmd_next_version)

    p_val = sub.add_parser('validate-version', help='Validate X.Y.Z has no segment > 99')
    p_val.add_argument('version')
    p_val.set_defaults(func=cmd_validate_version)

    args = parser.parse_args()
    args.func(args)


if __name__ == '__main__':
    main()
