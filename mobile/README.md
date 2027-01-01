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

1. Build with `python mobile/port.py --with-client --offline` once dependencies are cached. The combined archive enables Horizon audio through Core Audio. Sound assets must be present in the imported resources. Desktop controllers and Horizon extras stay disabled. Link only the combined library in the iOS project.
2. On first launch, choose **Prepare resources** and select a ZIP or a copy of the prepared PC folder `%LOCALAPPDATA%\RustCraft\resources\26.4` in Files. The folder must contain `horizon-resources.json`, schema 7, Minecraft 26.4, data version 5136. The importer checks the manifest and key paths. Full asset loading happens in Horizon. Close and reopen the app after installation.
3. After setup, reopen once. The launcher supports portrait and landscape. Verified resources remain installed across launches. **Controls** opens the practice screen. **Start Game** switches to landscape before graphics setup. The loading indicator stays visible until the title or game appears. Later cold launches show the launcher again. Returning from an active session resumes the existing game.

4. Use **Worlds → Import world → Add to game** to copy a PC world into the private saves folder. In Horizon open Singleplayer. Removing an import leaves the playable copy intact.
5. Touch menus directly. Tap the center of the movement pad to toggle Sneak. It stays on as you move. Choose **Touch**, **Buttons** or **Hybrid** under **Controls** or **Settings → Controls & engine → Split controls**. All modes let you drag to aim. Touch taps attack entities or interact with blocks. Hold for 350 ms to use a timed item or mine. Aim the crosshair at an entity to reveal the hand button for interactions such as trading. Buttons uses the hammer to attack and the hand to use. Hybrid combines tap attacks and interactions with both action buttons. Hold the screen to mine and hold the hand button for sustained use. The selection persists across launches. In flight the down arrow under Jump descends. The top-center arrows change hotbar slots. Inventory and pause open the game’s own screens. **Controls** stays a separate diagnostic.

Settings calls `rc_validate_client`. With the client linked, it checks for `Application Support/RustCraft/resources/horizon-resources.json` and validates startup options with Horizon's parser. It does not verify every resource or start the game. The client accepts explicit app directories, player name and an optional server. There is no dedicated server option on this path.

## Phone performance

**Use RustCraft performance settings** starts off, including on upgrades. Horizon then loads and saves its own graphics preferences. Switching on applies the saved preset. Choose a different preset and tap **Apply changes** to change it. Default explicitly requests Horizon factory values. Switch off to restore the seven original fields for this session. While the switch is on, edits to those fields inside Horizon are temporary. Earlier builds may already have saved overrides. Texture budgets take effect on the next resource load.

| Preset | World scale | FPS cap | Chunks | Block textures |
| --- | --- | --- | --- | --- |
| Max Performance (Saver) | 60–100% | 30 | 5 | 64 MiB |
| Performance | 80–100% | 60 | 8 | 128 MiB |
| Default | Horizon | Horizon | Horizon | Horizon |
| Quality | 100% | 60 | 10 | 256 MiB |

World scaling leaves the interface at display resolution. The engine uses existing culling, section reuse and nearest-first streaming. The normal outstanding mesh budget is 32 sections up to 4 GiB of physical memory, 48 up to 6 GiB and 64 above that. Sustained CPU pressure lowers it to 24 sections. Automatic uploads have a tighter time budget while busy. A memory warning releases unused staging buffers. No live terrain or tick is discarded.

**Adapt to device temperature** is independent and off by default. Warm devices reduce queued work. Hot and critical states cap the frame rate at 30 and 20 respectively, with smaller mesh budgets. Cooling removes these temporary caps. At critical temperature pause and let the phone cool.

**Show gameplay diagnostics** displays the latest presented FPS, average FPS over up to 300 gameplay frames, and FPS from the slowest 1% of frame times after 100 samples. The fixed-size panel refreshes once per second while active. App memory is sampled off the main thread every five updates. The Performance page retains the last sample. GPU time shows a dash without timestamps. Queued uploads count completed section meshes awaiting upload. App footprint and available memory measure different things.

Custom sky pipelines are compiled once per renderer when a pack supplies layers. The worker overlaps compilation with texture upload. The first sky draw waits if compilation is still running. Identical layer images share a GPU texture. The renderer combines adjacent compatible flat HUD draws while preserving depth passes. Lighting merges repeated block edits before propagation. Star pipelines compile alongside terrain pipelines and reuse the renderer’s device cache. The cache lasts for the device session. The iOS worker pool defaults to at most half the reported logical CPUs, with at least one worker. Explicit thread settings still take precedence.

