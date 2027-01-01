"""Offline structural checks. These do not substitute for type checking with the iOS SDK."""
from pathlib import Path
import argparse
import ctypes as c
import json
import math
import plistlib
import re
import struct

from openstep_parser import OpenStepDecoder
from PIL import Image
from tree_sitter import Language, Parser
import tree_sitter_swift

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/RustCraft"
ABI = {"rc_microphone", "rc_hotbar_slot", "rc_game_entries", "rc_audio_stats", "rc_mod_id", "rc_split_input", "rc_world_version", "rc_protocol_version", "rc_region_chunks", "rc_packet_size",
       "rc_gesture", "rc_validate_client", "rc_run_client", "rc_client_input", "rc_unpack_resources", "rc_stage_pack", "rc_unpack_percent", "rc_set_performance", "rc_disable_profile", "rc_frame_stats", "rc_pacing_stats", "rc_thermal", "rc_device_memory"}


def check_device_archive(archive):
    """Inspect every object, including non-Rust dependencies, without loading the game."""
    required = {b"horizon_game", b"horizon_client", b"horizon_client_render",
                b"rustcraft_ios", b"wgpu_hal", b"horizon_protocol", b"horizon_world"}
    count = 0
    with archive.open("rb") as stream:
        assert stream.read(8) == b"!<arch>\n"
        while header := stream.read(60):
            assert len(header) == 60 and header.startswith(b"#1/")
            size = int(header[48:58])
            length = int(header[3:16])
            name = stream.read(length).rstrip(b"\0")
            end = stream.tell() + size - length
            if not name.startswith(b"__.SYMDEF"):
                obj = stream.read(32)
                assert obj[:8] == bytes.fromhex("cffaedfe0c000001"), name
                assert struct.unpack_from("<I", obj, 12)[0] == 1, name
                for _ in range(struct.unpack_from("<I", obj, 16)[0]):
                    cmd, n, platform = struct.unpack("<III", stream.read(12))
                    assert n >= 12 and stream.tell() + n - 12 <= end, name
                    if cmd == 0x25 or (cmd == 0x32 and platform == 2):
                        break
                    stream.seek(n - 12, 1)
                else:
                    raise AssertionError(f"Missing iOS device version in {name!r}")
                count += 1
                required.discard(name.split(b"-")[0])
            stream.seek(end + size % 2)
        assert stream.tell() == archive.stat().st_size
    assert not required, required
    print(f"Verified all {count} ARM64 iPhone objects in the combined archive.")


