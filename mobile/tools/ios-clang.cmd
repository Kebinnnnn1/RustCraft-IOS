@echo off
setlocal
set "ZIG_DIR=%~dp0..\..\local-build\zig-tools\ziglang"
"%ZIG_DIR%\zig.exe" cc -target aarch64-ios.17.0 -mcpu=baseline -isystem "%ZIG_DIR%\lib\libc\include\any-macos-any" %*
