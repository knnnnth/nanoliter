//! Panel first-frame stability, Settings controls, System Settings panes, and scrolling.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const settings_view = @import("settings_view.zig");
const tests = @import("tests.zig");
const mac = @import("builtin").os.tag == .macos;
const placeholder = "Search apps, do math…";

/// Where the field's placeholder is in the first frame after the panel
/// shows, and once it has settled.
fn firstAndSettled(fades: bool) ![2]ui.Rect {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix, .window_fades = fades, .margin = view.shadow_margin };
    defer s.query.deinit();
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width + 2 * view.shadow_margin, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.frame();
    const first = t.findText(placeholder) orelse return error.NoField;
    t.settle(1);
    return .{ first, t.findText(placeholder) orelse return error.NoField };
}

test "on the Mac the panel's first frame is where it settles (issue #9)" {
    // The window fades in, the system's glass with it: the panel drawn
    // over that glass comes in at once, not from above and transparent.
    const r = try firstAndSettled(true);
    try std.testing.expectEqual(r[1].y, r[0].y);
    try std.testing.expectEqual(r[1].x, r[0].x);
    // Over its own glass (the film, the promo) it still comes in: this is
    // what the Mac's panel did over a glass that didn't.
    const own = try firstAndSettled(false);
    try std.testing.expect(own[0].y < own[1].y);
}

test "Settings hides the menu bar icon and stays inside the window (issue #8)" {
    if (!mac) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var prefs: tests.Prefs = .{};
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.host = prefs.host();
    s.openSettings();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    try t.clickText("Show in Menu Bar");
    t.settle(1);
    try std.testing.expect(!prefs.menu_bar_on);
    try t.clickText("Show in Menu Bar");
    t.settle(1);
    try std.testing.expect(prefs.menu_bar_on);
    // The rows fit: the last one is inside Settings, Settings in the window.
    const quit = t.findText("Quit Nanoliter").?;
    try std.testing.expect(quit.y + quit.h <= settings_view.height);
    try std.testing.expect(settings_view.height <= view.max_height);
}

test "Settings' header picks the panel's theme, and keeps it" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var prefs: tests.Prefs = .{};
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.host = prefs.host();
    s.openSettings();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    try std.testing.expect(t.findText("System") != null);
    // ↑ from the first row: round to the header's swatches; → twice.
    _ = t.shortcut(.{ .key = ui.Shortcut.up });
    _ = t.shortcut(.{ .key = ui.Shortcut.right });
    _ = t.shortcut(.{ .key = ui.Shortcut.right });
    t.settle(1);
    try std.testing.expectEqual(view.Theme.forest, s.theme);
    try std.testing.expectEqual(view.Theme.forest, prefs.theme.?);
    try std.testing.expect(t.findText("Forest") != null);
    // ← past the first: round to the last.
    _ = t.shortcut(.{ .key = ui.Shortcut.left });
    _ = t.shortcut(.{ .key = ui.Shortcut.left });
    _ = t.shortcut(.{ .key = ui.Shortcut.left });
    t.settle(1);
    try std.testing.expectEqual(view.Theme.violet, prefs.theme.?);
    // In the header, which the rows can't push out of sight.
    const name = t.findText("Violet").?;
    try std.testing.expect(name.y + name.h <= view.header_h);
}

test "System Settings' panes open from the panel, which stays in its window (#12)" {
    if (!mac) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    try ix.add("System Settings", "/System/Applications/System Settings.app");
    for ([_][]const u8{ "Sound A", "Sound B", "Sound C", "Sound D", "Sound E", "Sound F" }) |n| {
        var buf: [64]u8 = undefined;
        try ix.add(n, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{n}));
    }
    var prefs: tests.Prefs = .{};
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.host = prefs.host();
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    tests.press(&t, &.{.{ .insert = "login items" }});
    try std.testing.expect(t.hasText("Login Items & Extensions"));
    try std.testing.expect(t.hasText("Open in System Settings"));
    tests.press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqualStrings("x-apple.systempreferences:com.apple.LoginItems-Settings.extension", prefs.probe.opened[0..prefs.probe.opened_len]);
    try std.testing.expect(prefs.probe.hidden);
    s.reveal();
    tests.press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "sound" } });
    for (0..s.res.n) |_| {
        if (s.res.rows[s.sel].kind == .pane) break;
        _ = t.shortcut(.{ .key = ui.Shortcut.down });
    }
    t.frame();
    try std.testing.expect(t.hasText("System Settings"));
    try std.testing.expect(s.height() <= view.max_height);
}

