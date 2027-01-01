"""Cross-compile Horizon 26.4 for iOS. Use --bridge for launcher-only development."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import urllib.request

HERE = Path(__file__).resolve().parent
BASE = HERE.parent / "local-build"
SOURCE = BASE / "ios-source"
REV = "9d0612e713645c0a356d58549328d73188e1ace4"
DIGEST = "8fa059e22f18920adb74c6a176701f093b29863035472f0829f4be1e0ca16d96"
TARGET = "aarch64-apple-ios"
PATCH = HERE / "ios-engine.patch"


def windows_ios_tools(env):
    """Use Zig's Clang and Darwin headers for the native dependency objects only."""
    zig = BASE / "zig-tools/ziglang/zig.exe"
    if not zig.is_file() or subprocess.check_output([zig, "version"]).strip() != b"0.14.1":
        raise SystemExit("Run python -m pip install --target local-build/zig-tools ziglang==0.14.1")
    # cc-rs normally invokes xcrun for the SDK and deployment flags.
    env.update(CRATE_CC_NO_DEFAULTS="1",
               CC_aarch64_apple_ios=str(HERE / "tools/ios-clang.cmd"),
               AR_aarch64_apple_ios=str(HERE / "tools/ios-ar.cmd"),
               CFLAGS_aarch64_apple_ios="-O2 -fPIC -DRING_CORE_NOSTDLIBINC=1")


def verify_library(lib, game=False):
    """Confirm device Mach-O objects for each expected crate in the BSD archive."""
    missing = {b"horizon_world", b"horizon_core", b"horizon_protocol"}
    if game:
        missing.update({b"horizon_game", b"horizon_client", b"horizon_client_render",
                        b"wgpu", b"wgpu_hal", b"ring", b"wasmtime"})
    else:
        missing.add(b"rustcraft_ios")
    with lib.open("rb") as stream:
        if stream.read(8) != b"!<arch>\n":
            raise ValueError("Expected a static archive")
        while missing and (header := stream.read(60)):
            size = int(header[48:58])
            data = stream.read(size)
            stream.read(size % 2)
            if not header.startswith(b"#1/"):
                continue
            length = int(header[3:16])
            crate = data[:length].rstrip(b"\0").split(b"-")[0]
            obj = memoryview(data)[length:]
            if crate not in missing or obj[:8] != bytes.fromhex("cffaedfe0c000001"):
                continue
            offset = 32
            for _ in range(struct.unpack_from("<I", obj, 16)[0]):
                cmd, length, platform = struct.unpack_from("<III", obj, offset)
                # LC_VERSION_MIN_IPHONEOS or LC_BUILD_VERSION with PLATFORM_IOS.
                if cmd == 0x25 or (cmd == 0x32 and platform == 2):
                    missing.remove(crate)
                    break
                offset += length
    if missing:
        raise ValueError(f"Missing ARM64 iOS objects for {missing}")


VOICE = HERE / "voice.rs"


def stage_voice(tree):
    """Expose only the Suite's in-memory requests, never world or bulk files."""
    render = tree / "crates/horizon-client-render/src"
    shutil.copyfile(VOICE, render / "rustcraft_voice.rs")
    lib = render / "lib.rs"
    cfg = '#[cfg(all(any(windows, target_os = "ios"), feature = "audio"))]'
    code = lib.read_text(encoding="utf8")
    if "pub mod rustcraft_voice;" not in code:
        lib.write_text(code + f"\n{cfg}\npub mod rustcraft_voice;\n", encoding="utf8")
    service = tree / "crates/horizon-client/src/game/modding/native_config_files.rs"
    code = service.read_text(encoding="utf8")
    anchor = "    read_for(root, file, mod_id)"
    if code.count(anchor) != 1:
        raise ValueError("Horizon config service changed")
    hook = f"""    {cfg}
    if !root.bulk && mod_id == "rustcraft_suite"
        && let Some(reply) = horizon_client_render::rustcraft_voice::request(file.as_str())
    {{
        return Ok(reply);
    }}
"""
    if hook not in code:
        service.write_text(code.replace(anchor, hook + anchor), encoding="utf8")


