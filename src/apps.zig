//! The apps Nanoliter finds: on the Mac every `.app` in the usual folders
//! (and one folder down, for Utilities and suites), named without `.app`;
//! on Linux the desktop entries (apps_linux.zig), on Windows the Start
//! menu's shortcuts (apps_win.zig). Sorted and without duplicates. How often
//! and how lately each was opened, and what was typed to open it, are kept
//! in the app's defaults and lift it in the ranking (learn.zig). Icons are asked of the
//! system only for the rows on screen, and kept, a rescan keeping those of
//! the apps still there. What a scan looked at is kept with it (`Seen`):
//! the panel, opening, scans again only when that changed.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const mac = builtin.os.tag == .macos;
const objc = nanoui.objc;
const learn = @import("learn.zig");

pub const App = struct {
    name: []const u8,
    path: []const u8,
    /// The folder it is in, as the row shows it: "Applications", "Utilities".
    folder: []const u8,
    /// Mandarin reading as ASCII (scan time), for Latin queries.
    pinyin: []const u8 = "",
    /// The file it is (scan time): a rescan takes the name and icon of an
    /// app still the same file, not of one reinstalled at its path.
    inode: std.Io.File.INode = 0,
};

/// Where apps are, in the order a name is first taken from.
pub const roots = [_][]const u8{
    "/Applications",
    "/System/Applications",
    "/System/Library/CoreServices/Applications",
};

/// Shown with an empty query before anything was opened.
pub const default_starters: []const []const u8 = switch (builtin.os.tag) {
    .macos => &.{ "Safari", "Notes", "Calendar", "System Settings", "Finder" },
    .windows => &.{ "File Explorer", "Microsoft Edge", "Settings", "Notepad", "Calculator" },
    else => &.{ "Files", "Firefox", "Terminal", "Settings", "Text Editor" },
};

/// Finds this machine's apps.
pub fn scanSystem(ix: *Index, io: std.Io, env: *const std.process.Environ.Map) void {
    collect(ix, io, env, null);
    ix.sort();
}

/// `scanSystem`'s apps, unsorted (a caller adding more sorts once). The
/// names `prior` has for the same files are taken from it, not asked again.
pub fn collect(ix: *Index, io: std.Io, env: *const std.process.Environ.Map, prior: ?*const Index) void {
    switch (builtin.os.tag) {
        .macos => return ix.scanFrom(io, env.get("HOME"), prior),
        .windows => @import("apps_win.zig").scan(ix, io, env),
        else => @import("apps_linux.zig").scan(ix, io),
    }
    // Every name read again.
    ix.seen.named = now(io);
}

/// What a scan looked at: each folder it listed and file it read, as it
/// was (date, size, inode; none if it wasn't there), noted before it was
/// read. Finding them all as they were (`Index.stale`), a scan would find
/// the same rows: a folder's date changes as an entry is added, removed or
/// renamed in it, a file's as it is written. It can't tell what the system
/// answers without a file read here (an app's localized name, after a
/// language change or an update inside its bundle), nor a change within
/// the file system clock's tick of the look: `Index.due` asks for a full
/// scan for those, every few minutes.
pub const Seen = struct {
    marks: std.ArrayList(Mark) = .empty,
    paths: std.ArrayList(u8) = .empty,
    /// When every name was last asked of the system (`now`).
    named: i96 = 0,

    const Mark = struct { at: u32, len: u32, stamp: ?Stamp };

    fn path(seen: *const Seen, m: Mark) []const u8 {
        return seen.paths.items[m.at..][0..m.len];
    }

    fn deinit(seen: *Seen, gpa: std.mem.Allocator) void {
        seen.marks.deinit(gpa);
        seen.paths.deinit(gpa);
    }
};

const Stamp = struct { mtime: i96, size: u64, inode: std.Io.File.INode };

fn stampOf(io: std.Io, path: []const u8) ?Stamp {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return .{ .mtime = st.mtime.nanoseconds, .size = st.size, .inode = st.inode };
}

/// A full scan's age at which `Index.due` asks for another.
pub const recheck_ns: i96 = 5 * std.time.ns_per_min;

fn now(io: std.Io) i96 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}

/// An address for the browser or the system (a pane of System Settings),
/// not a file to open.
pub fn isUrl(target: []const u8) bool {
    for ([_][]const u8{ "https://", "http://", "browse://", @import("settings_panes.zig").url_prefix }) |p| if (std.mem.startsWith(u8, target, p)) return true;
    return false;
}

