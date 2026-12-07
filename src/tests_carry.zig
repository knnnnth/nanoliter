//! The answer stays after Return, and carries on: the panel keeps the
//! calculation on screen once it is copied, and the next one can start from
//! it ("* 2", "ans", "to ft", Tab). Through a Tester; nothing is opened.
const std = @import("std");
const font = @import("font.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const results = @import("results.zig");
const files = @import("files.zig");
const tests = @import("tests.zig");
const press = tests.press;

const expect = std.testing.expect;
const eq = std.testing.expectEqualStrings;

fn index(gpa: std.mem.Allocator, names: []const []const u8) !Index {
    var ix: Index = .init(gpa);
    for (names) |n| {
        var buf: [96]u8 = undefined;
        try ix.add(n, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{n}));
    }
    return ix;
}

const clear: ui.TextOp = .{ .command = .select_all };
const del: ui.TextOp = .{ .command = .delete_backward };
const enter: ui.TextOp = .{ .command = .insert_newline };

fn retype(t: *ui.Tester, q: []const u8) void {
    press(t, &.{ clear, del, .{ .insert = q } });
}

/// A panel over `probe`'s host, shown, in `dark` or light.
fn open(t: *ui.Tester, s: *view.Nanolight, probe: *tests.Probe, dark: bool) !void {
    s.host = probe.host();
    s.reveal();
    try t.init(std.testing.allocator, .init(s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .theme = font.themed(if (dark) .dark_theme else .light) });
    t.settle(1);
}

/// Shown again, as the hotkey does after the panel was away.
fn reshow(t: *ui.Tester, s: *view.Nanolight, probe: *tests.Probe) void {
    probe.hidden = false;
    s.reveal();
    t.settle(1);
}

test "Return copies the answer and the calculation stays, for each kind" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var probe: tests.Probe = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &probe, true);
    defer t.deinit();

    const currency = @import("currency.zig");
    const fxq = currency.parse("100 USD to EUR").?;
    var fx: currency.Answer = .{ .value = 89.09, .amount = 100, .from = fxq.from, .to = fxq.to, .date_len = 10 };
    @memcpy(fx.date[0..10], "2026-11-05");
    s.fx_cache.put(fx);

    const Case = struct { q: []const u8, shown: []const u8, copied: []const u8, kind: results.Kind };
    for ([_]Case{
        .{ .q = "2^10 * 3", .shown = "3,072", .copied = "3072", .kind = .calc },
        .{ .q = "20% of 50", .shown = "10", .copied = "10", .kind = .calc },
        .{ .q = "50 + 10%", .shown = "55", .copied = "55", .kind = .calc },
        .{ .q = "5 km to miles", .shown = "3.107 mi", .copied = "3.107", .kind = .calc },
        .{ .q = "100 USD to EUR", .shown = "89.09", .copied = "89.09", .kind = .currency },
    }) |k| {
        retype(&t, k.q);
        press(&t, &.{enter});
        try eq(k.copied, t.clipboard.items);
        // Still open, the same words, the same answer, said Copied.
        try expect(!probe.hidden);
        try expect(probe.opened_len == 0);
        try eq(k.q, s.query.text());
        try std.testing.expectEqual(k.kind, s.res.rows[0].kind);
        try expect(t.hasText(k.shown));
        try expect(t.hasText("Copied"));
    }
    // Shown again after a copy: Nanoliter clears the query bar, while keeping
    // the copied currency amount ready to carry into the next calculation.
    reshow(&t, &s, &probe);
    try eq("", s.query.text());
    retype(&t, "* 2");
    try expect(t.hasText("89.09 × 2") and t.hasText("178.18"));
}

test "an operator goes on from the last answer, written out on the card" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var probe: tests.Probe = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &probe, true);
    defer t.deinit();

    retype(&t, "2^10 * 3");
    press(&t, &.{enter});
    retype(&t, "* 2");
    try std.testing.expectEqual(results.Kind.calc, s.res.rows[0].kind);
    try expect(t.hasText("3,072 × 2"));
    try expect(t.hasText("6,144"));
    try expect(t.hasText("Copy Answer"));
    // Return copies it, and it is the last answer now.
    press(&t, &.{enter});
    try eq("6144", t.clipboard.items);
    // The card keeps what it worked out: not 6,144 × 2 now.
    try expect(t.hasText("3,072 × 2") and t.hasText("6,144"));
    retype(&t, "- 10%");
    try expect(t.hasText("6,144 − 10%") and t.hasText("5529.6"));
    retype(&t, "/ 4");
    try expect(t.hasText("6,144 ÷ 4") and t.hasText("1,536"));
    retype(&t, "^ 2");
    try expect(t.hasText("37,748,736"));
    // "+ 5 * 2" goes on from it, though it is math alone too.
    retype(&t, "+ 5 * 2");
    try expect(t.hasText("6,144 + 5 * 2") and t.hasText("6,154"));
    // A minus against its number: a negative number when that is math
    // alone ("-2*2"), else it goes on ("-5").
    retype(&t, "-2*2");
    try expect(t.hasText("-4"));
    try expect(!t.hasText("6,144 − 2*2"));
    retype(&t, "-5");
    try expect(t.hasText("6,144 − 5") and t.hasText("6,139"));
    retype(&t, "- 5");
    try expect(t.hasText("6,139"));
    // The number shown as typed math still is that math.
    retype(&t, "2 + 2");
    try expect(t.hasText("2 + 2") and t.hasText("4"));
}

