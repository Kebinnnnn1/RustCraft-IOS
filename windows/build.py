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
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "mobile"))
from port import BASE, DIGEST, PATCH, REV, VOICE, stage_voice

LAUNCHER = ROOT / "windows" / "launcher"


def collect_setup(tree, output, arch, env):
    """Stage only inputs needed by the client, preparer and WebView."""
    setup = output / "SetupFiles"
    setup.mkdir()
    shutil.copy2(tree / "research-lock.json", setup)
    rel = Path("mods/horizon/src/test/java/dev/horizonlab/parity")
    shutil.copytree(tree / rel, setup / rel)
    shutil.copytree(tree / "LICENSES", setup / "LICENSES")
    notices = output / "Launcher-Licenses"
    notices.mkdir()
    for family in ("arvo", "poppins"):
        shutil.copyfile(LAUNCHER / "fonts" / f"{family}-OFL.txt", notices / f"{family}-OFL.txt")
    go_root = subprocess.check_output(["go", "env", "GOROOT"], cwd=LAUNCHER, env=env, text=True)
    shutil.copy2(Path(go_root.strip()) / "LICENSE", notices / "go.txt")
    for dep, path in [
        ("github.com/jchv/go-webview2", "LICENSE"),
        ("github.com/jchv/go-webview2", "webviewloader/sdk/LICENSE.txt"),
        ("github.com/jchv/go-winloader", "LICENSE.md"),
        ("golang.org/x/sys", "LICENSE"),
        ("golang.org/x/net", "LICENSE"),
        ("github.com/yuin/goldmark", "LICENSE"),
        ("github.com/pelletier/go-toml/v2", "LICENSE"),
    ]:
        directory = subprocess.check_output(["go", "list", "-m", "-f", "{{.Dir}}", dep],
                                            cwd=LAUNCHER, env=env, text=True).strip()
        if not directory:
            raise RuntimeError(f"Missing Go module {dep}")
        name = "WebView2Loader" if "/" in path else dep.replace("/", "-")
        shutil.copyfile(Path(directory) / path, notices / (name + ".txt"))
        if name == "WebView2Loader":
            loader = Path(directory) / "webviewloader/sdk" / arch / "WebView2Loader.dll"
            shutil.copyfile(loader, output / loader.name)
    shutil.copy2(ROOT / "windows/README.md", output)
    for name in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
        shutil.copy2(tree / name, output)


def pack_runtime(runtime, archive):
    """Build in a fresh directory. Never include a player's game folder."""
    with zipfile.ZipFile(archive, "w") as bundle:
        for path in sorted(runtime.rglob("*")):
            if not path.is_file():
                continue
            info = zipfile.ZipInfo.from_file(path, path.relative_to(runtime).as_posix())
            info.compress_type = zipfile.ZIP_DEFLATED
            with path.open("rb") as source:
                info.comment = hashlib.file_digest(source, "sha256").hexdigest().encode("ascii")
                source.seek(0)
                with bundle.open(info, "w") as entry:
                    shutil.copyfileobj(source, entry, 1024 * 1024)


