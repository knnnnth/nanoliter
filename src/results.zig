//! What Root search lists for a query, in order: the answer when it is math or
//! currency, the apps that match it (or, with no query, suggestions), Settings,
//! System Settings panes, and Path completion / file rows. Arbitrary text that
//! matches nothing produces no web, AI, or browser fallback rows.
const std = @import("std");
const search = @import("search.zig");
const files = @import("files.zig");
const calc = @import("calc.zig");
const currency = @import("currency.zig");
const panes = @import("settings_panes.zig");
const mac = @import("builtin").os.tag == .macos;
const Index = @import("apps.zig").Index;

/// The key held for the panel's shortcuts (⌘1, ⌘,): Ctrl on a PC.
pub const mod = if (mac) "⌘" else "Ctrl+";
/// What the panel calls the computer it runs on.
pub const machine = if (mac) "Mac" else "PC";

pub const Kind = enum {
    calc,
    /// A currency conversion (`Row` carries none; `Results.answer` holds it).
    currency,
    app,
    file,
    /// Nanoliter's own Settings, listed when the query asks for them.
    settings,
    /// A pane of System Settings (`Row.app` its place in settings_panes.zig).
    pane,

    /// The row's kind as its trailing label shows it.
    pub fn label(k: Kind) []const u8 {
        return switch (k) {
            .calc => "Calculator",
            .currency => "Currency",
            .app => "Application",
            .file => "File",
            .settings => "Nanoliter",
            .pane => "System Settings",
        };
    }

    /// What Return does to it.
    pub fn action(k: Kind) []const u8 {
        return switch (k) {
            .calc => "Copy Answer",
            .currency => "Copy Amount",
            .app => "Open Application",
            .file => "Open",
            .settings => "Open Settings",
            .pane => "Open in System Settings",
        };
    }

    fn section(k: Kind, suggested: bool) []const u8 {
        return switch (k) {
            .calc, .currency => "Calculator",
            .app => if (suggested) "Suggestions" else "Applications",
            .file => "Files",
            .settings => "Nanoliter",
            .pane => "System Settings",
        };
    }
};

pub const Row = struct {
    kind: Kind,
    /// The app's index (`.app`).
    app: u32 = 0,
    file: u8 = 0,
    /// Which of its name's bytes the query matched.
    match: search.Match = .{ .score = 0 },
};

pub const max_apps = 6;
/// System Settings' panes, under the apps (the Mac's).
pub const max_panes = 3;
pub const max_rows = max_apps + 4 + 2;

