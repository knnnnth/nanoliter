//! The computer's own commands, as rows: sleep, the volume, and on a PC
//! lock, restart, shut down and the like. Found by name or by what people
//! call them ("reboot", "power off"), under the apps like System Settings'
//! panes, and only with a close match: a loose one would list under nearly
//! every query. Each platform lists only what it can do without asking
//! for a permission and through public means (system_actions.zig does
//! them). Left out, and why:
//!
//!   - Mac: Lock Screen (only a private call, login.framework's
//!     SACLockScreenImmediate); Restart, Shut Down, Log Out (Apple Events
//!     to loginwindow: Nanolight's hardened runtime has no Apple Events
//!     entitlement, and whether the system asks consent for them isn't
//!     documented); Empty Trash (Apple Events to Finder ask consent; the
//!     Trash folder needs Full Disk Access); Dark Mode (System Events asks
//!     consent; otherwise only SkyLight's private calls).
//!   - Windows: Show Screen Saver, Sleep Displays, Dark Mode (no
//!     documented call that doesn't depend on another window or an
//!     undocumented registry value).
//!   - Linux: Log Out, Show Screen Saver, Sleep Displays, Dark Mode (each
//!     desktop its own; logind's terminate-session would skip the
//!     desktop's own logout).
const std = @import("std");
const builtin = @import("builtin");
const search = @import("search.zig");
const nanoui = @import("nanoui");
const os = builtin.os.tag;

pub const Id = enum(u8) {
    lock,
    sleep,
    sleep_displays,
    screen_saver,
    restart,
    shut_down,
    log_out,
    empty_trash,
    mute,
    volume_up,
    volume_down,
};

pub const Command = struct {
    id: Id,
    name: []const u8,
    /// An SF Symbol (nanoui draws its own off the Mac).
    icon: []const u8,
    keywords: []const []const u8 = &.{},
    /// What it does, said when it asks first.
    note: []const u8 = "",
    /// Asks "Restart?" in the panel before it runs.
    confirm: bool = false,
    /// The panel stays up after it, to run it again.
    keep_open: bool = false,
};

const mac = os == .macos;
const windows = os == .windows;

/// What happens to open apps: Windows asks each to close, and one can
/// hold it up; systemd ends them.
const ends = if (windows) asked else "Open apps are closed, without asking to save.";
const asked = "Apps are asked to quit first; one with unsaved work can stop it.";

pub const all = [_]Command{
    .{ .id = .lock, .name = "Lock Screen", .icon = "lock.fill", .keywords = &.{ "lock", "lock computer" } },
    .{ .id = .sleep, .name = "Sleep", .icon = if (mac) "moon.fill" else "moon", .keywords = &.{ "suspend", "standby" } },
    .{ .id = .sleep_displays, .name = "Sleep Displays", .icon = "display", .keywords = &.{ "display off", "screen off", "turn off display" } },
    .{ .id = .screen_saver, .name = "Show Screen Saver", .icon = "tv", .keywords = &.{"screensaver"} },
    .{ .id = .restart, .name = "Restart", .icon = "arrow.clockwise", .keywords = &.{ "reboot", "restart computer" }, .confirm = true, .note = ends },
    .{ .id = .shut_down, .name = "Shut Down", .icon = if (mac) "power" else "stop.circle", .keywords = &.{ "shutdown", "power off", "turn off" }, .confirm = true, .note = ends },
    .{ .id = .log_out, .name = "Log Out", .icon = if (mac) "rectangle.portrait.and.arrow.right" else "arrow.right.square", .keywords = &.{ "logout", "log off", "sign out" }, .confirm = true, .note = asked },
    .{ .id = .empty_trash, .name = if (windows) "Empty Recycle Bin" else "Empty Trash", .icon = "trash", .keywords = &.{ "trash", "recycle bin", "empty bin" }, .confirm = true, .note = "What is in it is deleted for good." },
    .{ .id = .mute, .name = "Mute / Unmute", .icon = if (mac) "speaker.slash.fill" else "speaker.wave.2.fill", .keywords = &.{ "mute", "unmute", "volume mute", "sound off" } },
    .{ .id = .volume_up, .name = "Volume Up", .icon = if (mac) "speaker.wave.3.fill" else "speaker.wave.2.fill", .keywords = &.{ "louder", "turn up" }, .keep_open = true },
    .{ .id = .volume_down, .name = "Volume Down", .icon = if (mac) "speaker.wave.1.fill" else "speaker.wave.2.fill", .keywords = &.{ "quieter", "turn down" }, .keep_open = true },
};