def check_project(client=False):
    with (ROOT / "ios/RustCraft.xcodeproj/project.pbxproj").open() as stream:
        project = OpenStepDecoder.ParseFromFile(stream)
    objects = project["objects"]
    target = objects[objects[project["rootObject"]]["targets"][0]]
    files = {objects[objects[f]["fileRef"]]["path"] for phase in target["buildPhases"]
             for f in objects[phase]["files"]}
    assert files == {f.name for f in APP.glob("*.swift")} | {"Assets.xcassets"}
    for key in objects[target["buildConfigurationList"]]["buildConfigurations"]:
        spec = objects[key]["buildSettings"]
        assert spec["SWIFT_OBJC_BRIDGING_HEADER"] == "$(SRCROOT)/../Engine.h"
        assert "-lrustcraft_ios" in spec["OTHER_LDFLAGS"]
        for framework in ("Metal", "QuartzCore", "CoreGraphics", "UIKit", "Foundation", "CoreFoundation"):
            assert framework in spec["OTHER_LDFLAGS"], framework
        assert spec["SUPPORTED_PLATFORMS"] == "iphoneos"
        assert spec["INFOPLIST_FILE"] == "RustCraft/Info.plist"
    info = plistlib.loads((APP / "Info.plist").read_bytes())
    mods = [entry for entry in info["UTImportedTypeDeclarations"]
            if "hmod" in entry["UTTypeTagSpecification"].get("public.filename-extension", [])]
    assert len(mods) == 1 and "public.data" in mods[0]["UTTypeConformsTo"]
    assert f'UTType(importedAs: "{mods[0]["UTTypeIdentifier"]}")' in (APP / "RustCraftApp.swift").read_text()
    assert info["NSLocalNetworkUsageDescription"]
    assert info["NSMicrophoneUsageDescription"]
    assert "UIApplicationSceneManifest" not in info, "winit owns the single UIKit window"
    assert set(info["UISupportedInterfaceOrientations"]) == {
        "UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft",
        "UIInterfaceOrientationLandscapeRight"}
    for path in (APP / "Assets.xcassets").rglob("Contents.json"):
        for asset in json.loads(path.read_text()).get("images", []):
            with Image.open(path.parent / asset["filename"]) as im:
                if asset.get("size") == "1024x1024":
                    assert im.size == (1024, 1024) and im.mode == "RGB"
                im.verify()
    parser = Parser(Language(tree_sitter_swift.language()))
    sources = sorted(APP.glob("*.swift"))
    for f in sources:
        assert not parser.parse(f.read_bytes()).root_node.has_error, f
    names = r'\brc_[a-z_]+'
    assert set(re.findall(names, ''.join(f.read_text() for f in sources))) == ABI
    assert set(re.findall(names, ''.join(f.read_text() for f in ROOT.glob("*.h")))) == ABI
    archive = ROOT / "target/aarch64-apple-ios/debug/librustcraft_ios.a"
    with archive.open("rb") as f:
        assert f.read(8) == b"!<arch>\n"
        header = f.read(60)
        symbols = f.read(int(header[48:58]))
        assert symbols.startswith(b"__.SYMDEF")
        for name in ABI:
            assert b"_" + name.encode() + b"\0" in symbols, name
    print(f"Project, plist, artwork, {len(sources)} Swift syntax trees and {len(ABI)} iOS archive exports verified.")
    if client:
        check_device_archive(archive)


class Frame(c.Structure):
    _fields_ = [(k, c.c_float) for k in ("right", "forward", "yaw", "pitch")] + [("actions", c.c_uint32)]


def check_host(path, region):
    lib = c.CDLL(str(path.resolve()))
    assert lib.rc_protocol_version() == 778 and lib.rc_world_version() == 5136
    lib.rc_split_input.restype = Frame
    lib.rc_split_input.argtypes = [c.c_uint32, c.c_float, c.c_float, c.c_float]
    for mask in range(512):
        frame = lib.rc_split_input(mask, 2, -3, 0.125)
        assert math.hypot(frame.right, frame.forward) <= 1.000001
        assert frame.actions == mask & 0x1f0
        assert (frame.yaw, frame.pitch) == (0.25, 0.375)
        assert (frame.forward > 0) == (mask & 3 == 1)
        assert (frame.right > 0) == (mask & 12 == 8)
    lib.rc_packet_size.argtypes = [c.c_uint8] * 4
    assert lib.rc_packet_size(0, 0, 0, 0) == 0
    assert lib.rc_packet_size(128, 1, 0, 1) == 0
    assert lib.rc_packet_size(128, 1, 0, 2) == 130
    assert lib.rc_packet_size(255, 255, 255, 3) == -1
    lib.rc_region_chunks.argtypes = [c.c_char_p]
    assert lib.rc_region_chunks(None) == -1
    if region:
        chunks = lib.rc_region_chunks(str(region.resolve(strict=True)).encode())
        assert 0 < chunks <= 1024
        print(f"Read {chunks} chunks in the supplied region.")
    print("Host ABI checks passed, including all 512 button combinations.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host-library", type=Path)
    parser.add_argument("--region", type=Path)
    parser.add_argument("--client", action="store_true", help="Require the full ARM64 iPhone client")
    args = parser.parse_args()
    check_project(args.client)
    if args.host_library:
        check_host(args.host_library, args.region)
