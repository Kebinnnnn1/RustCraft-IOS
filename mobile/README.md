# RustCraft ARM64 iOS port

The PC reference is Horizon 26.4 at [9d0612e](https://github.com/horizon-rust/horizon/commit/9d0612e713645c0a356d58549328d73188e1ace4). The bridge checks protocol 778 and world data version 5136 at compile time. The source manifest must also match the launcher bundle. These checks do not prove multiplayer or mod interoperability.

## Port target

The game is the existing Horizon client in `local-build/ios-source`. The combined library includes the game entry point, winit application handler and wgpu Metal backend. Its SwiftUI host still needs an Apple SDK build and device validation.

## Local build

From the repository root, install the Rust device target with `rustup target add aarch64-apple-ios`. Python 3, Git and stable Rust are required. Use `--offline` to restrict Cargo to cached dependencies. The script reuses the development PC's existing Cargo cache when available.

On Windows install the project-local compiler once with `python -m pip install --target local-build/zig-tools ziglang==0.14.1`. The full client builds use Zig's Clang, Darwin C headers and archiver for ARM64 iOS 17. The script supplies the device target explicitly and disables cc-rs automatic SDK discovery for these Cargo processes. This covers the native dependencies of the pinned Rust build. The SwiftUI application, Apple frameworks, final linking and device tests still require an Apple toolchain and iOS SDK.

- `python mobile/port.py` requests a static archive of Horizon's actual `horizon-game` crate for ARM64 iOS with default features disabled. There is no fallback. A compiled Rust archive alone cannot launch the app.
- `python mobile/port.py --check-game` checks the same game library without generating the archive.
- `python mobile/port.py --check-platform` checks the input and graphics support crates only.
- `python mobile/port.py --bridge` builds the launcher interface used by [RustCraft.xcodeproj](ios/RustCraft.xcodeproj). This has no gameplay entry point.
- `python mobile/port.py --with-client` requests a single archive containing both the launcher interface and Horizon. Both bridge modes write the same Xcode library path. The most recent successful build determines what the app links.
- `python mobile/port.py --test-region PATH` runs host tests against a nonempty 26.4 PC region file.

The script verifies the source archive digest on extraction, applies `ios-engine.patch` in the separate iOS tree and checks the PC resource pins. The Windows installation and saves stay separate.

## Running the combined client

1. Build with `python mobile/port.py --with-client --offline` once dependencies are cached. The debug archive contains the Rust client with audio, desktop controllers and Horizon extras disabled. Link only the combined library in the iOS project.
2. On first launch, choose **Prepare resources** and select a copy of the prepared PC folder `%LOCALAPPDATA%\RustCraft\resources\26.4` in Files. The folder must contain `horizon-resources.json`, schema 7, Minecraft 26.4, data version 5136. The importer checks the manifest and key paths. Full asset loading happens in Horizon. Close and reopen the app after installation.
3. Setup supports portrait. Horizon opens in landscape and uses the full display for both Metal and touch coordinates. With resources present, Swift calls `rc_run_client` before UIKit startup. Horizon owns UIApplicationMain via winit. Its loading screen hands the same window and Metal surface to gameplay. When the game handler starts, it supplies the UIKit view to a transparent SwiftUI child controller. **Play** uncovers the running client. The launcher-only build has a separate UIKit entry and cannot run gameplay.
   The first title frame or game overlay clears the startup marker. Later launches start Horizon automatically. If startup was interrupted before that point, select **Start Horizon → Start on next launch** in recovery and reopen once.

4. Use **Worlds → Import world → Add to game** to copy a PC world into the private saves folder. In Horizon open Singleplayer. Removing an import leaves the playable copy intact.
5. Touch menus directly. During play the D-pad moves, the middle pad sneaks, and the action buttons jump and sprint. Drag to aim with Horizon’s crosshair, tap once to use or place and hold for 350 ms to attack or mine. The upper arrows change hotbar slots. Inventory and pause open the game’s own screens. **Controls** stays a separate diagnostic.

Settings calls `rc_validate_client`. With the client linked, it checks for `Application Support/RustCraft/resources/horizon-resources.json` and validates startup options with Horizon's parser. It does not verify every resource or start the game. The client accepts explicit app directories, player name and an optional server. There is no dedicated server option on this path.

## Phone performance

Open **Performance**, pick Saver, Balanced (default) or Quality, then tap **Apply changes**. World resolution scales independently of the interface. Dynamic resolution treats the selected percentage as its minimum. The frame rate is a cap, and the device may run slower. Texture memory is a block texture budget applied at the next resource load. The memory reading shows the extra memory iOS currently makes available to the app.

During setup, ZIP progress counts entries processed. Time spent on large entries varies. Folder installs and verification show the active stage and elapsed time instead.

## Verification and remaining risks

`cargo test --manifest-path mobile/Cargo.toml --locked --offline` exercises input transitions. `python mobile/tools/check_ui.py --client` checks the project, Swift syntax, archive exports and each ARM64 iOS object. These checks cannot validate Swift types, UIKit startup or GPU rendering. The combined path uses winit 0.30.13's single-window UIKit lifecycle. It starts Horizon before displaying the launcher overlay. Test cold launch duration, surface recreation, focus changes, memory limits and background saves on an iPhone. The iOS entry omits the desktop compiler subprocess and its large guest stack reservation. Wasm guest stack checks remain in place, and mod compatibility is unverified.

Validate the full client and PC interoperability on device before packaging. No IPA or GitHub Actions workflow is part of this step.