### Device benchmark

Use an identical world copy, route, draw distance, display brightness and starting thermal state on each run. Record the preset, thermal mode, frame times, 1% low, resolution, memory and upload queue. Compare stationary play, travel into new chunks, a crowded area, and 15 minutes of sustained play. Repeat after cooling. On iPhone 12 Pro Max the goals are 60 FPS in ordinary play, 30–60 exploring and a stable 30 in demanding scenes. These are targets pending device measurements. Test disabling overrides across a cold launch with custom Horizon values. Check mounted mobs, dismounting and chunk arrivals while flying.

During setup, ZIP progress counts entries processed. Time spent on large entries varies. Folder installs and verification show the active stage and elapsed time instead.

## Verification and remaining risks

`cargo test --manifest-path mobile/Cargo.toml --locked --offline` exercises input transitions. `python mobile/tools/check_ui.py --client` checks the project, Swift syntax, archive exports and each ARM64 iOS object. These checks cannot validate Swift types, UIKit startup or GPU rendering. The combined path uses winit 0.30.13's single-window UIKit lifecycle. The window opens before the resource loader starts. Test cold launch duration, surface recreation, focus changes, memory limits and background saves on an iPhone. The device build reserves 144 MiB of main stack address space for Horizon’s guest stack checks and UIKit. The IPA includes the matching horizon-wasm-std.wasm generated with Horizon’s pinned toolchain. iOS compiles Wasm to interpreted Pulley bytecode in process, so the desktop child-process compilation timeout is unavailable. First launch with new mods can take longer. Mod interoperability needs device testing.

Validate the full client and PC interoperability on device before packaging. No IPA or GitHub Actions workflow is part of this step.

### Touch layout and keyboard

Open **Controls → Edit layout** or **Settings → Controls & engine → Split controls → Edit layout**.
Drag a button, or select it by name and tap an empty spot in the landscape preview.
The slider adjusts the selected button from 35% to 300% of its base size.
Save commits the layout on this device. Cancel discards edits, including resets.
Attack and Use appear in Buttons and Hybrid. Touch previews the contextual Use button. Descend replaces Sneak in flight.
Overlapping buttons can cover one another, so use the picker to separate them.

In Add server and Player profile, tap Done above the keyboard or drag the form
to dismiss the keyboard without saving or losing the draft.

### Horizon mods and the in-game keyboard

In **Library → Import**, select a Horizon mod file (.hmod or ZIP with
`horizon-mod.toml` at its root) or choose the folder containing that manifest.
Only install trusted mods. Horizon validates the staged package before the
launcher installs it in `horizon-mods` and enables its ID in `horizon-mods.txt`.
Close RustCraft from the app switcher and reopen it after installing or removing
a mod. Horizon reads the list at startup. Remove the old copy before installing
another version with the same ID. Native packages require a custom build.
Java JARs, Bedrock add-ons and modpack ZIPs need a compatible Horizon port.
Passing package validation does not guarantee runtime or dependency compatibility.

In the in-game server form, press Return to lower the software keyboard.
The keyboard icon next to Home hides or reopens it while a field has focus.

### Build 15 audio and lifecycle checks

The launcher and Horizon share one iOS process. Performance → App session
shows a random ID kept only in memory. Returning to the launcher or resuming
an app still in memory keeps the ID. After saving your world and swiping
RustCraft away in the app switcher, reopening it should show a new ID.
A fresh ID also appears if iOS reclaims the app. Remote servers run independently.

On suspension, RustCraft releases held input, requests an audio output pause
and stops scheduling game frames until activation. Returning to the launcher
pauses output and stops the hidden title animation. In-world sessions can
still service network traffic and pending saves. Save and quit the world
before force-quitting the app.

Non-looping streamed sounds keep the encoded file in memory and decode
roughly one second at a time. Each worker combines adjacent blocks outside
the mixer lock. The mixer keeps its fractional playback position when a
window changes. Four buffered workers are allowed, separate from the two
full-clip workers used for looping streams. The static cache has a 32 MiB
eviction target. Active voices may retain samples beyond that target.

The diagnostics audio row shows the current buffered worker count, the last
worker's time to attach its first block (including file read), and cumulative
worker admission or effects queue refusals. These are not speaker latency or
an underrun count. To compare builds, use the same world, camera route,
settings and starting thermal state. Check first playback, overlapping
effects, background and return, paused playback, and travel into new chunks.

### Touch controls