/// Opens an app found by `scanSystem` (or a file, a folder).
pub fn launch(io: std.Io, path: []const u8) bool {
    if (builtin.os.tag == .linux and std.mem.endsWith(u8, path, ".desktop")) return @import("apps_linux.zig").launch(io, path);
    if (mac and std.mem.endsWith(u8, path, ".app")) {
        openApp(path);
        return true;
    }
    return nanoui.shell.openPath(path);
}

pub const Icon = struct { png: []u8 };

pub const Index = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    apps: std.ArrayList(App) = .empty,
    /// The names alone, for `search.rank`.
    names: std.ArrayList([]const u8) = .empty,
    /// Times each was opened (saturating).
    launches: std.ArrayList(u16) = .empty,
    /// How much and how lately each was opened (learn.zig `warm`; 0: never).
    warm: std.ArrayList(i64) = .empty,
    /// The points that lifts each by in a ranking, as of the last `age`.
    boost: std.ArrayList(u16) = .empty,
    /// What was typed to open which (learn.zig `Picks`).
    picks: learn.Picks = .{},
    icons: std.AutoHashMapUnmanaged(u32, ?Icon) = .empty,
    /// Listed with an empty query before anything was opened.
    starters: []const []const u8 = default_starters,
    seen: Seen = .{},

    pub fn init(gpa: std.mem.Allocator) Index {
        return .{ .gpa = gpa, .arena = .init(gpa) };
    }

    pub fn deinit(ix: *Index) void {
        var it = ix.icons.valueIterator();
        while (it.next()) |v| if (v.*) |i| ix.gpa.free(i.png);
        ix.icons.deinit(ix.gpa);
        ix.apps.deinit(ix.gpa);
        ix.names.deinit(ix.gpa);
        ix.launches.deinit(ix.gpa);
        ix.warm.deinit(ix.gpa);
        ix.boost.deinit(ix.gpa);
        ix.picks.deinit(ix.gpa);
        ix.seen.deinit(ix.gpa);
        ix.arena.deinit();
    }

    /// Notes `path` as it is now, before a scan lists or reads it (`Seen`).
    pub fn saw(ix: *Index, io: std.Io, path: []const u8) void {
        const seen = &ix.seen;
        const at = seen.paths.items.len;
        seen.paths.appendSlice(ix.gpa, path) catch return;
        seen.marks.append(ix.gpa, .{ .at = @intCast(at), .len = @intCast(path.len), .stamp = stampOf(io, path) }) catch
            seen.paths.shrinkRetainingCapacity(at);
    }

    /// Whether a scan now could find other rows than the one that made
    /// this index: what it looked at changed, or it looked at nothing.
    pub fn stale(ix: *const Index, io: std.Io) bool {
        if (ix.seen.marks.items.len == 0) return true;
        for (ix.seen.marks.items) |m| {
            if (!std.meta.eql(m.stamp, stampOf(io, ix.seen.path(m)))) return true;
        }
        return false;
    }

    /// Whether the names were last asked of the system `recheck_ns` ago or
    /// more: time for a full scan, for what `stale` can't tell.
    pub fn due(ix: *const Index, io: std.Io) bool {
        return now(io) - ix.seen.named >= recheck_ns;
    }

    /// After a rescan that found the same rows (`same`): its look kept in
    /// place of this index's own.
    pub fn took(ix: *Index, fresh: *Index) void {
        std.mem.swap(Seen, &ix.seen, &fresh.seen);
    }

    /// Takes `old`'s icons for the apps this index has too, the same files
    /// at the same paths: a rescan draws none of them again. `old` is
    /// deinit'd after.
    pub fn keepIcons(ix: *Index, old: *Index) void {
        var it = old.icons.iterator();
        while (it.next()) |e| {
            const was = old.apps.items[e.key_ptr.*];
            const i = ix.findPath(was.path) orelse continue;
            if (ix.apps.items[i].inode != was.inode or ix.icons.contains(i)) continue;
            ix.icons.put(ix.gpa, i, e.value_ptr.*) catch continue;
            e.value_ptr.* = null;
        }
    }

    /// Adds an app unless one of its name is there already, its folder
    /// the one it is in.
    pub fn add(ix: *Index, name: []const u8, path: []const u8) !void {
        return ix.addIn(name, path, std.fs.path.basename(std.fs.path.dirname(path) orelse ""));
    }

    /// Adds an app, its row saying `folder` ("Applications", "Start").
    pub fn addIn(ix: *Index, name: []const u8, path: []const u8, folder: []const u8) !void {
        for (ix.names.items) |n| if (std.ascii.eqlIgnoreCase(n, name)) return;
        const a = ix.arena.allocator();
        const p = try a.dupe(u8, path);
        try ix.apps.append(ix.gpa, .{ .name = try a.dupe(u8, name), .path = p, .folder = try a.dupe(u8, folder) });
        try ix.names.append(ix.gpa, ix.apps.items[ix.apps.items.len - 1].name);
        try ix.launches.append(ix.gpa, 0);
        try ix.warm.append(ix.gpa, 0);
        try ix.boost.append(ix.gpa, 0);
    }

    /// Finds the apps on this machine; `home` adds ~/Applications.
    pub fn scan(ix: *Index, io: std.Io, home: ?[]const u8) void {
        ix.scanFrom(io, home, null);
        ix.sort();
    }

    fn scanFrom(ix: *Index, io: std.Io, home: ?[]const u8, prior: ?*const Index) void {
        for (roots) |r| ix.scanDir(io, r, 1);
        ix.add("Finder", "/System/Library/CoreServices/Finder.app") catch {};
        if (home) |h| {
            var buf: [512]u8 = undefined;
            if (std.fmt.bufPrint(&buf, "{s}/Applications", .{h})) |p| ix.scanDir(io, p, 1) else |_| {}
        }
        ix.localize(prior);
        ix.seen.named = if (prior) |p| p.seen.named else now(io);
    }

    /// Localized display names and pinyin keys for search (macOS only),
    /// taken from `prior` for an app it has as the same file. Unsorted.
    pub fn localize(ix: *Index, prior: ?*const Index) void {
        if (!mac) return;
        const text = @import("text.zig");
        const a = ix.arena.allocator();
        for (ix.apps.items, ix.names.items) |*app, *name| {
            if (!wantsLocalizedDisplayName(app.path)) continue;
            defer name.* = app.name;
            if (prior) |p| if (p.findPath(app.path)) |i| if (p.apps.items[i].inode == app.inode) {
                const was = p.apps.items[i];
                app.name = a.dupe(u8, was.name) catch app.name;
                app.pinyin = a.dupe(u8, was.pinyin) catch "";
                continue;
            };
            if (displayNameInto(a, app.path)) |loc| {
                if (!std.ascii.eqlIgnoreCase(loc, app.name)) app.name = loc;
            }
            if (text.hasCjk(app.name)) app.pinyin = pinyinKey(a, app.name) orelse "";
        }
    }

    fn scanDir(ix: *Index, io: std.Io, dir_path: []const u8, depth: u8) void {
        ix.saw(io, dir_path);
        var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
        defer dir.close(io);
        var it = dir.iterate();
        var buf: [1024]u8 = undefined;
        while (it.next(io) catch null) |e| {
            if (e.name.len == 0 or e.name[0] == '.') continue;
            const full = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir_path, e.name }) catch continue;
            if (std.mem.endsWith(u8, e.name, ".app")) {
                const n = ix.apps.items.len;
                ix.add(e.name[0 .. e.name.len - 4], full) catch return;
                if (ix.apps.items.len > n) ix.apps.items[n].inode = e.inode;
            } else if (depth > 0 and e.kind == .directory) {
                // The callee formats into its own buffer: copy the path first.
                var sub: [1024]u8 = undefined;
                @memcpy(sub[0..full.len], full);
                ix.scanDir(io, sub[0..full.len], depth - 1);
            }
        }
    }

    /// Alphabetical, case-insensitive; names and counts kept in step. Two
    /// of a name (Siri.app and "Siri AI.app" are both "Siri") go by their
    /// files' names, then paths.
    pub fn sort(ix: *Index) void {
        const Ctx = struct {
            pub fn lessThan(_: @This(), a: App, b: App) bool {
                const fs = std.fs.path;
                return switch (std.ascii.orderIgnoreCase(a.name, b.name)) {
                    .lt => true,
                    .gt => false,
                    .eq => switch (std.ascii.orderIgnoreCase(fs.stem(fs.basename(a.path)), fs.stem(fs.basename(b.path)))) {
                        .lt => true,
                        .gt => false,
                        .eq => std.mem.lessThan(u8, a.path, b.path),
                    },
                };
            }
        };
        std.sort.pdq(App, ix.apps.items, Ctx{}, Ctx.lessThan);
        for (ix.apps.items, 0..) |a, i| ix.names.items[i] = a.name;
    }

    /// Whether `other` lists the same apps at the same paths: a rescan that
    /// found nothing new keeps cached icons intact.
    pub fn same(ix: *const Index, other: *const Index) bool {
        if (ix.apps.items.len != other.apps.items.len) return false;
        for (ix.apps.items, other.apps.items) |a, b| {
            if (!std.mem.eql(u8, a.path, b.path) or !std.mem.eql(u8, a.name, b.name)) return false;
        }
        return true;
    }

    pub fn find(ix: *const Index, name: []const u8) ?u32 {
        for (ix.names.items, 0..) |n, i| if (std.ascii.eqlIgnoreCase(n, name)) return @intCast(i);
        return null;
    }

    pub fn findPath(ix: *const Index, path: []const u8) ?u32 {
        for (ix.apps.items, 0..) |a, i| if (std.mem.eql(u8, a.path, path)) return @intCast(i);
        return null;
    }

    /// Up to `out.len` apps for an empty query: the most used lately (by
    /// `warm`, which keeps its order as time passes: no clock), two as warm
    /// (counts carried over past the cap) by their counts; else a few
    /// every Mac has.
    pub fn suggestions(ix: *const Index, out: []u32) usize {
        var n: usize = 0;
        for (ix.warm.items, 0..) |w, i| {
            if (w <= 0) continue;
            // Into its place among the few kept, best first.
            var at = n;
            while (at > 0 and ix.warmer(@intCast(i), out[at - 1])) at -= 1;
            if (at == out.len) continue;
            if (n < out.len) n += 1;
            std.mem.copyBackwards(u32, out[at + 1 .. n], out[at .. n - 1]);
            out[at] = @intCast(i);
        }
        for (ix.starters) |s| {
            if (n == out.len) break;
            const i = ix.find(s) orelse continue;
            if (std.mem.indexOfScalar(u32, out[0..n], i) == null) {
                out[n] = i;
                n += 1;
            }
        }
        return n;
    }

    fn warmer(ix: *const Index, a: u32, b: u32) bool {
        const wa = ix.warm.items[a];
        const wb = ix.warm.items[b];
        if (wa != wb) return wa > wb;
        return ix.launches.items[a] > ix.launches.items[b];
    }

    /// Counts an opening, and keeps the counts in `store`.
    pub fn opened(ix: *Index, i: u32, store: ?nanoui.kv.Store) void {
        ix.openedAt(i, "", store, wallNow());
    }

    /// Counts an opening from its row, `typed` in the field: that text
    /// lifts it next time (learn.zig `Picks`).
    pub fn picked(ix: *Index, i: u32, typed: []const u8, store: ?nanoui.kv.Store) void {
        ix.openedAt(i, typed, store, wallNow());
    }

    /// `opened` or `picked` at `when` (unix seconds).
    pub fn openedAt(ix: *Index, i: u32, typed: []const u8, store: ?nanoui.kv.Store, when: i64) void {
        ix.launches.items[i] +|= 1;
        ix.warm.items[i] = learn.open(ix.warm.items[i], when);
        ix.age(when);
        var buf: [learn.Picks.key_max]u8 = undefined;
        const teach = learn.Picks.key(typed, &buf) != null;
        if (teach) ix.picks.teach(ix.gpa, typed, ix.apps.items[i].path, i);
        const kv = store orelse return;
        ix.save(kv);
        if (teach) ix.savePicks(kv);
    }

    /// Each one's lift as of `when`: as the panel opens, and after anything
    /// changes it. Not per key: a ranking reads `boost` as it is.
    pub fn age(ix: *Index, when: i64) void {
        for (ix.warm.items, ix.boost.items) |w, *b| b.* = learn.boost(w, when);
    }

    /// `age` by this machine's clock.
    pub fn ageNow(ix: *Index) void {
        ix.age(wallNow());
    }

    /// Counts with no `warm` (kept before recency) start one, fading from
    /// `when`; then `age`. True if any started.
    pub fn settle(ix: *Index, when: i64) bool {
        var any = false;
        for (ix.launches.items, ix.warm.items) |c, *w| if (c > 0 and w.* <= 0) {
            w.* = learn.seed(c, when);
            any = true;
        };
        ix.age(when);
        return any;
    }

    /// Keeps every count in `kv` (as `opened` does):
    /// the counts as they always were, the `warm`s beside them.
    pub fn save(ix: *Index, kv: nanoui.kv.Store) void {
        var aw: std.Io.Writer.Allocating = .init(ix.gpa);
        defer aw.deinit();
        for (ix.apps.items, ix.launches.items) |a, l| if (l > 0) aw.writer.print("{s}\t{d}\n", .{ a.path, l }) catch return;
        kv.set(store_key, aw.written()) catch {};
        aw.clearRetainingCapacity();
        for (ix.apps.items, ix.warm.items) |a, w| if (w > 0) aw.writer.print("{s}\t{d}\n", .{ a.path, w }) catch return;
        kv.set(warm_key, aw.written()) catch {};
    }

    fn savePicks(ix: *Index, kv: nanoui.kv.Store) void {
        var aw: std.Io.Writer.Allocating = .init(ix.gpa);
        defer aw.deinit();
        ix.picks.write(&aw.writer) catch return;
        kv.set(picks_key, aw.written()) catch {};
    }

    /// What `opened` kept. Keys are app paths; older rows used display
    /// names and are still read once.
    pub fn load(ix: *Index, store: nanoui.kv.Store) void {
        ix.loadAt(store, wallNow());
    }

    /// `load` at `when`. Counts kept before recency (no `warm` beside them)
    /// start fading now, and that start is kept at once, or every launch
    /// would start them again.
    pub fn loadAt(ix: *Index, store: nanoui.kv.Store, when: i64) void {
        if (store.get(ix.gpa, store_key) catch null) |v| {
            defer ix.gpa.free(v);
            var lines = std.mem.splitScalar(u8, v, '\n');
            while (lines.next()) |line| {
                const kept = parseLine(ix, line) orelse continue;
                ix.launches.items[kept.i] = std.fmt.parseInt(u16, kept.value, 10) catch 0;
            }
        }
        if (store.get(ix.gpa, warm_key) catch null) |v| {
            defer ix.gpa.free(v);
            var lines = std.mem.splitScalar(u8, v, '\n');
            while (lines.next()) |line| {
                const kept = parseLine(ix, line) orelse continue;
                ix.warm.items[kept.i] = learn.clamp(std.fmt.parseInt(i64, kept.value, 10) catch 0, when);
            }
        }
        if (store.get(ix.gpa, picks_key) catch null) |v| {
            defer ix.gpa.free(v);
            ix.picks.read(ix.gpa, v);
        }
        ix.picks.resolve(@as(*const Index, ix), findPath);
        if (ix.settle(when)) ix.save(store);
    }

    /// The app's icon as PNG, made the first time it is asked for.
    pub fn icon(ix: *Index, i: u32) ?[]const u8 {
        if (ix.icons.get(i)) |cached| return if (cached) |c| c.png else null;
        const path = ix.apps.items[i].path;
        const png = switch (builtin.os.tag) {
            .macos => iconPng(ix.gpa, path),
            .windows => @import("apps_win.zig").icon(ix.gpa, path),
            else => @import("apps_linux.zig").icon(ix.gpa, std.Io.Threaded.global_single_threaded.io(), path),
        };
        ix.icons.put(ix.gpa, i, if (png) |p| .{ .png = p } else null) catch {};
        return png;
    }
};

