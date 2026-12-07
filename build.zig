//! Nanoliter: a local launcher for the Mac (⌘Space), drawn by nanoui.
//!
//!   zig build run            build and open it
//!   zig build app            zig-out/Nanoliter.app (copy to /Applications/Nanoliter.app)
//!   zig build test           its search, math, preferences and panel
//!   zig build film           the walkthrough's renderer (tools/film.sh)
//!   zig build promo          the promo's renderer (tools/promo.sh)
//!   zig build bench          what a keystroke costs the matcher (ReleaseFast)
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const os = target.result.os.tag;
    const nanoui_dep = b.dependency("nanoui", .{ .target = target, .optimize = optimize });
    const nanoui = nanoui_dep.module("nanoui");
    const version = b.option([]const u8, "version", "Nanoliter's version, as the app shows it") orelse "0.1.0";
    // The version, for `--version`.
    const opts = b.addOptions();
    opts.addOption([]const u8, "version", version);

    const exe = b.addExecutable(.{ .name = "nanoliter", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "nanoui", .module = nanoui }},
    }) });
    exe.root_module.addOptions("build_options", opts);
    // A release is shipped without its debug info (15 MB to 2.8 MB on Linux).
    if (optimize != .debug) exe.root_module.strip = true;
    switch (os) {
        .macos => {
            // Its hot key (⌘Space from any app, or the key its welcome picks) is Carbon's.
            exe.root_module.linkFramework("Carbon", .{});
            // In-process Spotlight File search (MDQuery / MDItem).
            exe.root_module.linkFramework("CoreServices", .{});
            // Opening at login, from its welcome (SMAppService).
            exe.root_module.linkFramework("ServiceManagement", .{});
        },
        .windows => {
            // A window app: no console. The hot key, the Start menu's icons,
            // the Credential Manager and the Run key.
            exe.subsystem = .windows;
            for ([_][]const u8{ "user32", "gdi32", "shell32", "advapi32", "dwmapi", "ole32" }) |lib| exe.root_module.linkSystemLibrary(lib, .{});
        },
        // Linux: X11, GTK and gdk-pixbuf are opened at run time (dlopen).
        else => {},
    }
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run Nanoliter (⌘Space)").dependOn(&run.step);

    // zig-out/Nanoliter.app: the program with its icon, for /Applications.
    if (os == .macos) {
        const app = b.addInstallDirectory(.{ .source_dir = bundle(b, exe, version), .install_dir = .prefix, .install_subdir = "Nanoliter.app" });
        b.getInstallStep().dependOn(&app.step);
        b.step("app", "Build zig-out/Nanoliter.app").dependOn(&app.step);
    }

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "nanoui", .module = nanoui }},
    }) });
    tests.root_module.addOptions("build_options", opts);
    // nanoui's own icons, drawn off the Mac, as text: a theme's glyph must
    // be one (as a .zig file it would belong to nanoui's module too).
    const icons = b.addWriteFiles().addCopyFile(nanoui_dep.path("src/ui/icons.zig"), "icons.txt");
    tests.root_module.addAnonymousImport("nanoui_icons", .{ .root_source_file = icons });
    if (os == .macos) tests.root_module.linkFramework("CoreServices", .{});
    if (os == .windows) for ([_][]const u8{ "user32", "gdi32", "shell32", "advapi32", "dwmapi", "ole32" }) |lib| tests.root_module.linkSystemLibrary(lib, .{});
    // zig-out/bin/nanoliter-tests: the tests, to run on another machine.
    b.step("test-bin", "Install the tests as zig-out/bin/nanoliter-tests").dependOn(&b.addInstallArtifact(tests, .{ .dest_sub_path = if (os == .windows) "nanoliter-tests.exe" else "nanoliter-tests" }).step);
    b.step("test", "Test Nanoliter's search, math, preferences and panel").dependOn(&b.addRunArtifact(tests).step);

    // The walkthrough, rendered offscreen (src/film.zig, tools/film.sh).
    const film = b.addExecutable(.{ .name = "nanoliter-film", .root_module = b.createModule(.{
        .root_source_file = b.path("src/film.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "nanoui", .module = nanoui }},
    }) });
    b.step("film", "Build the walkthrough's renderer (zig-out/bin/nanoliter-film)").dependOn(&b.addInstallArtifact(film, .{}).step);

    // The promo's shots, rendered offscreen (src/promo.zig, tools/promo.sh).
    const promo = b.addExecutable(.{ .name = "nanoliter-promo", .root_module = b.createModule(.{
        .root_source_file = b.path("src/promo.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "nanoui", .module = nanoui }},
    }) });
    b.step("promo", "Build the promo's renderer (zig-out/bin/nanoliter-promo)").dependOn(&b.addInstallArtifact(promo, .{}).step);

    // What a keystroke costs the matcher (src/bench.zig), always ReleaseFast.
    const bench = b.addExecutable(.{ .name = "nanoliter-bench", .root_module = b.createModule(.{
        .root_source_file = b.path("src/bench.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .imports = &.{.{ .name = "nanoui", .module = b.dependency("nanoui", .{ .target = target, .optimize = .ReleaseFast }).module("nanoui") }},
    }) });
    b.step("bench", "Time app ranking per keystroke (ReleaseFast)").dependOn(&b.addRunArtifact(bench).step);
}

/// Nanoliter as a Mac app: its program, its icon, and an Info.plist that
/// keeps it out of the Dock (a menu bar app).
fn bundle(b: *std.Build, exe: *std.Build.Step.Compile, version: []const u8) std.Build.LazyPath {
    const wf = b.addWriteFiles();
    _ = wf.add("Contents/Info.plist", infoPlist(b, version));
    _ = wf.addCopyFile(exe.getEmittedBin(), "Contents/MacOS/nanoliter");
    _ = wf.addCopyFile(b.path("macos/AppIcon.icns"), "Contents/Resources/AppIcon.icns");
    return wf.getDirectory();
}

/// The bundle's Info.plist.
pub fn infoPlist(b: *std.Build, version: []const u8) []const u8 {
    return b.fmt(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        \\<plist version="1.0">
        \\<dict>
        \\  <key>CFBundleExecutable</key><string>nanoliter</string>
        \\  <key>CFBundleIdentifier</key><string>com.knnnnth.nanoliter</string>
        \\  <key>CFBundleName</key><string>Nanoliter</string>
        \\  <key>CFBundleDisplayName</key><string>Nanoliter</string>
        \\  <key>CFBundleIconFile</key><string>AppIcon</string>
        \\  <key>CFBundlePackageType</key><string>APPL</string>
        \\  <key>CFBundleShortVersionString</key><string>{s}</string>
        \\  <key>CFBundleVersion</key><string>{s}</string>
        \\  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
        \\  <key>LSMinimumSystemVersion</key><string>14.0</string>
        \\  <key>LSUIElement</key><true/>
        \\  <key>NSPrincipalClass</key><string>NSApplication</string>
        \\  <key>NSHighResolutionCapable</key><true/>
        \\  <key>NSDesktopFolderUsageDescription</key><string>File Search lists the files and folders in a folder you type.</string>
        \\  <key>NSDocumentsFolderUsageDescription</key><string>File Search lists the files and folders in a folder you type.</string>
        \\  <key>NSDownloadsFolderUsageDescription</key><string>File Search lists the files and folders in a folder you type.</string>
        \\  <key>NSRemovableVolumesUsageDescription</key><string>File Search lists the files and folders in a folder you type.</string>
        \\  <key>NSNetworkVolumesUsageDescription</key><string>File Search lists the files and folders in a folder you type.</string>
        \\</dict>
        \\</plist>
        \\
    , .{ version, version });
}
