//! What Nanoliter learns from what is opened (apps.zig keeps it, search.zig
//! ranks by it): how much each entry was used lately, and which one was
//! opened for what was typed.
//!
//! Lately: every open adds one, and what was added fades by half every
//! `half_life`. Kept as one number an entry, `warm`: the unix second at
//! which that faded sum is (or was) one open's worth, later the more and
//! the more recently it was used; the sum at `now` is
//! 2^((warm - now) / half_life). One number, so it changes only when the
//! entry is opened, entries keep their order by it as time passes (the
//! empty panel's suggestions need no clock), and two Macs merge it by
//! keeping the later. A ranking reads none of it: `boost`, the points it
//! adds, is worked out for every entry once as the panel opens (one clock
//! read), and each key adds a number from a list, as it always did.
const std = @import("std");

/// How long an open takes to count half as much: two weeks. Used every
/// day, an app's faded sum settles near 20, twice what the whole lift
/// takes, so a fortnight away leaves it all; used weekly it keeps 60 to 85
/// points, monthly 7 to 32; used daily last year, none.
pub const half_life: i64 = 14 * std.time.s_per_day;

/// The most the faded sum holds: a little over daily use's 20, so years of
/// opening an app many times a day fade like a month of daily use: the
/// whole lift for three weeks after it stops, less than one fresh open's
/// after ten. Heavy use that recent still beats a single open.
pub const most: f64 = 32;

/// Points a ranking adds for each open's worth, up to `max_boost`: what
/// each count added before (25, up to 250), so a count carried over from
/// then (`seed`) lifts as much as it did.
pub const per_open: f64 = 25;
pub const max_boost: u16 = 250;

/// Points a pick (`Picks`) adds: more than a rival's whole usage lift with
/// a few points to spare, or about one tier (prefix 900, word start 800,
/// initials 750) when usage is level. Not enough to lift a substring over
/// a prefix of an app used as much.
pub const learned: i32 = 300;

/// The faded sum at `now` of an entry last `warm`; 0 if never opened.
pub fn uses(warm: i64, now: i64) f64 {
    if (warm <= 0) return 0;
    const d: f64 = @floatFromInt(warm - now);
    return @min(std.math.exp2(d / @as(f64, @floatFromInt(half_life))), most);
}

/// The `warm` of a faded sum of `n` at `now` (0 for none).
pub fn at(n: f64, now: i64) i64 {
    const c = @min(n, most);
    if (!(c > 0)) return 0;
    const s = std.math.log2(c) * @as(f64, @floatFromInt(half_life));
    return @max(1, now + @as(i64, @intFromFloat(@round(s))));
}

/// `warm` after one more open at `now`.
pub fn open(warm: i64, now: i64) i64 {
    return at(uses(warm, now) + 1, now);
}

/// A count kept before recency was, as a faded sum starting now: it lifts
/// as much as it did, then fades.
pub fn seed(count: u16, now: i64) i64 {
    return at(@floatFromInt(count), now);
}

/// A `warm` from elsewhere (another Mac, a file), no later than `most`
/// opens now: a wrong clock there can't pin an entry to the top here.
pub fn clamp(warm: i64, now: i64) i64 {
    return @max(0, @min(warm, at(most, now)));
}

/// The points `warm` lifts a match by at `now`.
pub fn boost(warm: i64, now: i64) u16 {
    return @intFromFloat(@min(@round(uses(warm, now) * per_open), @as(f64, max_boost)));
}

