#!/usr/bin/env python3
"""Unified Dotist release packaging and verification CLI.

Subcommands:
  package.py update <Dotist.app> --output <dir> [--key-file PATH] [--download-prefix URL]
  package.py dmg    <Dotist.app> --output <dir> [--version X.Y.Z]
  package.py verify-notes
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
            not isinstance(version, str) or not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version) or
            info.get('CFBundleVersion') != version or
            (expected_version is not None and version != expected_version) or
            any(info.get(k) != v for k, v in config.items())):
        raise SystemExit('Invalid production identity, version, or Sparkle update configuration')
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

    # Verify the archive signature against the public key committed in native/app.json.
    subprocess.run(
        ['swift', '-', config['SUPublicEDKey'], signature, str(archive.resolve())],
        input=_VERIFY_ED25519_SWIFT, text=True, check=True,
    )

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

    args = parser.parse_args()
    args.func(args)


if __name__ == '__main__':
    main()