const store_key = "nanoliter.launches";
/// "path\twarm" lines (learn.zig) beside the counts.
const warm_key = "nanoliter.recent";
/// "typed\tpath" lines (learn.zig `Picks`).
const picks_key = "nanoliter.picks";

/// A kept "key\tvalue" line: whose (an app's path, or an older row's
/// display name) and its value.
fn parseLine(ix: *const Index, line: []const u8) ?struct { i: u32, value: []const u8 } {
    const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return null;
    const i = resolveLaunchKey(ix, line[0..tab]) orelse return null;
    return .{ .i = i, .value = line[tab + 1 ..] };
}

/// Unix seconds by this machine's clock, what `warm` counts in on every
/// Mac alike. Read as the panel opens and as something is opened, never
/// per key or per entry.
pub fn wallNow() i64 {
    const ns = std.Io.Timestamp.now(std.Io.Threaded.global_single_threaded.io(), .real).nanoseconds;
    return @intCast(@divFloor(ns, std.time.ns_per_s));
}

fn resolveLaunchKey(ix: *const Index, key: []const u8) ?u32 {
    if (ix.findPath(key)) |i| return i;
    return ix.find(key);
}

/// Opens the Mac app at `path` without waiting for it: LaunchServices
/// answers when the app has started, which can take seconds (an app
/// reinstalled while Nanolight ran, issue #7), and `openURL:` waited on
/// the main thread meanwhile, with the panel frozen in front.
fn openApp(path: []const u8) void {
    const pool = objc.Pool.push();
    defer pool.pop();
    const url = objc.msg(objc.Object, objc.class("NSURL"), "fileURLWithPath:", .{objc.nsString(path)});
    const config = objc.msg(objc.Object, objc.class("NSWorkspaceOpenConfiguration"), "configuration", .{});
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    objc.msg(void, ws, "openApplicationAtURL:configuration:completionHandler:", .{ url, config, @as(?*anyopaque, null) });
}

