# RustCraft iOS — Frame pacing and engine optimization

**Reference device** — iPhone 12 Pro Max (A14), 60 Hz
**Status** — Build 22 local changes across all six phases. Physical device measurements and the unchecked items below remain open.

The goal is smooth camera movement and consistent frame delivery at 60 FPS while preserving visual quality. The original plan was labeled Build 17. That build shipped controls and mod fixes, so this work resumed in Build 22.

The gameplay screenshot showed 59 FPS average and a 30 FPS 1% low. It gives us a starting point. We need a frame trace to identify what caused the slow frames.

## Performance targets

| Metric | Goal |
| --- | --- |
| Average FPS | 60 |
| 1% low | At least 50 FPS |
| 0.1% low | At least 40 FPS |
| Typical frame interval | 16.67 ms |
| Noticeable microstutters | Minimal |
| Visual quality | Unchanged |

## Implementation checklist

### Phase 1 — Frame-time diagnostics

- [x] Record CPU and GPU frame times separately where supported.
- [x] Show 1% and 0.1% lows alongside average FPS.
- [ ] Graph frame intervals and count missed display deadlines.
- [ ] Correlate spikes with rendering, chunk generation, mesh updates and uploads.
- [ ] Compare diagnostics on and off to measure their overhead.

The overlay samples once per second. Average and 1% low use up to 300 frames. The 0.1% low uses the slowest of 1,000 frames. The graph groups the last 60 frames into 15 peaks, each step representing about 5 ms. Misses estimate lost target intervals from rendered frames. The slowest sample includes renderer wait time and pending uploads. These are proxies for display timing.

### Phase 2 — Frame synchronization

Non-default phone presets with VSync use Horizon’s sleep-based deadline grid to avoid accumulating small oversleeps. The renderer already requests two frames of latency on iOS. Verify actual Metal presentation intervals before changing the queue depth.

- [ ] Align rendering and Metal presentation with display refresh.
- [ ] Measure CPU–GPU waits and remove unnecessary blocking.
- [ ] Limit queued frames and check the effect on input latency.

### Phase 3 — Adaptive workload scheduling

At 60 Hz, each refresh is approximately 16.67 ms apart. Start with these budgets and adjust them using measured timings.

| Workload | Initial budget per frame |
| --- | ---: |
| Game simulation | 3.00 ms |
| CPU rendering preparation | 4.00 ms |
| Chunk processing | 3.00 ms |
| GPU uploads | 2.00 ms |
| Safety margin | 4.67 ms |
| **Total** | **16.67 ms** |

- [x] Track CPU and GPU work separately because they can overlap.
- [x] Defer lower-priority chunk work and uploads when a deadline is at risk.
- [ ] Restore throughput when timing stabilizes and check that pending work drains.

Sustained GPU load above 90% of the target interval lowers automatic upload time to 850 µs and limits outstanding sections to 24. Below 72% the GPU restriction releases. CPU, memory and thermal limits still apply. Missing GPU samples decay toward CPU-only scheduling.

### Phase 4 — Memory optimization

- [ ] Profile allocations and copies during camera turns and terrain loading.
- [ ] Reuse temporary rendering buffers and recycle mesh buffers.
- [ ] Remove redundant copies and compare allocation spikes and peak memory.

The input bridge now recycles its event vector after dispatch, unless a reentrant callback has already queued input. Horizon already recycles completed upload buffers. Profiling on device is needed to decide whether to adjust the pool.

### Phase 5 — Camera responsiveness

- [ ] Measure the interval from touch input to frame presentation.
- [x] Sample touch input consistently across native and synthetic redraws.
- [ ] Refine optional smoothing and compare slow pans and fast turns with smoothing on and off.

Look measures time from the first queued camera delta to the end of a rendered frame, excluding digitizer and display delay. Optional smoothing carries at most 25% of movement, reducing the fraction on slow frames and disabling carry after a hitch over 50 ms.

### Phase 6 — Thermal stability

- [ ] Monitor frame times and thermal state during extended gameplay.
- [ ] Smooth workload spikes as the device heats up and reduce unnecessary battery use.
- [ ] Restore performance gradually after cooling and check for repeated oscillation.

When enabled, hotter states take effect immediately. A cooler reading releases one level per 90 rendered gameplay frames. Opting out clears restrictions immediately. Unit tests exercise reheating during recovery and manual opt-out.

## Verification and progress updates

Repeat the same camera turns, village flyover and new-terrain route before and after each change. Keep the device, world, mods, resolution and graphics settings consistent. Record the build, run duration, thermal state, FPS metrics and missed deadlines. Compare screenshots from the same viewpoint for changes in visual quality.

After each phase, update the checklist and post a chat summary covering completed changes, measured results, outstanding device checks and remaining phases.

## Build 22 renderer counters

- **Metal peak** shows the longest CPU calls to acquire the surface texture and present a frame since the previous read. The peaks can come from different frames. The first read includes startup. These measurements do not include physical scanout.
- **Mesh** reports requests satisfied from existing GPU arena space and requests that needed growth or a new page. A growth request can fail. Counts reset on each read.
- Cleanup releases batches of up to eight known ranges directly. Larger batches reuse per-page scratch storage on the same thread, capped at 64 page lists and 8,192 range slots. This keeps GPU lifetime and synchronization unchanged.
- For a camera jitter report, capture the overlay during a slow pan in a loaded area, then during a flight into new terrain. Compare the peak waits, mesh counts and queued uploads. Run the same route with diagnostics disabled to check overhead.
