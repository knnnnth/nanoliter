//! What each of system_commands.zig's commands does, one small function
//! each, reached only through the panel's host (`Host.system`, main.zig):
//! no test calls them. Each is the platform's public way that asks for no
//! permission: a system tool, or a documented call.
//!
//!   Mac      Sleep           /usr/bin/pmset sleepnow             (man pmset)
//!            Sleep Displays  /usr/bin/pmset displaysleepnow      (man pmset)
//!            Screen Saver    opens ScreenSaverEngine.app         (NSWorkspace)
//!            Volume          the default output's volume and mute (CoreAudio's
//!                            AudioObject{Get,Set}PropertyData; output needs no
//!                            permission, only input does)
//!   Windows  Lock            LockWorkStation                     (user32)
//!            Sleep           SetSuspendState(FALSE, FALSE, FALSE) (powrprof),
//!                            SeShutdownPrivilege enabled first, as it says
//!            Restart         shutdown.exe /r /t 0
//!            Shut Down       shutdown.exe /s /t 0
//!            Log Out         shutdown.exe /l
//!            Recycle Bin     SHEmptyRecycleBinW, SHERB_NOCONFIRMATION (the
//!                            panel asked already)
//!            Volume          SendInput of VK_VOLUME_MUTE / _UP / _DOWN, the
//!                            keyboard's own keys (the system's volume flyout)
//!   Linux    Lock            loginctl lock-session
//!            Sleep           systemctl suspend
//!            Restart         systemctl reboot
//!            Shut Down       systemctl poweroff
//!            Empty Trash     gio trash --empty
//!            Volume          pactl set-sink-mute / set-sink-volume @DEFAULT_SINK@
//!   logind's are asked with --no-ask-password: where polkit would want a
//!   password (another user logged in), it says no rather than asking.
const std = @import("std");
const builtin = @import("builtin");
const system = @import("system_commands.zig");
const os = builtin.os.tag;
const mac = os == .macos;
const windows = os == .windows;

/// Does `id`. One the platform doesn't list (system_commands.available)
/// does nothing.
pub fn run(io: std.Io, id: system.Id) void {
    if (!system.available(id)) return;
    switch (os) {
        .macos => switch (id) {
            .sleep => spawn(io, &.{ "/usr/bin/pmset", "sleepnow" }),
            .sleep_displays => spawn(io, &.{ "/usr/bin/pmset", "displaysleepnow" }),
            .screen_saver => _ = @import("apps.zig").launch(io, "/System/Library/CoreServices/ScreenSaverEngine.app"),
            .mute => CoreAudio.toggleMute(),
            .volume_up => CoreAudio.step(1.0 / 16.0),
            .volume_down => CoreAudio.step(-1.0 / 16.0),
            else => {},
        },
        .windows => switch (id) {
            .lock => _ = Win.LockWorkStation(),
            .sleep => Win.suspendNow(),
            .restart => spawn(io, &.{ "shutdown.exe", "/r", "/t", "0" }),
            .shut_down => spawn(io, &.{ "shutdown.exe", "/s", "/t", "0" }),
            .log_out => spawn(io, &.{ "shutdown.exe", "/l" }),
            .empty_trash => _ = Win.SHEmptyRecycleBinW(null, null, Win.SHERB_NOCONFIRMATION),
            .mute => Win.key(0xAD),
            .volume_down => Win.key(0xAE),
            .volume_up => Win.key(0xAF),
            else => {},
        },
        .linux => switch (id) {
            .lock => spawn(io, &.{ "loginctl", "--no-ask-password", "lock-session" }),
            .sleep => spawn(io, &.{ "systemctl", "--no-ask-password", "suspend" }),
            .restart => spawn(io, &.{ "systemctl", "--no-ask-password", "reboot" }),
            .shut_down => spawn(io, &.{ "systemctl", "--no-ask-password", "poweroff" }),
            .empty_trash => spawn(io, &.{ "gio", "trash", "--empty" }),
            .mute => spawn(io, &.{ "pactl", "set-sink-mute", "@DEFAULT_SINK@", "toggle" }),
            .volume_up => spawn(io, &.{ "pactl", "set-sink-volume", "@DEFAULT_SINK@", "+5%" }),
            .volume_down => spawn(io, &.{ "pactl", "set-sink-volume", "@DEFAULT_SINK@", "-5%" }),
            else => {},
        },
        else => {},
    }
}