/// Which entry was opened for what was typed: "ca", then Calendar (not
/// Calculator). That text typed again, or a shorter one it starts with (on
/// the way to typing it), lifts that entry `learned` points (search.zig),
/// never past another named exactly what is typed. Not a longer one: the
/// letters added say something new ("calc" after a pick for "ca" means
/// Calculator), so the match ranks them.
///
/// A fixed table of `size` slots, the one taught longest ago given up for
/// a new text, looked up on every key without allocating. What is kept
/// (`nanoliter.picks`) is the text and the entry's path, oldest first, so
/// it outlives rescans; `entry` is its place in the index now (`resolve`).
/// Local to this Mac: typing differs from keyboard to keyboard.
pub const Picks = struct {
    pub const size = 64;
    /// Longer texts aren't kept: they're rarely typed twice.
    pub const key_max = 24;
    pub const none = std.math.maxInt(u32);

    pub const Slot = struct {
        key: [key_max]u8 = undefined,
        /// 0: free.
        len: u8 = 0,
        /// When it was taught, in teachings: the highest is the latest.
        tick: u32 = 0,
        entry: u32 = none,
        /// Owned (the table's allocator).
        path: []u8 = &.{},

        fn text(s: *const Slot) []const u8 {
            return s.key[0..s.len];
        }
    };

    slots: [size]Slot = @splat(.{}),
    tick: u32 = 0,

    pub fn deinit(p: *Picks, gpa: std.mem.Allocator) void {
        for (&p.slots) |*s| p.free(gpa, s);
    }

    fn free(_: *Picks, gpa: std.mem.Allocator, s: *Slot) void {
        if (s.len > 0) gpa.free(s.path);
        s.* = .{};
    }

    /// Typed text as it is kept: trimmed and in lower case; null when
    /// there is nothing to keep (empty, too long, a tab or line break).
    pub fn key(typed: []const u8, buf: *[key_max]u8) ?[]const u8 {
        const k = std.mem.trim(u8, typed, " ");
        if (k.len == 0 or k.len > key_max) return null;
        for (k, 0..) |ch, i| {
            if (ch < ' ') return null;
            buf[i] = std.ascii.toLower(ch);
        }
        return buf[0..k.len];
    }

    /// The entry `typed` (trimmed, as search.zig's `Query` has it) was
    /// last opened for, else the one last opened for a longer text it
    /// starts. Runs on every key: a pass over 64 slots, no allocation.
    pub fn lookup(p: *const Picks, typed: []const u8) ?u32 {
        if (typed.len == 0 or typed.len > key_max) return null;
        var best: ?*const Slot = null;
        for (&p.slots) |*s| {
            if (s.len < typed.len or s.entry == none) continue;
            for (typed, s.key[0..typed.len]) |a, b| {
                if (std.ascii.toLower(a) != b) break;
            } else {
                if (s.len == typed.len) return s.entry;
                if (best == null or s.tick > best.?.tick) best = s;
            }
        }
        return if (best) |b| b.entry else null;
    }

    /// `path` (at `entry` in the index now) was opened for `typed`.
    pub fn teach(p: *Picks, gpa: std.mem.Allocator, typed: []const u8, path: []const u8, entry: u32) void {
        var buf: [key_max]u8 = undefined;
        const k = key(typed, &buf) orelse return;
        const s = p.slotFor(gpa, k);
        if (s.len == 0 or !std.mem.eql(u8, s.path, path)) {
            const owned = gpa.dupe(u8, path) catch return;
            if (s.len > 0) gpa.free(s.path);
            s.path = owned;
        }
        @memcpy(s.key[0..k.len], k);
        s.len = @intCast(k.len);
        p.tick += 1;
        s.tick = p.tick;
        s.entry = entry;
    }

    /// The slot `k` has, else a free one, else the one taught longest ago
    /// (emptied).
    fn slotFor(p: *Picks, gpa: std.mem.Allocator, k: []const u8) *Slot {
        var free_slot: ?*Slot = null;
        var oldest: *Slot = &p.slots[0];
        for (&p.slots) |*s| {
            if (s.len == 0) {
                if (free_slot == null) free_slot = s;
                continue;
            }
            if (std.mem.eql(u8, s.text(), k)) return s;
            if (oldest.len > 0 and s.tick < oldest.tick) oldest = s;
        }
        if (free_slot) |s| return s;
        p.free(gpa, oldest);
        return oldest;
    }

    /// The places of the kept paths in the index now (after a load or a
    /// rescan); `find` gives a path's, or null if it is gone.
    pub fn resolve(p: *Picks, ctx: anytype, comptime find: fn (@TypeOf(ctx), []const u8) ?u32) void {
        for (&p.slots) |*s| if (s.len > 0) {
            s.entry = find(ctx, s.path) orelse none;
        };
    }

    /// "text\tpath" lines, oldest first.
    pub fn write(p: *const Picks, w: *std.Io.Writer) !void {
        var last: u32 = 0;
        while (true) {
            // Next by tick: 64 slots, written only as one is taught.
            var next: ?*const Slot = null;
            for (&p.slots) |*s| if (s.len > 0 and s.tick > last and (next == null or s.tick < next.?.tick)) {
                next = s;
            };
            const s = next orelse return;
            try w.print("{s}\t{s}\n", .{ s.text(), s.path });
            last = s.tick;
        }
    }

    /// What `write` wrote, in place of what the table had.
    pub fn read(p: *Picks, gpa: std.mem.Allocator, data: []const u8) void {
        p.deinit(gpa);
        p.tick = 0;
        var lines = std.mem.splitScalar(u8, data, '\n');
        while (lines.next()) |line| {
            const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
            const path = line[tab + 1 ..];
            if (path.len == 0 or path.len > 1024) continue;
            p.teach(gpa, line[0..tab], path, none);
        }
    }
};