fn longList(t: *ui.Tester, s: *view.Nanolight, gpa: std.mem.Allocator) !void {
    tests.press(t, &.{.{ .insert = "ho" }});
    var found: @import("files.zig").List = .{ .allocator = gpa };
    defer found.deinit();
    for (0..@import("files.zig").max_rows) |i| {
        var path: [64]u8 = undefined;
        found.add(try std.fmt.bufPrint(&path, "/tmp/ho-file-{d}.txt", .{i}), false, .{ .score = 1 });
    }
    s.filesAnswered("ho", &found);
    t.frame();
}

test "the panel keeps one height, and a long list shows whole rows" {
    if (!mac) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    for ([_][]const u8{ "Home", "Hopper", "Hotspot Shield", "Photos", "Shortcuts", "Photo Booth", "Phone" }) |n| {
        var buf: [64]u8 = undefined;
        try ix.add(n, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{n}));
    }
    var prefs: tests.Prefs = .{};
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix, .files_on = true };
    defer s.query.deinit();
    defer s.found.deinit();
    s.host = prefs.host();
    s.host.?.resize = struct {
        fn f(_: *anyopaque, _: f32) void {}
    }.f;
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height });
    defer t.deinit();
    t.settle(1);
    try std.testing.expectEqual(view.rows_height, s.last_h);
    tests.press(&t, &.{.{ .insert = "2+2" }});
    try std.testing.expectEqual(view.rows_height, s.last_h);
    tests.press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward } });
    try longList(&t, &s, gpa);
    try std.testing.expectEqual(view.rows_height, s.last_h);
    try std.testing.expect(s.res.n > 8);
    const last_entry = s.found.entries[s.res.rows[s.res.n - 1].file];
    const last = last_entry.name();
    const fold = view.rows_height - view.footer_h;
    // Below the fold it isn't drawn at all, rather than cut in half.
    try std.testing.expect(!t.hasText(last));
    while (s.sel + 1 < s.res.n) _ = t.shortcut(.{ .key = ui.Shortcut.down });
    t.frame();
    const shown = t.findText(last) orelse return error.NoRow;
    try std.testing.expect(shown.y + shown.h <= fold);
    // The wheel looks elsewhere a row at a time, and stays there.
    t.scroll(view.width / 2, 200, 40);
    try std.testing.expect(!t.hasText(last));
    t.settle(1);
    try std.testing.expect(!t.hasText(last));
    // The selection moves, and the list follows it: round to the first row.
    _ = t.shortcut(.{ .key = ui.Shortcut.down });
    t.frame();
    try std.testing.expectEqual(@as(usize, 0), s.sel);
    try std.testing.expect(!t.hasText(last));
    try std.testing.expect(t.hasText("Applications"));
}

test "a frame shows the state it was built for: nothing is on its way" {
    if (!mac) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    for ([_][]const u8{ "Home", "Hopper", "Hotspot Shield", "Photos", "Shortcuts", "Photo Booth", "Phone" }) |n| {
        var buf: [64]u8 = undefined;
        try ix.add(n, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{n}));
    }
    var prefs: tests.Prefs = .{};
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix, .files_on = true };
    defer s.query.deinit();
    defer s.found.deinit();
    s.host = prefs.host();
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.rows_height, .scale = 1 });
    defer t.deinit();
    t.settle(1);
    try longList(&t, &s, gpa);
    const steps = [_]enum { down, wheel_down, wheel_up, typed, up }{ .down, .wheel_down, .wheel_up, .typed, .up };
    for (steps) |step| {
        switch (step) {
            .down => {
                for (0..8) |_| _ = t.shortcut(.{ .key = ui.Shortcut.down });
            },
            .up => _ = t.shortcut(.{ .key = ui.Shortcut.up }),
            .wheel_down => t.scroll(view.width / 2, 200, -40),
            .wheel_up => t.scroll(view.width / 2, 200, 40),
            .typed => t.textOps(&.{.{ .insert = "m" }}),
        }
        // The frame after the change, against one well after it: below the
        // field, whose caret blinks, they are the same pixels.
        try std.testing.expect(!t.ctx.animating);
        const now = try t.render(gpa);
        defer now.deinit(gpa);
        t.advance(2);
        const later = try t.render(gpa);
        defer later.deinit(gpa);
        const from = @as(usize, view.header_h + 1) * now.width * 4;
        try std.testing.expectEqualSlices(u8, later.bytes[from..], now.bytes[from..]);
    }
}