def prepare():
    BASE.mkdir(exist_ok=True)
    # Keep git apply relative to the extracted engine, even inside Actions' checkout.
    patch_env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(BASE.resolve()))
    if not SOURCE.exists():
        archive = BASE / "dec14.zip"
        with tempfile.TemporaryDirectory(dir=BASE) as temp:
            temp = Path(temp)
            if not archive.exists():
                urllib.request.urlretrieve(
                    f"https://codeload.github.com/horizon-rust/horizon/zip/{REV}", temp / "source.zip"
                )
                archive = temp / "source.zip"
            if hashlib.sha256(archive.read_bytes()).hexdigest() != DIGEST:
                raise ValueError("Unexpected source archive SHA-256")
            shutil.unpack_archive(archive, temp)
            tree = temp / f"horizon-{REV}"
            subprocess.run(["git", "apply", str(PATCH)], cwd=tree, env=patch_env, check=True)
            tree.rename(SOURCE)
    # A stale or edited staging tree should never silently replace the PC source.
    subprocess.run(["git", "apply", "--reverse", "--check", str(PATCH)],
                   cwd=SOURCE, env=patch_env, check=True)
    def pin(path):
        return json.loads(path.read_text(encoding="utf-8"))["minecraft"]
    if pin(SOURCE / "research-lock.json") != pin(HERE.parent / "engine/research-lock.json"):
        raise ValueError("PC resource metadata differs")
    stage_voice(SOURCE)
    bridge = SOURCE / "crates/rustcraft-ios"
    ios_input = SOURCE / "crates/horizon-client/src/ios_input.rs"
    if not ios_input.exists() or ios_input.read_bytes() != (HERE / "ios_input.rs").read_bytes():
        shutil.copyfile(HERE / "ios_input.rs", ios_input)
    (bridge / "src").mkdir(parents=True, exist_ok=True)
    for src, dst in [("engine.Cargo.toml", "Cargo.toml"), ("engine.rs", "engine.rs"),
                     ("src/lib.rs", "src/lib.rs"), ("ios_input.rs", "ios_input.rs")]:
        if not (bridge / dst).exists() or (HERE / src).read_bytes() != (bridge / dst).read_bytes():
            shutil.copyfile(HERE / src, bridge / dst)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--bridge", action="store_true", help="Build only the launcher's C interface")
    group.add_argument("--with-client", action="store_true", help="Build the C interface and game together")
    group.add_argument("--check-game", action="store_true", help="Check the full game library")
    group.add_argument("--check-platform", action="store_true", help="Check the input and Metal dependencies")
    group.add_argument("--test-region", type=Path, help="Run host tests on a disposable .mca file")
    parser.add_argument("--offline", action="store_true", help="Use cached Cargo dependencies")
    args = parser.parse_args()
    prepare()
    env = dict(os.environ, HORIZON_GAME_BUILD_ID=REV, RUSTFLAGS="-Zthreads=2")
    cache = BASE / "pc-source/target"
    env.setdefault("CARGO_TARGET_DIR", str(cache if cache.is_dir() else SOURCE / "target"))
    if os.name == "nt" and not (args.test_region or args.bridge or args.check_platform):
        windows_ios_tools(env)
    flags = ["-j3", "--locked"] + (["--offline"] if args.offline else [])
    if args.test_region:
        env["RC_TEST_REGION"] = str(args.test_region.resolve(strict=True))
        cmd = ["test", "-p", "rustcraft-ios", *flags, "--", "--nocapture"]
    elif args.check_game:
        cmd = ["check", "--target", TARGET, "-p", "horizon-game",
               "--lib", "--no-default-features", *flags]
    elif args.check_platform:
        cmd = ["check", "--target", TARGET, "-p", "horizon-client-input", "-p", "horizon-hdr", *flags]
    elif args.bridge or args.with_client:
        features = ["--features", "client"] if args.with_client else []
        cmd = ["build", "--target", TARGET, "-p", "rustcraft-ios", *features, *flags]
    else:
        cmd = ["rustc", "--target", TARGET, "-p", "horizon-game", "--lib",
               "--crate-type", "staticlib", "--no-default-features", *flags]
    print("cargo", *cmd, flush=True)
    result = subprocess.run(["cargo", *cmd], cwd=SOURCE, env=env)
    if result.returncode:
        raise SystemExit(result.returncode)
    if cmd[0] == "rustc":
        lib = SOURCE / env["CARGO_TARGET_DIR"] / TARGET / "debug/libhorizon_game.a"
        verify_library(lib, game=True)
        print("Horizon client archive (requires iOS lifecycle integration):", lib)
    if args.bridge or args.with_client:
        lib = SOURCE / env["CARGO_TARGET_DIR"] / TARGET / "debug/librustcraft_ios.a"
        verify_library(lib)
        if args.with_client:
            verify_library(lib, game=True)
        output = HERE / "target" / TARGET / "debug"
        output.mkdir(parents=True, exist_ok=True)
        if lib.resolve() != (output / lib.name).resolve():
            shutil.copy2(lib, output)
        if args.with_client:
            # The loader looks beside the executable for the matching shared
            # Wasm member. Generate it from this exact engine checkout.
            wasm = output / "horizon-wasm-std.wasm"
            subprocess.run(["cargo", "run", *flags, "-p", "cargo-horizon-mod",
                            "--", "wasm-std", str(wasm.resolve())],
                           cwd=SOURCE, env=env, check=True)
            with wasm.open("rb") as member:
                if member.read(8) != b"\x00asm\x01\x00\x00\x00":
                    raise ValueError("Invalid Horizon Wasm standard library")
        print("Launcher and client:" if args.with_client else "Launcher bridge only:", output / lib.name)


if __name__ == "__main__":
    main()