pub fn get(id: Id) Command {
    return all[@intFromEnum(id)];
}

comptime {
    for (all, 0..) |c, i| std.debug.assert(@intFromEnum(c.id) == i);
}

/// Whether `id` is listed on `tag`: done cleanly, without a prompt.
pub fn availableOn(tag: std.Target.Os.Tag, id: Id) bool {
    return switch (tag) {
        .macos => switch (id) {
            .sleep, .sleep_displays, .screen_saver, .mute, .volume_up, .volume_down => true,
            .lock, .restart, .shut_down, .log_out, .empty_trash => false,
        },
        .windows => switch (id) {
            .lock, .sleep, .restart, .shut_down, .log_out, .empty_trash, .mute, .volume_up, .volume_down => true,
            .sleep_displays, .screen_saver => false,
        },
        .linux => switch (id) {
            .lock, .sleep, .restart, .shut_down, .empty_trash, .mute, .volume_up, .volume_down => true,
            .sleep_displays, .screen_saver, .log_out => false,
        },
        else => false,
    };
}

pub fn available(id: Id) bool {
    return availableOn(os, id);
}

/// At most this many rows.
pub const max_rows = 3;
/// A whole name, its start or a word's start: not initials ("ss" is
/// System Settings, not Show Screen Saver), not letters anywhere.
const min_score = 750;
/// Two letters are an app's start; a command wants a word.
const min_len = 3;

/// Times each was run, for the same lift opened apps get (search.zig).
var launches: [all.len]u16 = @splat(0);
const store_key = "nanoliter.system";

/// The commands `query` asks for on this platform, best first, into
/// `out`; how many.
pub fn rank(query: []const u8, out: []search.Ranked) usize {
    return rankOn(os, query, out);
}

pub fn rankOn(tag: std.Target.Os.Tag, query: []const u8, out: []search.Ranked) usize {
    const q = std.mem.trim(u8, query, " ");
    if (q.len < min_len) return 0;
    var n: usize = 0;
    for (all, 0..) |cmd, i| {
        if (!availableOn(tag, cmd.id)) continue;
        var best = search.score(q, cmd.name);
        if (best != null and best.?.score < min_score) best = null;
        for (cmd.keywords) |k| if (search.score(q, k)) |m| {
            // As a pane's words do: a little under its name, lighting nothing.
            var via = m;
            via.score -= 40;
            via.n = 0;
            if (m.score >= min_score and (best == null or via.score > best.?.score)) best = via;
        };
        var m = best orelse continue;
        m.score += @min(@as(i32, launches[i]) * 25, 250);
        const r: search.Ranked = .{ .index = @intCast(i), .match = m };
        if (n < out.len) {
            out[n] = r;
            n += 1;
        } else {
            var worst: usize = 0;
            for (out[1..n], 1..) |o, j| if (o.match.score < out[worst].match.score) {
                worst = j;
            };
            if (m.score > out[worst].match.score) out[worst] = r;
        }
    }
    std.sort.pdq(search.Ranked, out[0..n], {}, struct {
        fn f(_: void, a: search.Ranked, b: search.Ranked) bool {
            return a.match.score > b.match.score;
        }
    }.f);
    return n;
}

/// Counts a run, and keeps the counts in `store`.
pub fn ran(id: Id, store: ?nanoui.kv.Store) void {
    launches[@intFromEnum(id)] +|= 1;
    const kv = store orelse return;
    var buf: [all.len * 24]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (launches, 0..) |l, i| if (l > 0) w.print("{s}\t{d}\n", .{ @tagName(all[i].id), l }) catch break;
    kv.set(store_key, w.buffered()) catch {};
}

/// The counts `ran` kept.
pub fn load(store: nanoui.kv.Store, gpa: std.mem.Allocator) void {
    const v = (store.get(gpa, store_key) catch null) orelse return;
    defer gpa.free(v);
    var lines = std.mem.splitScalar(u8, v, '\n');
    while (lines.next()) |line| {
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const id = std.meta.stringToEnum(Id, line[0..tab]) orelse continue;
        launches[@intFromEnum(id)] = std.fmt.parseInt(u16, line[tab + 1 ..], 10) catch 0;
    }
}

/// Forgets the counts (tests).
pub fn reset() void {
    launches = @splat(0);
}

