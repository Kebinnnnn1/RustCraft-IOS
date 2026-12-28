//! UIKit and winit both call on the main thread. Never borrow Game across the FFI.
use std::cell::RefCell;
use std::ffi::c_void;

pub type Overlay = extern "C" fn(*mut c_void, bool);

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Event {
    Buttons(u32, u32),
    Look(f64, f64),
    Use,
    Wheel(i8),
    Pointer(f64, f64, bool),
    Reset,
}

#[derive(Default)]
struct State {
    callback: Option<Overlay>,
    view: Option<(usize, bool)>,
    held: u32,
    queue: Vec<Event>,
    landscape: Option<bool>,
}

thread_local! { static STATE: RefCell<State> = RefCell::default(); }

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
        self.queue.clear();
        self.held = 0;
        self.queue.push(Event::Reset);
    }
}

pub fn submit(kind: u32, mask: u32, x: f64, y: f64) {
    STATE.with_borrow_mut(|s| {
        if kind == 5 {
            s.reset();
            s.landscape = Some(mask != 0);
            return;
        }
        if kind == 3 || !x.is_finite() || !y.is_finite() || s.queue.len() >= 256 {
            s.reset();
            return;
        }
        match (kind, s.view.map(|v| v.1)) {
            (0, Some(true)) => {
                s.buttons(mask & 0x1bf);
                if x != 0.0 || y != 0.0 {
                    s.queue.push(Event::Look(x, y));
                }
                if mask & 64 != 0 {
                    s.queue.push(Event::Use);
                }
            }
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

pub(crate) fn orientation_change() -> Option<bool> {
    STATE.with_borrow_mut(|s| s.landscape.take())
}

pub(crate) fn drain(view: *mut c_void, playing: bool) -> Vec<Event> {
    let (callback, events) = STATE.with_borrow_mut(|s| {
        let next = Some((view as usize, playing));
        let changed = s.view != next;
        if changed {
            s.reset();
            s.view = next;
        }
        (
            if changed { s.callback } else { None },
            std::mem::take(&mut s.queue),
        )
    });
    if let Some(show) = callback {
        show(view, playing);
    }
    events
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn game_locks_landscape_and_launcher_restores_rotation() {
        submit(5, 1, 0., 0.);
        submit(3, 0, 0., 0.);
        assert_eq!(orientation_change(), Some(true));
        assert_eq!(orientation_change(), None);
        submit(5, 0, 0., 0.);
        assert_eq!(orientation_change(), Some(false));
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
        assert_eq!(drain(v, true), [Event::Reset]);
        for _ in 0..257 {
            submit(0, 64, 0., 0.);
        }
        assert_eq!(drain(v, true), [Event::Reset]);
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
        assert_eq!(drain(v, false), [Event::Reset]);
        submit(0, 64, 0., 0.);
        submit(1, 1, 0.5, 1.5);
        assert_eq!(drain(v, false), [Event::Pointer(0.5, 1., true)]);
        submit(3, 0, 0., 0.);
        assert_eq!(drain(v, false), [Event::Reset]);
    }
}