In a world, tap one of the nine visible hotbar slots to equip it. Touch,
Buttons and Hybrid all support direct selection. The arrows still cycle slots.
A finger that starts on a slot must lift on that slot. Moving off it cancels
the selection. Camera drags across the hotbar stay camera drags. Move custom
buttons off the hotbar in the layout editor if they cover a slot.

On iOS, Quit on the title screen returns to the RustCraft launcher. Use
Save and Quit in a local world before leaving. The title shortcut keeps the
game process loaded and does not close a world or terminate iOS.

Open Controls → Edit layout. F3 is the first shortcut. Tap + or choose
Hotkey 1–16, then select F1–F12, A–Z, 0–9 or Off. Match the key configured by
your mod in Horizon. Drag to move, pinch to resize the selected control, or tap a button to edit
its size, opacity and behavior. Normal releases on lift. Toggle stays down
until tapped again. Pause, inventory and slot changes are single actions.
Move the toolbar with the double arrow to reach covered buttons. Use the
control menu to restore hidden buttons. Preview flying to position Descend
separately from Sneak. Tap Done and then Save to commit the layout. The test
screen identifies presses without sending them to the game. In play, key
press and release events also reach Horizon's mod input hooks.

Settings → Controls & engine → Split controls → Smooth camera turns is off by default. It carries
25% of the final uninterrupted look motion into the next redraw. Compare a
slow pan with smoothing on and off under the same render settings.

### Build 18 layout and diagnostics

In Controls → Edit layout, tap a button to set its shape, background, opacity
and border width. Set the border to zero to remove it. The default top row
groups F3 with the slot, inventory and pause buttons. Saved positions take
precedence over defaults.

Select Diagnostics from the editor menu. Drag the panel or pinch to resize it,
then tap Save. Restore automatic placement returns it to the left of the top
row or below the row on narrow screens. Enable Show gameplay diagnostics in
Performance. The panel passes touches through to the game.

### Build 19 mod checks and button placement

Drag a button toward another in Edit layout. It stops at the nearest free
edge. Keep dragging into the target until “Overlap allowed” appears to
override the stop for this drag. Lift to restore edge resistance. Resizing
and previously saved overlaps are left alone.

The launcher stages mod changes until the next process start, when it merges
them into horizon-mods.txt before Horizon scans packages. This keeps a later
game settings save from clearing pending imports. Use Enable for a disabled
package, then close and reopen RustCraft.

After trying to join, return to the launcher without closing RustCraft.
Open Library and tap the document with a magnifying glass.
The report shows the startup inventory, the latest configuration attempt,
the shared IDs and versions queued for transmission and the server's list
when available. Queuing does not confirm delivery. Only Both entries
participate in Horizon's version check. Review the report before sharing it.
The next app launch clears these diagnostics.

Device checks

- Start with a disabled mod. Enable it, change game settings and restart.
  Confirm the mod loads and unrelated bindings and memory limits survive.
- Try a matching server and then a different version. Compare the queued
  entries and any received entries. Check that a vanilla server gets no list.
- Drag a control into a neighbour, stop at contact and release. Repeat with
  a deeper drag. Save and reopen, then test the same actions left-handed.

### Build 20 Wasm memory reservations

On iOS, Wasmtime now requests a 16 MiB initial reservation per group, with
8 MiB of additional reservation when relocating for growth. A larger guest
minimum still takes precedence. Horizon's per-group memory limits still apply.

On device, cold-launch with SaturationHUD, VeinMiner and Zoomify enabled.
Check startup results before joining. Repeat after restarting to exercise
the module cache. Compare shared entries only against a server configured
for the same shared mods. A server listing only SaturationHUD may reject
additional shared mods once they load.

### Build 21 item interaction checks

Hybrid is the default for new installs. Explicit legacy preferences migrate
to Touch or Buttons. Start with a Normal Use button for press-and-release
actions. A Toggle button needs a second tap to release.

Under **Settings → Controls & engine → Split controls**, choose the D-pad (default) or enable the eight-way joystick. Move and resize it in Edit layout. Crosshair targeting is the default. Direct touch uses the tapped position in first person. Dedicated buttons, third-person views and projectile direction still use the crosshair.

Repeat these checks in a local world and on a compatible server.

- In Touch and Hybrid, tap an off-center mob with Direct touch enabled. Check that the mob takes a single hit and that a wall blocks the attack. Switch to Crosshair and check that the centered target takes the hit instead.
- Move diagonally with the joystick while looking and attacking with a second finger. Lift each finger separately and verify that movement and attacks stop independently.
- Aim at a villager in Touch mode, press the contextual hand to trade, then turn away and check that the hand disappears.

