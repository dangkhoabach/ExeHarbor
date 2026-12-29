# ExeHarbor

![The VLC installer dropped onto ExeHarbor, run through its setup, and VLC in the library](docs/screenshots/open-and-run.webp)

Windows programs on your Mac, as Mac apps. A native macOS app (Swift, SwiftUI) for Apple silicon
that installs and runs Windows programs with an engine built for arm64: Wine with FEX, no
Rosetta.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/programs-dark.png"><img src="docs/screenshots/programs-light.png" alt="The library: two programs running in the harbor at the top, with Show and Quit, and the other programs as cards below"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/program-dark.png"><img src="docs/screenshots/program-light.png" alt="A program's page: a large Run button, four graphics choices, a chart of how long the latest starts took, and its settings"></picture>

## What it does

- **Open a Windows file and it runs.** Double-click a `.exe`, `.msi` or `.lnk`, drop it on the
  window or the Dock icon, or choose File › Open Windows Program…. Before the first run a card
  says what the file is (program or installer, the CPU it was built for, the graphics it uses)
  and anything known to stop it. Opening the `.exe` of a program that already runs brings its window
  forward; a second copy starts from **Open Another Copy** in the program's menu.
- **A harbor for what runs.** Running programs are moored at the top of the library, each with its
  icon, how long it has run, Show and Quit, and a game's measured frame rate when it has the
  Performance Overlay on. Below them every program is a card with its own icon and a run button.
- **Each program is a Mac app.** ExeHarbor makes a small app for every program in
  `~/Applications/ExeHarbor`, with the program's own name and icon, so it shows in the Dock,
  ⌘Tab, Spotlight and Launchpad like any other app.
- **Steam's games are programs too.** Each game Steam has installed, in any of its library
  folders, shows in Programs and in `~/Applications/ExeHarbor` with its own name and icon, and
  leaves when Steam uninstalls it. It starts through Steam, which opens first when it is not
  running. A game's page has its own frame rate limit and Performance Overlay, which reach the game
  through Steam's rules file also when Steam already runs.
- **Installers get an environment of their own.** An installer runs in a fresh Windows
  environment and what it puts in the Start menu becomes your programs. The Windows desktop stays
  inside the environment, so installers never drop shortcuts on your Mac's Desktop. A new
  environment takes under a second and almost no disk: it is a copy-on-write clone of a template.
  The template has what Windows has out of the box and the engine lacks: Microsoft's Visual C++
  runtime (x64 and x86), .NET Framework as Wine Mono with its assemblies where Windows keeps them,
  COM type libraries that Python's comtypes and pywinauto can load, and a font in the fonts folder
  for programs that read font files themselves, such as GIMP. Environments made before get them
  the next time ExeHarbor opens.
