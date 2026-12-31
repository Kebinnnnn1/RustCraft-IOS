# RustCraft for Windows

This is a native Horizon 26.4 client with shared RustCraft engine optimizations.
Use x64 for Intel and AMD PCs or ARM64 for Windows on Arm. The client uses
Horizon’s desktop graphics backend selection, audio output and keyboard,
mouse and controller support. It needs a GPU and driver supported by Horizon.

## Build

Run **Actions → RustCraft Windows client → Run workflow** and select x64,
arm64 or both. The workflow runs manually, separately from the iPhone build.
Download the matching artifact and extract it before launching.

For a local build, install Git, Python 3.11 or later, Visual Studio C++ Build
Tools with the Windows SDK and Rustup for the native MSVC host. From a short
checkout path, run these PowerShell commands.

```powershell
rustup toolchain install stable --profile minimal --component rust-src --target wasm32-unknown-unknown
rustup default stable
python windows/build.py
```

The output is under `local-build/RustCraft-Windows-x86_64` or
`local-build/RustCraft-Windows-aarch64`. Use `--prepare-only` to stage the pinned
source without compiling. Use `--archive PATH` to provide the matching source zip.
The script verifies the source SHA-256 and applies only the selected engine files
from the shared patch. It keeps the upstream desktop Cargo workspace and lockfile.

## Play

Use a separate, writable folder. With JDK 25 and your own Minecraft Java
26.4 installation and matching server jar, run the following from the extracted
folder. Adjust the paths if needed. No game assets are bundled.

```powershell
.\horizon-prepare.exe --prepare --minecraft-dir "$env:APPDATA\.minecraft" --server-jar "$env:USERPROFILE\Downloads\server.jar"
.\horizon-prepare.exe sounds --minecraft-dir "$env:APPDATA\.minecraft"
.\horizon-client.exe --resources "$PWD\.local\horizon-client\26.4"
```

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