test "ans names the last answer, and a conversion goes on to another unit" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var probe: tests.Probe = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &probe, true);
    defer t.deinit();

    retype(&t, "4^2");
    press(&t, &.{enter});
    retype(&t, "ans * 1.5");
    try expect(t.hasText("16 * 1.5") and t.hasText("24"));
    retype(&t, "sqrt(ans)");
    try expect(t.hasText("sqrt(16)") and t.hasText("4"));
    retype(&t, "ans km to mi");
    try expect(t.hasText("16 km") and t.hasText("9.942 mi"));
    try expect(t.hasText("Kilometers"));
    // A plain number has no unit to go on from.
    retype(&t, "to ft");
    for (s.res.slice()) |row| try expect(row.kind != .calc);

    retype(&t, "5 km to miles");
    press(&t, &.{enter});
    retype(&t, "to ft");
    try std.testing.expectEqual(results.Kind.calc, s.res.rows[0].kind);
    try expect(t.hasText("3.107 mi") and t.hasText("16,404 ft"));
    try expect(t.hasText("Miles") and t.hasText("Feet"));
    press(&t, &.{enter});
    try eq("16404", t.clipboard.items);
    retype(&t, "in m");
    try expect(t.hasText("5,000 m"));
    // Its number goes on as math, too.
    retype(&t, "* 2");
    try expect(t.hasText("16,404 × 2"));
}

test "Tab, or → at the end, puts the answer in the field to type on" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var probe: tests.Probe = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &probe, true);
    defer t.deinit();

    retype(&t, "2^10 * 3");
    try expect(t.hasText("Use Answer"));
    try expect(t.shortcut(.{ .key = ui.Shortcut.tab }));
    t.settle(1);
    try eq("3072", s.query.text());
    // Nothing is copied.
    try eq("", t.clipboard.items);
    // The caret is after it: typing goes on.
    press(&t, &.{.{ .insert = " * 2" }});
    try eq("3072 * 2", s.query.text());
    try expect(t.hasText("6,144"));
    // → at the end does the same; it is the last answer, too.
    press(&t, &.{.{ .command = .move_right }});
    try eq("6144", s.query.text());
    retype(&t, "+ 1");
    try expect(t.hasText("6,144 + 1") and t.hasText("6,145"));
    // A conversion's number as Return copies it.
    retype(&t, "5 km to miles");
    try expect(t.shortcut(.{ .key = ui.Shortcut.tab }));
    t.settle(1);
    try eq("3.107", s.query.text());
    // → elsewhere still only moves the caret.
    retype(&t, "2^10 * 3");
    press(&t, &.{.{ .command = .move_left }});
    press(&t, &.{.{ .command = .move_right }});
    try eq("2^10 * 3", s.query.text());
    // Shown again (without pressing Return), the query is kept and selected:
    // → only collapses the selection.
    reshow(&t, &s, &probe);
    press(&t, &.{.{ .command = .move_right }});
    try eq("2^10 * 3", s.query.text());
    // On other rows Tab and → are what they were: the top app's name.
    retype(&t, "saf");
    try expect(!t.hasText("Use Answer"));
    try expect(t.shortcut(.{ .key = ui.Shortcut.tab }));
    t.settle(1);
    try eq("safari", s.query.text());
    retype(&t, "saf");
    press(&t, &.{.{ .command = .move_right }});
    try eq("safari", s.query.text());
}

