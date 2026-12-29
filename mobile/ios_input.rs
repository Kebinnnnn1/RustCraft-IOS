//! UIKit and winit both call on the main thread. Never borrow Game across the FFI.
use std::cell::RefCell;
use std::ffi::c_void;

pub type Overlay = extern "C" fn(*mut c_void, u8);

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Event {
    Buttons(u32, u32),
    Look(f64, f64),
    Use,
    Keyboard(bool),
    Wheel(i8),
    Pointer(f64, f64, bool),
    Reset(u32),
}

#[derive(Default)]
struct State {
    callback: Option<Overlay>,
    view: Option<(usize, bool)>,
    shortcuts: [u8; 16],
    smooth: bool,
    carry: (f64, f64),
    held: u32,
    delivered: u32,
    context_action: u32,
    action_slot: Option<usize>,
    blocked_actions: u32,
    flying: bool,
    requested: bool,
    running: bool,
    first_frame: bool,
    drained_on_redraw: bool,
    launcher: bool,
    orientation: Option<bool>,
    queue: Vec<Event>,
}

thread_local! { static STATE: RefCell<State> = RefCell::default(); }

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct Performance {
    pub scale: u32,
    pub fps: u32,
    pub chunks: i32,
    pub textures: u32,
    pub particles: u8,
    pub dynamic: bool,
}

// Startup and Swift UI callbacks both run on the event loop thread. Keep
// settings independent of transient input so a focus reset cannot drop them.
thread_local! {
    static PROFILE: std::cell::Cell<Option<Performance>> = const { std::cell::Cell::new(None) };
}

pub fn configure(scale: u32, fps: u32, chunks: u32, textures: u32, particles: u32, dynamic: bool) {
    RESTORE.set(false);
    PROFILE.set(Some(Performance {
        scale: if scale == 0 { 0 } else { scale.clamp(50, 100) },
        fps: fps.clamp(30, 120),
        chunks: chunks.clamp(2, 16) as i32,
        textures: if textures == 0 { 0 } else { textures.clamp(64, 256) },
        particles: particles.min(2) as u8,
        dynamic,
    }));
}

#[cfg(test)]
pub(crate) fn profile() -> Option<Performance> { PROFILE.get() }
pub(crate) fn take_profile() -> Option<Performance> { PROFILE.replace(None) }

pub fn register(callback: Overlay) {
    STATE.with_borrow_mut(|s| s.callback = Some(callback));
}

impl State {
    fn buttons(&mut self, next: u32) {
        if self.held != next {
            self.queue.push(Event::Buttons(self.held, next));
            self.held = next;
        }
    }

    fn reset(&mut self) {
        self.carry = (0., 0.);
        self.queue.clear();
        self.held = 0;
        self.context_action = 0;
        self.action_slot = None;
        self.blocked_actions = 0;
        self.queue.push(Event::Reset(self.delivered));
    }
}

pub(crate) fn touch_holds(mapping: &str) -> bool {
    let bit = match mapping {
        "key.use" => USE,
        "key.attack" => ATTACK,
        "key.sneak" => 128,
        "key.sprint" => 256,
        _ => return false,
    };
    STATE.with_borrow(|s| s.delivered & bit != 0)
}

pub(crate) fn launcher_visible() -> bool {
    STATE.with_borrow(|s| s.launcher)
}

fn take_orientation() -> Option<bool> {
    STATE.with_borrow_mut(|s| s.orientation.take())
}

// Set the controller mask before UIKit requests geometry, outside the input borrow.
#[cfg(target_os = "ios")]
pub(crate) fn update_orientation(window: &winit::window::Window) {
    use winit::platform::ios::{ValidOrientations, WindowExtIOS};
    let Some(landscape) = take_orientation() else { return };
    window.set_valid_orientations(if landscape {
        ValidOrientations::Landscape
    } else {
        ValidOrientations::LandscapeAndPortrait
    });
    if let Some(show) = STATE.with_borrow(|s| s.callback) {
        show(std::ptr::null_mut(), if landscape { 6 } else { 7 });
    }
}

pub(crate) fn mark_redraw_input() {
    STATE.with_borrow_mut(|s| s.drained_on_redraw = true);
}

