# RustCraft for Windows

This is a native Horizon 26.4 client with shared RustCraft engine optimizations.
Use x64 for Intel and AMD PCs or ARM64 for Windows on Arm. The client uses
Horizon’s desktop graphics backend selection, audio output and keyboard,
mouse and controller support. It needs a GPU and driver supported by Horizon.

## Play on Windows

1. From the [latest release](https://github.com/Kebinnnnn1/RustCraft-IOS/releases/latest),
   download **RustCraft-x64.exe** for Intel or AMD, or **RustCraft-arm64.exe**
   for Windows on Arm. One file contains the launcher, Horizon client, WebAssembly
   support, preparation tools and license notices.
2. If upgrading a Build 27 folder, close the game and put the new executable
   beside `horizon-client.exe` and `horizon-prepare.exe`. Leave those files and the
   rest of the folder in place so RustCraft continues to use that folder for saves,
   packs, options and prepared resources.
3. Double-click the downloaded executable. New installations keep game data under
   `%LOCALAPPDATA%\RustCraft\Game`. Use **Open folder** in Play to find it.
   RustCraft unpacks and verifies its own files in `.rustcraft/runtime-<arch>`
   inside the game folder. Windows may prompt you to install the
   [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/).
   If **Play game** appears, skip preparation.
4. Preparation needs JDK 25. RustCraft checks `JAVA_HOME` and `PATH` for an
   existing JDK. If needed, leave **Download Microsoft OpenJDK 25** checked
   during preparation, or choose **Download JDK 25** under **Game files**.
   The launcher downloads about 220 MB directly from Microsoft and verifies
   the archive's SHA-256 before extracting it. Allow 650 MB of free space
   for Java setup. The private copy stays under `.rustcraft` and is used by
   the preparation process without changing system settings or requiring a restart.
   Use **Reinstall** to replace a damaged copy. Cancelling a Java download
   discards the partial archive.
5. Minecraft Java Edition owners can choose either source.
   - **Download & prepare** fetches the pinned 26.4 client and server, Windows
     libraries, language files, sound effects and other required assets from
     Mojang's Piston service and official file hosts. Allow about 380 MB for a
     fresh download plus disk space for the prepared resources. Clear **Include
     sound effects** for a smaller download. **Verify & repair** remembers
     this choice and lets you change it later. Existing verified downloads
     stay cached. Music and records require a local installation. If a local
     installation is detected, use **Download files** in the Mojang Piston row.
   - **Prepare game** uses an existing installation, including music and records.
     Use **Choose folder** if your 26.4 installation is outside %APPDATA%\.minecraft.
     If Horizon is already prepared, use **Use local files** to switch sources.
6. Click **Play game**. Quit the game before editing files. The launcher stays
   available after play. If you close it mid-game, it finishes restoring any temporary
   settings after Horizon exits.

### Resuming and repairing

Cancel setup at any point and start it again to reuse verified files. RustCraft
checks the Mojang metadata against pinned hashes and checks each downloaded
file before caching it under `.rustcraft`. **Verify & repair** rebuilds prepared
resources from the cache and downloads missing or damaged files. The old set
stays in place until preparation succeeds. Check `.rustcraft/prepare.log` if
Horizon preparation fails. Minecraft files are never bundled in the executable.

## Manage your game

- **Library** imports multiple files or a folder. Enable trusted Horizon mods
  (.hmod), resource packs or a shader in the list. Native mods require a custom build.
  Data packs install into the selected save's datapacks folder. Horizon controls
  activation inside that world. Archive removes content from the active folder.
- **Downloads** searches Modrinth for Minecraft 26.4 resource packs. Click a
  thumbnail or title to read the full description. Only Modrinth-hosted images
  are loaded. Choose **Download** and confirm the download. RustCraft checks the stable release ZIP against
  its size and SHA-512, then validates the archive before adding it to **Library →
  Resource packs**. Enable it there. Some packs require Java-only features
  that Horizon does not implement. Java mods are excluded.
- **Play → Workspace → Minimize to tray** is off by default. Turn it on to hide
  the launcher when Horizon starts. Click the RustCraft tray icon or open the
  launcher again for the same game folder to restore the running window.
  While the game runs, minimizing or closing that window returns it to the
  tray. The launcher reappears when the game exits.
- **Play → Workspace → RustCraft Suite microphone** grants microphone access
  to the enabled RustCraft Suite package. This is optional and off by default.
  Only grant access to a trusted package. If you change the package, turn
  the switch off and on again to grant access to the new copy. The voice
  feature also requires a compatible server and in-game voice settings.
  Windows must allow microphone access for desktop applications. The game
  uses the default input device and sends speech through the server.
  Anyone operating that server could hear or record it.
- **Worlds** lists saves with level.dat. Import a folder, launch a save directly,
  create a backup or archive a world. To restore, open Archive and import the
  saved folder under its timestamp. Existing saves are never merged.
- **Servers** reads and edits the game's servers.dat. Add, edit, remove or join
  a server. This version does not supply a Microsoft session for online-mode servers.
- **Performance** is off by default. Opt in to temporarily change FPS, VSync,
  render distance, simulation distance, 3D scale and dynamic resolution. Other
  settings remain under Horizon's control. Disabling profiles leaves them alone.
- **Updates → Check for updates → Update & restart** installs a newer release
  in place. Close the game first. RustCraft checks the GitHub asset size,
  SHA-256, Windows architecture and bundled game files before replacing the
  launcher. The launcher folder must be writable. Cancelling the download
  leaves your EXE intact. If starting the new EXE fails, RustCraft attempts
  to restore the previous one. Your worlds, packs and settings stay in place.
  Older launchers that only open GitHub need one manual upgrade to this build.

Check .rustcraft/prepare.log or .rustcraft/last-launch.log for errors. Keep
the .rustcraft directory when updating, including any pending settings recovery.

## Build from source

Every push to `main` builds both Windows architectures. Once both jobs succeed,
the workflow publishes the two standalone EXEs together in a GitHub Release
tagged `windows-<run number>` at the exact commit that was built. A failed
build leaves the previous release available. Re-run the failed jobs to retry.

For an artifact-only test, select **Actions → RustCraft Windows client →
Run workflow** and choose x64, arm64 or both. Manual runs never publish.

Each Windows job builds the client and preparer from source, compiles the
launcher, checks the PE architecture and runs the executable's `--verify-bundle`
self-test in a temporary folder. The upload step uses `archive: false` to deliver
one directly downloadable executable for each selected architecture.

For a local build, install Git, Go 1.26 or later, Python 3.11 or later, Visual Studio C++ Build
Tools with the Windows SDK and Rustup for the native MSVC host. From a short
checkout path, run these PowerShell commands.

```powershell
rustup toolchain install stable --profile minimal --component rust-src --target wasm32-unknown-unknown
rustup default stable
python windows/build.py
```

The launcher embeds Arvo Bold and Poppins Regular, SemiBold and Bold for offline use. Transitions respect the Windows animation setting. Their SIL Open Font License files ship in `Launcher-Licenses`. The window and Explorer icons use the same rounded cube from `launcher/logo.svg`, exported as `launcher/RustCraft.ico` at ten sizes.

The output is `local-build/RustCraft-x64.exe` or
`local-build/RustCraft-arm64.exe`. Use `--prepare-only` to stage the pinned
source without compiling. Use `--archive PATH` to provide the matching source zip.
The script verifies the source SHA-256 and applies only the selected engine files
from the shared patch. It keeps the upstream desktop Cargo workspace and lockfile.

## Performance and validation

- Enable Dynamic Resolution in Horizon to adapt the world between 70% and
  100% at the native setting. A lower setting selects the floor. Above 100%
  remains fixed. Leave the toggle off for fixed resolution.
- Mesh submission scales with Horizon's worker count. The efficient limiter,
  HUD upload cache, arena reuse, shader clear planning, entity visibility and
  save scheduling share the mobile engine changes. Desktop settings control
  frame limits. Windows does not use mobile thermal tiers, iOS memory caps,
  UIKit controls or Metal.
- Check frame time, actual world size, terrain fill, audio, UI updates and
  shader reloads on each GPU and driver. Test with and without GPU timestamps,
  at 60 Hz and higher refresh rates, and on battery and AC when available.
  The architecture check verifies the executable format only.
