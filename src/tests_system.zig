//! System commands' rows and their question (system_commands.zig,
//! system_view.zig), through a Tester: the host's command is a stub that
//! counts, so nothing sleeps, restarts or changes the volume here.
const std = @import("std");
const font = @import("font.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const results = @import("results.zig");
const files = @import("files.zig");
const system = @import("system_commands.zig");
const press = @import("tests.zig").press;

/// Stands in for system_actions.zig: what it was asked to do, and how often.
const Stub = struct {
    calls: usize = 0,
    last: ?system.Id = null,
    hidden: bool = false,
    opened: usize = 0,

    fn host(st: *Stub) view.Host {
        return .{ .ctx = st, .open = open, .hide = hide, .system = run };
    }
    fn open(ctx: *anyopaque, _: []const u8) void {
        const st: *Stub = @ptrCast(@alignCast(ctx));
        st.opened += 1;
    }
    fn hide(ctx: *anyopaque) void {
        const st: *Stub = @ptrCast(@alignCast(ctx));
        st.hidden = true;
    }
    fn run(ctx: *anyopaque, id: system.Id) void {
        const st: *Stub = @ptrCast(@alignCast(ctx));
        st.calls += 1;
        st.last = id;
    }
};

fn testIndex(a: std.mem.Allocator, names: []const []const u8) !Index {
    var ix: Index = .init(a);
    for (names) |n| {
        var buf: [128]u8 = undefined;
        try ix.add(n, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{n}));
    }
    return ix;
}

fn count(r: *const results.Results, kind: results.Kind) usize {
    var n: usize = 0;
    for (r.slice()) |row| n += @intFromBool(row.kind == kind);
    return n;
}

test "commands come under the apps, and ordinary queries list none" {
    const t = std.testing;
    const mac = @import("builtin").os.tag == .macos;
    system.reset();
    var ix = try testIndex(t.allocator, &.{ "Safari", "Sleep Cycle", "System Settings", "Mail", "Maps", "Pages", "Calendar", "Calculator", "FaceTime" });
    defer ix.deinit();
    const none: files.List = .{ .allocator = t.allocator };
    var r: results.Results = .{};
    // "sleep": the app first, the command under it in its own section.
    r.build("sleep", &ix, &.{}, &none);
    try t.expectEqual(results.Kind.app, r.rows[0].kind);
    try t.expectEqual(results.Kind.system, r.rows[1].kind);
    try t.expectEqualStrings("Sleep", system.all[r.rows[1].app].name);
    try t.expectEqualStrings("System", r.section(1).?);
    if (mac) try t.expectEqual(results.Kind.search_files, r.rows[r.n - 1].kind);
    // Apps' queries: no command, and the list as it was.
    for ([_][]const u8{ "saf", "ss", "s", "sl", "mail", "ma", "cal", "a", "facetime" }) |q| {
        r.build(q, &ix, &.{}, &none);
        try t.expectEqual(@as(usize, 0), count(&r, .system));
    }
    r.build("a", &ix, &.{}, &none);
    try t.expectEqual(@as(usize, results.max_apps), count(&r, .app));
    // Six apps and three commands: apps and commands stay bounded, and Search Files remains last on macOS.
    var vix = try testIndex(t.allocator, &.{ "Volume A", "Volume B", "Volume C", "Volume D", "Volume E", "Volume F", "Volume G" });
    defer vix.deinit();
    r.build("volume", &vix, &.{}, &none);
    try t.expect(count(&r, .app) >= results.max_apps - 2);
    try t.expect(count(&r, .system) >= 1);
    try t.expect(r.n <= results.max_rows);
    if (mac) try t.expectEqual(results.Kind.search_files, r.rows[r.n - 1].kind);
    // Math lists none.
    r.build("2+2", &ix, &.{}, &none);
    try t.expectEqual(@as(usize, 1), r.n);
}

fn panel(t: *ui.Tester, s: *view.Nanolight, dark: bool) !void {
    try t.init(std.testing.allocator, .init(s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .theme = font.themed(if (dark) .dark_theme else .light) });
    t.settle(1);
}

