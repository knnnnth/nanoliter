//! What Nanoliter learns (learn.zig), end to end: picks in the ranking and
//! the panel, counts kept before recency carried over, what is kept read
//! back, and strict `nanoliter.*` preference isolation.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const t = std.testing;
const apps = @import("apps.zig");
const Index = apps.Index;
const search = @import("search.zig");
const view = @import("view.zig");
const font = @import("font.zig");
const tests = @import("tests.zig");

const day = std.time.s_per_day;
const t0: i64 = 1_800_000_000;

fn indexOf(gpa: std.mem.Allocator, names: []const []const u8) !Index {
    var ix: Index = .init(gpa);
    errdefer ix.deinit();
    for (names) |n| {
        var buf: [64]u8 = undefined;
        try ix.add(n, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{n}));
    }
    ix.sort();
    return ix;
}

fn top(ix: *const Index, q: []const u8) []const u8 {
    var out: [6]search.Ranked = undefined;
    const n = search.rankApps(q, ix, ix.boost.items, &out);
    return if (n == 0) "" else ix.names.items[out[0].index];
}

test "a pick lifts its app over a slightly better match, never over one named exactly that" {
    var ix = try indexOf(t.allocator, &.{ "Calculator", "Calendar", "Notes", "Notes Helper", "Chess", "Google Chrome" });
    defer ix.deinit();
    // Calculator, used daily: it leads "ca" (and Calendar, by a hair, would
    // without it).
    for (0..30) |d| ix.openedAt(ix.find("Calculator").?, "", null, t0 - @as(i64, @intCast(d)) * day);
    try t.expectEqualStrings("Calculator", top(&ix, "ca"));
    // Calendar, opened once for "ca": it leads "ca" and "c", not "calc".
    ix.openedAt(ix.find("Calendar").?, "ca", null, t0);
    try t.expectEqualStrings("Calendar", top(&ix, "ca"));
    try t.expectEqualStrings("Calendar", top(&ix, "C"));
    try t.expectEqualStrings("Calculator", top(&ix, "calc"));
    // A word's start over a prefix: Chrome for "ch", not Chess.
    try t.expectEqualStrings("Chess", top(&ix, "ch"));
    ix.openedAt(ix.find("Google Chrome").?, "ch", null, t0);
    try t.expectEqualStrings("Google Chrome", top(&ix, "ch"));
    // Notes Helper opened for "notes": still under Notes for "notes", just
    // under it; first for "note", which no app is named.
    ix.openedAt(ix.find("Notes Helper").?, "notes", null, t0);
    var out: [6]search.Ranked = undefined;
    const n = search.rankApps("Notes ", &ix, ix.boost.items, &out);
    try t.expect(n >= 2);
    try t.expectEqualStrings("Notes", ix.names.items[out[0].index]);
    try t.expectEqualStrings("Notes Helper", ix.names.items[out[1].index]);
    try t.expectEqual(out[0].match.score - 1, out[1].match.score);
    try t.expectEqualStrings("Notes Helper", top(&ix, "note"));
    // Used more than Notes Helper, Notes still wins "notes" by its name.
    for (0..10) |_| ix.openedAt(ix.find("Notes").?, "", null, t0);
    try t.expectEqualStrings("Notes", top(&ix, "notes"));
}

test "opening without a text, or with one too long, teaches nothing" {
    var ix = try indexOf(t.allocator, &.{ "Calculator", "Calendar" });
    defer ix.deinit();
    ix.openedAt(1, "", null, t0);
    ix.openedAt(1, "   ", null, t0);
    const long: [40]u8 = @splat('c');
    ix.openedAt(1, &long, null, t0);
    try t.expectEqual(@as(?u32, null), ix.picks.lookup("c"));
}

test "only an app's row teaches: not the answer or Search Files" {
    const gpa = t.allocator;
    var ix = try indexOf(gpa, &.{ "Chess", "Google Chrome", "Calculator" });
    defer ix.deinit();
    var probe: tests.Probe = .{};
    var mem: nanoui.kv.Memory = .{ .gpa = gpa };
    defer mem.deinit();
    var s: view.Nanolight = .{ .index = &ix, .kv = mem.store() };
    defer s.query.deinit();
    s.host = probe.host();
    s.reveal();
    var tt: ui.Tester = undefined;
    try tt.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = 480, .theme = font.themed(.dark_theme) });
    defer tt.deinit();
    tt.settle(1);
    // The answer, copied; Search Files for what no app is called.
    for ([_][]const u8{ "2+2", "zqxjv" }) |q| {
        tests.press(&tt, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = q } });
        tests.press(&tt, &.{.{ .command = .insert_newline }});
        // Return to Root search cleanly (zqxjv enters File search on macOS).
        s.reveal();
        tt.settle(1);
    }
    for (ix.picks.slots) |slot| try t.expectEqual(@as(u8, 0), slot.len);
    try t.expect(!mem.store().has("nanoliter.picks"));
    // Chrome, a row down under Chess, for "ch": next time it leads.
    tests.press(&tt, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "ch" } });
    try t.expectEqual(@as(u32, ix.find("Chess").?), s.res.rows[0].app);
    try t.expect(tt.shortcut(.{ .key = ui.Shortcut.down }));
    tests.press(&tt, &.{.{ .command = .insert_newline }});
    try t.expectEqualStrings("/Applications/Google Chrome.app", probe.opened[0..probe.opened_len]);
    try t.expectEqual(@as(?u32, ix.find("Google Chrome").?), ix.picks.lookup("ch"));
    // The panel again, the same text typed.
    s.reveal();
    tests.press(&tt, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "ch" } });
    try t.expectEqual(@as(u32, ix.find("Google Chrome").?), s.res.rows[0].app);
    // Kept under nanoliter.picks, never nanolight.picks.
    const kept = (try mem.store().get(gpa, "nanoliter.picks")).?;
    defer gpa.free(kept);
    try t.expectEqualStrings("ch\t/Applications/Google Chrome.app\n", kept);
    try t.expect(!mem.store().has("nanolight.picks"));
}