fn names(tag: std.Target.Os.Tag, q: []const u8, buf: *[max_rows][]const u8) [][]const u8 {
    var out: [max_rows]search.Ranked = undefined;
    const n = rankOn(tag, q, &out);
    for (out[0..n], 0..) |r, i| buf[i] = all[r.index].name;
    return buf[0..n];
}

test "commands are found by name and by the words people use" {
    const t = std.testing;
    reset();
    var buf: [max_rows][]const u8 = undefined;
    try t.expectEqualStrings("Sleep", names(.macos, "sleep", &buf)[0]);
    try t.expectEqualStrings("Sleep Displays", names(.macos, "sleep", &buf)[1]);
    try t.expectEqualStrings("Sleep Displays", names(.macos, "display off", &buf)[0]);
    try t.expectEqualStrings("Show Screen Saver", names(.macos, "screensaver", &buf)[0]);
    try t.expectEqualStrings("Mute / Unmute", names(.macos, "mute", &buf)[0]);
    try t.expectEqual(@as(usize, 3), names(.macos, "volume", &buf).len);
    try t.expectEqualStrings("Restart", names(.windows, "reboot", &buf)[0]);
    try t.expectEqualStrings("Shut Down", names(.linux, "power off", &buf)[0]);
    try t.expectEqualStrings("Shut Down", names(.windows, "shutdown", &buf)[0]);
    try t.expectEqualStrings("Log Out", names(.windows, "logout", &buf)[0]);
    try t.expectEqualStrings("Log Out", names(.windows, "sign out", &buf)[0]);
    try t.expectEqualStrings("Lock Screen", names(.linux, "lock", &buf)[0]);
    try t.expectEqualStrings(get(.empty_trash).name, names(.linux, "trash", &buf)[0]);
    try t.expectEqualStrings(get(.empty_trash).name, names(.windows, "recycle bin", &buf)[0]);
    // A word's start in the name lights its letters; a keyword's light none.
    var out: [max_rows]search.Ranked = undefined;
    _ = rankOn(.macos, "displays", &out);
    try t.expectEqual(@as(u8, 8), out[0].match.n);
    _ = rankOn(.windows, "reboot", &out);
    try t.expectEqual(@as(u8, 0), out[0].match.n);
}

test "loose letters, initials and two letters list no command" {
    const t = std.testing;
    reset();
    var out: [max_rows]search.Ranked = undefined;
    for ([_]std.Target.Os.Tag{ .macos, .windows, .linux }) |tag| {
        // Initials ("ss" is System Settings), short starts, letters anywhere.
        for ([_][]const u8{ "ss", "sl", "re", "saf", "sss", "slp", "safari", "notes", "chrome", "terminal", "code", "own", "art", "liquid glass" }) |q|
            try t.expectEqual(@as(usize, 0), rankOn(tag, q, &out));
    }
}

test "each platform lists only what it can do without a prompt" {
    const t = std.testing;
    reset();
    var out: [max_rows]search.Ranked = undefined;
    // The Mac: nothing that would need Apple Events or a private call.
    for ([_][]const u8{ "lock screen", "restart", "shut down", "log out", "empty trash" }) |q|
        try t.expectEqual(@as(usize, 0), rankOn(.macos, q, &out));
    try t.expect(availableOn(.macos, .screen_saver) and availableOn(.macos, .sleep_displays));
    // Windows: no screen saver or display sleep; Linux: no log out.
    try t.expectEqual(@as(usize, 0), rankOn(.windows, "screen saver", &out));
    try t.expectEqual(@as(usize, 0), rankOn(.windows, "sleep displays", &out));
    try t.expectEqual(@as(usize, 0), rankOn(.linux, "log out", &out));
    try t.expectEqual(@as(usize, 0), rankOn(.freebsd, "sleep", &out));
    // What asks first: the ones that can't be undone.
    for (all) |c| try t.expectEqual(c.id == .restart or c.id == .shut_down or c.id == .log_out or c.id == .empty_trash, c.confirm);
}

test "running one lifts it, and the counts are kept" {
    const t = std.testing;
    reset();
    defer reset();
    var out: [max_rows]search.Ranked = undefined;
    _ = rankOn(.macos, "sleep", &out);
    try t.expectEqualStrings("Sleep", all[out[0].index].name);
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    for (0..5) |_| ran(.sleep_displays, mem.store());
    _ = rankOn(.macos, "sleep", &out);
    try t.expectEqualStrings("Sleep Displays", all[out[0].index].name);
    reset();
    load(mem.store(), t.allocator);
    try t.expectEqual(@as(u16, 5), launches[@intFromEnum(Id.sleep_displays)]);
}
