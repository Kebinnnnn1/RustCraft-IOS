//! Rust entry points for the native app. Linked with the pinned engine crates.
#[path = "src/lib.rs"]
mod controls;

use std::{ffi::CStr, os::raw::c_char, path::Path};

const _: () = assert!(horizon_protocol::PROTOCOL_VERSION == 778);
const _: () = assert!(horizon_world::DATA_VERSION == 5136);

type Overlay = extern "C" fn(*mut std::ffi::c_void, u8);

use std::sync::atomic::{AtomicI32, Ordering};
static UNPACK_PERCENT: AtomicI32 = AtomicI32::new(-1);

#[no_mangle]
pub extern "C" fn rc_unpack_percent() -> i32 {
    UNPACK_PERCENT.load(Ordering::Relaxed)
}

#[no_mangle]
pub extern "C" fn rc_set_performance(scale: u32, fps: u32, chunks: u32, textures: u32, particles: u32, dynamic: bool) {
    #[cfg(all(feature = "client", target_os = "ios"))]
    horizon_game::ios_input::configure(scale, fps, chunks, textures, particles, dynamic);
    let _ = (scale, fps, chunks, textures, particles, dynamic);
}

fn unpack_resources(archive: &Path, staging: &Path) -> Result<(), Box<dyn std::error::Error>> {
    use std::fs::{self, File};
    use std::io::{self, Read};
    use std::path::Component;
    let mut zip = zip::ZipArchive::new(File::open(archive)?)?;
    if zip.len() > 100_000 {
        return Err("Too many entries".into());
    }
    fs::create_dir(staging)?;
    let mut remaining = 4_u64 * 1024 * 1024 * 1024;
    for index in 0..zip.len() {
        UNPACK_PERCENT.store((index * 100 / zip.len()) as i32, Ordering::Relaxed);
        let entry = zip.by_index(index)?;
        let path = entry.enclosed_name().ok_or("Invalid path")?;
        if entry.is_symlink()
            || path.components().count() > 64
            || !path.components().all(|c| matches!(c, Component::Normal(_)))
        {
            return Err("Unsafe resource entry".into());
        }
        if entry.is_dir() || path.starts_with("__MACOSX") {
            continue;
        }
        let size = entry.size();
        remaining = remaining
            .checked_sub(size)
            .ok_or("Unpacked data exceeds limit")?;
        let target = staging.join(path);
        fs::create_dir_all(target.parent().ok_or("Missing parent")?)?;
        let mut dest = File::create_new(target)?;
        if io::copy(&mut entry.take(size + 1), &mut dest)? != size {
            return Err("Incomplete resource".into());
        }
    }
    Ok(())
}

/// # Safety
/// Both paths are NUL-terminated UTF-8 for this call. The staging directory
/// must be a fresh child of the app's private import directory.
#[no_mangle]
pub unsafe extern "C" fn rc_unpack_resources(
    archive: *const c_char,
    staging: *const c_char,
) -> bool {
    if archive.is_null() || staging.is_null() {
        return false;
    }
    let (Ok(src), Ok(dst)) = (
        unsafe { CStr::from_ptr(archive) }.to_str(),
        unsafe { CStr::from_ptr(staging) }.to_str(),
    ) else {
        return false;
    };
    let result = unpack_resources(Path::new(src), Path::new(dst));
    UNPACK_PERCENT.store(-1, Ordering::Relaxed);
    result.is_ok()
}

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

#[no_mangle]
pub extern "C" fn rc_hotbar_slot(x: f64, y: f64) -> i32 {
    #[cfg(all(feature = "client", target_os = "ios"))]
    { horizon_game::ios_input::hotbar_slot(x, y) }
    #[cfg(not(all(feature = "client", target_os = "ios")))]
    { let _ = (x, y); -1 }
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
    fn read_horizon_mod_id() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../horizon-mod-package/tests/index/coords_hud-0.1.0.hmod");
        let path = std::ffi::CString::new(path.to_str().unwrap()).unwrap();
        let mut out = [0; 64];
        assert!(unsafe { rc_mod_id(path.as_ptr(), out.as_mut_ptr(), 64) });
        assert_eq!(unsafe { CStr::from_ptr(out.as_ptr()) }.to_bytes(), b"coords_hud");
        assert!(!unsafe { rc_mod_id(path.as_ptr(), out.as_mut_ptr(), 4) });
        assert_eq!(out[3], 0);
    }

    #[test]
    fn import_fixture() {
        let Some(dir) = std::env::var_os("RC_ZIP_TEST_DIR") else {
            return;
        };
        let dir = Path::new(&dir);
        assert!(unpack_resources(&dir.join("invalid.zip"), &dir.join("bad")).is_err());
        assert!(!dir.join("outside").exists());
        unpack_resources(&dir.join("resources.zip"), &dir.join("good")).unwrap();
        for entry in [
            "horizon-resources.json",
            "data",
            "assets",
            "worldgen",
            "asset-index.json",
            "block-tags.json",
        ] {
            assert!(dir.join("good").join(entry).exists(), "{entry}");
        }
    }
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