/// Starts a system tool, reaped once it ends (each returns at once).
fn spawn(io: std.Io, argv: []const []const u8) void {
    var child = std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .create_no_window = windows }) catch return;
    const t = std.Thread.spawn(.{}, reap, .{ io, child }) catch {
        _ = child.wait(io) catch {};
        return;
    };
    t.detach();
}

fn reap(io: std.Io, child: std.process.Child) void {
    var c = child;
    _ = c.wait(io) catch {};
}

/// The default output's volume and mute, through CoreAudio, opened the
/// first time it's asked for (nothing of it loads at launch).
const CoreAudio = if (!mac) struct {} else struct {
    const Address = extern struct { selector: u32, scope: u32, element: u32 };
    const Fns = struct {
        has: *const fn (u32, *const Address) callconv(.c) u8,
        get: *const fn (u32, *const Address, u32, ?*const anyopaque, *u32, *anyopaque) callconv(.c) i32,
        set: *const fn (u32, *const Address, u32, ?*const anyopaque, u32, *const anyopaque) callconv(.c) i32,
    };
    var fns: ?Fns = null;

    fn code(comptime s: *const [4]u8) u32 {
        return std.mem.readInt(u32, s, .big);
    }
    const system_object: u32 = 1;
    const main_element: u32 = 0;

    fn load() ?Fns {
        if (fns) |f| return f;
        // AudioToolbox serves the virtual main volume; CoreAudio the calls.
        _ = std.c.dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox", .{ .LAZY = true });
        const lib = std.c.dlopen("/System/Library/Frameworks/CoreAudio.framework/CoreAudio", .{ .LAZY = true }) orelse return null;
        fns = .{
            .has = @ptrCast(@alignCast(std.c.dlsym(lib, "AudioObjectHasProperty") orelse return null)),
            .get = @ptrCast(@alignCast(std.c.dlsym(lib, "AudioObjectGetPropertyData") orelse return null)),
            .set = @ptrCast(@alignCast(std.c.dlsym(lib, "AudioObjectSetPropertyData") orelse return null)),
        };
        return fns;
    }

    fn output(f: Fns) ?u32 {
        const a: Address = .{ .selector = code("dOut"), .scope = code("glob"), .element = main_element };
        var dev: u32 = 0;
        var size: u32 = @sizeOf(u32);
        if (f.get(system_object, &a, 0, null, &size, &dev) != 0 or dev == 0) return null;
        return dev;
    }

    fn toggleMute() void {
        const f = load() orelse return;
        const dev = output(f) orelse return;
        const a: Address = .{ .selector = code("mute"), .scope = code("outp"), .element = main_element };
        if (f.has(dev, &a) == 0) return;
        var on: u32 = 0;
        var size: u32 = @sizeOf(u32);
        if (f.get(dev, &a, 0, null, &size, &on) != 0) return;
        const next: u32 = @intFromBool(on == 0);
        _ = f.set(dev, &a, 0, null, @sizeOf(u32), &next);
    }

    /// The volume by `by` (of 0…1): the device's own main control, or
    /// the virtual one over its channels. Raising it unmutes, as the keys do.
    fn step(by: f32) void {
        const f = load() orelse return;
        const dev = output(f) orelse return;
        const virtual: Address = .{ .selector = code("vmvc"), .scope = code("outp"), .element = main_element };
        const scalar: Address = .{ .selector = code("volm"), .scope = code("outp"), .element = main_element };
        const a = if (f.has(dev, &virtual) != 0) virtual else if (f.has(dev, &scalar) != 0) scalar else return;
        var v: f32 = 0;
        var size: u32 = @sizeOf(f32);
        if (f.get(dev, &a, 0, null, &size, &v) != 0) return;
        const next = std.math.clamp(v + by, 0, 1);
        _ = f.set(dev, &a, 0, null, @sizeOf(f32), &next);
        if (by > 0) {
            const m: Address = .{ .selector = code("mute"), .scope = code("outp"), .element = main_element };
            const off: u32 = 0;
            if (f.has(dev, &m) != 0) _ = f.set(dev, &m, 0, null, @sizeOf(u32), &off);
        }
    }
};