- **Bottles from Whisky come along.** File › Import from Whisky… makes an environment out of a
  bottle: see [Coming from Whisky](#coming-from-whisky).
- **What a program needs, before it fails.** A .NET Framework program gets Wine Mono, a .NET
  program the .NET Desktop Runtime, and a program built on MFC the Visual C++ Redistributable,
  installed into its environment before its first run.
- **Settings that come from measurements.** A program's page has the graphics choices in plain words
  and a chart of how long its latest starts took. ⌘ works as Ctrl, the hardware x86 memory ordering of
  Apple silicon, msync, an environment kept up for a minute after its last program so the next
  start is about twice as fast. Each program can override the Direct3D implementation, msync and the
  cores it sees; each environment can draw at Retina resolution for programs
  that handle high DPI (off by default: programs that don't would come out at half size). A
  program's compiled shaders are kept for faster first frames, and its page shows their size
  and clears them. A program that draws with Direct3D or Vulkan, also through a DLL next to it as
  game engines do, is marked as a game, so macOS turns on Game Mode when it runs full screen.
- **Works around what the engine does differently from Windows, by class of program.**
  Electron and other Chromium apps (Obsidian, Discord, Bitwarden) run without Chromium's sandbox,
  and on macOS 26 get their GPU work in their own process, so their window is not left empty;
  installers built with electron-builder no longer give up on the engine's PowerShell stub; .NET 5
  and later read text through Windows' NLS; a program that loads Direct3D 12 by name and can also
  draw with Direct3D 11 or Vulkan (Godot) is kept off Direct3D 12. An installer made for x64
  Windows only gets a pointer to the program's ARM64 build.
  Each of these was checked on the program that showed it, against CrossOver 26.3 on the same Mac.
  An Unreal Engine game, Steam's too, starts with Direct3D 11: its Direct3D 12 renderer shows a
  black window on the engine (checked on Lyra, Unreal Engine 5.2). A program's page can still pick
  Direct3D 11 or 12, and a game that puts a renderer flag of its own on its command line keeps it:
  Unreal stops when it is given two.
  A packed 32-bit game in which the engine's Direct3D 9 fails to start is run once more with wined3d
  for the files it failed in; the program's page lists them and can undo it.
  On macOS 26, a program whose code writes into the pages it runs from (a section of writable code
  in the program or a DLL next to it) gets the engine's translator checking its code before every
  block: by default that engine's translator loses track of such code. Checked on a racing game
  whose patch DLL works that way: it crashed while loading and when a race started, and then
  raced at 71 to 87 fps with its limit at 90. The engine for macOS 27 keeps track of such code by
  itself, so ExeHarbor sets nothing there.
- **Game controllers.** The engine reads controllers through SDL in a background process, and
  SDL now passes their input on there. A DualShock 4 or DualSense comes through as an Xbox
  controller, so every game that reads XInput sees it (checked with a DualShock 4 over Bluetooth:
  every button, both sticks and both triggers); an environment can give it back as a PlayStation
  controller, for Steam Input and games with PlayStation support of their own.
- **Says why something fails.** A run with diagnostics explains the log in plain words (a missing
  DLL, .NET Framework needed, a crash) and installs the fix when there is one: Wine Mono, Wine
  Gecko, the Visual C++ Redistributable or the .NET Desktop Runtime, from their publishers.
- **Measures itself.** A Performance page runs 7-Zip's benchmark as the Mac build, as a Windows
  ARM64 program and as a Windows x64 program, and keeps how long each program takes to show its
  first window.
- **Backs up a game's saves.** After a run ExeHarbor looks which folders of the Windows profile the
  game wrote to, and lists them on the game's page. It copies them when you ask, or after every run
  once you turn that on for the game, into plain folders in `~/ExeHarbor Backups` or a folder you
  choose. Before a backup is put back, the saves of that moment go into a backup of their own.
- **Extensions, off until you add them.** The first is the Performance Overlay: while a game
  that has it on is in front (every Steam game when Steam has it), one panel in a corner shows its
  frame rate and the processor, graphics, memory, chip temperature and fans, read on the Mac
  without administrator rights. The frame rate is the game's own: Apple's Metal HUD, made
  invisible, writes each frame's time to the program's log, where ExeHarbor reads it. The corner,
  a row or column layout and the opacity are set on the Extensions page, with a preview.
  Each run's frame rate is kept on the game's page, with its average, 1% low and a chart, and two
  runs can be compared or saved as CSV.
  The second is the Mod Manager: it puts a mod (zip, 7z, rar or a folder) into the game's folder,
  sets aside every file it replaces, and takes all of it out again. It knows files a game reads by
  itself and mod loaders (BepInEx, MelonLoader, UE4SS, REFramework, ASI loaders), refuses a loader
  built for the other architecture, and says whether the loader was loaded.
  Extensions come inside the app and its updates: code downloaded on its own could not be
  notarized without a Developer ID.
- **English and Vietnamese,** light, dark or system appearance, a menu bar panel with what runs
  and what you ran last, Sparkle updates.

## Coming from Whisky

Whisky is no longer maintained, and its Wine needs Rosetta, which Apple makes available through
macOS 27. ExeHarbor runs Windows programs on Apple silicon without Rosetta, and can bring over what
you have in Whisky: choose File › Import from Whisky…, or the button on the Environments page.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/import-dark.png"><img src="docs/screenshots/import-light.png" alt="What comes over from a bottle: its programs with a checkbox each, one marked because of its anti-cheat, and tabs for what needs attention and what stays behind"></picture>

- **You see the list first.** For each bottle ExeHarbor shows what comes over, what stays behind and
  what needs your attention, before it copies anything. Copy Report puts all of it on the
  clipboard, with every path.
- **What comes over:** the programs with their arguments, their saves and settings, fonts you added,
  and Steam with its games. A Steam library on another drive is used where it is, if you want it.
- **What stays behind:** Whisky's own Windows, DXVK and the other switches of a bottle, environment
  variables, and what installers put into the folders of Windows or registered there. A program that
  needs those asks for its installer again, which runs in the new environment.
- **The bottle is only read.** It is copied, never moved or changed, and keeps working in Whisky. On
  the same disk the copy shares its files with the bottle until one side changes them: copying a
  bottle of 50 GB in 200,000 files takes a few seconds and 0.2 GB. If the import is cancelled or
  fails, nothing of it is left.

Not everything that ran in Whisky runs here: a game with kernel-level anti-cheat does not, and some
Direct3D 12 games do not start yet. ExeHarbor is not affiliated with the Whisky project.

## How it works

ExeHarbor does not translate anything itself. It downloads, checks and drives the
[Mach9](https://github.com/athei/mach9) engine: Wine built for arm64, with
[FEX](https://github.com/FEX-Emu/FEX) translating x86 and x64 code, DXMT for Direct3D 10 and 11,
vkd3d-proton or Mullion for Direct3D 12 and mtld3d for Direct3D 9, all on Metal. x64 programs run as
ARM64EC: Wine and the graphics stack run natively and only the program's own code is translated.

A Mac gets the newest engine release its macOS runs: 0.9.1 (Wine 12.0-rc3) on macOS 27, and
0.4.0 (Wine 11.21), the last one for macOS 26, there. When a version of ExeHarbor moves to a
newer engine, it asks for that download once, replaces the earlier engine and brings each
environment up to the new one before a program runs in it; programs and environments are kept.

Wine on arm64 needs Apple's cross-architecture entitlement, which only a signed, provisioned app
bundle can carry. The engine ships that bundle signed and notarized; ExeHarbor downloads it on first
launch (about 185 MB on macOS 27, 130 MB on macOS 26; an interrupted download continues where it
stopped), checks its SHA-256 and that it is signed by the engine's Developer ID team, and never
modifies it. A program shortcut runs the engine's loader through a link inside the shortcut, which
is how the Dock shows the program's own name and icon.

## How fast

Measured on a MacBook Pro M3 Pro with macOS 27.3 and engine 0.4.0, against CrossOver 26.3 (Wine
x86_64 under Rosetta 2) on the same Mac:

| Benchmark | Windows x64 | Windows x86 | Windows ARM64 |
|---|---|---|---|
| 7-Zip, multi-thread, of the Mac build | 84% (CrossOver: 84%) | 64% (CrossOver: 57%) | 94% |
| 7-Zip, single-thread, of the Mac build | 83% (CrossOver: 84%) | 63% (CrossOver: 59%) | 93% |
| CPython, of the Mac build | 42% (CrossOver: 44%) | 31% (CrossOver: 28%) | 79% |

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/performance-dark.png"><img src="docs/screenshots/performance-light.png" alt="The Performance page: 7-Zip's benchmark as the Mac build, a Windows ARM64 program and a Windows x64 program"></picture>

A program with a Windows ARM64 build runs almost at native speed: prefer it when there is one.
Small programs show their window in about 1 s when their environment is up (2 s cold).

Graphics, 1920×1080 in a window, built-in display:

| Benchmark | ExeHarbor | CrossOver 26.3 | Mac build |
|---|---|---|---|
| Unigine Heaven 4.0, Direct3D 11 (32-bit) | 58.5 fps | 25.7 fps | none |
| Unigine Heaven 4.0, Direct3D 9 (32-bit) | 91.2 fps | 36.0 fps | none |
| GravityMark 1.89, Direct3D 11 | 60.7 fps | stops while loading | 76.6 fps (Metal) |
| GravityMark 1.89, Direct3D 12 | does not start | 75.1 fps | 76.6 fps (Metal) |

GravityMark at 1600×900 in a window, against the Mac build on Metal (82.6 fps): Direct3D 11
66.6 fps (81%), Vulkan 6.0 fps (7%), OpenGL does not start. msync made no difference in Heaven
(67.5 fps on, 67.4 off, two runs each); Retina mode cost 3% at the same window size.

## What does not work

- **Kernel-level anti-cheat** (Easy Anti-Cheat, BattlEye, Vanguard, ApexProtect and the like) and
  anything else that needs a Windows driver: the game does not start, or removes you from online
  matches. ExeHarbor says so before the first run.
- **WebView2 apps** (Yaak, and apps built with Tauri) open an empty window on macOS 26: WebView2
  draws in a program of its own, which the switches that fix Electron do not reach. On macOS 27 the
  engine has a fix since 0.9.0, and Yaak opens and draws. On macOS 26, Electron apps that
  refuse unknown command-line switches (Joplin) say so at start instead of opening.
- **Programs that need a DLL the engine lacks.** On macOS 26 that includes `WinSCard.dll` (smart
  cards, which KeePassXC loads at start); the engine for macOS 27 has it.
- **Some Direct3D 12 programs** do not start, or flicker: Direct3D 12 is the weakest part of the
  engine today. On macOS 27 the engine has a second driver for it,
  [Mullion](https://github.com/dttdrv/mullion): GTA V Enhanced gets it by itself, and another game
  that flickers, freezes or uses a lot of memory can try it on its page, under **Direct3D 12 driver**.
- **Vulkan is slow and OpenGL may not start.** Vulkan runs on the Mac's GPU through the engine's
  KosmicKrisp driver, at a fraction of the speed of Direct3D 11; pick a program's Direct3D renderer
  when it offers one.
- The windows are Windows windows: their buttons, menus and dialogs look like Windows.
- **A window from a process the program starts itself shows "wine" in the Dock,** not the
  program's name: the engine names those processes after its own loader. Inno Setup installers
  open their window that way, as do programs an installer opens on its last page.
- **Mods that replace the graphics** (ReShade, DXVK and other `d3d11.dll` or `dxgi.dll` files), mods
  with an installer of their own (FOMOD) and plug-ins that need a set order (`.esp`, `.esm`): the Mod
  Manager says so and leaves the game as it is.
- **Saves a game keeps in the Windows registry** are not in its backups. The frame rate is measured
  only for what is drawn with Metal, which leaves out OpenGL.
- A program runs with your user's rights. Wine is not a sandbox: run only what you trust.
- When a program opens your Documents or Downloads, macOS asks for permission in that program's
  name, as for any Mac app. ExeHarbor itself reads there only what you point it at: a folder you
  add for a game's saves, or the folder of a game you put mods into.
  So a program kept there is not checked for writable code: move it into its environment's
  drive C: first.

Known programs and what they need are in
[`compat-rules.json`](ExeHarborApp/Resources/compat-rules.json); corrections and new entries are
welcome, each with the engine, macOS version and date it was checked on.

## Requirements

- A Mac with Apple silicon.
- macOS 26.4 or later. macOS 27 gets the engine's current release; macOS 26 stays on the last
  one that runs there, without the fixes made since. Tested on macOS 27.3.

## Privacy

No account, no telemetry, no analytics. ExeHarbor reads Whisky's folder only after you press the
button that looks for bottles, and nothing of it leaves the Mac. ExeHarbor connects only to
download the engine (from GitHub), the components you ask for (from WineHQ and Microsoft), 7-Zip
for the benchmark (from GitHub), and to check for its own updates at `updates.dangkhoabach.vn`.

## Building

Xcode 27 and macOS 26.4 or later.

```bash
cp Local.xcconfig.example Local.xcconfig
(cd ExeHarborCore && swift test)
xcodebuild -project ExeHarbor.xcodeproj -scheme ExeHarborApp -configuration Debug build
```

`ExeHarborCore` is a Swift package with everything that is not UI: reading PE files and Windows
shortcuts, the engine download and checks, environments, launch plans, the compatibility rules
and the library database (GRDB). `ExeHarborApp` is the app. `Launcher/launcher.c` is the
executable of every program shortcut, built into the app's resources.

Releases: [docs/release.md](docs/release.md).

## Licence

MIT, see [LICENSE](LICENSE). The engine and the components ExeHarbor downloads keep their own
licences: see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
