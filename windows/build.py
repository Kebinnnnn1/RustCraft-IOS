"""Stage the pinned desktop engine and build for the native Windows MSVC host."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "mobile"))
from port import BASE, DIGEST, PATCH, REV

# Share engine hunks, never the mobile manifests, bridge or platform entry points.
FILES = [
    "horizon-client/src/game.rs",
    "horizon-client/src/game/entities/passengers.rs",
    "horizon-client/src/game/mobs/natural_spawning.rs",
    "horizon-client/src/game/runtime/frame_autotune.rs",
    "horizon-client/src/game/world/world_update.rs",
    "horizon-client/src/mobs/seen_grid.rs",
    "horizon-client-gameplay/src/entity_occlusion.rs",
    "horizon-client-input/src/window.rs",
    *("horizon-client-render/src/" + name for name in (
        "audio.rs", "chunk.rs", "dynamic_resolution.rs", "gfx.rs", "graphics_ui.rs",
        "hud.rs", "light.rs", "streaming.rs", "gfx/arena.rs", "gfx/occlusion.rs",
        "gfx/pack_post.rs", "gfx/pack_post/targets.rs", "gfx/stars.rs",
    )),
]


def prepare(archive):
    BASE.mkdir(exist_ok=True)
    patch = PATCH.read_bytes()
    includes = []
    for name in FILES:
        path = "crates/" + name
        if patch.count(f"--- a/{path}\n".encode()) != 1:
            raise ValueError(f"Expected one shared patch for {path}")
        includes.append("--include=" + path)
    env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(BASE.resolve()))
    dest = BASE / ("windows-" + REV[:8] + "-" + hashlib.sha256(
        patch + repr(FILES).encode()).hexdigest()[:12])
    if not dest.exists():
        with tempfile.TemporaryDirectory(dir=BASE) as tmp:
            if archive is None:
                archive = Path(tmp) / "source.zip"
                urllib.request.urlretrieve(
                    f"https://codeload.github.com/horizon-rust/horizon/zip/{REV}", archive)
            if hashlib.sha256(archive.read_bytes()).hexdigest() != DIGEST:
                raise ValueError("Unexpected Horizon source SHA-256")
            shutil.unpack_archive(archive, tmp)
            tree = Path(tmp) / f"horizon-{REV}"
            subprocess.run(["git", "apply", *includes, PATCH], cwd=tree, env=env, check=True)
            tree.rename(dest)
    subprocess.run(["git", "apply", "--reverse", "--check", *includes, PATCH],
                   cwd=dest, env=env, check=True)
    def metadata(folder):
        return json.loads((folder / "research-lock.json").read_text(encoding="utf8"))["minecraft"]
    if metadata(dest) != metadata(ROOT / "engine"):
        raise ValueError("PC resource metadata differs")
    return dest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, help="Use a local copy of the pinned zip")
    parser.add_argument("--prepare-only", action="store_true")
    args = parser.parse_args()
    tree = prepare(args.archive)
    print(tree, flush=True)
    if args.prepare_only:
        return
    host = subprocess.check_output(["rustc", "-vV"], text=True)
    arch = next((name for name in ("x86_64", "aarch64")
                 if f"host: {name}-pc-windows-msvc" in host), None)
    if not arch or sys.platform != "win32":
        raise SystemExit("Use native Windows x64 or ARM64 with the MSVC Rust toolchain.")
    target = BASE / ("target-" + arch)
    output = BASE / ("RustCraft-Windows-" + arch)
    env = dict(os.environ, CARGO_TARGET_DIR=str(target), RUSTFLAGS="-C target-feature=+crt-static")
    subprocess.run(["cargo", "build", "--release", "--locked", "-p", "horizon-game",
                    "--bin", "horizon-client", "-p", "horizon-prepare", "--bin", "horizon-prepare"],
                   cwd=tree, env=env, check=True)
    output.mkdir(exist_ok=True)
    subprocess.run(["cargo", "run", "--locked", "-p", "cargo-horizon-mod", "--",
                    "wasm-std", output / "horizon-wasm-std.wasm"], cwd=tree, check=True,
                   env=dict(env, RUSTFLAGS=""))
    for program in ("horizon-client.exe", "horizon-prepare.exe"):
        shutil.copy2(target / "release" / program, output)
    shutil.copy2(tree / "LICENSE", output)
    shutil.copy2(tree / "THIRD_PARTY_NOTICES.md", output)
    shutil.copy2(ROOT / "windows/README.md", output)
    print(output)


if __name__ == "__main__":
    main()