/// A command's row selected, as typing finds it: Restart and the rest are
/// listed only on a PC, so the row is put there by hand here.
fn selectCommand(t: *ui.Tester, s: *view.Nanolight, id: system.Id) void {
    press(t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "zzqx" } });
    s.res.rows[0] = .{ .kind = .system, .app = @intFromEnum(id) };
    s.sel = 0;
    t.settle(1);
}

test "a command that can't be undone asks first: Return runs it once, Escape runs nothing" {
    const gpa = std.testing.allocator;
    system.reset();
    defer system.reset();
    var ix = try testIndex(gpa, &.{"Safari"});
    defer ix.deinit();
    var stub: Stub = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.host = stub.host();
    s.reveal();
    var t: ui.Tester = undefined;
    try panel(&t, &s, true);
    defer t.deinit();
    for ([_]system.Id{ .restart, .shut_down, .log_out, .empty_trash }) |id| {
        stub = .{};
        selectCommand(&t, &s, id);
        // Return asks; nothing runs yet.
        press(&t, &.{.{ .command = .insert_newline }});
        try std.testing.expectEqual(@as(usize, 0), stub.calls);
        try std.testing.expect(!stub.hidden);
        try std.testing.expectEqual(id, s.confirm.id.?);
        var q: [32]u8 = undefined;
        try std.testing.expect(t.hasText(try std.fmt.bufPrint(&q, "{s}?", .{system.get(id).name})));
        try std.testing.expect(t.hasText("Cancel"));
        // Escape: back to the rows, nothing run, the words kept.
        _ = t.shortcut(.{ .key = ui.Shortcut.escape });
        t.settle(1);
        try std.testing.expectEqual(@as(usize, 0), stub.calls);
        try std.testing.expect(!stub.hidden);
        try std.testing.expect(s.confirm.id == null);
        try std.testing.expectEqualStrings("zzqx", s.query.text());
        // Asked again, Return runs it, once, and the panel goes.
        s.res.rows[0] = .{ .kind = .system, .app = @intFromEnum(id) };
        s.sel = 0;
        press(&t, &.{.{ .command = .insert_newline }});
        try std.testing.expectEqual(@as(usize, 0), stub.calls);
        press(&t, &.{.{ .command = .insert_newline }});
        try std.testing.expectEqual(@as(usize, 1), stub.calls);
        try std.testing.expectEqual(id, stub.last.?);
        try std.testing.expect(stub.hidden);
        try std.testing.expect(s.confirm.id == null);
    }
    // The back button cancels too; showing the panel again forgets a question.
    stub = .{};
    selectCommand(&t, &s, .restart);
    press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expect(s.confirm.id != null);
    s.reveal();
    t.settle(1);
    try std.testing.expect(s.confirm.id == null);
    try std.testing.expectEqual(@as(usize, 0), stub.calls);
}

test "the Return that asks is never the yes" {
    const gpa = std.testing.allocator;
    system.reset();
    defer system.reset();
    var ix = try testIndex(gpa, &.{"Safari"});
    defer ix.deinit();
    var stub: Stub = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.host = stub.host();
    s.reveal();
    var t: ui.Tester = undefined;
    try panel(&t, &s, true);
    defer t.deinit();
    selectCommand(&t, &s, .shut_down);
    // Asked and answered in the same frame's keys: still only asked.
    @import("system_view.zig").activate(&s, .shut_down);
    t.textOps(&.{.{ .command = .insert_newline }});
    try std.testing.expectEqual(@as(usize, 0), stub.calls);
    try std.testing.expect(s.confirm.id != null);
    t.settle(1);
    press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqual(@as(usize, 1), stub.calls);
}

