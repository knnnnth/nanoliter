//! What Root search lists for a query, in order: the answer when it is math or
//! currency, the apps that match it (or, with no query, suggestions), Settings,
//! System Settings panes, Path completion rows (for `/` or `~`), and the
//! explicit Search Files row under `Use "<text>" with…` for searchable text.
//! Root search never searches files by name and never adds web/AI fallbacks.
const std = @import("std");
const search = @import("search.zig");
const files = @import("files.zig");
const calc = @import("calc.zig");
const currency = @import("currency.zig");
const network_quality = @import("network_quality.zig");
const units = @import("units.zig");
const carry = @import("carry.zig");
const panes = @import("settings_panes.zig");
const system = @import("system_commands.zig");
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
    /// Path completion row (`/` or `~`) in Root search.
    file,
    /// Apple's built-in network test, when explicitly requested on macOS.
    speed_test,
    /// Nanoliter's own Settings, listed when the query asks for them.
    settings,
    /// A pane of System Settings (`Row.app` its place in settings_panes.zig).
    pane,
    /// A command of the computer's own (`Row.app` its place in system_commands.zig).
    system,
    /// Explicit Search Files row under `Use "<text>" with…`, entering File search.
    search_files,

    /// The row's kind as its trailing label shows it.
    pub fn label(k: Kind) []const u8 {
        return switch (k) {
            .calc => "Calculator",
            .currency => "Currency",
            .app => "Application",
            .file => "File",
            .speed_test => "Network",
            .settings => "Nanoliter",
            .pane => "System Settings",
            .system => "System",
            .search_files => "File search",
        };
    }

    /// What Return does to it.
    pub fn action(k: Kind) []const u8 {
        return switch (k) {
            .calc => "Copy Answer",
            .currency => "Copy Amount",
            .app => "Open Application",
            .file => "Open",
            .speed_test => "Run Speed Test",
            .settings => "Open Settings",
            .pane => "Open in System Settings",
            .system => "Run Command",
            .search_files => "Search Files",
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
    /// A unit conversion's side of the card: what was typed read back
    /// ("5 ft 3 in") over its unit's name; empty for math and currency,
    /// whose card shows the query.
    from_buf: [64]u8 = undefined,
    from: []const u8 = "",
    from_name: []const u8 = "",
    /// Math that went on from the last answer, written out for the card
    /// ("3,072 × 2"); empty when the card shows the query as typed.
    expr_buf: [128]u8 = undefined,
    expr: []const u8 = "",
    /// What a continuation goes on from (carry.zig), set by the panel.
    base: ?carry.Last = null,
    /// The math row's answer as it would be carried on: its value and unit.
    value: carry.Last = .{ .value = 0 },
    /// Section header for Search Files: `Use "<text>" with…`.
    use_head_buf: [280]u8 = undefined,
    use_head_len: usize = 0,

    pub fn slice(r: *const Results) []const Row {
        return r.rows[0..r.n];
    }

    /// Lists what `query` finds in the app index, System Settings panes,
    /// Path completion (`/` or `~`), and the explicit Search Files handoff,
    /// or `suggestions` when the query is empty.
    pub fn build(r: *Results, query_in: []const u8, ix: *const Index, suggestions: []const u32, found: *const files.List) void {
        const boost = ix.boost.items;
        r.n = 0;
        r.use_head_len = 0;
        r.from = "";
        r.from_name = "";
        r.expr = "";
        const query = std.mem.trim(u8, query_in, " \t\r\n");
        r.suggested = query.len == 0;
        if (query.len == 0) {
            for (suggestions[0..@min(suggestions.len, max_apps)]) |i| r.push(.{ .kind = .app, .app = i });
            return;
        }
        // Going on from the last answer: first when it starts with an
        // operator ("+ 5 * 2"), else only when nothing else answers ("-5").
        const cont = if (r.base) |b| carry.resolve(query, b, &r.expr_buf) else null;
        if (cont != null and carry.leads(query)) {
            r.carried(cont.?);
        } else if (calc.eval(query)) |v| {
            r.math(v);
        } else if (currency.parse(query)) |_| {
            // Answer / note filled by the caller from a live rate (or a status).
            r.push(.{ .kind = .currency });
        } else if (units.parse(query)) |cv| {
            r.conversion(&cv);
        } else if (cont) |k| r.carried(k);
        var ranked: [max_apps]search.Ranked = undefined;
        const n = search.rankApps(query, ix, boost, &ranked);
        const settings = isSettings(query);
        const speed_test = network_quality.matchesOn(@import("builtin").os.tag, query);
        // Math and currency keep their answer and matching apps.
        if (r.n > 0 and (r.rows[0].kind == .calc or r.rows[0].kind == .currency)) {
            for (ranked[0..n]) |x| r.push(.{ .kind = .app, .app = x.index, .match = x.match });
            return;
        }
        // Root search includes file rows only for Path completion (`/` or `~`).
        const is_path = files.isPath(query);
        const path_found: usize = if (is_path) found.n else 0;
        // Search Files is offered for searchable non-path text (2+ printable chars on macOS).
        const search_files = files.eligible(query);
        if (search_files) {
            const head = std.fmt.bufPrint(&r.use_head_buf, "Use \"{s}\" with…", .{query}) catch "Use with…";
            r.use_head_len = head.len;
        }
        var pane_rows: [max_panes]search.Ranked = undefined;
        const np = if (settings) 0 else panes.rank(query, &pane_rows);
        var sys_rows: [system.max_rows]search.Ranked = undefined;
        const ns = if (settings) 0 else system.rank(query, &sys_rows);
        const heads: usize = @as(usize, @intFromBool(speed_test)) + @as(usize, @intFromBool(n > 0)) +
            @as(usize, @intFromBool(np > 0)) + @as(usize, @intFromBool(ns > 0)) +
            @as(usize, @intFromBool(settings)) + @as(usize, @intFromBool(path_found > 0)) +
            @as(usize, @intFromBool(search_files));
        const limit = max_rows -| (heads -| 3);
        const fixed: usize = @as(usize, @intFromBool(speed_test)) + @as(usize, @intFromBool(settings)) + @as(usize, @intFromBool(search_files));
        const first_sys: usize = @intFromBool(ns > 0);
        const first_pane: usize = @intFromBool(np > 0);
        const file_row: usize = @intFromBool(path_found > 0);
        // Apps come first. System commands, panes, and Path completion each claim a row if present;
        // Search Files is always appended under `Use "<text>" with…`.
        const app_count = @min(n, limit -| fixed -| first_sys -| first_pane -| file_row);
        const sys_count = @min(ns, limit -| fixed -| first_pane -| file_row -| app_count);
        const pane_count = @min(np, limit -| fixed -| file_row -| app_count -| sys_count);
        const count = @min(path_found, limit -| fixed -| app_count -| sys_count -| pane_count);
        // The explicit speed-test action leads its query, without running on type.
        if (speed_test) r.push(.{ .kind = .speed_test });
        // An exact path leads, with its siblings under one Files head.
        if (is_path and found.exact) for (0..count) |i| {
            r.push(.{ .kind = .file, .file = @intCast(i), .match = found.entries[i].match });
        };
        for (ranked[0..app_count]) |x| r.push(.{ .kind = .app, .app = x.index, .match = x.match });
        for (sys_rows[0..sys_count]) |x| r.push(.{ .kind = .system, .app = x.index, .match = x.match });
        // "settings" / "preferences": Nanoliter's own screen, right under
        // the apps: Return still opens System Settings, a key away from this.
        if (settings) r.push(.{ .kind = .settings });
        for (pane_rows[0..pane_count]) |x| r.push(.{ .kind = .pane, .app = x.index, .match = x.match });
        if (is_path and !found.exact) for (0..count) |i| {
            r.push(.{ .kind = .file, .file = @intCast(i), .match = found.entries[i].match });
        };
        if (search_files) r.push(.{ .kind = .search_files });
    }

    fn math(r: *Results, v: f64) void {
        r.answer = calc.format(&r.answer_buf, v, true);
        r.hex = if (v >= 0 and v < 1e15 and v == @round(v))
            std.fmt.bufPrint(&r.hex_buf, "0x{X}", .{@as(u64, @intFromFloat(v))}) catch ""
        else
            "";
        r.value = .{ .value = v };
        r.push(.{ .kind = .calc });
    }

    /// Offline, so the math row: it copies as math does.
    fn conversion(r: *Results, cv: *const units.Conversion) void {
        r.answer = units.amount(&r.answer_buf, cv.value, cv.to);
        r.hex = cv.to.name;
        r.from = units.source(&r.from_buf, cv);
        r.from_name = cv.fromName();
        r.value = .{ .value = cv.value, .unit = cv.to };
        r.push(.{ .kind = .calc });
    }

    fn carried(r: *Results, k: carry.Carried) void {
        switch (k.answer) {
            .math => |v| {
                r.math(v);
                r.expr = k.expr;
            },
            .conversion => |cv| r.conversion(&cv),
        }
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

    fn sectionName(r: *const Results, k: Kind) []const u8 {
        return switch (k) {
            .calc, .currency => "Calculator",
            .app => if (r.suggested) "Suggestions" else "Applications",
            .file => "Files",
            .speed_test => "Network",
            .settings => "Nanoliter",
            .pane => "System Settings",
            .system => "System",
            .search_files => r.use_head_buf[0..r.use_head_len],
        };
    }

    /// The header above row `i`, if a section starts there.
    pub fn section(r: *const Results, i: usize) ?[]const u8 {
        const name = r.sectionName(r.rows[i].kind);
        if (i > 0 and std.mem.eql(u8, r.sectionName(r.rows[i - 1].kind), name)) return null;
        return name;
    }
};

/// What Return on the math row copies for `query` alone (no last answer to
/// go on from): the number as shown, ungrouped, without its unit, as
/// carry.plain gives `Results.value`.
pub fn copied(buf: []u8, query: []const u8) ?[]const u8 {
    if (calc.eval(query)) |v| return calc.format(buf, v, false);
    return units.copy(buf, query);
}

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

test "math, apps, and Search Files handoff in Root search" {
    const t = std.testing;
    var ix = try testIndex(t.allocator, &.{ "Safari", "System Settings", "Calculator" });
    defer ix.deinit();
    var r: Results = .{};
    r.build("saf", &ix, &.{}, &.{});
    try t.expectEqual(Kind.app, r.rows[0].kind);
    try t.expectEqual(@as(u32, 0), r.rows[0].app);
    try t.expectEqualStrings("Applications", r.section(0).?);
    if (mac) {
        // Top match keeps row 0; Search Files is appended under Use "<text>" with….
        try t.expectEqual(@as(usize, 2), r.n);
        try t.expectEqual(Kind.search_files, r.rows[1].kind);
        try t.expectEqualStrings("Use \"saf\" with…", r.section(1).?);
    } else {
        try t.expectEqual(@as(usize, 1), r.n);
    }
    r.build("2^10 * 3", &ix, &.{}, &.{});
    try t.expectEqual(Kind.calc, r.rows[0].kind);
    try t.expectEqualStrings("3,072", r.answer);
    try t.expectEqualStrings("0xC00", r.hex);
    try t.expectEqual(@as(usize, 1), r.n);
    r.build("", &ix, &.{ 2, 0 }, &.{});
    try t.expectEqual(@as(usize, 2), r.n);
    try t.expectEqualStrings("Suggestions", r.section(0).?);
    // Below 2 chars: no Search Files row.
    r.build("z", &ix, &.{}, &.{});
    try t.expectEqual(@as(usize, 0), r.n);
    // Arbitrary unmatched text (2+ chars): Search Files is first and selected on macOS;
    // zero web, AI, or browser fallback rows.
    r.build("liquid glass", &ix, &.{}, &.{});
    if (mac) {
        try t.expectEqual(@as(usize, 1), r.n);
        try t.expectEqual(Kind.search_files, r.rows[0].kind);
        try t.expectEqualStrings("Use \"liquid glass\" with…", r.section(0).?);
    } else {
        try t.expectEqual(@as(usize, 0), r.n);
    }
    // Paths never offer Search Files and only splice Path completion rows.
    var path_found: files.List = .{ .allocator = t.allocator, .exact = true };
    defer path_found.deinit();
    path_found.add("/tmp", true, .{ .score = 2000 });
    r.build("/tmp", &ix, &.{}, &path_found);
    try t.expectEqual(@as(usize, 1), r.n);
    try t.expectEqual(Kind.file, r.rows[0].kind);
    try t.expectEqualStrings("Files", r.section(0).?);
    // Non-path queries ignore stale entries in `found` (Root search never searches files by name).
    r.build("liquid glass", &ix, &.{}, &path_found);
    for (r.slice()) |row| try t.expect(row.kind != .file);
    // "settings": System Settings first, Nanoliter's own a row under it, then Search Files on macOS.
    r.build("settings", &ix, &.{}, &.{});
    try t.expectEqual(Kind.app, r.rows[0].kind);
    try t.expectEqual(@as(u32, 1), r.rows[0].app);
    try t.expectEqual(Kind.settings, r.rows[1].kind);
    try t.expectEqual(@as(usize, if (mac) 3 else 2), r.n);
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

test "apps, panes, and Search Files stay within max_rows" {
    if (!mac) return error.SkipZigTest;
    const t = std.testing;
    var ix = try testIndex(t.allocator, &.{ "Home", "Hopper", "Hotspot Shield", "Photos", "Shortcuts", "Photo Booth", "Phone" });
    defer ix.deinit();
    var r: Results = .{};
    r.build("ho", &ix, &.{}, &.{});
    var counts = std.enums.EnumArray(Kind, usize).initFill(0);
    for (r.slice()) |row| counts.set(row.kind, counts.get(row.kind) + 1);
    try t.expectEqual(@as(usize, max_apps), counts.get(.app));
    try t.expectEqual(@as(usize, max_panes), counts.get(.pane));
    try t.expectEqual(@as(usize, 1), counts.get(.search_files));
    try t.expectEqual(@as(usize, 0), counts.get(.file));
    try t.expectEqual(Kind.search_files, r.rows[r.n - 1].kind);
    try t.expect(r.n <= max_rows);
}