const t = std.testing;
const day = std.time.s_per_day;
const t0: i64 = 1_800_000_000;

test "a recent open counts more than an old one; heavy use outlasts one open, for a while" {
    // Five opens each, two months ago and this week.
    var old: i64 = 0;
    var new: i64 = 0;
    for (0..5) |k| old = open(old, t0 - 60 * day + @as(i64, @intCast(k)) * day);
    for (0..5) |k| new = open(new, t0 - 5 * day + @as(i64, @intCast(k)) * day);
    try t.expect(new > old);
    try t.expect(boost(new, t0) > boost(old, t0));
    // Every day for a year, stopped two weeks ago: still the whole lift,
    // and more than one open today.
    var heavy: i64 = 0;
    var d: i64 = 365;
    while (d >= 14) : (d -= 1) heavy = open(heavy, t0 - d * day);
    const once = open(0, t0);
    try t.expectEqual(max_boost, boost(heavy, t0));
    try t.expect(heavy > once);
    // Ten weeks and more on, the single fresh open wins.
    try t.expect(boost(heavy, t0 + 60 * day) < boost(open(0, t0 + 60 * day), t0 + 60 * day));
    // The daily app of last year is nothing now.
    try t.expectEqual(@as(u16, 0), boost(heavy, t0 + 365 * day));
}

test "the faded sum stops at its cap, and so does the lift" {
    var w: i64 = 0;
    for (0..1000) |_| w = open(w, t0);
    try t.expectApproxEqAbs(most, uses(w, t0), 1e-6);
    try t.expectEqual(max_boost, boost(w, t0));
    // Capped, it fades below the whole lift in about three weeks.
    try t.expectEqual(max_boost, boost(w, t0 + 23 * day));
    try t.expect(boost(w, t0 + 24 * day) < max_boost);
    // Ten opens' worth is already the whole lift; one is 25 points.
    try t.expectEqual(max_boost, boost(seed(10, t0), t0));
    try t.expectEqual(@as(u16, 25), boost(open(0, t0), t0));
    // A far-off date from another Mac is held to the cap.
    try t.expectEqual(at(most, t0), clamp(t0 + 1000 * day, t0));
    try t.expectEqual(@as(i64, 0), clamp(-5, t0));
}

test "a count carried over lifts exactly as it did" {
    for (0..300) |c| {
        const count: u16 = @intCast(c);
        const was: u16 = @intCast(@min(@as(u32, count) * 25, 250));
        try t.expectEqual(was, boost(seed(count, t0), t0));
    }
    try t.expectEqual(@as(i64, 0), seed(0, t0));
}