def bundle_launcher(tree, runtime, arch, revision, env):
    """Compile a single Windows GUI executable with a compressed native runtime."""
    goarch = {"x64": "amd64", "arm64": "arm64"}[arch]
    host = {k: v for k, v in env.items() if k not in ("GOOS", "GOARCH")}
    target = dict(env, GOOS="windows", GOARCH=goarch, CGO_ENABLED="0")
    output = BASE / f"RustCraft-{arch}.exe"
    subprocess.run(["go", "mod", "download"], cwd=LAUNCHER, env=host, check=True)
    collect_setup(tree, runtime, arch, host)
    with tempfile.TemporaryDirectory(dir=BASE) as temp:
        # Keep both generated files out of the checkout and other architecture builds.
        src = Path(temp) / "launcher"
        shutil.copytree(LAUNCHER, src, ignore=shutil.ignore_patterns("*.syso", "*.exe", "*.zip"))
        pack_runtime(runtime, src / "runtime.zip")
        subprocess.run(["go", "tool", "rsrc", "-ico", "RustCraft.ico", "-arch", goarch,
                        "-o", f"icon_windows_{goarch}.syso"], cwd=src, env=host, check=True)
        built = Path(temp) / output.name
        subprocess.run(["go", "build", "-tags", "bundled", "-trimpath", "-mod=readonly",
                        "-buildvcs=false", "-ldflags", f"-s -w -H=windowsgui -X main.revision={revision} "
                        f"-X main.buildNumber={env.get('GITHUB_RUN_NUMBER', '0')}",
                        "-o", str(built), "."], cwd=src, env=target, check=True)
        subprocess.run([sys.executable, tree / "tools/check_pe_arch.py", arch, built,
                        runtime / "horizon-client.exe", runtime / "horizon-prepare.exe",
                        runtime / "WebView2Loader.dll"], check=True)
        if sys.platform == "win32":
            subprocess.run([built, "--verify-bundle"], check=True, timeout=180)
        built.replace(output)
    return output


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
        patch + repr(FILES).encode() + VOICE.read_bytes() + (VOICE.parent / "voice_windows.rs").read_bytes() + (ROOT / "mobile/port.py").read_bytes() + Path(__file__).read_bytes()).hexdigest()[:12])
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
            stage_voice(tree)
            # WASAPI is already in the lockfile through CPAL. Expose the same
            # bindings to the Windows input worker without updating dependencies.
            render = tree / "crates/horizon-client-render"
            # Isolate COM calls in a small platform crate. The renderer keeps
            # its existing forbid(unsafe_code) boundary.
            capture = tree / "crates/rustcraft-voice"
            (capture / "src").mkdir(parents=True)
            shutil.copy2(VOICE, capture / "src/lib.rs")
            shutil.copy2(VOICE.parent / "voice_windows.rs", capture / "src")
            bindings = 'windows = { version = "0.54", features = ["Win32_Media_Audio", "Win32_System_Com", "Win32_System_Com_StructuredStorage", "Win32_Devices_Properties", "Win32_UI_Shell_PropertiesSystem", "Win32_Media_KernelStreaming", "Win32_Media_Multimedia", "Win32_System_Variant"] }'
            (capture / "Cargo.toml").write_text(
                '[package]\nname = "rustcraft-voice"\nversion = "0.1.0"\nedition = "2024"\n'
                '[dependencies]\n' + bindings + '\n', encoding="utf8")
            manifest = render / "Cargo.toml"
            section = "[target.'cfg(windows)'.dependencies]"
            manifest.write_text(manifest.read_text(encoding="utf8").replace(
                section, section + '\nrustcraft-voice = { path = "../rustcraft-voice" }'), encoding="utf8")
            lib = render / "src/lib.rs"
            lib.write_text(lib.read_text(encoding="utf8").replace(
                'pub mod rustcraft_voice;', 'pub use rustcraft_voice;'), encoding="utf8")
            lock = tree / "Cargo.lock"
            entries = lock.read_text(encoding="utf8")
            pos = entries.index(' "rustix ', entries.index('name = "horizon-client-render"'))
            entries = entries[:pos] + ' "rustcraft-voice",\n' + entries[pos:]
            entries += '\n[[package]]\nname = "rustcraft-voice"\nversion = "0.1.0"\ndependencies = [\n "windows 0.54.0",\n]\n'
            lock.write_text(entries, encoding="utf8")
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
    platform = "x64" if arch == "x86_64" else "arm64"
    env = dict(os.environ, CARGO_TARGET_DIR=str(target), RUSTFLAGS="-C target-feature=+crt-static")
    subprocess.run(["cargo", "test", "--locked", "--manifest-path", "crates/rustcraft-voice/Cargo.toml"],
                   cwd=tree, env=env, check=True)
    subprocess.run(["cargo", "build", "--release", "--locked", "-p", "horizon-game",
                    "--bin", "horizon-client", "-p", "horizon-prepare", "--bin", "horizon-prepare"],
                   cwd=tree, env=env, check=True)
    with tempfile.TemporaryDirectory(dir=BASE) as temp:
        runtime = Path(temp)
        subprocess.run(["cargo", "run", "--locked", "-p", "cargo-horizon-mod", "--",
                        "wasm-std", runtime / "horizon-wasm-std.wasm"], cwd=tree, check=True,
                       env=dict(env, RUSTFLAGS=""))
        for name in ("horizon-client.exe", "horizon-prepare.exe"):
            shutil.copy2(target / "release" / name, runtime)
        revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        output = bundle_launcher(tree, runtime, platform, revision, os.environ.copy())
    print(output)


if __name__ == "__main__":
    main()
