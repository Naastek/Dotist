# Third-Party Notices

Dotist includes third-party software and font assets. The full license texts
are distributed with the native app in `Contents/Resources/Licenses/`.

## Adapted source code

### Tic

- Upstream: https://github.com/kasvith/tic
- License: MIT
- Copyright: Copyright (c) 2026 Kasun Vithanage
- Full license: `third_party/Tic-LICENSE.txt` in the source tree and
  `Tic-LICENSE.txt` in the app bundle

Dotist's local MCP proxy and service are adapted from Tic's MCP integration.

## Swift Package dependencies

| Component | License | Bundled license or notice |
| --- | --- | --- |
| GRDB.swift | MIT | `GRDB.swift-LICENSE` |
| Model Context Protocol Swift SDK | MIT and Apache-2.0 | `swift-sdk-LICENSE` |
| EventSource | MIT | `eventsource-LICENSE.md` |
| Swift Atomics | Apache-2.0 | `swift-atomics-LICENSE.txt` |
| Swift Collections | Apache-2.0 | `swift-collections-LICENSE.txt` |
| Swift Log | Apache-2.0 | `swift-log-LICENSE.txt`, `swift-log-NOTICE.txt` |
| SwiftNIO | Apache-2.0 | `swift-nio-LICENSE.txt`, `swift-nio-NOTICE.txt` |
| Swift System | Apache-2.0 | `swift-system-LICENSE.txt` |
| Sparkle | MIT and external component licenses | `Sparkle-LICENSE.txt` |

The bundled license files contain the complete copyright, permission, notice,
and warranty terms supplied by each upstream project.

## Fonts

The following default Latin sans-serif font is bundled with the native app under
the SIL Open Font License 1.1:

- Atkinson Hyperlegible Next (`AtkinsonHyperlegibleNext-OFL.txt` in `Contents/Resources/Licenses/`)

Optional open-source sans-serif fonts (`Plus Jakarta Sans`, `Figtree`,
`Source Sans 3`, `Public Sans`, `Work Sans`, `Rubik`, `Quicksand`, and
`Noto Sans SC / TC / JP`) can be downloaded on demand in `Settings → Appearance`
from the official Google Fonts GitHub repository. Each downloaded font verifies
its pinned SHA-256 checksum and stores its companion `<font-name>-OFL.txt`
license alongside the font file in the user's local Dotist `Fonts/` data
directory.

## Apple frameworks

The native app links to Apple system frameworks provided by macOS. Those
frameworks are governed by Apple's SDK and operating-system terms and are not
redistributed as part of this repository.

## Legacy source

The retired web, Rust, and Tauri clients have been removed. Historical design
previews and documentation remain; their former runtime dependencies are not
part of the current native build or release.
