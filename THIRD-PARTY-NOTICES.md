# Third-party software

## Bundled in the app

| Component | Version | Licence |
|---|---|---|
| [GRDB.swift](https://github.com/groue/GRDB.swift) | 7.12.0 | MIT |
| [Sparkle](https://sparkle-project.org) | 2.10.0 | MIT-style (see its licence) |

Their full licence texts ship in the app as `ThirdPartyNotices.txt`.

## Downloaded at run time, never bundled

ExeHarbor downloads these from their publishers when they are first needed and keeps them in
`~/Library/Application Support/ExeHarbor`. None of them is in this repository or in the app.

| Component | From | Licence |
|---|---|---|
| Mach9 engine, 0.9.0 on macOS 27 (Wine 12.0-rc3) and 0.4.0 on macOS 26 (Wine 11.21): Wine, FEX, DXMT, vkd3d-proton, Mullion, mtld3d, Mesa (KosmicKrisp, Zink), GStreamer | [github.com/athei/mach9](https://github.com/athei/mach9) | Zlib for Mach9's own code; Wine, DXMT, vkd3d-proton, Mullion and GStreamer under the GNU LGPL; FEX and Mesa under MIT. Mach9 lists the source of each GNU-licensed part (licences of [0.9.0](https://github.com/athei/mach9/blob/v0.9.0/docs/internals.md#licences) and of [0.4.0](https://github.com/athei/mach9/blob/v0.4.0/docs/internals.md#licences)). |
| Wine Mono 11.3.0 | [dl.winehq.org](https://dl.winehq.org/wine/wine-mono/) | MIT and others (see the package) |
| Wine Gecko 2.47.4 | [dl.winehq.org](https://dl.winehq.org/wine/wine-gecko/) | MPL 2.0 |
| Microsoft Visual C++ Redistributable | Microsoft | Microsoft software licence |
| .NET Desktop Runtime 8, 9, 10 | Microsoft | MIT (runtime) and Microsoft licence terms |
| 7-Zip 26.06 (benchmark only) | [github.com/ip7z/7zip](https://github.com/ip7z/7zip) | GNU LGPL with unRAR restriction |

The engine and Wine Mono, Wine Gecko and 7-Zip are checked against pinned SHA-256 values; the
Microsoft packages, which Microsoft replaces behind the same links with each update, are checked
by the server they come from and the publisher named in the file.
