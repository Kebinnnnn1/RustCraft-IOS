#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
case "${1:-}" in
  check)
    plutil -lint mobile/ios/RustCraft/Info.plist
    checks="$(mktemp -d)"
    xcrun --sdk macosx swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
      -sdk "$(xcrun --sdk macosx --show-sdk-path)" -parse-as-library \
      mobile/ios/RustCraft/ImportFiles.swift mobile/tools/import_tests.swift -o "$checks/import-tests"
    "$checks/import-tests"
    xcrun --sdk iphoneos swiftc -typecheck -parse-as-library -swift-version 5 \
      -target arm64-apple-ios17.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
      -import-objc-header mobile/Engine.h mobile/ios/RustCraft/*.swift
    ;;
  package)
    work="$(mktemp -d)"
    xcodebuild -project mobile/ios/RustCraft.xcodeproj -target RustCraft \
      -configuration Release -sdk iphoneos ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
      CONFIGURATION_BUILD_DIR="$work/products" OBJROOT="$work/objects" build
    mkdir "$work/Payload"
    app="$work/Payload/RustCraft.app"
    ditto "$work/products/RustCraft.app" "$app"
    test -x "$app/RustCraft"
    wasm=mobile/target/aarch64-apple-ios/debug/horizon-wasm-std.wasm
    test -s "$wasm"
    cp "$wasm" "$app/horizon-wasm-std.wasm"
    test ! -e "$app/embedded.mobileprovision"
    test ! -e "$app/_CodeSignature"
    archs="$(xcrun lipo -archs "$app/RustCraft")"
    echo "Device executable architectures: $archs"
    test "$archs" = arm64
    xcrun vtool -show-build "$app/RustCraft" | tee "$work/build-info"
    grep -Ei 'platform[[:space:]]+ios[[:space:]]*$' "$work/build-info"
    if codesign -d "$app/RustCraft" 2>/dev/null; then
      codesign --remove-signature "$app/RustCraft"
    fi
    if codesign -d "$app/RustCraft" 2>/dev/null; then
      echo "Unexpected signature on device executable"
      exit 1
    fi
    # Verify the actual LC_MAIN reservation after linking and signature removal.
    # Horizon requires 128 MiB for guests and 8 MiB for host frames.
    # Reserve another 8 MiB for UIKit and frames above the first guest call.
    stack_bytes="$(xcrun otool -l "$app/RustCraft" | awk '$1 == "stacksize" {print $2}')"
    if [[ -z "$stack_bytes" ]] || (( stack_bytes < 150994944 )); then
      echo "Expected at least 144 MiB of main stack, got ${stack_bytes:-no LC_MAIN stack size}" >&2
      exit 1
    fi
    ipa="$PWD/RustCraft-26.4-unsigned.ipa"
    (cd "$work" && /usr/bin/zip -qry unsigned.ipa Payload)
    cp "$work/unsigned.ipa" "$ipa"
    unzip -tq "$ipa"
    unzip -p "$ipa" Payload/RustCraft.app/horizon-wasm-std.wasm | cmp - "$wasm"
    shasum -a 256 "$ipa"
    ;;
  *) echo "Expected check or package" >&2; exit 2 ;;
esac