// idle() can synthesize a frame without calling ApplicationHandler::window_event.
// Service those turns too, but never advance camera smoothing twice per turn.
pub(crate) fn needs_idle_input() -> bool {
    STATE.with_borrow_mut(|s| !std::mem::take(&mut s.drained_on_redraw))
}

pub(crate) fn running() -> bool {
    STATE.with_borrow(|s| s.running)
}

pub(crate) fn consume_start() -> bool {
    STATE.with_borrow_mut(|s| {
        if s.running || !s.requested { return false; }
        s.running = true;
        s.requested = false;
        true
    })
}

#[cfg(target_os = "ios")]
pub(crate) fn show_launcher(view: *mut c_void) {
    if let Some(show) = STATE.with_borrow(|s| s.callback) {
        show(view, 3);
    }
}

pub fn submit(kind: u32, mask: u32, x: f64, y: f64) {
    STATE.with_borrow_mut(|s| {
        if kind == 8 {
            if let Some(binding) = s.shortcuts.get_mut(mask as usize) {
                *binding = x as u8;
                s.smooth = y != 0.;
            }
            return;
        }
        if kind == 6 {
            s.reset();
            s.launcher = mask == 0;
            s.orientation = Some(!s.launcher);
            return;
        }
        if kind == 5 {
            s.requested = !s.running;
            return;
        }
        if kind == 3 || !x.is_finite() || !y.is_finite() || s.queue.len() >= 256 {
            s.reset();
            return;
        }
        match (kind, s.view.map(|v| v.1)) {
            (0, Some(true)) => {
                s.buttons(mask & (0xffff_09bf | CONTEXT));
                if x != 0.0 || y != 0.0 {
                    // Horizon consumes relative motion once per frame. Never
                    // combine across a button, click or other ordered event.
                    if let Some(Event::Look(dx, dy)) = s.queue.last_mut() {
                        *dx += x;
                        *dy += y;
                    } else {
                        s.queue.push(Event::Look(x, y));
                    }
                }
                if mask & 64 != 0 {
                    s.queue.push(Event::Use);
                }
            }
            (7, Some(false)) => s.queue.push(Event::Keyboard(mask != 0)),
            (1, Some(false)) => s.queue.push(Event::Pointer(
                x.clamp(0.0, 1.0),
                y.clamp(0.0, 1.0),
                mask != 0,
            )),
            (2, Some(_)) if matches!(mask, 512 | 1024) => {
                let old = s.held;
                s.buttons(old | mask);
                s.buttons(old);
            }
            (4, Some(_)) if y != 0.0 => s.queue.push(Event::Wheel(if y < 0.0 { -1 } else { 1 })),
            _ => {}
        }
    });
}

// An explicit desktop size overrides UIScreen.bounds in winit. Always let
// UIKit size the Metal view, including the title and loading windows.
#[cfg(target_os = "ios")]
pub(crate) fn screen(mut attributes: winit::window::WindowAttributes) -> winit::window::WindowAttributes {
    use winit::platform::ios::{ValidOrientations, WindowAttributesExtIOS};
    attributes.inner_size = None;
    attributes.fullscreen = None;
    attributes.with_valid_orientations(ValidOrientations::LandscapeAndPortrait)
        .with_prefers_status_bar_hidden(true)
}

#[cfg(target_os = "ios")]
pub(crate) fn first_frame() {
    let notify = STATE.with_borrow_mut(|s| {
        if std::mem::replace(&mut s.first_frame, true) { None } else { s.callback }
    });
    if let Some(show) = notify {
        show(std::ptr::null_mut(), 4);
    }
}

// The title can remain interactive indefinitely before the game overlay exists.
#[cfg(any(test, target_os = "ios"))]
pub(crate) fn title_ready() {
    if let Some(show) = STATE.with_borrow(|state| state.callback) {
        show(std::ptr::null_mut(), 5);
    }
}

#[cfg(test)]
fn drain(view: *mut c_void, playing: bool) -> Vec<Event> {
    drain_flight(view, playing, false)
}

#[cfg(test)]
fn drain_flight(view: *mut c_void, playing: bool, flying: bool) -> Vec<Event> {
    drain_items(view, playing, flying, 0, || false)
}

const ATTACK: u32 = 32;
const USE: u32 = 2048;
// Swift translates the descend icon to Sneak before publishing its mask.
const CONTEXT: u32 = 4096;

