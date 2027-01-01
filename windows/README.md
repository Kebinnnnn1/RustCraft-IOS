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
  tries the default recording device first and can fall back to other available
  inputs. In the updated Suite, press **Insert → Voice Chat** and click the
  microphone name to cycle through Windows recording inputs (including webcam
  microphones). The choice lasts for this game session. Select **Auto** to
  follow the default again. A disconnected manual selection stays unavailable
  until you switch it or reconnect it. The Suite asks again on each connection.
  Release and hold **V** after allowing access. Speech travels through the server.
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

## Host a dedicated server

1. Prepare Horizon on **Play**. Open **Servers → Host Server** beside **Add server**.
2. Enter a server name, port and player limit. Choose the game mode, difficulty,
   spawn protection and access level. The server name appears in the server list.
3. In **World & packs**, generate a world with an optional seed, terrain type,
   structures and hardcore settings, or copy a local save or another folder
   containing `level.dat`. Close the original world before copying it.
4. Import trusted files or folders. Data packs go in the copy’s `world/datapacks`.
   Horizon controls activation, including packs already in an imported world.
   The launcher enables Horizon mods on the side specified by each manifest.
   Other players must install matching shared mods themselves. Java mods do
   not run in Horizon.
5. Under **Performance**, choose **Efficiency**, **Balanced** or **Long view**.
   Lower simulation distance to reduce tick work and view distance to reduce
   chunk generation and network traffic. The saved chunk distance can extend
   the view into previously generated areas. Other controls adjust entity
   range, compression, per-player packet limits, idle timeout and pausing
   while empty. Parallel server ticks are optional and can affect mob
   behavior and spawn outcomes. Horizon runs natively without a JVM heap.
6. Review the settings and the Minecraft EULA. Create the server if you agree,
   then choose **Start**. Once it shows **Running**, use **Join** for local or
   unauthenticated play. Exit the game to return to the server controls.
   **Log** shows the latest output, including port conflicts and startup errors.
   **Stop** asks the engine to save and exit. Keep RustCraft open while hosting.

### Access and content

- **This PC only** is the default. It listens on `127.0.0.1` and accepts the
  local launcher without a Microsoft account session.
- **Network · verified accounts** listens on all interfaces and checks
  player accounts. Use a signed-in client to join. RustCraft does not provide
  Microsoft sign-in. For network play, share the appropriate private address
  and port with your players. RustCraft leaves firewall and router settings alone.
- **Network · no authentication** also listens on all interfaces. Anyone who
  can reach the port can impersonate another player. Only use this on a trusted,
  isolated network. Never forward an unauthenticated server to the internet.
- **Only on this PC** installs your personal packs and shader in the isolated
  player profile used by **Join**. Other players choose their own local files.
- RustCraft runs one server at a time. Stop it before editing settings,
  preparing resources or updating the launcher. The folder button opens
  `.rustcraft/servers/<id>`. Back up that entire folder while stopped.
  RustCraft rebuilds `server.properties` from the saved profile on each start.
  Create a new profile to change the initial world or imported content.
  The main game's saves, client options and packs stay separate.

### Whitelist

The whitelist is off by default, including for older launcher profiles without
a whitelist setting. Anyone who meets the server's network and account
requirements can join unless banned. This does not change the default
**This PC only** binding.

To restrict access, stop the server, choose **Edit → Server → Enable whitelist**
and save. Start the server and select **Whitelist** to add or remove a player
by name. Check **Log** for the server's response. You can also add players
before enabling enforcement. Horizon keeps its list in `whitelist.json` when
you turn the switch off. Operators can join without a list entry. For network
access, use verified accounts to prevent name impersonation.

### Offer a resource pack when players join

In **World & packs → Server resource pack**, choose how the server will
offer a pack. The game downloads and applies it on joining, according to
each player's server pack preferences. Leaving restores their usual packs.

- **No pack** leaves each player's packs alone.
- **Modrinth** lets you search for a pack and choose **Use pack**. Modrinth
  hosts the ZIP. RustCraft saves the download URL and checksum for a stable
  26.4 release. Change the selection to use a different version.
- **Direct link** is for an existing ZIP or one you host yourself. Upload the
  ZIP to a file host if needed, then paste its public HTTPS download link.
  Test the URL in a private browser window. The ZIP should download without
  login or another click. Players receive the URL, so keep credentials and
  private links out of it. The in-game download limit is 250 MiB.
  **Verify the file → Read from ZIP** calculates the optional SHA-1 on your
  PC. Choose the same ZIP you uploaded. RustCraft never uploads it.

Leave **Require this pack to join** off to let players decline. Turning it on
prevents players who decline from joining. Stop the server before changing
a saved profile. Select **No pack** and save to remove an existing offer.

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

## Voice troubleshooting

Install the same RustCraft Suite 1.3.2 package on the server and all clients.
Approve the new package in the launcher, then open **Ins → Voice Chat**.
Use **Test** and speak for a few seconds. The local meter sends no audio to
the server. Release your push-to-talk key after granting connection access,
then hold it again to speak. Other players need **Hear players** enabled and
must be in range. Never select a virtual input that mixes back game output.
On Windows, allow desktop apps to use your microphone in Windows Privacy
settings. Select the recording endpoint for your webcam, USB interface or
wireless headset with **Change**. Windows must expose an active recording
endpoint. If you disconnect a selected input, choose another one or Auto.