#[no_mangle]
pub extern "C" fn rc_disable_profile() {
    #[cfg(all(feature = "client", target_os = "ios"))]
    horizon_game::ios_input::disable_profile();
}

/// # Safety
/// out must reference at least ten writable floats on the main thread.
#[no_mangle]
pub unsafe extern "C" fn rc_frame_stats(out: *mut f32) {
    if out.is_null() { return; }
    #[cfg(all(feature = "client", target_os = "ios"))]
    let values = horizon_game::ios_input::diagnostics();
    #[cfg(not(all(feature = "client", target_os = "ios")))]
    let values = [0f32; 10];
    unsafe { std::ptr::copy_nonoverlapping(values.as_ptr(), out, values.len()); }
}

/// # Safety
/// out must reference at least 24 writable floats on the main thread.
#[no_mangle]
pub unsafe extern "C" fn rc_pacing_stats(out: *mut f32) {
    if out.is_null() { return; }
    #[cfg(all(feature = "client", target_os = "ios"))]
    let values = horizon_game::ios_input::pacing_stats();
    #[cfg(not(all(feature = "client", target_os = "ios")))]
    let values = [0f32; 24];
    unsafe { std::ptr::copy_nonoverlapping(values.as_ptr(), out, values.len()); }
}

#[no_mangle]
pub extern "C" fn rc_thermal(level: u32) {
    #[cfg(all(feature = "client", target_os = "ios"))]
    horizon_game::ios_input::thermal(level);
    let _ = level;
}

#[no_mangle]
pub extern "C" fn rc_device_memory(mib: u32) {
    #[cfg(all(feature = "client", target_os = "ios"))]
    horizon_game::ios_input::device_memory(mib);
    let _ = mib;
}

/// # Safety
/// path is a NUL-terminated local staging path, output holds capacity writable bytes.
#[no_mangle]
pub unsafe extern "C" fn rc_mod_id(path: *const c_char, output: *mut c_char, capacity: u32) -> bool {
    if path.is_null() || output.is_null() || capacity == 0 {
        return false;
    }
    let result = unsafe { CStr::from_ptr(path) }.to_str()
        .map_err(|_| "Invalid file path.".to_owned())
        .and_then(|path| horizon_mod_package::Package::read(Path::new(path)))
        .and_then(|package| {
            if package.is_native() {
                Err("Native mods must be compiled into the game and cannot be imported on iOS.".to_owned())
            } else {
                Ok(package.manifest.id)
            }
        });
    let valid = result.is_ok();
    let message = result.unwrap_or_else(|reason| reason);
    let n = message.len().min(capacity as usize - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(message.as_ptr(), output.cast::<u8>(), n);
        *output.add(n) = 0;
    }
    valid && n == message.len()
}

/// # Safety
/// out must reference at least three writable floats.
#[no_mangle]
pub unsafe extern "C" fn rc_audio_stats(out: *mut f32) {
    if out.is_null() { return; }
    #[cfg(all(feature = "client", target_os = "ios"))]
    let values = horizon_game::ios_input::audio_stats();
    #[cfg(not(all(feature = "client", target_os = "ios")))]
    let values = [0f32; 3];
    unsafe { std::ptr::copy_nonoverlapping(values.as_ptr(), out, values.len()); }
}

// Synchronous enumeration. Strings are borrowed only for the duration of emit.
// Swift runs this on a worker and copies the rows before updating the UI.
#[no_mangle]
pub unsafe extern "C" fn rc_game_entries(
    root: *const c_char,
    servers: bool,
    context: *mut std::ffi::c_void,
    emit: extern "C" fn(*mut std::ffi::c_void, *const c_char, *const c_char, u16),
) {
    #[cfg(all(feature = "client", target_os = "ios"))]
    {
        use horizon_game::ios_input::{list_worlds, servers_file};
        use horizon_protocol::servers as saved;
        use std::ffi::CString;
        if root.is_null() { return; }
        let Ok(path) = (unsafe { CStr::from_ptr(root) }).to_str() else { return };
        let saves = Path::new(path).join("saves");
        let row = |name: String, detail: String, port| {
            let name = CString::new(name.replace('\0', "�")).unwrap_or_default();
            let detail = CString::new(detail).unwrap_or_default();
            emit(context, name.as_ptr(), detail.as_ptr(), port);
        };
        if servers {
            let entries = {
                let _guard = saved::lock();
                saved::load(&servers_file(&saves))
            };
            for entry in entries {
                if let Some((host, port)) = saved::parse_address(&entry.ip) {
                    row(entry.name, host, port);
                }
            }
        } else {
            for world in list_worlds(&saves) {
                row(world.name, world.folder, 0);
            }
        }
    }
    let _ = (root, servers, context, emit);
}

/// # Safety
/// A non-null route is a NUL-terminated UTF-8 input name valid for this call.
#[no_mangle]
pub unsafe extern "C" fn rc_microphone(route: *const c_char, speaker: bool) {
    #[cfg(all(feature = "client", target_os = "ios"))]
    {
        let name = if route.is_null() { None } else {
            unsafe { CStr::from_ptr(route) }.to_str().ok()
        };
        horizon_game::ios_input::set_route(name, speaker);
    }
    let _ = (route, speaker);
}