fn wantsLocalizedDisplayName(path: []const u8) bool {
    if (std.mem.indexOf(u8, path, "zig-cache") != null) return false;
    for (roots) |r| if (std.mem.startsWith(u8, path, r)) return true;
    return std.mem.indexOf(u8, path, "/Applications/") != null;
}

/// The Finder's icon for `path`, drawn at 64 pixels and encoded as PNG.
fn displayNameInto(a: std.mem.Allocator, path: []const u8) ?[]const u8 {
    const pool = objc.Pool.push();
    defer pool.pop();
    const fm = objc.msg(objc.Object, objc.class("NSFileManager"), "defaultManager", .{});
    const ns = objc.msg(objc.Object, fm, "displayNameAtPath:", .{objc.nsString(path)});
    const utf8 = objc.msg(?[*]const u8, ns, "UTF8String", .{}) orelse return null;
    return a.dupe(u8, std.mem.sliceTo(utf8, 0)) catch null;
}

fn pinyinKey(a: std.mem.Allocator, name: []const u8) ?[]const u8 {
    const pool = objc.Pool.push();
    defer pool.pop();
    const ns = objc.nsString(name);
    const step1 = objc.msg(objc.Object, ns, "stringByApplyingTransform:reverse:", .{ objc.nsString("Mandarin-Latin"), objc.NO });
    const step2 = objc.msg(objc.Object, step1, "stringByApplyingTransform:reverse:", .{ objc.nsString("Latin-ASCII"), objc.NO });
    const latin = objc.msg(?[*]const u8, step2, "UTF8String", .{}) orelse return null;
    var buf: [128]u8 = undefined;
    var n: usize = 0;
    for (std.mem.sliceTo(latin, 0)) |ch| {
        if (ch == ' ' or ch == '\'') continue;
        if (n == buf.len) break;
        buf[n] = std.ascii.toLower(ch);
        n += 1;
    }
    if (n == 0) return null;
    return a.dupe(u8, buf[0..n]) catch null;
}