pub(crate) fn drain_items(
    view: *mut c_void, playing: bool, flying: bool, selected: usize,
    timed_use: impl FnOnce() -> bool,
) -> Vec<Event> {
    // Query item and mod metadata only at the start of a screen hold and
    // outside the RefCell borrow. Keep the choice fixed until release.
    let starts = playing && STATE.with_borrow(|s| s.queue.iter().any(|event| {
        matches!(event, Event::Buttons(a, b) if *a & CONTEXT == 0 && *b & CONTEXT != 0)
    }));
    let action = if starts && timed_use() { USE } else { ATTACK };
    let (callback, events) = STATE.with_borrow_mut(|s| {
        let next = Some((view as usize, playing));
        let changed = s.view != next;
        if changed {
            s.reset();
            s.view = next;
        }
        // Flight transitions must not release movement or jump.
        let notify = changed || s.flying != flying;
        s.flying = flying;
        let mut previous = s.delivered;
        // A slot change ends a held action. Require a new press rather than
        // using the newly selected item with the previous item's gesture.
        let changed_slot = s.action_slot.is_some_and(|slot| slot != selected);
        let release = changed_slot && previous & (USE | ATTACK) != 0;
        if release { previous &= !(USE | ATTACK); }
        let mut context = s.context_action;
        let mut blocked = s.blocked_actions;
        if release { blocked |= s.delivered & (USE | ATTACK); }
        for event in &mut s.queue {
            match *event {
                Event::Reset(_) => { previous = 0; blocked = 0; context = 0; }
                Event::Buttons(old, raw) => {
                    if raw & CONTEXT == 0 { context = 0; }
                    else if old & CONTEXT == 0 { context = action; }
                    let mut next = (raw & !CONTEXT) | context;
                    blocked &= next;
                    next &= !blocked;
                    *event = Event::Buttons(previous, next);
                    previous = next;
                }
                _ => {}
            }
        }
        if release {
            let down = s.delivered;
            s.queue.insert(0, Event::Buttons(down, down & !(USE | ATTACK)));
        }
        s.context_action = context;
        s.blocked_actions = blocked;
        s.action_slot = (previous & (USE | ATTACK) != 0).then_some(selected);
        s.delivered = previous;
        if playing && s.smooth {
            // Defer a quarter of the last uninterrupted motion to the next
            // frame. Flush before ordered actions, never across a reset.
            let (dx, dy) = std::mem::take(&mut s.carry);
            if let Some(Event::Look(x, y)) = s.queue.last_mut() {
                let tail = (*x * 0.25, *y * 0.25);
                *x -= tail.0;
                *y -= tail.1;
                s.carry = tail;
            }
            if dx != 0. || dy != 0. {
                if let Some(Event::Look(x, y)) = s.queue.first_mut() {
                    *x += dx;
                    *y += dy;
                } else {
                    s.queue.insert(0, Event::Look(dx, dy));
                }
            }
        }
        (
            if notify { s.callback } else { None },
            std::mem::take(&mut s.queue),
        )
    });
    if let Some(show) = callback {
        show(view, if flying { 2 } else { u8::from(playing) });
    }
    events
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn title_ready_does_not_consume_the_first_overlay_attachment() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        static CALLS: AtomicUsize = AtomicUsize::new(0);
        extern "C" fn record(view: *mut c_void, phase: u8) {
            let bit = if view.is_null() && phase == 5 { 1 } else { 2 };
            CALLS.fetch_or(bit, Ordering::Relaxed);
        }
        register(record);
        title_ready();
        assert_eq!(CALLS.load(Ordering::Relaxed), 1);
        drain(std::ptr::dangling_mut::<u8>().cast(), false);
        assert_eq!(CALLS.load(Ordering::Relaxed), 3);
        STATE.with_borrow_mut(|s| *s = State::default());
    }

    #[test]
    fn input_follows_native_and_synthetic_redraws() {
        assert!(needs_idle_input());
        mark_redraw_input();
        assert!(!needs_idle_input());
        assert!(needs_idle_input());
        assert!(needs_idle_input());
    }

    #[test]
    fn profile_survives_resets_and_is_applied_once() {
        configure(25, 500, 0, 1024, 9, true);
        submit(3, 0, 0., 0.);
        let expected = Some(Performance { scale: 50, fps: 120, chunks: 2,
            textures: 256, particles: 2, dynamic: true });
        assert_eq!(profile(), expected);
        assert_eq!(take_profile(), expected);
        assert_eq!(take_profile(), None);
    }
    #[test]
    fn default_profile_keeps_the_horizon_default_sentinel() {
        configure(0, 60, 6, 128, 1, true);
        assert_eq!(take_profile().unwrap().scale, 0);
    }

    #[test]
    fn rotation_is_one_shot_and_does_not_start_the_game() {
        submit(6, 1, 0., 0.);
        submit(3, 0, 0., 0.);
        assert_eq!(take_orientation(), Some(true));
        assert_eq!(take_orientation(), None);
        assert!(!launcher_visible());
        assert!(!consume_start());
        submit(6, 0, 0., 0.);
        assert!(launcher_visible());
        assert_eq!(take_orientation(), Some(false));
    }

    #[test]
    fn launch_requires_one_explicit_start() {
        assert!(!running());
        assert!(!consume_start());
        submit(5, 0, 0., 0.);
        submit(3, 0, 0., 0.);
        assert!(consume_start());
        assert!(running());
        submit(5, 0, 0., 0.);
        assert!(!consume_start());
    }

    #[test]
    fn flying_preserves_movement_during_descent() {
        let v = std::ptr::null_mut();
        drain(v, true);
        submit(0, 1, 0., 0.);
        assert_eq!(drain_flight(v, true, true), [Event::Buttons(0, 1)]);
        submit(0, 129, 0., 0.);
        assert_eq!(drain_flight(v, true, true), [Event::Buttons(1, 129)]);
    }

    #[test]
    fn quick_taps_wheel_and_cancel() {
        let v = std::ptr::null_mut();
        drain(v, true);
        for _ in 0..3 {
            submit(0, 64, 0., 0.);
        }
        submit(4, 0, 0., -1.);
        submit(4, 0, 0., 1.);
        assert_eq!(
            drain(v, true),
            [
                Event::Use,
                Event::Use,
                Event::Use,
                Event::Wheel(-1),
                Event::Wheel(1)
            ]
        );
        submit(0, 32, 0., 0.);
        submit(0, 32, f64::NAN, 1.);
        assert_eq!(drain(v, true), [Event::Reset(0)]);
        for _ in 0..257 {
            submit(0, 64, 0., 0.);
        }
        assert_eq!(drain(v, true), [Event::Reset(0)]);
    }
    #[test]
    fn transition_discards_stale_clicks_and_releases_holds() {
        let v = std::ptr::null_mut();
        drain(v, true);
        submit(0, 33, 3., -1.);
        submit(0, 33, 0., 0.);
        submit(0, 65, 0., 0.);
        assert_eq!(
            drain(v, true),
            [
                Event::Buttons(0, 33),
                Event::Look(3., -1.),
                Event::Buttons(33, 1),
                Event::Use
            ]
        );
        submit(0, 64, 0., 0.);
        assert_eq!(drain(v, false), [Event::Reset(1)]);
        submit(0, 64, 0., 0.);
        submit(1, 1, 0.5, 1.5);
        assert_eq!(drain(v, false), [Event::Pointer(0.5, 1., true)]);
        submit(3, 0, 0., 0.);
        assert_eq!(drain(v, false), [Event::Reset(0)]);
    }
}