test "the rest run at once; a volume step keeps the panel up" {
    const gpa = std.testing.allocator;
    system.reset();
    defer system.reset();
    var ix = try testIndex(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var stub: Stub = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.host = stub.host();
    s.reveal();
    var t: ui.Tester = undefined;
    try panel(&t, &s, true);
    defer t.deinit();
    // Found by typing, on every platform: Sleep and the volume.
    press(&t, &.{.{ .insert = "sleep" }});
    try std.testing.expect(t.hasText("Sleep"));
    try std.testing.expectEqual(results.Kind.system, s.res.rows[0].kind);
    press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqual(@as(usize, 1), stub.calls);
    try std.testing.expectEqual(system.Id.sleep, stub.last.?);
    try std.testing.expect(stub.hidden);
    try std.testing.expect(s.confirm.id == null);
    try std.testing.expectEqual(@as(usize, 0), stub.opened);
    for ([_]struct { q: []const u8, id: system.Id, stays: bool }{
        .{ .q = "mute", .id = .mute, .stays = false },
        .{ .q = "volume up", .id = .volume_up, .stays = true },
        .{ .q = "volume down", .id = .volume_down, .stays = true },
    }) |c| {
        stub = .{};
        press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = c.q } });
        try std.testing.expectEqual(c.id, system.all[s.res.rows[0].app].id);
        press(&t, &.{.{ .command = .insert_newline }});
        try std.testing.expectEqual(@as(usize, 1), stub.calls);
        try std.testing.expectEqual(c.id, stub.last.?);
        try std.testing.expectEqual(!c.stays, stub.hidden);
        // Again, at once: stepping the volume needs no retyping.
        if (c.stays) {
            press(&t, &.{.{ .command = .insert_newline }});
            try std.testing.expectEqual(@as(usize, 2), stub.calls);
        }
    }
    // Each run counts towards its rank.
    try std.testing.expect(t.hasText("Volume Down"));
}

test "the platform's actions compile, and are reached only through the host" {
    // Referenced, never called: a test that ran one would sleep the machine.
    _ = &@import("system_actions.zig").run;
}

test "system command counts use nanoliter.system and ignore nanolight.system" {
    const t = std.testing;
    system.reset();
    defer system.reset();
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    try mem.put("nanolight.system", "sleep_displays\t99\n");
    system.load(mem.store(), t.allocator);
    var out: [system.max_rows] @import("search.zig").Ranked = undefined;
    const n1 = system.rank("sleep", &out);
    try t.expect(n1 >= 2);
    try t.expectEqual(system.Id.sleep, system.all[out[0].index].id);

    system.ran(.sleep_displays, mem.store());
    try t.expect(mem.store().has("nanoliter.system"));
    const upstream_val = (try mem.store().get(t.allocator, "nanolight.system")).?;
    defer t.allocator.free(upstream_val);
    try t.expectEqualStrings("sleep_displays\t99\n", upstream_val);
    const val = (try mem.store().get(t.allocator, "nanoliter.system")).?;
    defer t.allocator.free(val);
    try t.expect(std.mem.indexOf(u8, val, "sleep_displays\t1") != null);
}

/// The panel alone, as tall as it is now.
fn shot(t: *ui.Tester, s: *view.Nanolight, path: []const u8) !void {
    t.resize(view.width, s.height());
    t.settle(2);
    try t.screenshot(path);
}

test "stills of a command's row and its question, dark and light" {
    const dir = std.c.getenv("NANOLIGHT_SYSTEM_SHOTS") orelse return error.SkipZigTest;
    const gpa = std.testing.allocator;
    system.reset();
    defer system.reset();
    var ix = try testIndex(gpa, &.{"Safari"});
    defer ix.deinit();
    for ([_]bool{ true, false }) |dark| {
        var stub: Stub = .{};
        var s: view.Nanolight = .{ .index = &ix };
        defer s.query.deinit();
        s.host = stub.host();
        s.reveal();
        var t: ui.Tester = undefined;
        try panel(&t, &s, dark);
        defer t.deinit();
        var path: [512]u8 = undefined;
        const theme = if (dark) "dark" else "light";
        press(&t, &.{.{ .insert = "sleep" }});
        try shot(&t, &s, try std.fmt.bufPrint(&path, "{s}/row-sleep-{s}.png", .{ std.mem.span(dir), theme }));
        press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "volume" } });
        try shot(&t, &s, try std.fmt.bufPrint(&path, "{s}/row-volume-{s}.png", .{ std.mem.span(dir), theme }));
        selectCommand(&t, &s, .restart);
        press(&t, &.{.{ .command = .insert_newline }});
        try shot(&t, &s, try std.fmt.bufPrint(&path, "{s}/confirm-restart-{s}.png", .{ std.mem.span(dir), theme }));
        _ = t.shortcut(.{ .key = ui.Shortcut.escape });
        t.resize(view.width, view.max_height);
        try std.testing.expectEqual(@as(usize, 0), stub.calls);
    }
}