pub fn iconPng(gpa: std.mem.Allocator, path: []const u8) ?[]u8 {
    const pool = objc.Pool.push();
    defer pool.pop();
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    const img = objc.msg(objc.Object, ws, "iconForFile:", .{objc.nsString(path)});
    var rect: objc.CGRect = .{ .size = .{ .width = 64, .height = 64 } };
    const cg = objc.msg(?*anyopaque, img, "CGImageForProposedRect:context:hints:", .{ &rect, @as(?objc.Object, null), @as(?objc.Object, null) }) orelse return null;
    const rep = objc.msg(objc.Object, objc.alloc("NSBitmapImageRep"), "initWithCGImage:", .{cg});
    defer objc.release(rep);
    const props = objc.msg(objc.Object, objc.class("NSDictionary"), "dictionary", .{});
    // NSBitmapImageFileTypePNG
    const data = objc.msg(?objc.Object, rep, "representationUsingType:properties:", .{ @as(objc.NSUInteger, 4), props }) orelse return null;
    const len = objc.msg(objc.NSUInteger, data, "length", .{});
    const bytes = objc.msg(?[*]const u8, data, "bytes", .{}) orelse return null;
    return gpa.dupe(u8, bytes[0..len]) catch null;
}

test "names are kept once, sorted, and opening one suggests it" {
    const t = std.testing;
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    ix.starters = &.{ "Safari", "Notes", "Calendar" };
    try ix.add("Safari", "/Applications/Safari.app");
    try ix.add("notes", "/System/Applications/Notes.app");
    try ix.add("Notes", "/Applications/Notes.app");
    try ix.add("Calculator", "/System/Applications/Calculator.app");
    ix.sort();
    try t.expectEqual(@as(usize, 3), ix.apps.items.len);
    try t.expectEqualStrings("Calculator", ix.names.items[0]);
    try t.expectEqualStrings("Applications", ix.apps.items[0].folder);
    var out: [3]u32 = undefined;
    // Nothing opened yet: the starters there are.
    try t.expectEqual(@as(usize, 2), ix.suggestions(&out));
    try t.expectEqualStrings("Safari", ix.names.items[out[0]]);
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    ix.opened(0, mem.store());
    ix.opened(0, mem.store());
    try t.expectEqual(@as(usize, 3), ix.suggestions(&out));
    try t.expectEqualStrings("Calculator", ix.names.items[out[0]]);
    // Kept, and read back.
    ix.launches.items[0] = 0;
    ix.load(mem.store());
    try t.expectEqual(@as(u16, 2), ix.launches.items[0]);
}