const Win = if (!windows) struct {} else struct {
    const w = std.os.windows;
    extern "user32" fn LockWorkStation() callconv(.winapi) i32;
    extern "shell32" fn SHEmptyRecycleBinW(hwnd: ?*anyopaque, root: ?[*:0]const u16, flags: u32) callconv(.winapi) i32;
    const SHERB_NOCONFIRMATION: u32 = 0x1;

    const KEYBDINPUT = extern struct { vk: u16, scan: u16 = 0, flags: u32 = 0, time: u32 = 0, extra: usize = 0 };
    /// INPUT: a type, then a union whose largest member (MOUSEINPUT) is
    /// 8 bytes longer than KEYBDINPUT.
    const INPUT = extern struct { type: u32 = 1, ki: KEYBDINPUT, pad: [8]u8 = @splat(0) };
    extern "user32" fn SendInput(n: u32, inputs: [*]const INPUT, size: i32) callconv(.winapi) u32;
    const KEYEVENTF_KEYUP: u32 = 0x2;

    /// A media key pressed and let go.
    fn key(vk: u16) void {
        const in = [2]INPUT{ .{ .ki = .{ .vk = vk } }, .{ .ki = .{ .vk = vk, .flags = KEYEVENTF_KEYUP } } };
        _ = SendInput(2, &in, @sizeOf(INPUT));
    }

    const LUID = extern struct { low: u32, high: i32 };
    const TOKEN_PRIVILEGES = extern struct { count: u32, luid: LUID, attributes: u32 };
    extern "advapi32" fn OpenProcessToken(process: w.HANDLE, access: u32, token: *w.HANDLE) callconv(.winapi) i32;
    extern "advapi32" fn LookupPrivilegeValueW(system_name: ?[*:0]const u16, name: [*:0]const u16, luid: *LUID) callconv(.winapi) i32;
    extern "advapi32" fn AdjustTokenPrivileges(token: w.HANDLE, disable_all: i32, new: *const TOKEN_PRIVILEGES, len: u32, prev: ?*anyopaque, ret_len: ?*u32) callconv(.winapi) i32;
    extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
    const TOKEN_ADJUST_PRIVILEGES: u32 = 0x20;
    const TOKEN_QUERY: u32 = 0x8;
    const SE_PRIVILEGE_ENABLED: u32 = 0x2;

    /// Sleep (not hibernate). SetSuspendState needs SeShutdownPrivilege,
    /// which a user has but which starts off: turned on for this process.
    fn suspendNow() void {
        var token: w.HANDLE = undefined;
        if (OpenProcessToken(w.GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token) == 0) return;
        defer w.CloseHandle(token);
        var tp: TOKEN_PRIVILEGES = .{ .count = 1, .luid = undefined, .attributes = SE_PRIVILEGE_ENABLED };
        if (LookupPrivilegeValueW(null, std.unicode.utf8ToUtf16LeStringLiteral("SeShutdownPrivilege"), &tp.luid) == 0) return;
        if (AdjustTokenPrivileges(token, 0, &tp, 0, null, null) == 0) return;
        const lib = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("powrprof.dll")) orelse return;
        const f: *const fn (hibernate: u8, force: u8, no_wake_events: u8) callconv(.winapi) u8 = @ptrCast(@alignCast(GetProcAddress(lib, "SetSuspendState") orelse return));
        _ = f(0, 0, 0);
    }
};
