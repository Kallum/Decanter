# Decanter

Run Windows games and apps on your Mac.

Decanter is a native macOS app built around [Wine](https://www.winehq.org). It keeps each Windows setup in its own **bottle**, installs Steam for you, and picks the right graphics translation for each game. Every game gets its own Mac app you can keep in the Dock. You don't need the Terminal.

## Features

- **Bottles.** Each bottle is a separate Windows environment with its own settings, programs and saves. Bottles can live on an external drive and show up when the drive is plugged in.
- **One-click Steam.** Decanter creates a Steam bottle, installs Steam and fixes its black login window. Your Steam games then appear as tiles.
- **Choice of graphics.** Each bottle can use one of these:

  | Option | Good for |
  | --- | --- |
  | **D3DMetal** (Apple, Game Porting Toolkit) | DirectX 11 and 12 games on Apple silicon. Best for newer games. |
  | **DXMT** | DirectX 10 and 11 on Metal. Worth trying when a DirectX 11 game misbehaves on D3DMetal. |
  | **DXVK** | DirectX 9 to 11 through Vulkan (MoltenVK). Also works on Intel Macs. |
  | **WineD3D** | OpenGL. The most compatible, and the slowest. |

- **A Mac app per game.** Drag a game's tile into Finder or the Dock to get a normal `.app`. Opening it starts the game, and starts Steam first if the game needs it.
- **Install Dependencies.** Installs Microsoft runtimes that games often need: Visual C++ 2010 to 2022, the DirectX June 2010 runtime (D3DX and D3DCompiler) and .NET Framework 4.8. Everything is downloaded from Microsoft and checked against a known checksum.
- **Per-bottle settings.**
  - Retina (full-resolution) mode
  - A frame-rate cap
  - The Windows version reported to programs
  - DLSS through Apple's MetalFX (D3DMetal and DXMT)
  - Wine's own tools: Wine Configuration, the Registry Editor, Game Controllers and Uninstall Programs
- **Run Command.** Run any Windows program, installer (`.exe` / `.msi`) or command in a bottle. You can add environment variables and Wine log channels, and save the command as a tile.
- **32-bit games on Apple silicon.** Ships a patched `wow64cpu.dll` so 32-bit games don't crash under Rosetta 2 (WineHQ bug 60494).
- **Activity log** for everything Decanter and Wine report, and **built-in updates** (Decanter ▸ Check for Updates…).

## Requirements

- macOS 14 Sonoma or later.
- Apple silicon (M1 or later) for D3DMetal and DXMT. Intel Macs can use DXVK or WineD3D.
- Rosetta 2 on Apple silicon. Decanter offers to install it.
- About 1 GB of space for Wine and the graphics engines, plus your games.

## Getting started

1. Drag **Decanter.app** into Applications and open it.

   Decanter isn't notarized, so the first time macOS refuses to open it. Go to **System Settings ▸ Privacy & Security**, click **Open Anyway** next to Decanter, then confirm. You only do this once.
2. Click **Install Wine**. It's about 190 MB.
3. Open **Install** in the sidebar and choose **Steam**. Decanter makes the bottle, installs Steam and sets up D3DMetal. D3DMetal's engine is downloaded once and is about 480 MB.
4. Sign in to Steam and install games. Click a game's tile to play, or drag it out to make an app.

For anything else, open **Install** and click **Choose Installer…** under *Install an unlisted application*, or drop an `.exe` or `.msi` there. The program goes into a new bottle or one you pick, and gets a tile.

### Tips

- A game's first start can stay black for a while. It's preparing shaders.
- If a game crashes at start, try **Install Dependencies** in its bottle, or a different graphics option.
- Everything Decanter downloads, and bottles you don't move elsewhere, are kept in `~/Library/Application Support/Decanter`. Logs are in `~/Library/Logs/Decanter`.

## What won't run

- Games with kernel-level anti-cheat, such as Riot Vanguard and some EasyAntiCheat or BattlEye titles. Decanter doesn't try to get around anti-cheat.
- Microsoft Store (UWP) apps and Xbox Game Pass titles.
- Launchers other than Steam don't have one-click setup yet. You can usually install them yourself with **Choose Installer…**.

## Building from source

You need Xcode or the Command Line Tools (Swift 5.10 or later).

```bash
git clone https://github.com/Kallum/decanter.git
cd decanter
./build.sh                 # universal app in dist/Decanter.app
ARCHS=arm64 ./build.sh     # Apple silicon only, quicker
```

`build.sh` options:

| Variable | Sets |
| --- | --- |
| `VERSION` | The version shown in Finder and used by the updater. |
| `UPDATE_URL` | The update feed the app checks. |
| `D3DMETAL_DIR` | A D3DMetal folder to bundle in the app. Use `none` to leave it out. |

To run the tests:

```bash
swift test                          # with Xcode
./Scripts/test-without-xcode.sh     # with only the Command Line Tools
```

### Project layout

| Path | What's there |
| --- | --- |
| `Sources/Decanter` | The app (SwiftUI). |
| `Sources/DecanterSpinner` | The small helper that shows a spinner while a game's app starts. |
| `Tests/DecanterTests` | Unit tests. |
| `WinePatches` | The Rosetta 2 fix for Wine's `wow64cpu.dll`, and the source of the Steam window fix. |
| `Scripts` | Builds those two DLLs, draws the icon, publishes updates, and runs the tests without Xcode. |
| `Resources` | The app icon, the prebuilt DLLs and the Read Me shipped with the app. |

## Credits

Decanter stands on these projects:

- [Wine](https://www.winehq.org) (LGPL), using [Gcenx's macOS builds](https://github.com/Gcenx/macOS_Wine_builds).
- CodeWeavers' CrossOver sources, for the Wine engine used with D3DMetal and for the Rosetta 2 `wow64cpu` fix.
- [DXMT](https://github.com/3Shain/dxmt), [DXVK-macOS](https://github.com/Gcenx/DXVK-macOS) and [MoltenVK](https://github.com/KhronosGroup/MoltenVK).
- Apple's D3DMetal, from the Game Porting Toolkit.

D3DMetal is Apple software under Apple's own licence. It isn't part of this repository. If you build Decanter with D3DMetal included, its licence goes with it: it may only be shared free of charge and used on Apple computers. Don't sell Decanter builds that include it.

Decanter isn't affiliated with Valve, Microsoft, Apple or CodeWeavers.

## License

[MIT](LICENSE)
