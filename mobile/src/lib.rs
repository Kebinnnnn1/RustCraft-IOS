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
    if previous == 1 || (previous == 0 && distance >= 6.) {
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
        assert_eq!(rc_gesture(0, 0.1, 6., false, false), 1);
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

// Only examine staged content. Accept a pack at the root or one unambiguous
// wrapper folder. Never silently choose between packs in a collection.
fn pack_root(root: &std::path::Path, shader: bool) -> Option<std::path::PathBuf> {
    use std::fs;
    let valid = |dir: &std::path::Path| {
        let marker = dir.join(if shader { "shaders" } else { "pack.mcmeta" });
        fs::symlink_metadata(marker).is_ok_and(|info| {
            if shader { info.is_dir() } else { info.is_file() && info.len() > 0 }
        })
    };
    if !fs::symlink_metadata(root).ok()?.is_dir() { return None; }
    if valid(root) { return Some(root.to_owned()); }
    let mut found = None;
    for entry in fs::read_dir(root).ok()? {
        let entry = entry.ok()?;
        let name = entry.file_name();
        if name == "__MACOSX" || name.to_string_lossy().starts_with('.') { continue; }
        if entry.file_type().ok()?.is_dir() && valid(&entry.path()) {
            if found.is_some() { return None; }
            found = Some(entry.path());
        }
    }
    found
}

/// # Safety
/// Both pointers refer to NUL-terminated UTF-8 paths in a private staging
/// directory. The output must be a fresh sibling of the input.
#[no_mangle]
pub unsafe extern "C" fn rc_stage_pack(
    input: *const std::ffi::c_char, output: *const std::ffi::c_char, shader: bool,
) -> bool {
    use std::{ffi::CStr, path::Path};
    if input.is_null() || output.is_null() { return false; }
    let (Ok(input), Ok(output)) = (
        unsafe { CStr::from_ptr(input) }.to_str(),
        unsafe { CStr::from_ptr(output) }.to_str(),
    ) else { return false };
    let (input, output) = (Path::new(input), Path::new(output));
    if input.parent() != output.parent() || output.try_exists().unwrap_or(true) {
        return false;
    }
    pack_root(input, shader).is_some_and(|src| std::fs::rename(src, output).is_ok())
}

#[test]
fn pack_staging_handles_wrappers_wrong_types_and_multiple_roots() {
    use std::{ffi::CString, fs};
    let tmp = std::env::temp_dir().join(format!("rustcraft-pack-{}", std::process::id()));
    fs::create_dir(&tmp).unwrap();
    let src = tmp.join("content");
    let dst = tmp.join("ready");
    fs::create_dir_all(src.join("Example/shaders")).unwrap();
    assert!(pack_root(&src, false).is_none());
    assert_eq!(pack_root(&src, true), Some(src.join("Example")));
    fs::create_dir_all(src.join("Second/shaders")).unwrap();
    assert!(pack_root(&src, true).is_none());
    fs::write(src.join("pack.mcmeta"), b"").unwrap();
    assert!(pack_root(&src, false).is_none());
    fs::write(src.join("pack.mcmeta"), b"{}").unwrap();
    let c = |p: &std::path::Path| CString::new(p.to_str().unwrap()).unwrap();
    assert!(unsafe { rc_stage_pack(c(&src).as_ptr(), c(&dst).as_ptr(), false) });
    assert!(dst.join("pack.mcmeta").is_file());
    fs::create_dir_all(src.join("shaders")).unwrap();
    assert!(!unsafe { rc_stage_pack(c(&src).as_ptr(), c(&dst).as_ptr(), true) });
    let fresh = tmp.join("shader");
    assert!(unsafe { rc_stage_pack(c(&src).as_ptr(), c(&fresh).as_ptr(), true) });
    assert!(fresh.join("shaders").is_dir());
    fs::create_dir_all(src.join("Wrapped/shaders")).unwrap();
    let nested = tmp.join("nested");
    assert!(unsafe { rc_stage_pack(c(&src).as_ptr(), c(&nested).as_ptr(), true) });
    assert!(nested.join("shaders").is_dir());
    fs::remove_dir_all(tmp).unwrap();
}
