# Build 27 power audit · Phase 1

Baseline Build 26 (427139a), Horizon 9d0612e7, iPhone 12 Pro Max.
This is a source review and test plan. No power trace, thermal timeline or controlled comparison has been captured. Engine paths below refer to Horizon after applying ios-engine.patch.

## Evidence

The phone heats up even with packs off. An earlier gameplay sample showed 59 average FPS, 30 FPS 1% low, 12.7 ms GPU and 1.3 ms CPU. At 60 FPS that GPU time occupies about 76% of the 16.67 ms frame interval. It does not measure watts or total CPU use across workers. The 2778 × 1284 display size alone cannot establish internal world resolution.

With shaders, two samples showed 83.2–97.6 ms GPU and 9.7–17.1 ms CPU at 10–12 FPS. GPU time alone exceeds the 33.3 ms budget for 30 FPS. Do not add wait time to GPU time. Renderer::last_wait includes acquisition, queue waits and presentation (horizon-client-render/src/gfx.rs, 9574–14995). Different scenes prevent a precise pack cost comparison.

## Findings in priority order

1. **Resolution recovery spends available GPU time.** ios/RustCraft/Preferences.swift defines Performance as 60 FPS with dynamic scaling from 80%. horizon-client-render/src/dynamic_resolution.rs can recover to 100%. At 80% per axis the world has 36% fewer pixels than native. This does not imply 36% less power. Test the existing fixed setting first. If it helps, offer a separate maximum while retaining dynamic drops and native UI.
2. **Check covered gameplay.** horizon-client/src/game/runtime/window_handler.rs around 1056 sleeps between checks for a covered title, while a live session can reach idle and request redraws. Count actual presents with the launcher covering a world before suppressing drawing. Keep networking, saves, disconnects and resume working. This path alone cannot explain heat during visible play.
3. **Existing controls already reduce some work.** ios_input.rs streaming_budget limits queue capacity and processing time under load. thermal_scale and frame_limit cap world scale at 85/70/55% for fair/serious/critical and FPS at 30/20 for serious/critical. Recovery takes 300 frames per step. Adaptive thermal is opt-in. Record effective values before tuning. Check worker activity separately while stationary and exploring. Zero queued chunks in one sample does not show that workers are idle.
4. **Separate shader work.** gfx.rs around 10100 excludes pack terrain and shadow views from the usual GPU culling path. Preserve those correctness guards. Rank individual passes by GPU time before changing shadows or post-processing. Dynamic scale changes rebuild targets and reset temporal history, so retain gentle adjustment for packs.

## Phone-only comparison

Start each run unplugged at nominal thermal state with the same brightness, world, camera, mods and diagnostics. Disable shaders. Keep adaptive thermal and all other settings identical. Stop if the phone gets uncomfortably hot or shows a temperature warning.

- A. Performance, dynamic 80% minimum, 60 FPS.
- B. Same settings with dynamic off and fixed 80%, 60 FPS.
- C. Same as B with a 30 FPS cap to isolate frame rate.

For each run stand still for two minutes, then follow the same route for three minutes. Record GPU and CPU ms, average and 1% low FPS, pending chunks, time to thermal changes and battery percentage at start and finish where available. Repeat after cooling. Short battery readings are coarse. If internal scale or thermal state is unavailable, mark it unknown. Add lightweight sampling for missing counters before drawing conclusions.

If B consistently delays heating while retaining smoothness, prioritize the world ceiling. If only C helps, prioritize frame rate and pacing. If exploration alone triggers spikes, profile mesh uploads and simulation. If all runs heat quickly, measure worker activity and pass timings before changing quality. Repeat a matched scene with shaders separately.

## Remaining phases

2. Measure and reduce redundant rendering and background work.
3. Tune chunk and simulation scheduling against exploration results.
4. Reduce measured bandwidth costs and redundant passes.
5. Inspect Metal acquire, queue and present timings separately.
6. Tune opt-in thermal response and recovery with sustained tests.
7. Optimize the highest-cost shader passes, checking image quality and temporal stability.

## Phase 2 implementation and device checks

The iOS launcher now schedules an established covered world at most once per 50 ms through the existing synthetic frame path. Skip render_and_flip, report an occluded interval to the presentation clock and avoid a second frame limiter. Leave world updates and immediate mesh flushes in place. Loading, saving, capture, scripted runs and shutdown retain their own paths. This change targets time spent in the launcher with a live session. It does not reduce the cost of visible gameplay.