test "counts kept before recency carry over as they ranked, once, then fade" {
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    const before = "/Applications/Safari.app\t5\n/Applications/Notes.app\t40\nCalendar\t2\n/Applications/Gone.app\t9\n";
    try mem.put("nanoliter.launches", before);
    var ix = try indexOf(t.allocator, &.{ "Safari", "Notes", "Calendar", "Mail" });
    defer ix.deinit();
    ix.starters = &.{ "Mail", "Safari" };
    ix.loadAt(mem.store(), t0);
    const safari = ix.find("Safari").?;
    const notes = ix.find("Notes").?;
    const calendar = ix.find("Calendar").?;
    // Lifted as the counts lifted them (25 a count, up to 250) ...
    try t.expectEqual(@as(u16, 125), ix.boost.items[safari]);
    try t.expectEqual(@as(u16, 250), ix.boost.items[notes]);
    try t.expectEqual(@as(u16, 50), ix.boost.items[calendar]);
    try t.expectEqual(@as(u16, 0), ix.boost.items[ix.find("Mail").?]);
    // ... and suggested in the order they were.
    var out: [5]u32 = undefined;
    try t.expectEqual(@as(usize, 4), ix.suggestions(&out));
    try t.expectEqualSlices(u32, &.{ notes, safari, calendar, ix.find("Mail").? }, out[0..4]);
    const counts = (try mem.store().get(t.allocator, "nanoliter.launches")).?;
    defer t.allocator.free(counts);
    try t.expectEqualStrings("/Applications/Calendar.app\t2\n/Applications/Notes.app\t40\n/Applications/Safari.app\t5\n", counts);
    try t.expect(mem.store().has("nanoliter.recent"));
    try t.expect(!mem.store().has("nanolight.recent"));
    // A week on, not started again: faded.
    var later = try indexOf(t.allocator, &.{ "Safari", "Notes", "Calendar", "Mail" });
    defer later.deinit();
    later.loadAt(mem.store(), t0 + 7 * day);
    try t.expectEqual(ix.warm.items[safari], later.warm.items[safari]);
    try t.expectEqual(@as(u16, 88), later.boost.items[safari]);
    try t.expectEqual(@as(u16, 5), later.launches.items[safari]);
    // A brand-new install: nothing lifted, the starters suggested.
    var fresh = try indexOf(t.allocator, &.{ "Safari", "Mail" });
    defer fresh.deinit();
    fresh.starters = &.{ "Mail", "Safari" };
    var empty: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer empty.deinit();
    fresh.loadAt(empty.store(), t0);
    for (fresh.boost.items) |b| try t.expectEqual(@as(u16, 0), b);
    try t.expectEqual(@as(usize, 2), fresh.suggestions(&out));
    try t.expectEqualStrings("Mail", fresh.names.items[out[0]]);
    try t.expect(!empty.store().has("nanoliter.recent"));
}

test "what is kept reads back the same, ignores nanolight.* keys, and suggests latest first" {
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    // Seed upstream keys to prove Nanoliter ignores them completely.
    try mem.put("nanolight.launches", "/Applications/Safari.app\t99\n");
    try mem.put("nanolight.recent", "/Applications/Safari.app\t1800000000\n");
    try mem.put("nanolight.picks", "ma\t/Applications/Safari.app\n");

    var ix = try indexOf(t.allocator, &.{ "Safari", "Notes", "Mail", "Maps" });
    defer ix.deinit();
    // Notes used a lot a month ago, Mail twice this week, Maps for "ma".
    for (0..8) |k| ix.openedAt(ix.find("Notes").?, "", mem.store(), t0 - 40 * day + @as(i64, @intCast(k)) * day);
    ix.openedAt(ix.find("Mail").?, "", mem.store(), t0 - 2 * day);
    ix.openedAt(ix.find("Mail").?, "", mem.store(), t0 - day);
    ix.openedAt(ix.find("Maps").?, "ma", mem.store(), t0);
    var back = try indexOf(t.allocator, &.{ "Maps", "Mail", "Safari", "Notes", "Weather" });
    defer back.deinit();
    back.loadAt(mem.store(), t0);
    for ([_][]const u8{ "Safari", "Notes", "Mail", "Maps" }) |name| {
        const a = ix.find(name).?;
        const b = back.find(name).?;
        try t.expectEqual(ix.launches.items[a], back.launches.items[b]);
        try t.expectEqual(ix.warm.items[a], back.warm.items[b]);
        try t.expectEqual(ix.boost.items[a], back.boost.items[b]);
    }
    try t.expectEqual(@as(u16, 0), back.launches.items[back.find("Safari").?]);
    try t.expectEqual(@as(?u32, back.find("Maps").?), back.picks.lookup("ma"));
    try t.expectEqualStrings("Maps", top(&back, "ma"));
    // Notes was opened most (8), Mail lately (twice): Mail first.
    var out: [3]u32 = undefined;
    _ = back.suggestions(&out);
    try t.expectEqualStrings("Mail", back.names.items[out[0]]);
    try t.expectEqualStrings("Notes", back.names.items[out[1]]);
    try t.expectEqualStrings("Maps", back.names.items[out[2]]);
}
