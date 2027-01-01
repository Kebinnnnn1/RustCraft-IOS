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
    Hotbar(u8),
    Pointer(f64, f64, bool),
    Reset(u32),
}

#[derive(Default)]
struct State {
    callback: Option<Overlay>,
    want_prompt: bool,
    prompt: bool,
    last_prompt: Option<std::time::Instant>,
    view: Option<(usize, bool)>,
    shortcuts: [u8; 16],
    smooth: bool,
    carry: (f64, f64),
    look_start: Option<std::time::Instant>,
    taps: std::collections::VecDeque<Option<[f64; 2]>>,
    hold_point: Option<[f64; 2]>,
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
    covered_tick: Option<std::time::Instant>,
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
    static PHONE_GRID: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    static PROFILE: std::cell::Cell<Option<Performance>> = const { std::cell::Cell::new(None) };
}

pub fn configure(scale: u32, fps: u32, chunks: u32, textures: u32, particles: u32, dynamic: bool) {
    PHONE_GRID.set(scale != 0);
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
        self.look_start = None;
        self.queue.clear();
        self.taps.clear();
        self.hold_point = None;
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

// UIKit can wake winit early. Keep one deadline across unrelated UI events.
pub(crate) fn covered_tick(now: std::time::Instant) -> (bool, std::time::Instant) {
    STATE.with_borrow_mut(|s| {
        if let Some(deadline) = s.covered_tick.filter(|&t| t > now) {
            return (false, deadline);
        }
        let next = now + std::time::Duration::from_millis(50);
        s.covered_tick = Some(next);
        (true, next)
    })
}

#[test]
fn covered_world_ignores_early_wakes_and_does_not_burst_after_sleep() {
    use std::time::{Duration, Instant};
    let now = Instant::now();
    submit(6, 0, 0., 0.);
    let next = now + Duration::from_millis(50);
    assert_eq!(covered_tick(now), (true, next));
    assert_eq!(covered_tick(now + Duration::from_millis(10)), (false, next));
    assert!(covered_tick(next).0);
    let late = next + Duration::from_secs(3);
    assert!(covered_tick(late).0);
    assert!(!covered_tick(late).0);
    submit(6, 1, 0., 0.);
    assert!(!launcher_visible());
    submit(6, 0, 0., 0.);
    assert!(covered_tick(late).0);
    submit(6, 1, 0., 0.);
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

// The HUD uses its own scaled coordinate system. Keep only the geometry
// actually drawn by the last frame, never a reference to Game across UIKit.
#[derive(Clone, Copy)]
struct Hotbar {
    origin: [i32; 2],
    size: [i32; 2],
}

thread_local! {
    static HOTBAR: std::cell::Cell<Option<Hotbar>> = const { std::cell::Cell::new(None) };
}

pub(crate) fn clear_hotbar() { HOTBAR.set(None); }

pub(crate) fn show_hotbar(origin: [i32; 2], size: [i32; 2]) {
    HOTBAR.set(Some(Hotbar { origin, size }));
}

// Return a zero-based slot, or -1 for a touch outside the nine item slots.
pub fn hotbar_slot(x: f64, y: f64) -> i32 {
    let Some(bar) = HOTBAR.get() else { return -1 };
    if inactive() || !(0.0..=1.0).contains(&x) || !(0.0..=1.0).contains(&y)
        || !STATE.with_borrow(|s| !s.launcher && matches!(s.view, Some((_, true))))
    {
        return -1;
    }
    let dx = x * f64::from(bar.size[0]) - f64::from(bar.origin[0]);
    let dy = y * f64::from(bar.size[1]) - f64::from(bar.origin[1]);
    // Horizon draws a 182 x 22 sprite with a one-pixel border and nine
    // 20-unit cells. Give the outer border to the nearest slot.
    if !(0.0..182.0).contains(&dx) || !(0.0..=22.0).contains(&dy) {
        return -1;
    }
    (((dx - 1.0) / 20.0) as i32).clamp(0, 8)
}

pub fn submit(kind: u32, mask: u32, x: f64, y: f64) {
    STATE.with_borrow_mut(|s| {
        if kind == 11 { s.want_prompt = mask != 0; return; }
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
            s.covered_tick = None;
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
            (9 | 10, Some(true)) => {
                let point = (mask != 0).then_some([x.clamp(0., 1.), y.clamp(0., 1.)]);
                if kind == 10 {
                    s.hold_point = point;
                } else if s.taps.len() < 4 {
                    s.taps.push_back(point);
                }
            }
            (0, Some(true)) => {
                s.buttons(mask & (0xffff_09bf | CONTEXT));
                if x != 0.0 || y != 0.0 {
                    s.look_start.get_or_insert_with(std::time::Instant::now);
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
            (12, Some(true)) if mask < 9 && !s.launcher && !inactive() && HOTBAR.get().is_some() => {
                s.queue.push(Event::Hotbar(mask as u8));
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
        let changed_slot = s.action_slot.is_some_and(|slot| {
            slot != selected || s.queue.iter().any(|event| {
                matches!(event, Event::Hotbar(next) if usize::from(*next) != selected)
            })
        });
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
            // Bound smoothing delay on slower frames. Carry only to the next
            // frame. Flush before ordered actions, never across a reset.
            let (dx, dy) = std::mem::take(&mut s.carry);
            if let Some(Event::Look(x, y)) = s.queue.last_mut() {
                let weight = FRAMES.with_borrow(|f| smoothing_weight(f.times.back().copied()));
                let tail = (*x * weight, *y * weight);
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
    fn hotbar_hits_follow_hud_scale_and_border() {
        drain(std::ptr::null_mut(), true);
        for (w, h) in [(556, 257), (927, 428), (1389, 642)] {
            let left = w / 2 - 91;
            show_hotbar([left, h - 22], [w, h]);
            let at = |x: i32, y: i32| hotbar_slot(f64::from(x) / f64::from(w), f64::from(y) / f64::from(h));
            for slot in 0..9 {
                assert_eq!(at(left + 11 + 20 * slot, h - 11), slot);
            }
            assert_eq!(at(left + 1, h), 0);
            assert_eq!(at(left + 181, h - 1), 8);
            assert_eq!(at(left - 1, h - 1), -1);
            assert_eq!(at(left + 183, h - 1), -1);
            assert_eq!(at(left + 91, h - 23), -1);
        }
        assert_eq!(hotbar_slot(f64::NAN, 1.), -1);
        clear_hotbar();
        assert_eq!(hotbar_slot(0.5, 1.), -1);
    }

    #[test]
    fn hotbar_bottom_inset_taps_reach_the_next_input_drain_once() {
        let view = std::ptr::null_mut();
        drain(view, true);
        // Landscape 12 Pro Max, with the lower 21 points outside the safe area.
        for (width, height) in [(556, 257), (695, 321), (926, 428)] {
            let left = width / 2 - 91;
            show_hotbar([left, height - 22], [width, height]);
            for slot in 0..9 {
                let x = 926. * f64::from(left + 11 + slot * 20) / f64::from(width);
                let hit = hotbar_slot(x / 926., 417. / 428.);
                assert_eq!(hit, slot);
                submit(12, hit as u32, 0., 0.);
                submit(0, 0, 0., 0.);
                assert_eq!(drain(view, true), [Event::Hotbar(slot as u8)]);
                assert!(drain(view, true).is_empty());
            }
        }
        clear_hotbar();
    }

    #[test]
    fn hotbar_is_gameplay_only_and_never_an_item_tap() {
        let view = std::ptr::null_mut();
        drain(view, false);
        show_hotbar([109, 218], [400, 240]);
        assert_eq!(hotbar_slot(0.5, 0.98), -1);
        submit(12, 5, 0., 0.);
        assert!(drain(view, false).is_empty());
        drain(view, true);
        submit(12, 9, 0., 0.);
        submit(12, 8, 0., 0.);
        submit(12, 0, 0., 0.);
        assert_eq!(drain(view, true), [Event::Hotbar(8), Event::Hotbar(0)]);
        assert!(STATE.with_borrow(|s| s.taps.is_empty()));
        clear_hotbar();
        submit(12, 1, 0., 0.);
        assert!(drain(view, true).is_empty());
    }

    #[test]
    fn selecting_another_slot_releases_use_but_keeps_walking() {
        let view = std::ptr::null_mut();
        drain(view, true);
        show_hotbar([109, 218], [400, 240]);
        submit(0, 1 | USE, 0., 0.);
        drain(view, true);
        submit(12, 4, 0., 0.);
        assert_eq!(drain(view, true), [Event::Buttons(1 | USE, 1), Event::Hotbar(4)]);
        assert!(!touch_holds("key.use"));
        assert!(drain_items(view, true, false, 4, || false).is_empty());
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
    pacing: std::collections::VecDeque<(f32, usize, f32)>,
    target: u32,
    wait: f32,
    look_ms: f32,
    latest: [f32; 10],
}

thread_local! {
    static FRAMES: RefCell<Frames> = RefCell::new(Frames::default());
    static RESTORE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

pub fn disable_profile() {
    PHONE_GRID.set(false);
    PROFILE.set(None);
    RESTORE.set(running());
}

pub(crate) fn take_restore() -> bool { RESTORE.replace(false) }

pub(crate) fn record_frame(ms: f32, cpu: f32, gpu: Option<f32>, size: [u32; 2], chunks: usize, pending: usize) {
    if !ms.is_finite() || ms <= 0.0 { return; }
    let look = STATE.with_borrow_mut(|s| s.look_start.take());
    FRAMES.with_borrow_mut(|f| {
        f.look_ms = look.map_or(0., |start| start.elapsed().as_secs_f32() * 1000.);
        if f.times.len() == 300 { f.times.pop_front(); }
        f.times.push_back(ms);
        if f.pacing.len() == 1000 { f.pacing.pop_front(); }
        let wait = f.wait;
        f.pacing.push_back((ms, pending, wait));
        f.latest = [1000.0 / ms, 0., 0., cpu, gpu.unwrap_or(-1.), size[0] as f32,
                    size[1] as f32, chunks as f32, pending as f32, f.times.len() as f32];
    });
}

pub(crate) fn frame_context(target: u32, wait: f32) {
    FRAMES.with_borrow_mut(|f| {
        let target = frame_limit(target.clamp(20, 120) as i32) as u32;
        if target != f.target {
            f.pacing.clear();
            f.times.clear();
            f.target = target;
        }
        f.wait = wait;
    });
}

// Read once per HUD refresh. These intervals are between rendered frames,
// not hardware display timestamps. Count estimated lost target slots.
pub fn pacing_stats() -> [f32; 24] {
    FRAMES.with_borrow(|f| {
        let mut out = [0.; 24];
        let slot = 1000. / f.target.max(1) as f32;
        let mut peak = 0.;
        for &(ms, queued, wait) in &f.pacing {
            out[1] += ((ms / slot).round() - 1.).max(0.);
            if ms > peak {
                peak = ms;
                out[2] = queued as f32;
                out[3] = wait;
            }
        }
        if f.pacing.len() == 1000 { out[0] = 1000. / peak; }
        out[4] = f.look_ms;
        #[cfg(target_os = "ios")]
        out[20..].copy_from_slice(&horizon_client_render::gfx::phone_trace::read());
        // Fifteen peak intervals over the most recent 60 frames.
        for (i, &(ms, _, _)) in f.pacing.iter().rev().take(60).enumerate() {
            let bar = &mut out[19 - i / 4];
            *bar = ms.max(*bar);
        }
        out
    })
}

#[test]
fn pacing_tracks_peak_context_expiry_and_target_changes() {
    frame_context(60, 2.);
    record_frame(50., 4., None, [800,600], 21, 7);
    assert_eq!(&pacing_stats()[..4], &[0., 2., 7., 2.]);
    assert_eq!(pacing_stats()[19], 50.);
    for _ in 0..999 { record_frame(16., 4., None, [800,600], 21, 0); }
    assert_eq!(pacing_stats()[0], 20.);
    record_frame(16., 4., None, [800,600], 21, 0);
    assert_eq!(pacing_stats()[1], 0.);
    frame_context(30, 1.);
    assert_eq!(pacing_stats(), [0.; 24]);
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
    gpu_ms: f32,
    gpu_busy: bool,
    warm_pressure: u16,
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
    let remaining = COOLING.get();
    if remaining > 0 {
        COOLING.set(remaining - 1);
        if remaining == 1 {
            let next = HEAT.get().saturating_sub(1).max(REQUESTED_HEAT.get());
            HEAT.set(next);
            if next == 0 { LOAD.with_borrow_mut(|l| l.warm_pressure = 0); }
            if next > REQUESTED_HEAT.get() { COOLING.set(COOLING_FRAMES); }
        }
    }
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
        _ if LOAD.with_borrow(|load| load.busy || load.gpu_busy) => (24, 850),
        1 => (32, 1100),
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

// The queue ceiling bounds retained meshes, not the cost of preparing a
// burst of new region snapshots. Spread refills over roughly four updates
// in play. World entry can still fill the queue immediately.
pub(crate) fn mesh_batch_limit(capacity: usize, playing: bool) -> usize {
    if playing { capacity.div_ceil(4) } else { capacity }
}

#[test]
fn mesh_refills_preserve_entry_capacity_and_make_progress_under_pressure() {
    for (capacity, batch) in [(64, 16), (48, 12), (32, 8), (24, 6), (20, 5), (12, 3), (1, 1), (0, 0)] {
        assert_eq!(mesh_batch_limit(capacity, false), capacity);
        assert_eq!(mesh_batch_limit(capacity, true), batch);
    }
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
    static REQUESTED_HEAT: std::cell::Cell<u32> = const { std::cell::Cell::new(0) };
    static COOLING: std::cell::Cell<u32> = const { std::cell::Cell::new(0) };
    static HEAT: std::cell::Cell<u32> = const { std::cell::Cell::new(0) };
}

// Require sustained cooling before each step back up, even after a pause.
const COOLING_FRAMES: u32 = 300;

// A slower FPS target gives dynamic resolution more time per frame. Keep
// those savings instead of spending them on extra pixels while hot.
const WARM_FRAMES: u16 = 120;

pub(crate) fn thermal_scale(scale: u32) -> u32 {
    match HEAT.get() {
        1 if LOAD.with_borrow(|l| l.warm_pressure == WARM_FRAMES) => scale.min(75),
        1 => scale.min(85),
        2 => scale.min(70),
        3 => scale.min(55),
        _ => scale,
    }
}

#[test]
fn thermal_scale_preserves_lower_settings_and_recovers_in_steps() {
    thermal(1);
    assert_eq!(thermal_scale(100), 85);
    assert_eq!(thermal_scale(60), 60);
    thermal(3);
    assert_eq!(thermal_scale(100), 55);
    thermal(0);
    for cap in [70, 85, 100] {
        for _ in 0..COOLING_FRAMES { observe_load(5., 60); }
        assert_eq!(thermal_scale(100), cap);
    }
    thermal(2);
    thermal(4);
    assert_eq!(thermal_scale(150), 150);
}

pub fn thermal(level: u32) {
    // UIKit sends 4 for opt-out, distinct from nominal while enabled.
    let requested = if level == 4 { 0 } else { level.min(3) };
    REQUESTED_HEAT.set(requested);
    if level == 4 || requested >= HEAT.get() {
        HEAT.set(requested);
        if requested == 0 { LOAD.with_borrow_mut(|l| l.warm_pressure = 0); }
        COOLING.set(0);
    } else if COOLING.get() == 0 {
        COOLING.set(COOLING_FRAMES);
    }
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
    assert_eq!(streaming_budget(), (32, 1100));
    thermal(2);
    assert_eq!(frame_limit(60), 30);
    assert_eq!(frame_limit(15), 15);
    thermal(3);
    assert_eq!(frame_limit(60), 20);
    assert_eq!(streaming_budget(), (12, 500));
    thermal(0);
    for _ in 0..COOLING_FRAMES - 1 { observe_load(4., 60); }
    assert_eq!(frame_limit(60), 20);
    observe_load(4., 60);
    assert_eq!(frame_limit(60), 30);
    for _ in 0..2 * COOLING_FRAMES { observe_load(4., 60); }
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
    thermal(4);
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
    thermal(4);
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
        FRAMES.with_borrow_mut(|f| *f = Frames::default());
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
        13 => Some("key.keyboard.insert".into()),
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
    assert_eq!(shortcut_name(13).as_deref(), Some("key.keyboard.insert"));
    assert_eq!(shortcut_name(b'V').as_deref(), Some("key.keyboard.v"));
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

// Positions use normalized screen coordinates, independent of render scale.
// Queue each tap separately so two fingers cannot redirect the same tick.
thread_local! {
    static PICK_RAY: std::cell::Cell<Option<[f64; 3]>> = const { std::cell::Cell::new(None) };
}

pub(crate) struct PickScope(Option<[f64; 3]>);

impl Drop for PickScope {
    fn drop(&mut self) {
        PICK_RAY.set(self.0);
    }
}

pub(crate) fn scope(ray: Option<[f64; 3]>) -> PickScope {
    PickScope(PICK_RAY.replace(ray))
}

pub(crate) fn pick_ray() -> Option<[f64; 3]> { PICK_RAY.get() }

pub(crate) fn screen_ray(
    point: [f64; 2], yaw: f32, pitch: f32, vertical_fov: f32, aspect: f64,
) -> Option<[f64; 3]> {
    if !aspect.is_finite() || aspect <= 0. || !(0.01..179.99).contains(&vertical_fov) {
        return None;
    }
    let scale = (f64::from(vertical_fov).to_radians() * 0.5).tan();
    let x = (2. * point[0] - 1.) * scale * aspect;
    let y = (1. - 2. * point[1]) * scale;
    let (sy, cy) = f64::from(yaw).to_radians().sin_cos();
    let (sp, cp) = f64::from(pitch).to_radians().sin_cos();
    let norm = (1. + x*x + y*y).sqrt();
    let z = cp + y * sp;
    Some([(-sy*z - cy*x)/norm, (y*cp - sp)/norm, (cy*z - sy*x)/norm])
}

pub(crate) fn hold_point() -> Option<[f64; 2]> {
    STATE.with_borrow(|s| s.hold_point)
}

pub(crate) fn next_target(ready: bool, slot: usize) -> (bool, Option<[f64; 2]>) {
    STATE.with_borrow_mut(|s| {
        if !ready || s.view.is_none_or(|v| !v.1) {
            s.taps.clear();
            s.hold_point = None;
            return (false, None);
        }
        if let Some(point) = s.taps.pop_front() {
            return (true, point);
        }
        (false, if s.action_slot == Some(slot) { s.hold_point } else { None })
    })
}

#[test]
fn direct_pick_is_normalized_and_scoped() {
    let center = screen_ray([0.5, 0.5], 0., 0., 90., 2.).unwrap();
    assert_eq!(center, [0., 0., 1.]);
    let ray = screen_ray([1., 0.], 0., 0., 90., 2.).unwrap();
    assert!((ray[0] / ray[2] + 2.).abs() < 1e-6);
    assert!((ray[1] / ray[2] - 1.).abs() < 1e-6);
    assert!((ray.iter().map(|x| x*x).sum::<f64>() - 1.).abs() < 1e-6);
    assert!(screen_ray([0.,0.], 0.,0.,90.,f64::INFINITY).is_none());
    { let _guard = scope(Some(ray)); assert_eq!(pick_ray(), Some(ray)); }
    assert_eq!(pick_ray(), None);
}

#[test]
fn touch_targets_keep_order_and_reset_on_menu() {
    let v = std::ptr::null_mut();
    drain(v, true);
    submit(9, 1, 0.7, 0.4);
    submit(9, 0, 0., 0.);
    assert_eq!(next_target(true, 0), (true, Some([0.7, 0.4])));
    assert_eq!(next_target(true, 0), (true, None));
    submit(10, 1, 0.3, 0.5);
    submit(0, CONTEXT, 0., 0.);
    drain(v, true);
    assert_eq!(next_target(true, 0), (false, Some([0.3, 0.5])));
    submit(9, 1, 1., 1.);
    drain(v, false);
    assert_eq!(hold_point(), None);
    assert_eq!(next_target(true, 0), (false, None));
}

pub(crate) fn update_prompt(playing: bool, check: impl FnOnce() -> bool) {
    let wanted = playing && STATE.with_borrow(|s| s.want_prompt);
    if wanted && STATE.with_borrow(|s| s.last_prompt.is_some_and(|t| t.elapsed().as_millis() < 150)) {
        return;
    }
    let show = wanted && check();
    let notify = STATE.with_borrow_mut(|s| {
        s.last_prompt = wanted.then(std::time::Instant::now);
        if std::mem::replace(&mut s.prompt, show) != show { s.callback } else { None }
    });
    if let Some(callback) = notify {
        callback(std::ptr::null_mut(), if show { 9 } else { 10 });
    }
}

#[test]
fn prompt_only_checks_in_touch_play_and_throttles() {
    update_prompt(true, || panic!("disabled"));
    submit(11, 1, 0., 0.);
    update_prompt(true, || true);
    assert!(STATE.with_borrow(|s| s.prompt));
    update_prompt(true, || panic!("too soon"));
    update_prompt(false, || panic!("menu"));
    assert!(!STATE.with_borrow(|s| s.prompt));
    submit(11, 0, 0., 0.);
}

// Keep Horizon's selected limiter when the launcher is off or set to Default.
pub(crate) fn grid_pacing(vsync: bool) -> bool {
    (vsync && PHONE_GRID.get()) || frame_limit(60) < 60
}

#[test]
fn grid_pacing_follows_active_profile_and_vsync() {
    configure(80, 60, 8, 128, 1, true);
    let _ = take_profile();
    assert!(grid_pacing(true));
    assert!(!grid_pacing(false));
    configure(0, 60, 8, 128, 1, true);
    assert!(!grid_pacing(true));
    configure(80, 60, 8, 128, 1, true);
    disable_profile();
    assert!(!grid_pacing(true));
}

// Compare CPU and GPU independently. Adding them would double-count overlap.
pub(crate) fn observe_gpu(sample: Option<f32>, fps: u32) {
    LOAD.with_borrow_mut(|load| {
        let slot = 1000. / frame_limit(fps.clamp(20, 120) as i32) as f32;
        let valid = sample.filter(|v| v.is_finite() && *v >= 0.);
        // Only actual GPU readings count. Latch until fully cool to avoid
        // recreating render targets whenever the lower scale pays off.
        if HEAT.get() == 1 && load.warm_pressure < WARM_FRAMES {
            if valid.is_some_and(|ms| ms >= slot * 0.85) {
                load.warm_pressure += 1;
            } else {
                load.warm_pressure = load.warm_pressure.saturating_sub(2);
            }
        }
        let ms = valid.unwrap_or(0.);
        load.gpu_ms += (ms.min(slot * 2.) - load.gpu_ms) / 12.;
        if load.gpu_ms > slot * 0.9 { load.gpu_busy = true; }
        if load.gpu_ms < slot * 0.72 { load.gpu_busy = false; }
    });
}

#[test]
fn gpu_pressure_defers_streaming_without_stalling_or_summing_cpu() {
    for _ in 0..60 {
        observe_load(10., 60);
        observe_gpu(Some(11.), 60);
    }
    assert_eq!(streaming_budget(), (64, 2000));
    observe_gpu(Some(70.), 60);
    assert_eq!(streaming_budget(), (64, 2000));
    for _ in 0..60 { observe_gpu(Some(16.), 60); }
    assert_eq!(streaming_budget(), (24, 850));
    observe_gpu(None, 60);
    assert_eq!(streaming_budget(), (24, 850));
    for _ in 0..40 { observe_gpu(None, 60); }
    assert_eq!(streaming_budget(), (64, 2000));
}

// A UIKit callback during dispatch may have populated the next batch.
pub(crate) fn recycle_events(mut batch: Vec<Event>) {
    if batch.capacity() == 0 || batch.capacity() > 512 { return; }
    batch.clear();
    STATE.with_borrow_mut(|s| {
        if s.queue.is_empty() && batch.capacity() > s.queue.capacity() {
            s.queue = batch;
        }
    });
}

#[test]
fn recycling_reuses_camera_storage_without_erasing_reentrant_input() {
    let v = std::ptr::null_mut();
    let batch = drain(v, true);
    let ptr = batch.as_ptr();
    recycle_events(batch);
    submit(0, 0, 3., 2.);
    let next = drain(v, true);
    assert_eq!(ptr, next.as_ptr());
    submit(0, 0, 4., 5.);
    recycle_events(next);
    assert_eq!(drain(v, true), [Event::Look(4., 5.)]);
}

fn smoothing_weight(previous_ms: Option<f32>) -> f64 {
    let ms = f64::from(previous_ms.unwrap_or(0.));
    if ms > 50. { return 0.; }
    (1000. / 240. / ms.max(1.)).min(0.25)
}

#[test]
fn smoothing_does_not_extend_latency_on_slow_frames() {
    assert_eq!(smoothing_weight(None), 0.25);
    assert!((smoothing_weight(Some(33.333)) - 0.125).abs() < 0.001);
    assert_eq!(smoothing_weight(Some(80.)), 0.);
}

#[test]
fn renewed_heat_cancels_recovery_and_opt_out_is_immediate() {
    thermal(2);
    thermal(0);
    for _ in 0..80 { observe_load(4., 60); }
    thermal(3);
    for _ in 0..100 { observe_load(4., 60); }
    assert_eq!(frame_limit(60), 20);
    thermal(4);
    assert_eq!(frame_limit(60), 60);
    assert_eq!(streaming_budget(), (64, 2000));
}

#[cfg(target_os = "ios")]
pub use crate::{multiplayer::servers_file, title::list_worlds};

// UIKit sends text on press and a separate release without text.
pub(crate) fn soft_return(text: Option<&str>, pressed: bool, repeat: bool) -> bool {
    pressed && !repeat && matches!(text, Some("\n" | "\r" | "\r\n"))
}

#[test]
fn return_only_fires_once_per_keyboard_press() {
    for newline in ["\n", "\r", "\r\n"] {
        assert!(soft_return(Some(newline), true, false));
        assert!(!soft_return(Some(newline), false, false));
        assert!(!soft_return(Some(newline), true, true));
    }
    for text in [None, Some(""), Some("/help"), Some("hi\nthere")] {
        assert!(!soft_return(text, true, false));
    }
}

#[test]
fn warm_gpu_cap_needs_sustained_work_and_releases_after_cooling() {
    for _ in 0..150 { observe_gpu(Some(18.), 60); }
    thermal(1);
    for _ in 0..150 { observe_gpu(None, 60); }
    for _ in 0..119 { observe_gpu(Some(15.), 60); }
    assert_eq!(thermal_scale(100), 85);
    observe_gpu(Some(15.), 60);
    assert_eq!(thermal_scale(100), 75);
    assert_eq!(thermal_scale(60), 60);
    for _ in 0..150 { observe_gpu(Some(5.), 60); }
    assert_eq!(thermal_scale(100), 75);
    thermal(0);
    for _ in 0..COOLING_FRAMES { observe_load(2., 60); }
    assert_eq!(thermal_scale(100), 100);
    thermal(1);
    assert_eq!(thermal_scale(100), 85);
    for _ in 0..120 { observe_gpu(Some(16.), 60); }
    thermal(4);
    assert_eq!(thermal_scale(100), 100);
    thermal(1);
    assert_eq!(thermal_scale(100), 85);
    thermal(4);
}

#[cfg(all(target_os = "ios", feature = "audio"))]
pub use horizon_client_render::rustcraft_voice::set_route;
