//! Unit conversions and percentages in the panel: answered on the math
//! row, copied by Return, and never taking an ordinary search's place.
const std = @import("std");
const font = @import("font.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const results = @import("results.zig");
const files = @import("files.zig");
const tests = @import("tests.zig");

const expect = std.testing.expect;

fn index(gpa: std.mem.Allocator, names: []const []const u8) !Index {
    var ix: Index = .init(gpa);
    for (names) |n| {
        var buf: [96]u8 = undefined;
        try ix.add(n, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{n}));
    }
    return ix;
}

test "a conversion is the math row, with both sides named" {
    const t = std.testing;
    var ix = try index(t.allocator, &.{ "Safari", "Meter", "Inkscape" });
    defer ix.deinit();
    const none: files.List = .{ .allocator = t.allocator };
    var r: results.Results = .{};
    r.build("5 km to miles", &ix, &.{}, &none);
    try t.expectEqual(results.Kind.calc, r.rows[0].kind);
    try t.expectEqual(@as(usize, 1), r.n);
    try t.expectEqualStrings("3.107 mi", r.answer);
    try t.expectEqualStrings("Miles", r.hex);
    try t.expectEqualStrings("5 km", r.from);
    try t.expectEqualStrings("Kilometers", r.from_name);
    r.build("5 ft 3 in to cm", &ix, &.{}, &none);
    try t.expectEqualStrings("160.02 cm", r.answer);
    try t.expectEqualStrings("5 ft 3 in", r.from);
    try t.expectEqualStrings("Length", r.from_name);
    // Math after it shows the query again, not the last conversion.
    r.build("20% of 50", &ix, &.{}, &none);
    try t.expectEqual(results.Kind.calc, r.rows[0].kind);
    try t.expectEqualStrings("10", r.answer);
    try t.expectEqualStrings("", r.from);
    // Two currency codes are currency; a code and a unit, nothing.
    r.build("100 usd to eur", &ix, &.{}, &none);
    try t.expectEqual(results.Kind.currency, r.rows[0].kind);
    r.build("100 cad to cup", &ix, &.{}, &none);
    for (r.slice()) |row| try expect(row.kind != .calc and row.kind != .currency);
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("22.22", results.copied(&buf, "72 f in c").?);
    try t.expectEqualStrings("55", results.copied(&buf, "50 + 10%").?);
    try expect(results.copied(&buf, "safari") == null);
}

test "ordinary searches keep their rows" {
    const t = std.testing;
    var ix = try index(t.allocator, &.{ "Safari", "Meter", "Inkscape", "Feet Finder", "Kilo", "Cup Timer", "C Compiler", "Mail" });
    defer ix.deinit();
    const none: files.List = .{ .allocator = t.allocator };
    var r: results.Results = .{};
    for ([_][]const u8{
        "5 m",  "in",    "safari", "100",  "ft",    "c",     "10 in", "5 km", "meter", "Meter",
        "kilo", "cup",   "feet",   "mail", "1 gb",  "10%",   "e",     "pi",   "g",     "kb",
        "inkscape", "5 km to", "what is love", "100 cad to cup", "3 in 1", "2 in 1 laptop",
    }) |q| {
        r.build(q, &ix, &.{}, &none);
        for (r.slice()) |row| {
            if (row.kind == .calc or row.kind == .currency) {
                std.debug.print("an answer for: {s}\n", .{q});
                return error.TestUnexpectedResult;
            }
        }
    }
    // An app called Meter is still found, first.
    r.build("meter", &ix, &.{}, &none);
    try t.expectEqual(results.Kind.app, r.rows[0].kind);
    try t.expectEqualStrings("Meter", ix.apps.items[r.rows[0].app].name);
}

test "Return copies a conversion; Search Files is never offered for one" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var probe: tests.Probe = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.host = probe.host();
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = 480, .theme = font.themed(.dark_theme) });
    defer t.deinit();
    t.settle(1);

    const clear: ui.TextOp = .{ .command = .select_all };
    const del: ui.TextOp = .{ .command = .delete_backward };
    for ([_][]const u8{ "5 km to miles", "72 f in c", "1.5 gb to mb", "20% of 50", "50 - 10%" }) |q| {
        tests.press(&t, &.{ clear, del, .{ .insert = q } });
        try std.testing.expectEqual(results.Kind.calc, s.res.rows[0].kind);
        for (s.res.slice()) |row| try expect(row.kind != .search_files);
    }
    tests.press(&t, &.{ clear, del, .{ .insert = "5 km to miles" } });
    try expect(t.hasText("3.107 mi"));
    try expect(t.hasText("5 km"));
    try expect(t.hasText("Kilometers") and t.hasText("Miles"));
    try expect(t.hasText("Copy Answer"));
    tests.press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqualStrings("3.107", t.clipboard.items);
    try expect(t.hasText("Copied"));

    tests.press(&t, &.{ clear, del, .{ .insert = "72 f in c" } });
    try expect(t.hasText("22.22°C") and t.hasText("72°F"));
    tests.press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqualStrings("22.22", t.clipboard.items);

    tests.press(&t, &.{ clear, del, .{ .insert = "200 * 15%" } });
    try expect(t.hasText("30") and t.hasText("Expression"));
    tests.press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqualStrings("30", t.clipboard.items);
}