Local checks cover early wakes, late wakes and resetting the deadline on launcher transitions. On device, compare Build 26 and the patched build with the same world. Check the following before claiming power savings.

- Cover a live world for one minute. Verify world presents stop after outstanding frames drain, then resume without a black screen or a long sample in the frame graph.
- Repeat while connected to a server. Confirm position updates, reconnect behavior after a server disconnect and input after returning.
- Save and quit, relaunch and verify the latest world changes. Repeat with a lock and unlock while covered.
- Compare visible gameplay separately. Keep the Phase 1 resolution test independent.

## Phase 3 · Chunk scheduling and simulation overhead

- In world_update.rs the planning loop now snapshots villager claims once before its first full chunk write. A plan with no full writes skips the mob traversal, allocation and lock. Proto writes only queue region data. Dirty unloads still publish their own snapshot. Simulation tick rates are unchanged.
- In streaming.rs the existing outstanding mesh limit still counts queued uploads and active jobs. During play with a player present, each update can fill at most one quarter of that limit (rounded up). For example, 48 outstanding slots allow up to 12 new sections per update, falling to 3 at a 12-slot ceiling. This is an initial tuning choice. Deferred sections remain dirty for nearest-first selection. The limit does not apply before player entry or outside the playing screen.
- Local verification included the mobile unit suite and a mocked run of the patched plan loop for 0, 1, 2 and 128 saves. The mock checks scan count and order, not disk persistence.
- On device compare stationary village CPU time and fast flight over fresh terrain against the baseline. Watch for slower terrain fill, pending meshes and frame-time spikes. Reload a saved village and check job sites and beds. No phone power measurements yet.

## Phase 4 · Incremental HUD transfers

The iOS renderer now compares the current HUD vertex bytes with the previous batch. It skips identical uploads and sends one aligned range spanning edits, omitting unchanged 64-byte blocks at the ends. Vertex counts that change trigger full uploads. Batches above 128 KiB bypass the cache. Buffer replacement, unsuccessful frames and the existing lost-upload recovery path invalidate cached data. Texture patches, uniforms, shader effects and draw order still update independently.

The two standalone Rust tests replay edits against a simulated buffer and exercise invalidation and large batches. With a 1,024-byte batch, an identical repeat needs zero vertex bytes and an edit at offset 512 needs 64. These are transfer sizes for test inputs, not measured Metal traffic. The CPU still compares memory. Rapidly changing HUDs may see little benefit.

On iPhone compare fixed-camera gameplay with the HUD visible and hidden. Change the selected slot, health, inventory, chat, glint and menu scale. Check for stale geometry after backgrounding, screenshots and resume. Compare frame times with diagnostics both enabled and disabled. This phase does not reduce full-screen shader cost. Depth and color stores with later readers remain intact.

## Phase 5 · iOS frame pacing

The efficient frame limiter groups early sleep requests into steps of at most 4 ms, keeping at least 2 ms of headroom after a longer step. It checks the clock again after each sleep. A simulated 14 ms park requires five requests with exact wakes, down from fourteen. Test at 30 and 60 FPS for oversleep and worse 1% lows. This CPU change leaves Metal queue depth, presentation and synchronization unchanged pending on-device traces.

## Phase 6 · Optional thermal response

At the warm tier, GPU samples using at least 85% of the target interval add one point, and lighter or missing samples subtract two. At 120 points, the world scale ceiling falls from 85% to 75% until staged recovery reaches nominal or adaptation is disabled. The score does not raise lower settings or change saved preferences. Compare time to serious heat and actual world scale during repeated runs. The previous tier table describes the Build 26 baseline.

## Phase 7 · Shader pack setup

Group shader buffer clears at render target creation and rebuild on resize. Each frame still uses current texture views and clear colors with the original order and attachment limits. A fixed eight-slot array replaces the per-group temporary allocation. A mock comparison against the previous loop matched in 2,048 configurations. No shader passes or effects were removed. Test dynamic resizing, toggling packs, weather, water and scene transitions on Metal. GPU-heavy packs still require pass-level timing before predicting FPS improvements.

All seven phases have a local review or implementation. Hardware validation remains open. No full iOS build was run locally.