test "a second look tells an app installed since from no change (#15)" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "Applications/Alpha.app");
    var buf: [128]u8 = undefined;
    const home = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    ix.scan(t.io, home);
    var again: Index = .init(t.allocator);
    defer again.deinit();
    again.scan(t.io, home);
    try t.expect(ix.same(&again));
    // DOSBox-X, installed while Nanolight ran.
    try tmp.dir.createDirPath(t.io, "Applications/DOSBox-X.app");
    var later: Index = .init(t.allocator);
    defer later.deinit();
    later.scan(t.io, home);
    try t.expect(!ix.same(&later));
    try t.expect(later.find("DOSBox-X") != null);
}

test "launch counts resolve stored paths on Windows-style keys" {
    const t = std.testing;
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    try ix.add("Explorer", "C:\\Windows\\explorer.exe");
    const i = ix.findPath("C:\\Windows\\explorer.exe").?;
    ix.opened(i, null);
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    ix.save(mem.store());
    ix.launches.items[i] = 0;
    ix.load(mem.store());
    try t.expectEqual(@as(u16, 1), ix.launches.items[i]);
}

test "launch counts follow the app path when the display name changes" {
    const t = std.testing;
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    try ix.add("WeChat", "/Applications/WeChat.app");
    const i = ix.findPath("/Applications/WeChat.app").?;
    ix.opened(i, null);
    ix.opened(i, null);
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    ix.save(mem.store());
    ix.apps.items[i].name = "微信";
    ix.names.items[i] = "微信";
    ix.launches.items[i] = 0;
    ix.load(mem.store());
    try t.expectEqual(@as(u16, 2), ix.launches.items[i]);
}

