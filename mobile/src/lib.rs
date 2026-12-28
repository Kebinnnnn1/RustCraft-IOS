//! Independent of the Windows launcher and its process-management dependencies.
#[cfg(test)]
#[path = "../ios_input.rs"]
mod ios_input;
#[repr(C)]
#[derive(Debug, PartialEq, Copy, Clone, Default)]
pub struct Frame {
    pub right: f32,
    pub forward: f32,
    pub yaw: f32,
    pub pitch: f32,
    pub actions: u32,
}

/// Sample all fingers together. Only camera drags affect aim, never button locations.
#[no_mangle]
pub extern "C" fn rc_split_input(held: u32, dx: f32, dy: f32, radians_per_point: f32) -> Frame {
    let axis = |a: u32, b: u32| ((held & a != 0) as i8 - (held & b != 0) as i8) as f32;
    let right = axis(8, 4);
    let forward = axis(1, 2);
    let length = right.hypot(forward).max(1.0);
    Frame {
        right: right / length,
        forward: forward / length,
        yaw: dx * radians_per_point,
        pitch: -dy * radians_per_point,
        actions: held & 0x1f0,
    }
}

// Pending, drag, mining, place once, cancelled. Distance is maximum excursion,
// not displacement at release. A drag never becomes a placement or a hold.
#[no_mangle]
pub extern "C" fn rc_gesture(
    previous: u32,
    elapsed: f32,
    distance: f32,
    ended: bool,
    cancelled: bool,
) -> u32 {
    if cancelled || previous >= 3 || !elapsed.is_finite() || !distance.is_finite() {
        return 4;
    }
    if previous == 1 || (previous == 0 && distance >= 10.) {
        return if ended { 4 } else { 1 };
    }
    if previous == 2 || elapsed >= 0.350 {
        return if ended { 4 } else { 2 };
    }
    if ended {
        3
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn tap_swipe_and_hold_are_exclusive() {
        assert_eq!(rc_gesture(0, 0.2, 4., true, false), 3);
        assert_eq!(rc_gesture(0, 0.1, 10., false, false), 1);
        assert_eq!(rc_gesture(1, 0.8, 30., true, false), 4);
        assert_eq!(rc_gesture(0, 0.35, 1., false, false), 2);
        assert_eq!(rc_gesture(2, 0.9, 15., true, false), 4);
        assert_eq!(rc_gesture(0, 0.1, 0., true, true), 4);
    }

    #[test]
    fn diagonal_and_mining_while_looking() {
        let f = rc_split_input(1 | 8 | 32, 4., -2., 0.125);
        assert!((f.right.hypot(f.forward) - 1.).abs() < 1e-6);
        assert!(f.right > 0. && f.forward > 0.);
        assert_eq!((f.yaw, f.pitch, f.actions), (0.5, 0.25, 32));
    }
    #[test]
    fn opposing_directions_cancel_and_use_preserves_aim() {
        let f = rc_split_input(15 | 64, 0., 0., 0.1);
        assert_eq!(
            (f.right, f.forward, f.yaw, f.pitch, f.actions),
            (0., 0., 0., 0., 64)
        );
    }
}