pub const Results = struct {
    rows: [max_rows]Row = undefined,
    n: usize = 0,
    /// No query: the apps are suggestions, nothing else is listed.
    suggested: bool = false,
    /// The math's answer, as shown.
    answer_buf: [64]u8 = undefined,
    answer: []const u8 = "",
    /// A whole answer in hexadecimal too ("0xC00"), else empty.
    hex_buf: [24]u8 = undefined,
    hex: []const u8 = "",

    pub fn slice(r: *const Results) []const Row {
        return r.rows[0..r.n];
    }

    /// Lists what `query` finds in the app index, System Settings panes, and
    /// files, or `suggestions` when the query is empty.
    pub fn build(r: *Results, query_in: []const u8, ix: *const Index, suggestions: []const u32, found: *const files.List) void {
        const boost = ix.launches.items;
        r.n = 0;
        const query = std.mem.trim(u8, query_in, " ");
        r.suggested = query.len == 0;
        if (query.len == 0) {
            for (suggestions[0..@min(suggestions.len, max_apps)]) |i| r.push(.{ .kind = .app, .app = i });
            return;
        }
        if (calc.eval(query)) |v| {
            r.answer = calc.format(&r.answer_buf, v, true);
            r.hex = if (v >= 0 and v < 1e15 and v == @round(v))
                std.fmt.bufPrint(&r.hex_buf, "0x{X}", .{@as(u64, @intFromFloat(v))}) catch ""
            else
                "";
            r.push(.{ .kind = .calc });
        } else if (currency.parse(query)) |_| {
            // Answer / note filled by the caller from a live rate (or a status).
            r.push(.{ .kind = .currency });
        }
        var ranked: [max_apps]search.Ranked = undefined;
        const n = search.rankApps(query, ix, boost, &ranked);
        const settings = isSettings(query);
        // Math and currency keep their answer and matching apps.
        if (r.n > 0 and (r.rows[0].kind == .calc or r.rows[0].kind == .currency)) {
            for (ranked[0..n]) |x| r.push(.{ .kind = .app, .app = x.index, .match = x.match });
            return;
        }
        var pane_rows: [max_panes]search.Ranked = undefined;
        const np = if (settings) 0 else panes.rank(query, &pane_rows);
        const heads: usize = @as(usize, @intFromBool(n > 0)) + @as(usize, @intFromBool(np > 0)) +
            @as(usize, @intFromBool(settings)) + @as(usize, @intFromBool(found.n > 0));
        const limit = max_rows -| (heads -| 3);
        const fixed: usize = @intFromBool(settings);
        const first_pane: usize = @intFromBool(np > 0);
        const file_row: usize = @intFromBool(found.n > 0);
        // Apps come first. Panes and files each claim a row if present.
        const app_count = @min(n, limit -| fixed -| first_pane -| file_row);
        const pane_count = @min(np, limit -| fixed -| file_row -| app_count);
        const count = @min(found.n, limit -| fixed -| app_count -| pane_count);
        // An exact path leads, with its siblings under one Files head.
        if (found.exact) for (0..count) |i| {
            r.push(.{ .kind = .file, .file = @intCast(i), .match = found.entries[i].match });
        };
        for (ranked[0..app_count]) |x| r.push(.{ .kind = .app, .app = x.index, .match = x.match });
        // "settings" / "preferences": Nanoliter's own screen, right under
        // the apps: Return still opens System Settings, a key away from this.
        if (settings) r.push(.{ .kind = .settings });
        for (pane_rows[0..pane_count]) |x| r.push(.{ .kind = .pane, .app = x.index, .match = x.match });
        if (!found.exact) for (0..count) |i| {
            r.push(.{ .kind = .file, .file = @intCast(i), .match = found.entries[i].match });
        };
    }

    /// "settings" and "preferences", the words people type for this.
    fn isSettings(query: []const u8) bool {
        if (std.ascii.eqlIgnoreCase(query, "settings") or std.ascii.eqlIgnoreCase(query, "preferences")) return true;
        const keys = [_][]const u8{ "设置", "偏好设置", "系统设置", "nanoliter 设置" };
        const q = std.mem.trim(u8, query, " ");
        for (keys) |k| if (std.mem.eql(u8, q, k)) return true;
        return false;
    }

    fn push(r: *Results, row: Row) void {
        if (r.n == max_rows) return;
        r.rows[r.n] = row;
        r.n += 1;
    }

    /// The header above row `i`, if a section starts there.
    pub fn section(r: *const Results, i: usize) ?[]const u8 {
        const k = r.rows[i].kind;
        const name = k.section(r.suggested);
        if (i > 0 and std.mem.eql(u8, r.rows[i - 1].kind.section(r.suggested), name)) return null;
        return name;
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

test "currency is listed like math, without inventing a rate" {
    const t = std.testing;
    var ix = try testIndex(t.allocator, &.{"Safari"});
    defer ix.deinit();
    var r: Results = .{};
    r.build("100 USD to EUR", &ix, &.{}, &.{});
    try t.expectEqual(Kind.currency, r.rows[0].kind);
    try t.expectEqual(@as(usize, 1), r.n); // no apps match "100 USD to EUR"
    r.build("2^10 * 3", &ix, &.{}, &.{});
    try t.expectEqual(Kind.calc, r.rows[0].kind);
    // Math wins over a currency-shaped string that also evaluates (none today).
    r.build("safari", &ix, &.{}, &.{});
    try t.expect(r.rows[0].kind != .currency);
}

test "math and apps match locally; unmatched text produces no web or AI rows" {
    const t = std.testing;
    var ix = try testIndex(t.allocator, &.{ "Safari", "System Settings", "Calculator" });
    defer ix.deinit();
    var r: Results = .{};
    r.build("saf", &ix, &.{}, &.{});
    try t.expectEqual(@as(usize, 1), r.n);
    try t.expectEqual(Kind.app, r.rows[0].kind);
    try t.expectEqual(@as(u32, 0), r.rows[0].app);
    try t.expectEqualStrings("Applications", r.section(0).?);
    r.build("2^10 * 3", &ix, &.{}, &.{});
    try t.expectEqual(Kind.calc, r.rows[0].kind);
    try t.expectEqualStrings("3,072", r.answer);
    try t.expectEqualStrings("0xC00", r.hex);
    try t.expectEqual(@as(usize, 1), r.n);
    r.build("", &ix, &.{ 2, 0 }, &.{});
    try t.expectEqual(@as(usize, 2), r.n);
    try t.expectEqualStrings("Suggestions", r.section(0).?);
    // Arbitrary unmatched text produces zero web, AI, or browser fallback rows.
    r.build("liquid glass", &ix, &.{}, &.{});
    try t.expectEqual(@as(usize, 0), r.n);
    // "settings": System Settings first, Nanoliter's own a row under it.
    r.build("settings", &ix, &.{}, &.{});
    try t.expectEqual(Kind.app, r.rows[0].kind);
    try t.expectEqual(@as(u32, 1), r.rows[0].app);
    try t.expectEqual(Kind.settings, r.rows[1].kind);
    try t.expectEqual(@as(usize, 2), r.n);
}

test "System Settings' panes come under the apps (#12)" {
    if (!mac) return error.SkipZigTest;
    const t = std.testing;
    var ix = try testIndex(t.allocator, &.{ "Safari", "System Settings", "Calculator" });
    defer ix.deinit();
    var r: Results = .{};
    r.build("login items", &ix, &.{}, &.{});
    try t.expectEqual(Kind.pane, r.rows[0].kind);
    try t.expectEqualStrings("System Settings", r.section(0).?);
    try t.expectEqualStrings("Login Items & Extensions", panes.all[r.rows[0].app].name);
    // "settings" is Nanoliter's own Settings and System Settings the app,
    // not every pane with "settings" in a word for it.
    r.build("settings", &ix, &.{}, &.{});
    for (r.slice()) |row| try t.expect(row.kind != .pane);
    // Math lists no panes.
    r.build("2+2", &ix, &.{}, &.{});
    try t.expectEqual(@as(usize, 1), r.n);
}

test "apps, panes, and files stay within max_rows" {
    if (!mac) return error.SkipZigTest;
    const t = std.testing;
    var ix = try testIndex(t.allocator, &.{ "Home", "Hopper", "Hotspot Shield", "Photos", "Shortcuts", "Photo Booth", "Phone" });
    defer ix.deinit();
    var r: Results = .{};
    r.build("ho", &ix, &.{}, &.{});
    var apps_n: usize = 0;
    var panes_n: usize = 0;
    for (r.slice()) |row| switch (row.kind) {
        .app => apps_n += 1,
        .pane => panes_n += 1,
        else => {},
    };
    try t.expectEqual(@as(usize, max_apps), apps_n);
    try t.expect(panes_n > 0 and panes_n <= max_panes);
    try t.expect(r.n <= max_rows);
    var found: files.List = .{ .allocator = t.allocator };
    defer found.deinit();
    for (0..files.max_rows) |i| {
        var path: [64]u8 = undefined;
        found.add(try std.fmt.bufPrint(&path, "/tmp/ho{d}", .{i}), false, .{ .score = 1 });
    }
    r.build("ho", &ix, &.{}, &found);
    var counts = std.enums.EnumArray(Kind, usize).initFill(0);
    for (r.slice()) |row| counts.set(row.kind, counts.get(row.kind) + 1);
    try t.expectEqual(@as(usize, max_apps), counts.get(.app));
    try t.expectEqual(@as(usize, max_panes), counts.get(.pane));
    try t.expect(counts.get(.file) > 0);
    try t.expect(r.n <= max_rows);
}