test "a pick is found for its text and the texts on the way to it, not past it" {
    var p: Picks = .{};
    defer p.deinit(t.allocator);
    p.teach(t.allocator, " Cal ", "/Applications/Calendar.app", 3);
    try t.expectEqual(@as(?u32, 3), p.lookup("cal"));
    try t.expectEqual(@as(?u32, 3), p.lookup("CA"));
    try t.expectEqual(@as(?u32, 3), p.lookup("c"));
    try t.expectEqual(@as(?u32, null), p.lookup("calc"));
    try t.expectEqual(@as(?u32, null), p.lookup(""));
    // Two texts "c" starts: the one taught last. Its own text: its own.
    p.teach(t.allocator, "chr", "/Applications/Google Chrome.app", 7);
    try t.expectEqual(@as(?u32, 7), p.lookup("c"));
    try t.expectEqual(@as(?u32, 3), p.lookup("ca"));
    p.teach(t.allocator, "c", "/Applications/Calculator.app", 2);
    p.teach(t.allocator, "cx", "/Applications/Cx.app", 9);
    try t.expectEqual(@as(?u32, 2), p.lookup("c"));
    // Taught again, it changes its mind.
    p.teach(t.allocator, "cal", "/Applications/Calculator.app", 2);
    try t.expectEqual(@as(?u32, 2), p.lookup("cal"));
    // Nothing kept for an empty, long or odd text.
    var n: usize = 0;
    for (p.slots) |s| n += @intFromBool(s.len > 0);
    p.teach(t.allocator, "   ", "/x", 1);
    p.teach(t.allocator, "a\tb", "/x", 1);
    const long: [Picks.key_max + 1]u8 = @splat('x');
    p.teach(t.allocator, &long, "/x", 1);
    var m: usize = 0;
    for (p.slots) |s| m += @intFromBool(s.len > 0);
    try t.expectEqual(n, m);
}

test "the table gives up the pick taught longest ago" {
    var p: Picks = .{};
    defer p.deinit(t.allocator);
    var buf: [16]u8 = undefined;
    for (0..Picks.size) |i| p.teach(t.allocator, try std.fmt.bufPrint(&buf, "k{d:0>2}", .{i}), "/p", @intCast(i));
    // k00 taught again: k01 is now the oldest, and goes first.
    p.teach(t.allocator, "k00", "/p", 0);
    p.teach(t.allocator, "new", "/q", 99);
    try t.expectEqual(@as(?u32, 99), p.lookup("new"));
    try t.expectEqual(@as(?u32, 0), p.lookup("k00"));
    try t.expectEqual(@as(?u32, null), p.lookup("k01"));
    try t.expectEqual(@as(?u32, 2), p.lookup("k02"));
    var n: usize = 0;
    for (p.slots) |s| n += @intFromBool(s.len > 0);
    try t.expectEqual(@as(usize, Picks.size), n);
}

test "picks are kept as text and path, and read back in their order" {
    var p: Picks = .{};
    defer p.deinit(t.allocator);
    p.teach(t.allocator, "ca", "/Applications/Calendar.app", 1);
    p.teach(t.allocator, "chr", "/Applications/Google Chrome.app", 2);
    p.teach(t.allocator, "ch", "/Applications/Chess.app", 3);
    p.teach(t.allocator, "ca", "/Applications/Calculator.app", 4);
    var aw: std.Io.Writer.Allocating = .init(t.allocator);
    defer aw.deinit();
    try p.write(&aw.writer);
    try t.expectEqualStrings("chr\t/Applications/Google Chrome.app\nch\t/Applications/Chess.app\nca\t/Applications/Calculator.app\n", aw.written());
    var q: Picks = .{};
    defer q.deinit(t.allocator);
    q.read(t.allocator, aw.written());
    const Find = struct {
        fn f(_: void, path: []const u8) ?u32 {
            if (std.mem.eql(u8, path, "/Applications/Chess.app")) return 5;
            if (std.mem.eql(u8, path, "/Applications/Google Chrome.app")) return 6;
            return null;
        }
    };
    q.resolve({}, Find.f);
    // Chess was taught after Chrome, and Calculator is gone.
    try t.expectEqual(@as(?u32, 5), q.lookup("c"));
    try t.expectEqual(@as(?u32, 6), q.lookup("chr"));
    try t.expectEqual(@as(?u32, null), q.lookup("ca"));
    // Gone from this index, still kept.
    var again: std.Io.Writer.Allocating = .init(t.allocator);
    defer again.deinit();
    try q.write(&again.writer);
    try t.expectEqualStrings(aw.written(), again.written());
}