- Aim at open sky and tap once with a pearl off cooldown. Verify one throw.
- Carry arrows and hold Use with a bow, aim while charging, then release.
  Test loading a crossbow and tapping again to fire.
- In Survival with hunger missing, hold Use to eat. Repeat with a drinkable
  potion, then test a shield and trident. Try a modded timed-use item.
- Switch slots mid-hold, open inventory, pause and background the app.
  Check that use stops and that no new item activates without a fresh press.
- Verify block placement, container interaction and sustained mining in each
  mode. In Touch, use a mining tool to test a hold with no item use duration.

## Build 25 imports

For one file, choose **Choose one ZIP**, **Choose .hmod or ZIP** or **Choose PNG** and tap the file. For folders, go inside the desired folder before tapping **Open**. The launcher shows progress and an import result above the tabs. Tap the result for the complete message.

If the system Files picker stalls, use **Local Imports**.

1. Launch RustCraft once to create **On My iPhone → RustCraft → Imports**. In Files, copy a fully downloaded file or folder directly into **Imports**. The original and the local copy remain yours.
2. In RustCraft, open the relevant import menu and choose **Local Imports**. Use **Prepare resources** during initial setup, **Settings → Import game resources** before starting Horizon, **Worlds → Import world** for a world folder, or **Library → Import** next to the desired category.
3. Tap **Refresh** if needed, select the items, then tap **Import**. Only resource packs and shaders allow multiple selections. This list filters by file extension and includes folders for categories that accept them. The installer validates the contents before installation. World folders need a top-level level.dat. Choose **Add to game** after importing a world.

## Launcher and pack imports

Home → Graphics and Settings → Performance open the same presets. With overrides off, Home shows Managed by Horizon. Home → Touch mode opens the controls preferences. The large Controls button opens practice mode. Tap your avatar to change your profile.

Library, Worlds and Servers load on first use. Tap a Library category to expand it, or choose its Import button directly. You can switch tabs during an import. The progress bar counts completed selections. After a partial failure, return to Library and choose Retry failed imports to retry those selections in the current session. Re-select files if their provider has revoked access.


Open **Library → Resource Packs** or **Library → Shaders**. Tap **Import → Choose multiple ZIPs**, select multiple archives from Files and confirm. Use **Choose multiple folders** for extracted packs. Pick one category per batch. A resource pack needs a nonempty `pack.mcmeta`. A shader pack needs a `shaders/` directory. A single enclosing directory is supported. Collections containing multiple pack roots should be split into separate selections.

The launcher stages one selection at a time and moves each successful pack into Horizon's `resourcepacks/` or `shaderpacks/` directory. Existing names are preserved. A failed selection does not roll back the other files. Older library-only resource packs have an **Install** button. Installing makes a separate game copy.

Enable resource packs in **Options → Resource Packs** and shaders in **Options → Horizon Settings → Shader Packs**. Reopen the relevant game settings screen to refresh the list. Import checks structure only. Horizon determines compatibility.

Device check: select two valid archives plus a wrong-category archive. Expect two installations and one named error. Verify duplicate handling, cancellation, an iCloud selection, folder import, relaunch, in-game selection and removal. Confirm single-file .hmod and startup resource import still work.

[Build 23 launcher design and device test plan](LAUNCHER_PROPOSAL.md)

## RustCraft Suite voice chat

Import the trusted Suite .hmod under Library and reopen RustCraft. Under
**Settings → Voice chat**, turn on **RustCraft Suite microphone** and grant
the iOS permission. Use **Add V and Ins controls** to add touch buttons, then
use **Edit layout** to move them. Reapprove each replacement package.

Join a compatible server. Tap **Ins → Voice Chat** to see the current iOS
input and enable **Hear players** if desired. iOS routes built-in, wired,
USB and Bluetooth inputs. Hold **V**, allow voice for this connection, then
release and hold **V** again to talk. Speech is relayed through the server,
which can record it. The microphone stops on release, interruption or return
to the launcher. If access was denied, open iOS Settings from Voice chat.

## Voice troubleshooting

Install the same RustCraft Suite 1.3.2 package on the server and all clients.
Approve the new package in the launcher, then open **Ins → Voice Chat**.
Use **Test** and speak for a few seconds. The local meter sends no audio to
the server. Release your push-to-talk key after granting connection access,
then hold it again to speak. Other players need **Hear players** enabled and
must be in range. Never select a virtual input that mixes back game output.
On iPhone the game requests echo cancellation when iOS supports it. The
speaker gets quieter during capture. Headphones give better isolation if the
speaker is still audible on the receiving end.
