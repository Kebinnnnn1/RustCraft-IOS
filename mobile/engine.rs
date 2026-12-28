//! Rust entry points for the native app. Linked with the pinned engine crates.
#[path = "src/lib.rs"]
mod controls;

use std::{ffi::CStr, os::raw::c_char, path::Path};

const _: () = assert!(horizon_protocol::PROTOCOL_VERSION == 778);
const _: () = assert!(horizon_world::DATA_VERSION == 5136);

type Overlay = extern "C" fn(*mut std::ffi::c_void, bool);

/// # Safety
/// Called once on the main thread before UIApplicationMain. The callback must
/// remain valid for the app lifetime. Paths and player are UTF-8 C strings.
#[no_mangle]
pub unsafe extern "C" fn rc_run_client(
    game_dir: *const c_char,
    resources: *const c_char,
    player: *const c_char,
    overlay: Overlay,
) -> i32 {
    let status = unsafe { rc_validate_client(game_dir, resources, player, std::ptr::null()) };
    if status != 1 || player.is_null() {
        return status;
    }
    #[cfg(all(feature = "client", target_os = "ios"))]
    {
        let path = |p| unsafe { CStr::from_ptr(p) }.to_str().ok();
        let (Some(dir), Some(root), Some(name)) = (path(game_dir), path(resources), path(player))
        else {
            return 0;
        };
        let Ok(startup) =
            horizon_game::prepare_ios(Path::new(dir), Path::new(root), Some(name), None)
        else {
            return 0;
        };
        horizon_game::ios_input::register(overlay);
        horizon_game::run_ios(startup);
    }
    let _ = overlay;
    0
}

#[no_mangle]
pub extern "C" fn rc_client_input(kind: u32, mask: u32, x: f64, y: f64) {
    #[cfg(all(feature = "client", target_os = "ios"))]
    horizon_game::ios_input::submit(kind, mask, x, y);
    let _ = (kind, mask, x, y);
}

/// Validate the app's launch parameters without entering the desktop event loop.
/// # Safety
/// Non-null arguments must point to NUL-terminated UTF-8 strings for this call.
#[no_mangle]
pub unsafe extern "C" fn rc_validate_client(
    game_dir: *const c_char,
    resources: *const c_char,
    name: *const c_char,
    server: *const c_char,
) -> i32 {
    #[cfg(all(feature = "client", target_os = "ios"))]
    {
        let read = |ptr: *const c_char| {
            if ptr.is_null() {
                return Ok("");
            }
            unsafe { CStr::from_ptr(ptr) }.to_str()
        };
        let (Ok(dir), Ok(root), Ok(player), Ok(host)) =
            (read(game_dir), read(resources), read(name), read(server))
        else {
            return 0;
        };
        let dir = Path::new(dir);
        let root = Path::new(root);
        if !dir.is_dir() || !root.join("horizon-resources.json").is_file() {
            return 0;
        }
        i32::from(horizon_game::prepare_ios(dir, root, Some(player), Some(host)).is_ok())
    }
    #[cfg(not(all(feature = "client", target_os = "ios")))]
    {
        let _ = (game_dir, resources, name, server);
        -1
    }
}

#[no_mangle]
pub extern "C" fn rc_protocol_version() -> i32 {
    horizon_protocol::PROTOCOL_VERSION
}

#[no_mangle]
pub extern "C" fn rc_world_version() -> i32 {
    horizon_world::DATA_VERSION
}

/// # Safety
/// The path must be null or a valid NUL-terminated UTF-8 string for this call.
#[no_mangle]
pub unsafe extern "C" fn rc_region_chunks(path: *const c_char) -> i32 {
    if path.is_null() {
        return -1;
    }
    let Ok(path) = unsafe { CStr::from_ptr(path) }.to_str() else {
        return -1;
    };
    match horizon_world::region::RegionFile::open(Path::new(path)) {
        Ok(region) => region.chunks().count() as i32,
        Err(_) => -1,
    }
}

/// Total packet size including prefix, 0 if incomplete, -1 on invalid input.
#[no_mangle]
pub extern "C" fn rc_packet_size(first: u8, second: u8, third: u8, available: u8) -> i32 {
    let bytes = [first, second, third];
    match horizon_protocol::frame::header(&bytes[..available.min(3) as usize]) {
        Ok(Some((prefix, body))) => (prefix + body) as i32,
        Ok(None) => 0,
        Err(_) => -1,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn packet_framing() {
        assert_eq!(rc_packet_size(128, 1, 0, 1), 0);
        assert_eq!(rc_packet_size(128, 1, 0, 2), 130);
        assert_eq!(rc_packet_size(0, 0, 0, 1), -1);
    }
    #[test]
    fn read_pc_save() {
        let path = std::env::var("RC_TEST_REGION").expect("supply a PC region file");
        let path = std::ffi::CString::new(path).unwrap();
        let count = unsafe { rc_region_chunks(path.as_ptr()) };
        assert!(
            (1..=1024).contains(&count),
            "unexpected chunk count {count}"
        );
        println!("PC region contains {count} chunks");
    }
}