// Only the event loop writes samples. Sort a copy only when the UI reads them.
#[derive(Default)]
struct Frames {
    times: std::collections::VecDeque<f32>,
    latest: [f32; 10],
}

thread_local! {
    static FRAMES: RefCell<Frames> = RefCell::new(Frames::default());
    static RESTORE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

pub fn disable_profile() {
    PROFILE.set(None);
    RESTORE.set(running());
}

pub(crate) fn take_restore() -> bool { RESTORE.replace(false) }

pub(crate) fn record_frame(ms: f32, cpu: f32, gpu: Option<f32>, size: [u32; 2], chunks: usize, pending: usize) {
    if !ms.is_finite() || ms <= 0.0 { return; }
    FRAMES.with_borrow_mut(|f| {
        if f.times.len() == 300 { f.times.pop_front(); }
        f.times.push_back(ms);
        f.latest = [1000.0 / ms, 0., 0., cpu, gpu.unwrap_or(-1.), size[0] as f32,
                    size[1] as f32, chunks as f32, pending as f32, f.times.len() as f32];
    });
}

pub fn diagnostics() -> [f32; 10] {
    FRAMES.with_borrow(|f| {
        let mut out = f.latest;
        let n = f.times.len();
        if n == 0 { return out; }
        let mut times = [0f32; 300];
        for (dest, src) in times.iter_mut().zip(&f.times) { *dest = *src; }
        out[1] = 1000. * n as f32 / times[..n].iter().sum::<f32>();
        if n >= 100 {
            let tail = n.div_ceil(100);
            // Only the slowest tail matters. Partition the copy without
            // sorting all 300 samples on the UIKit thread.
            times[..n].select_nth_unstable_by(n - tail, f32::total_cmp);
            out[2] = 1000. * tail as f32 / times[n-tail..n].iter().sum::<f32>();
        }
        out
    })
}

#[test]
fn frame_stats_limit_history_and_measure_slowest_percent() {
    for _ in 0..305 { record_frame(10., 4., None, [800,600], 21, 3); }
    for _ in 0..3 { record_frame(50., 9., None, [800,600], 21, 3); }
    let d = diagnostics();
    assert_eq!(d[2], 20.);
    assert_eq!(d[4], -1.);
    assert_eq!(d[9], 300.);
    assert!((d[1] - 96.154).abs() < 0.01);
}

#[test]
fn disabled_profile_cancels_queued_settings() {
    configure(80, 60, 8, 128, 1, true);
    disable_profile();
    assert!(take_profile().is_none());
    assert!(!take_restore());
}

// Smooth individual spikes. Entry and exit thresholds differ to avoid
// alternating between budgets every other frame.
#[derive(Default)]
struct Load {
    cpu_ms: f32,
    busy: bool,
    recovery_frames: u16,
}

impl Load {
    fn observe(&mut self, cpu: f32, fps: u32) {
        if !cpu.is_finite() || cpu < 0. { return; }
        self.recovery_frames = self.recovery_frames.saturating_sub(1);
        let slot = 1000. / frame_limit(fps.clamp(30, 120) as i32) as f32;
        self.cpu_ms += (cpu.min(slot * 2.) - self.cpu_ms) / 12.;
        if self.cpu_ms > slot * 0.85 { self.busy = true; }
        if self.cpu_ms < slot * 0.65 { self.busy = false; }
    }
}

thread_local! {
    static LOAD: RefCell<Load> = RefCell::new(Load::default());
}

pub(crate) fn observe_load(cpu: f32, fps: u32) {
    LOAD.with_borrow_mut(|load| load.observe(cpu, fps));
}

// Recover over presented gameplay frames so a trip to the background
// cannot consume the cooldown before chunk streaming resumes.
pub(crate) fn memory_warning() {
    LOAD.with_borrow_mut(|load| load.recovery_frames = 300);
}

// Maximum outstanding sections and time for automatic uploads. The engine
// always allows the nearest section through, even above the time budget.
pub(crate) fn streaming_budget() -> (usize, u64) {
    let (sections, micros) = match HEAT.get() {
        3 => (12, 500),
        2 => (20, 750),
        _ if LOAD.with_borrow(|load| load.busy) => (24, 850),
        1 => (48, 1500),
        _ => (64, 2000),
    };
    let recovery = LOAD.with_borrow(|load| load.recovery_frames);
    let (cap, time) = match recovery {
        181.. => (12, 500),
        1..=180 => (24, 850),
        0 => (64, 2000),
    };
    (sections.min(SECTION_LIMIT.get()).min(cap), micros.min(time))
}

#[test]
fn streaming_recovers_without_reacting_to_one_hitch() {
    observe_load(90., 60);
    assert_eq!(streaming_budget(), (64, 2000));
    for _ in 0..40 { observe_load(18., 60); }
    assert_eq!(streaming_budget(), (24, 850));
    observe_load(4., 60);
    assert_eq!(streaming_budget(), (24, 850));
    for _ in 0..40 { observe_load(6., 60); }
    assert_eq!(streaming_budget(), (64, 2000));
}

thread_local! {
    static HEAT: std::cell::Cell<u32> = const { std::cell::Cell::new(0) };
}

pub fn thermal(level: u32) {
    HEAT.set(level.min(3));
}

pub(crate) fn frame_limit(limit: i32) -> i32 {
    match HEAT.get() {
        3 => limit.min(20),
        2 => limit.min(30),
        _ => limit,
    }
}

#[test]
fn thermal_caps_recover_and_never_raise_a_limit() {
    thermal(1);
    assert_eq!(frame_limit(60), 60);
    assert_eq!(streaming_budget().0, 48);
    thermal(2);
    assert_eq!(frame_limit(60), 30);
    assert_eq!(frame_limit(15), 15);
    thermal(3);
    assert_eq!(frame_limit(60), 20);
    assert_eq!(streaming_budget(), (12, 500));
    thermal(0);
    assert_eq!(frame_limit(60), 60);
    assert_eq!(streaming_budget(), (64, 2000));
}

// Bound outstanding mesh snapshots on phones with less physical RAM.
// This is independent of the user's render distance and texture preferences.
thread_local! {
    static SECTION_LIMIT: std::cell::Cell<usize> = const { std::cell::Cell::new(64) };
}

pub fn device_memory(mib: u32) {
    SECTION_LIMIT.set(match mib {
        0 => 64,
        1..=4096 => 32,
        4097..=6144 => 48,
        _ => 64,
    });
}

#[test]
fn device_caps_combine_with_heat_without_overriding_it() {
    device_memory(3900);
    assert_eq!(streaming_budget().0, 32);
    device_memory(5900);
    assert_eq!(streaming_budget().0, 48);
    thermal(3);
    assert_eq!(streaming_budget().0, 12);
    thermal(0);
    assert_eq!(streaming_budget().0, 48);
    device_memory(8192);
    assert_eq!(streaming_budget().0, 64);
}

#[test]
fn touch_use_is_edge_triggered_and_sneak_survives_movement() {
    let v = std::ptr::null_mut();
    drain(v, true);
    submit(0, 128, 0., 0.);
    submit(0, 129, 0., 0.);
    submit(0, 129 | 2048, 0., 0.);
    submit(0, 129 | 2048, 0., 0.);
    submit(0, 129, 0., 0.);
    assert_eq!(drain(v, true), [
        Event::Buttons(0, 128), Event::Buttons(128, 129),
        Event::Buttons(129, 2177), Event::Buttons(2177, 129)
    ]);
    assert!(touch_holds("key.sneak"));
    submit(0, 129 | 64, 0., 0.);
    assert_eq!(drain(v, true), [Event::Use]);
    submit(0, 0, 0., 0.);
    submit(3, 0, 0., 0.);
    assert_eq!(drain(v, true), [Event::Reset(129)]);
    assert!(!touch_holds("key.sneak"));
}

#[test]
fn leaving_game_releases_both_action_buttons_and_sneak() {
    let v = std::ptr::null_mut();
    drain(v, true);
    let held = 32 | 128 | 2048;
    submit(0, held, 0., 0.);
    assert_eq!(drain(v, true), [Event::Buttons(0, held)]);
    submit(0, held, 2., -3.);
    assert_eq!(drain(v, true), [Event::Look(2., -3.)]);
    assert_eq!(drain(v, false), [Event::Reset(held)]);
    assert!(!touch_holds("key.sneak"));
    assert_eq!(drain(v, true), [Event::Reset(0)]);
}

#[test]
fn warning_limits_mesh_bursts_then_recovers_in_stages() {
    device_memory(5900);
    memory_warning();
    assert_eq!(streaming_budget(), (12, 500));
    for _ in 0..120 { observe_load(4., 60); }
    assert_eq!(streaming_budget(), (24, 850));
    memory_warning();
    assert_eq!(streaming_budget(), (12, 500));
    for _ in 0..300 { observe_load(4., 60); }
    assert_eq!(streaming_budget(), (48, 2000));
}

#[test]
fn cpu_load_tracks_the_thermal_frame_interval() {
    thermal(2);
    for _ in 0..60 { observe_load(19., 60); }
    assert!(!LOAD.with_borrow(|load| load.busy));
    thermal(0);
    for _ in 0..60 { observe_load(19., 60); }
    assert!(LOAD.with_borrow(|load| load.busy));
}

#[test]
fn keyboard_requests_are_menu_only() {
    let v = std::ptr::null_mut();
    drain(v, false);
    submit(7, 0, 0., 0.);
    submit(7, 1, 0., 0.);
    assert_eq!(drain(v, false), [Event::Keyboard(false), Event::Keyboard(true)]);
    drain(v, true);
    submit(7, 1, 0., 0.);
    assert!(drain(v, true).is_empty());
}

#[test]
fn diagnostics_preserve_history_and_include_scattered_slow_frames() {
    FRAMES.with_borrow_mut(|f| *f = Frames::default());
    for i in 0..201 {
        record_frame(match i { 0 => 60., 88 => 30., 127 => 60., _ => 10. },
                     4., Some(5.), [900, 450], 12, 4);
    }
    let sample = diagnostics();
    assert_eq!(sample[2], 20.);
    assert_eq!(sample, diagnostics());
    assert_eq!(FRAMES.with_borrow(|f| f.times[0]), 60.);
}

// App::Ready receives UIKit lifecycle events on the same thread as input.
// Keep system suspension separate from returning to the in-process launcher.
thread_local! {
    static INACTIVE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    static OUTPUT_IDLE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

pub(crate) fn set_inactive(value: bool) {
    if value && !INACTIVE.get() {
        STATE.with_borrow_mut(State::reset);
    }
    INACTIVE.set(value);
}

pub(crate) fn inactive() -> bool { INACTIVE.get() }

pub(crate) fn output_transition() -> Option<bool> {
    let idle = inactive() || launcher_visible();
    (OUTPUT_IDLE.replace(idle) != idle).then_some(idle)
}

#[test]
fn suspension_releases_input_and_does_not_resume_behind_launcher() {
    let view = std::ptr::null_mut();
    drain(view, true);
    submit(0, 129, 0., 0.);
    drain(view, true);
    set_inactive(true);
    assert_eq!(output_transition(), Some(true));
    assert_eq!(drain(view, true), [Event::Reset(129)]);
    submit(6, 0, 0., 0.);
    set_inactive(false);
    assert_eq!(output_transition(), None);
    submit(6, 1, 0., 0.);
    assert_eq!(output_transition(), Some(false));
    assert_eq!(output_transition(), None);
}

#[cfg(target_os = "ios")]
pub fn audio_stats() -> [f32; 3] {
    horizon_client_render::audio::phone_audio_stats()
}

#[cfg(target_os = "ios")]
pub(crate) fn return_to_launcher() {
    if let Some(show) = STATE.with_borrow(|s| s.callback) {
        show(std::ptr::null_mut(), 8);
    }
}

fn shortcut_name(code: u8) -> Option<String> {
    match code {
        1..=12 => Some(format!("key.keyboard.f{code}")),
        b'A'..=b'Z' | b'0'..=b'9' => Some(format!("key.keyboard.{}", char::from(code.to_ascii_lowercase()))),
        _ => None,
    }
}

#[cfg(target_os = "ios")]
pub(crate) fn hotkey(slot: usize) -> Option<winit::keyboard::KeyCode> {
    let code = STATE.with_borrow(|s| s.shortcuts[slot]);
    horizon_client::keybinds::key_code(&shortcut_name(code)?)
}

#[test]
fn hotkeys_and_look_preserve_button_order() {
    let v = std::ptr::null_mut();
    drain(v, true);
    submit(8, 0, 3., 0.);
    assert_eq!(shortcut_name(STATE.with_borrow(|s| s.shortcuts[0])).as_deref(), Some("key.keyboard.f3"));
    assert_eq!(shortcut_name(b'K').as_deref(), Some("key.keyboard.k"));
    assert_eq!(shortcut_name(b'7').as_deref(), Some("key.keyboard.7"));
    assert_eq!(shortcut_name(0), None);
    let key = 1 << 16;
    submit(0, 0, 1., 2.);
    submit(0, 0, 2., -1.);
    submit(0, key, 0., 0.);
    submit(0, key, -1., 1.);
    submit(0, 0, 0., 0.);
    assert_eq!(drain(v, true), [
        Event::Look(3., 1.), Event::Buttons(0, key),
        Event::Look(-1., 1.), Event::Buttons(key, 0)
    ]);
    submit(0, 1 << 19, 0., 0.);
    drain(v, true);
    assert_eq!(drain(v, false), [Event::Reset(1 << 19)]);
}

#[test]
fn smoothing_preserves_turn_distance_and_stops_on_reset() {
    let v = std::ptr::null_mut();
    drain(v, true);
    submit(8, 0, 3., 1.);
    submit(0, 0, 8., -4.);
    assert_eq!(drain(v, true), [Event::Look(6., -3.)]);
    submit(0, 0, 4., 0.);
    assert_eq!(drain(v, true), [Event::Look(5., -1.)]);
    assert_eq!(drain(v, true), [Event::Look(1., 0.)]);
    assert!(drain(v, true).is_empty());
    submit(0, 0, 8., -4.);
    drain(v, true);
    submit(3, 0, 0., 0.);
    assert_eq!(drain(v, true), [Event::Reset(0)]);
    assert!(drain(v, true).is_empty());
}

#[test]
fn highest_shortcut_can_stay_down_across_movement_and_reset() {
    let v = std::ptr::null_mut();
    drain(v, true);
    submit(8, 15, f64::from(b'Z'), 0.);
    assert_eq!(STATE.with_borrow(|s| s.shortcuts[15]), b'Z');
    let key = 1u32 << 31;
    submit(0, key, 0., 0.);
    submit(0, key | 1, 0., 0.);
    submit(0, key, 0., 0.);
    assert_eq!(drain(v, true), [
        Event::Buttons(0, key), Event::Buttons(key, key | 1),
        Event::Buttons(key | 1, key),
    ]);
    submit(3, 0, 0., 0.);
    assert_eq!(drain(v, true), [Event::Reset(key)]);
}

#[test]
fn timed_hold_uses_once_and_releases_after_aiming() {
    let v = std::ptr::null_mut();
    drain(v, true);
    submit(0, CONTEXT, 0., 0.);
    assert_eq!(drain_items(v, true, false, 0, || true), [Event::Buttons(0, USE)]);
    assert!(touch_holds("key.use"));
    assert!(!touch_holds("key.attack"));
    submit(0, CONTEXT | 1, 3., -2.);
    assert_eq!(drain_items(v, true, false, 0, || panic!("reclassified hold")),
        [Event::Buttons(USE, USE | 1), Event::Look(3., -2.)]);
    submit(0, 1, 0., 0.);
    assert_eq!(drain(v, true), [Event::Buttons(USE | 1, 1)]);
    assert!(!touch_holds("key.use"));
}

#[test]
fn mining_hold_resets_on_menu_and_tap_is_a_single_use() {
    let v = std::ptr::null_mut();
    drain(v, true);
    submit(0, 64, 0., 0.);
    assert_eq!(drain(v, true), [Event::Use]);
    assert!(!touch_holds("key.use"));
    submit(0, CONTEXT, 0., 0.);
    assert_eq!(drain(v, true), [Event::Buttons(0, ATTACK)]);
    assert!(touch_holds("key.attack"));
    assert_eq!(drain(v, false), [Event::Reset(ATTACK)]);
    assert!(!touch_holds("key.attack"));
}

#[test]
fn changing_slot_requires_release_before_using_again() {
    let v = std::ptr::null_mut();
    drain(v, true);
    submit(0, USE, 0., 0.);
    assert_eq!(drain(v, true), [Event::Buttons(0, USE)]);
    assert_eq!(drain_items(v, true, false, 1, || false), [Event::Buttons(USE, 0)]);
    assert!(!touch_holds("key.use"));
    submit(0, USE | 1, 0., 0.);
    assert_eq!(drain(v, true), [Event::Buttons(0, 1)]);
    submit(0, 1, 0., 0.);
    submit(0, USE | 1, 0., 0.);
    drain(v, true);
    assert!(touch_holds("key.use"));
    submit(3, 0, 0., 0.);
    assert_eq!(drain(v, true), [Event::Reset(USE | 1)]);
}

#[test]
fn context_press_and_release_inside_one_frame_stay_ordered() {
    let v = std::ptr::null_mut();
    drain(v, true);
    submit(0, CONTEXT, 0., 0.);
    submit(0, 0, 0., 0.);
    assert_eq!(drain_items(v, true, false, 0, || true),
        [Event::Buttons(0, USE), Event::Buttons(USE, 0)]);
    assert!(!touch_holds("key.use"));
}