test "with no last answer, and for ordinary words, nothing changes" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Meter", "Answers", "Mail", "Fans" });
    defer ix.deinit();
    const none: files.List = .{ .allocator = gpa };
    const carry = @import("carry.zig");
    const queries = [_][]const u8{
        "+ 5",    "* 2",    "ans",    "to miles", "to ft",   "-5",   "- 10%",  "ans * 2",
        "safari", "5 m",    "100",    "e",        "meter",   "mail", "answers", "fans * 2",
        "in",     "ft",     "10%",    "what is love", "+1 555 123 4567", "+ safari", "/ 0",
    };
    var before: [queries.len]results.Results = undefined;
    // No last answer: what the rows were before there was one.
    for (queries, 0..) |q, i| {
        before[i] = .{};
        before[i].build(q, &ix, &.{}, &none);
    }
    // "+ 5", "ans", "to miles": no answer without a prior taken value.
    for (queries[0..8], 0..) |q, i| {
        for (before[i].slice()) |row| try expect(row.kind != .calc and row.kind != .currency);
        var probe: tests.Probe = .{};
        var s: view.Nanolight = .{ .index = &ix };
        defer s.query.deinit();
        s.host = probe.host();
        s.query.set(q);
        s.rebuild();
        try expect(!s.continues(q));
    }
    // With one, ordinary words list the same rows.
    for ([_]carry.Last{ .{ .value = 3072 }, .{ .value = 3.1, .unit = units_mi } }) |l| {
        for (queries[8..], 8..) |q, i| {
            var r: results.Results = .{ .base = l };
            r.build(q, &ix, &.{}, &none);
            try std.testing.expectEqual(before[i].n, r.n);
            for (r.slice(), before[i].slice()) |a, b| {
                try std.testing.expectEqual(b.kind, a.kind);
                try std.testing.expectEqual(b.app, a.app);
            }
        }
    }
}

const units_mi: *const @import("units.zig").Unit = blk: {
    for (&@import("units.zig").all) |*u| if (std.mem.eql(u8, u.sym, "mi")) break :blk u;
    unreachable;
};

test "the last answer outlives hiding the panel, and only a taken one counts" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var probe: tests.Probe = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &probe, true);
    defer t.deinit();

    // Typed, never taken: no last answer.
    retype(&t, "6 * 7");
    retype(&t, "* 2");
    for (s.res.slice()) |row| try expect(row.kind != .calc);
    retype(&t, "6 * 7");
    press(&t, &.{enter});
    // Away and back (Esc, Esc, the hotkey): it is still there.
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    try expect(probe.hidden);
    reshow(&t, &s, &probe);
    try eq("", s.query.text());
    retype(&t, "* 2");
    try expect(t.hasText("42 × 2") and t.hasText("84"));
    // Values typed on the way are not taken: "* 3" is still 42's.
    retype(&t, "* 3");
    try expect(t.hasText("42 × 3") and t.hasText("126"));
    press(&t, &.{enter});
    // Still open: what is on screen doesn't change under them even though 126 is now last.
    try expect(t.hasText("42 × 3") and t.hasText("126"));
    // Shown again after copy: Nanoliter clears the query bar, and new words go on from 126.
    reshow(&t, &s, &probe);
    try eq("", s.query.text());
    retype(&t, "+ 4");
    try expect(t.hasText("126 + 4") and t.hasText("130"));
}

/// The panel alone, as tall as it is now.
fn shot(t: *ui.Tester, s: *view.Nanolight, path: []const u8) !void {
    t.resize(view.width, s.height());
    t.settle(0.2);
    try t.screenshot(path);
    t.resize(view.width, view.max_height);
}

test "stills: copied, carried on, and in the field, dark and light" {
    const dir = std.c.getenv("NANOLIGHT_CARRY_SHOTS") orelse return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    for ([_]bool{ true, false }) |dark| {
        var probe: tests.Probe = .{};
        var s: view.Nanolight = .{ .index = &ix };
        defer s.query.deinit();
        var t: ui.Tester = undefined;
        try open(&t, &s, &probe, dark);
        defer t.deinit();
        var path: [512]u8 = undefined;
        const theme = if (dark) "dark" else "light";
        retype(&t, "2^10 * 3");
        press(&t, &.{enter});
        try shot(&t, &s, try std.fmt.bufPrint(&path, "{s}/copied-{s}.png", .{ std.mem.span(dir), theme }));
        retype(&t, "* 2");
        try shot(&t, &s, try std.fmt.bufPrint(&path, "{s}/carried-{s}.png", .{ std.mem.span(dir), theme }));
        _ = t.shortcut(.{ .key = ui.Shortcut.tab });
        try shot(&t, &s, try std.fmt.bufPrint(&path, "{s}/tabbed-{s}.png", .{ std.mem.span(dir), theme }));
        retype(&t, "5 km to miles");
        press(&t, &.{enter});
        retype(&t, "to ft");
        try shot(&t, &s, try std.fmt.bufPrint(&path, "{s}/onward-{s}.png", .{ std.mem.span(dir), theme }));
    }
}