test "launch counts use nanoliter.launches and ignore nanolight.launches" {
    const t = std.testing;
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    try ix.add("Safari", "/Applications/Safari.app");
    const i = ix.findPath("/Applications/Safari.app").?;
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    const store = mem.store();
    try store.set("nanolight.launches", "/Applications/Safari.app\t9\n");
    ix.load(store);
    try t.expectEqual(@as(u16, 0), ix.launches.items[i]);

    ix.opened(i, null);
    ix.save(store);
    try t.expect(store.has("nanoliter.launches"));
    ix.launches.items[i] = 0;
    ix.load(store);
    try t.expectEqual(@as(u16, 1), ix.launches.items[i]);
}

test "a look at what the scan read tells no change from an app installed (#15)" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "Applications/Alpha.app");
    try tmp.dir.createDirPath(t.io, "Applications/Utilities/Beta.app");
    var buf: [128]u8 = undefined;
    const home = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    ix.scan(t.io, home);
    try t.expect(!ix.stale(t.io));
    // Inside a bundle: nothing the scan reads.
    try tmp.dir.createDirPath(t.io, "Applications/Alpha.app/Contents");
    try t.expect(!ix.stale(t.io));
    // An app a folder down.
    try tmp.dir.createDirPath(t.io, "Applications/Utilities/Gamma.app");
    try t.expect(ix.stale(t.io));
    var again: Index = .init(t.allocator);
    defer again.deinit();
    again.scan(t.io, home);
    try t.expect(!again.stale(t.io));
    try t.expect(again.find("Gamma") != null);
    // A file read, written in place; a folder that wasn't there.
    try tmp.dir.writeFile(t.io, .{ .sub_path = "note.txt", .data = "alpha\n" });
    var files: Index = .init(t.allocator);
    defer files.deinit();
    try t.expect(files.stale(t.io));
    files.saw(t.io, try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/note.txt", .{tmp.sub_path}));
    try t.expect(!files.stale(t.io));
    try tmp.dir.writeFile(t.io, .{ .sub_path = "note.txt", .data = "alpha longer\n" });
    try t.expect(files.stale(t.io));
    var none: Index = .init(t.allocator);
    defer none.deinit();
    none.saw(t.io, try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/Later", .{tmp.sub_path}));
    try t.expect(!none.stale(t.io));
    try tmp.dir.createDirPath(t.io, "Later");
    try t.expect(none.stale(t.io));
    // A full scan is due only a while after the names were asked.
    try t.expect(!ix.due(t.io));
    ix.seen.named -= recheck_ns;
    try t.expect(ix.due(t.io));
    // A rescan finding the same rows keeps its look.
    ix.took(&again);
    try t.expect(!ix.stale(t.io) and !ix.due(t.io));
}

test "two apps of one name keep their files' order, however they were found" {
    const t = std.testing;
    for ([_]bool{ false, true }) |flip| {
        var ix: Index = .init(t.allocator);
        defer ix.deinit();
        const files = [2][]const u8{ "/System/Applications/Siri AI.app", "/System/Applications/Siri.app" };
        for (0..2) |k| try ix.addIn(if (k == 0) "Siri" else "Siri AI", files[if (flip) 1 - k else k], "Applications");
        for (ix.apps.items, ix.names.items) |*a, *n| {
            a.name = "Siri";
            n.* = "Siri";
        }
        ix.sort();
        try t.expectEqualStrings("/System/Applications/Siri.app", ix.apps.items[0].path);
    }
}

test "a rescan keeps the names and icons of the apps still the same files" {
    const t = std.testing;
    var old: Index = .init(t.allocator);
    defer old.deinit();
    try old.add("Notes", "/Applications/Notes.app");
    try old.add("Safari", "/Applications/Safari.app");
    try old.add("Mail", "/Applications/Mail.app");
    old.apps.items[2].inode = 5;
    for (0..3) |i| try old.icons.put(t.allocator, @intCast(i), .{ .png = try t.allocator.dupe(u8, old.apps.items[i].name) });
    var fresh: Index = .init(t.allocator);
    defer fresh.deinit();
    try fresh.add("Calendar", "/Applications/Calendar.app");
    try fresh.add("Mail", "/Applications/Mail.app");
    try fresh.add("Safari", "/Applications/Safari.app");
    fresh.apps.items[1].inode = 6;
    fresh.keepIcons(&old);
    // Safari's, at its new place; Mail is another file now, Notes is gone.
    try t.expectEqual(@as(u32, 1), fresh.icons.count());
    try t.expectEqualStrings("Safari", fresh.icons.get(2).?.?.png);
    try t.expect(old.icons.get(1).? == null);

    // The names: those the system gave the same files, not asked again.
    if (!mac) return;
    var sys: Index = .init(t.allocator);
    defer sys.deinit();
    sys.scan(t.io, null);
    const i = for (sys.apps.items, 0..) |a, i| {
        if (std.mem.startsWith(u8, a.path, "/System/Applications/")) break i;
    } else return error.SkipZigTest;
    const path = sys.apps.items[i].path;
    sys.apps.items[i].name = "Kept Name";
    sys.apps.items[i].pinyin = "kept";
    var again: Index = .init(t.allocator);
    defer again.deinit();
    again.scanFrom(t.io, null, &sys);
    again.sort();
    const j = again.findPath(path).?;
    try t.expectEqualStrings("Kept Name", again.apps.items[j].name);
    try t.expectEqualStrings("Kept Name", again.names.items[j]);
    try t.expectEqualStrings("kept", again.apps.items[j].pinyin);
    // Another file at that path: asked again.
    sys.apps.items[i].inode +%= 1;
    var asked: Index = .init(t.allocator);
    defer asked.deinit();
    asked.scanFrom(t.io, null, &sys);
    asked.sort();
    try t.expect(!std.mem.eql(u8, "Kept Name", asked.apps.items[asked.findPath(path).?].name));
}
