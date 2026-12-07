//! Mac Path completion and File search helpers. Spotlight owns the index;
//! only paths and names are read here. Path completion uses a parent directory
//! listing directly and stays independent of Spotlight.
const std = @import("std");
const search = @import("search.zig");
const mac = @import("builtin").os.tag == .macos;

pub const locations_key = "nanoliter.files.locations";
pub const exclusions_key = "nanoliter.files.exclusions";
pub const max_rows = 8;
pub const max_path = 4096;

pub const Entry = struct {
    bytes: [max_path]u8 = undefined,
    len: usize = 0,
    folder: bool = false,
    match: search.Match = .{ .score = 0 },
    png: []u8 = &.{},

    pub fn path(e: *const Entry) []const u8 {
        return e.bytes[0..e.len];
    }

    pub fn name(e: *const Entry) []const u8 {
        const p = e.path();
        return if (std.mem.eql(u8, p, "/")) p else std.fs.path.basename(p);
    }
};

pub const List = struct {
    /// Owns every entry icon; a list must be moved, never copied.
    allocator: std.mem.Allocator = std.heap.page_allocator,
    entries: [max_rows]Entry = undefined,
    n: usize = 0,
    exact: bool = false,

    pub fn deinit(l: *List) void {
        for (l.entries[0..l.n]) |e| l.allocator.free(e.png);
        l.n = 0;
        l.exact = false;
    }

    /// Transfer ownership, leaving the source safe to destroy on the main thread.
    pub fn replace(l: *List, source: *List) void {
        std.debug.assert(l != source);
        l.deinit();
        l.* = source.*;
        source.n = 0;
        source.exact = false;
    }

    pub fn add(l: *List, path: []const u8, folder: bool, m: search.Match) void {
        if (path.len == 0 or path.len >= max_path) return;
        for (l.entries[0..l.n]) |*e| if (std.mem.eql(u8, e.path(), path)) return;
        var at: usize = 0;
        while (at < l.n and l.entries[at].match.score >= m.score) : (at += 1) {}
        if (at == max_rows) return;
        if (l.n == max_rows) l.allocator.free(l.entries[max_rows - 1].png);
        var i = @min(l.n, max_rows - 1);
        while (i > at) : (i -= 1) l.entries[i] = l.entries[i - 1];
        l.entries[at] = .{ .len = path.len, .folder = folder, .match = m };
        @memcpy(l.entries[at].bytes[0..path.len], path);
        l.n = @min(l.n + 1, max_rows);
    }

    /// Keep the last answer's matching rows while a new answer is on its way.
    pub fn filter(l: *List, query: []const u8) void {
        var expanded: [max_path]u8 = undefined;
        const path = if (isPath(query)) expand(&expanded, query) else null;
        const clean = if (path) |p| (if (p.len > 1) std.mem.trimEnd(u8, p, "/") else p) else "";
        const old_n = l.n;
        var n: usize = 0;
        l.exact = false;
        for (0..old_n) |i| {
            const e = &l.entries[i];
            var keep = false;
            defer if (!keep) l.allocator.free(e.png);
            const m = if (path) |p| blk: {
                if (std.mem.eql(u8, e.path(), clean)) {
                    l.exact = true;
                    break :blk search.Match{ .score = 2000 };
                }
                const slash = std.mem.lastIndexOfScalar(u8, p, '/') orelse continue;
                const dir = if (slash == 0) "/" else p[0..slash];
                if (!std.mem.eql(u8, std.fs.path.dirname(e.path()) orelse "/", dir)) continue;
                const prefix = p[slash + 1 ..];
                if (!std.ascii.startsWithIgnoreCase(e.name(), prefix)) continue;
                if (e.name()[0] == '.' and (prefix.len == 0 or prefix[0] != '.')) continue;
                break :blk search.score(prefix, e.name()) orelse search.Match{ .score = 1 };
            } else if (isPath(query)) continue else search.score(query, e.name()) orelse continue;
            keep = true;
            l.entries[n] = e.*;
            l.entries[n].match = m;
            n += 1;
        }
        l.n = n;
        std.sort.insertion(Entry, l.entries[0..n], {}, struct {
            fn before(_: void, a: Entry, b: Entry) bool {
                return a.match.score > b.match.score;
            }
        }.before);
    }

    /// In-place filename filter for File search: drops rows whose basename no
    /// longer matches `query`, treating paths typed in File search as names.
    pub fn filterNames(l: *List, query: []const u8) void {
        const old_n = l.n;
        var n: usize = 0;
        l.exact = false;
        for (0..old_n) |i| {
            const e = &l.entries[i];
            var keep = false;
            defer if (!keep) l.allocator.free(e.png);
            const m = search.scoreStrict(query, e.name()) orelse continue;
            keep = true;
            l.entries[n] = e.*;
            l.entries[n].match = m;
            n += 1;
        }
        l.n = n;
        std.sort.insertion(Entry, l.entries[0..n], {}, struct {
            fn before(_: void, a: Entry, b: Entry) bool {
                return a.match.score > b.match.score;
            }
        }.before);
    }

    /// Finder icons are prepared off the UI thread along with the answer,
    /// reusing recently rendered icons by path.
    pub fn icons(l: *List) void {
        if (!mac) return;
        for (l.entries[0..l.n]) |*e| {
            const p = e.path();
            const png = icon_cache.get(l.allocator, p) orelse blk: {
                const fresh = @import("apps.zig").iconPng(l.allocator, p) orelse continue;
                icon_cache.put(p, fresh);
                break :blk fresh;
            };
            l.allocator.free(e.png);
            e.png = png;
        }
    }
};

/// The icons of the last rows shown, by path: typing on through a query
/// mostly lists the same files again.
var icon_cache: IconCache = .{};

const IconCache = struct {
    const size = 24;
    const gpa = std.heap.page_allocator;

    lock: std.atomic.Mutex = .unlocked,
    paths: [size][]u8 = @splat(&.{}),
    pngs: [size][]u8 = @splat(&.{}),
    /// The next slot to reuse, oldest first.
    next: usize = 0,

    /// A copy the caller owns, from `a`.
    fn get(c: *IconCache, a: std.mem.Allocator, path: []const u8) ?[]u8 {
        if (!c.lock.tryLock()) return null;
        defer c.lock.unlock();
        for (c.paths, c.pngs) |p, png| if (png.len > 0 and std.mem.eql(u8, p, path)) return a.dupe(u8, png) catch null;
        return null;
    }

    fn put(c: *IconCache, path: []const u8, png: []const u8) void {
        if (!c.lock.tryLock()) return;
        defer c.lock.unlock();
        const p = gpa.dupe(u8, path) catch return;
        const copy = gpa.dupe(u8, png) catch {
            gpa.free(p);
            return;
        };
        gpa.free(c.paths[c.next]);
        gpa.free(c.pngs[c.next]);
        c.paths[c.next] = p;
        c.pngs[c.next] = copy;
        c.next = (c.next + 1) % size;
    }
};

pub fn isPath(q: []const u8) bool {
    return q.len > 0 and (q[0] == '/' or q[0] == '~');
}

/// Whether `q` is searchable inside File search (2–256 printable chars; paths
/// typed inside File search are searched as filenames like any other text).
pub fn filenameEligible(q: []const u8) bool {
    if (q.len < 2 or q.len > 256) return false;
    for (q) |c| if (c < 0x20 or c == 0x7f) return false;
    return true;
}

/// Whether Root search offers the Search Files row for `q` (2–256 printable
/// chars on macOS, never for a path).
pub fn eligible(q: []const u8) bool {
    if (!mac or isPath(q)) return false;
    return filenameEligible(q);
}

pub fn home() []const u8 {
    if (!mac) return "";
    return if (std.c.getenv("HOME")) |p| std.mem.span(p) else "";
}

pub fn expand(buf: []u8, path: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, path, "~")) return path;
    if (path.len > 1 and path[1] != '/') return null;
    const h = home();
    if (h.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}{s}", .{ h, path[1..] }) catch null;
}

pub fn parent(buf: []u8, path: []const u8) []const u8 {
    const p = std.fs.path.dirname(path) orelse "/";
    const h = home();
    if (h.len > 0 and within(p, h)) return std.fmt.bufPrint(buf, "~{s}", .{p[h.len..]}) catch p;
    return p;
}

/// Existing paths lead; partial paths list a handful of matching siblings.
pub fn complete(io: std.Io, query: []const u8, out: *List) void {
    out.deinit();
    if (!mac or !isPath(query)) return;
    var expanded: [max_path]u8 = undefined;
    const path = expand(&expanded, query) orelse return;
    const clean = if (path.len > 1) std.mem.trimEnd(u8, path, "/") else path;
    if (std.Io.Dir.cwd().statFile(io, clean, .{})) |st| {
        out.add(clean, st.kind == .directory, .{ .score = 2000 });
        out.exact = true;
        if (!std.mem.endsWith(u8, path, "/")) return;
    } else |_| {}
    const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return;
    const dir_path = if (slash == 0) "/" else path[0..slash];
    const prefix = path[slash + 1 ..];
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    var buf: [max_path]u8 = undefined;
    // Bound work even in very large directories. No recursive crawl.
    var seen: usize = 0;
    while (seen < 2048) : (seen += 1) {
        const e = (it.next(io) catch null) orelse break;
        if (e.name.len == 0 or (e.name[0] == '.' and (prefix.len == 0 or prefix[0] != '.'))) continue;
        if (!std.ascii.startsWithIgnoreCase(e.name, prefix)) continue;
        const full = std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ dir_path, if (slash == 0) "" else "/", e.name }) catch continue;
        const st = std.Io.Dir.cwd().statFile(io, full, .{}) catch continue;
        out.add(full, st.kind == .directory, search.score(prefix, e.name) orelse .{ .score = 1 });
        if (out.n == max_rows) break;
    }
}

fn within(path: []const u8, root: []const u8) bool {
    return std.mem.eql(u8, path, root) or (std.mem.startsWith(u8, path, root) and (std.mem.endsWith(u8, root, "/") or (path.len > root.len and path[root.len] == '/')));
}

fn hasComponent(path: []const u8, component: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, path, from, component)) |i| {
        const end = i + component.len;
        if ((i == 0 or path[i - 1] == '/') and (end == path.len or path[end] == '/')) return true;
        from = i + 1;
    }
    return false;
}

pub fn excluded(path: []const u8, extra: []const u8) bool {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const x = Exclusions.init(arena.allocator(), extra) catch return true;
    return x.has(path);
}

/// The paths a query's results leave out, read once per query: ~/Library,
/// caches and build output, and the user's own list (`extra`, one a line,
/// a path or a folder's name).
pub const Exclusions = struct {
    /// ~/Library, or "" without a home; null when it didn't fit (all out).
    library: ?[]const u8,
    /// Whole paths (no trailing slash) and folder names, from `extra`.
    paths: []const []const u8,
    names: []const []const u8,

    pub fn init(a: std.mem.Allocator, extra: []const u8) !Exclusions {
        var library_buf: [max_path]u8 = undefined;
        const h = home();
        const library: ?[]const u8 = if (h.len == 0) "" else if (std.fmt.bufPrint(&library_buf, "{s}/Library", .{h})) |l| try a.dupe(u8, l) else |_| null;
        var paths: std.ArrayList([]const u8) = .empty;
        var names: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.tokenizeScalar(u8, extra, '\n');
        var buf: [max_path]u8 = undefined;
        while (lines.next()) |line| {
            const p = expand(&buf, std.mem.trim(u8, line, " \r\t")) orelse continue;
            if (p.len == 0) continue;
            if (p[0] == '/') try paths.append(a, try a.dupe(u8, std.mem.trimEnd(u8, p, "/"))) else try names.append(a, try a.dupe(u8, p));
        }
        return .{ .library = library, .paths = paths.items, .names = names.items };
    }

    pub fn has(x: *const Exclusions, path: []const u8) bool {
        const library = x.library orelse return true;
        if (library.len > 0 and within(path, library)) return true;
        for ([_][]const u8{ "node_modules", ".git", "Library/Caches", ".cache", ".Trash", ".zig-cache", "zig-cache", "zig-out" }) |part| {
            if (hasComponent(path, part)) return true;
        }
        for (x.paths) |p| if (within(path, p)) return true;
        for (x.names) |n| if (hasComponent(path, n)) return true;
        return false;
    }
};

pub const Tier = enum { exact, prefix, word, contains, subsequence };

/// Literal, case/diacritic-insensitive Spotlight filename queries (`kMDItemFSName`),
/// never shell text. Rejects input that cannot be encoded literally rather than
/// broadening the search.
pub fn predicate(buf: []u8, query: []const u8, tier: Tier) ?[]const u8 {
    if (!filenameEligible(query)) return null;
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll("kMDItemFSName == \"") catch return null;
    w.writeAll(switch (tier) {
        .exact, .prefix => "",
        .word => "* ",
        .contains, .subsequence => "*",
    }) catch return null;
    var i: usize = 0;
    while (i < query.len) {
        const len = std.unicode.utf8ByteSequenceLength(query[i]) catch return null;
        if (i + len > query.len) return null;
        _ = std.unicode.utf8Decode(query[i..][0..len]) catch return null;
        if (len == 1 and (query[i] == '"' or query[i] == '*' or query[i] == '\\' or query[i] == '?')) w.writeByte('\\') catch return null;
        w.writeAll(query[i..][0..len]) catch return null;
        if (tier == .subsequence) w.writeByte('*') catch return null;
        i += len;
    }
    if (tier == .prefix or tier == .word or tier == .contains) w.writeByte('*') catch return null;
    w.writeAll("\"cd") catch return null;
    return w.buffered();
}

/// Owned, expanded directory roots for a single `MDQuerySetSearchScope` call.
pub const RootScope = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayList([]u8) = .empty,

    pub fn deinit(s: *RootScope) void {
        for (s.items.items) |p| s.allocator.free(p);
        s.items.deinit(s.allocator);
    }
};

pub const ResolveRootsError = error{ NoUsableRoots, OutOfMemory };

/// Expands `locations` into absolute directory roots for `MDQuerySetSearchScope`.
/// Blank configuration defaults to `default_root` (home); an explicit non-blank
/// list that yields zero usable roots returns `error.NoUsableRoots` and never
/// falls back to an unscoped search (`nanolight-7z9.2`).
pub fn resolveRootsWithDefault(allocator: std.mem.Allocator, locations: []const u8, default_root: []const u8) ResolveRootsError!RootScope {
    var scope: RootScope = .{ .allocator = allocator };
    errdefer scope.deinit();

    const trimmed = std.mem.trim(u8, locations, " \r\n\t");
    if (trimmed.len == 0) {
        if (default_root.len == 0 or default_root[0] != '/') return error.NoUsableRoots;
        const clean = if (default_root.len > 1) std.mem.trimEnd(u8, default_root, "/") else default_root;
        try scope.items.append(allocator, try allocator.dupe(u8, clean));
        return scope;
    }

    var lines = std.mem.tokenizeScalar(u8, trimmed, '\n');
    while (lines.next()) |line| {
        const entry = std.mem.trim(u8, line, " \r\t");
        if (entry.len == 0) continue;
        var buf: [max_path]u8 = undefined;
        const expanded = expandWithHome(&buf, entry, default_root) orelse continue;
        if (expanded.len == 0 or expanded[0] != '/') continue;
        const clean = if (expanded.len > 1) std.mem.trimEnd(u8, expanded, "/") else expanded;
        var dup = false;
        for (scope.items.items) |existing| {
            if (std.mem.eql(u8, existing, clean)) {
                dup = true;
                break;
            }
        }
        if (dup) continue;
        try scope.items.append(allocator, try allocator.dupe(u8, clean));
    }

    if (scope.items.items.len == 0) return error.NoUsableRoots;
    return scope;
}

pub fn resolveRoots(allocator: std.mem.Allocator, locations: []const u8) ResolveRootsError!RootScope {
    return resolveRootsWithDefault(allocator, locations, home());
}

fn expandWithHome(buf: []u8, path: []const u8, home_dir: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, path, "~")) return path;
    if (path.len > 1 and path[1] != '/') return null;
    if (home_dir.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}{s}", .{ home_dir, path[1..] }) catch null;
}

/// Counts valid UTF-8 codepoints in `s` (returns `null` on invalid UTF-8).
pub fn utf8Count(s: []const u8) ?usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch return null;
        if (i + len > s.len) return null;
        _ = std.unicode.utf8Decode(s[i..][0..len]) catch return null;
        i += len;
        count += 1;
    }
    return count;
}

test "exclusions read once say what the line-by-line check said" {
    const t = std.testing;
    const old = struct {
        fn excluded(path: []const u8, extra: []const u8) bool {
            var library_buf: [max_path]u8 = undefined;
            const h = home();
            if (h.len > 0) {
                const library = std.fmt.bufPrint(&library_buf, "{s}/Library", .{h}) catch return true;
                if (within(path, library)) return true;
            }
            for ([_][]const u8{ "node_modules", ".git", "Library/Caches", ".cache", ".Trash", ".zig-cache", "zig-cache", "zig-out" }) |part| {
                if (hasComponent(path, part)) return true;
            }
            var lines = std.mem.tokenizeScalar(u8, extra, '\n');
            var buf: [max_path]u8 = undefined;
            while (lines.next()) |line| {
                const p = expand(&buf, std.mem.trim(u8, line, " \r\t")) orelse continue;
                if (p.len == 0) continue;
                if (p[0] == '/') {
                    if (within(path, std.mem.trimEnd(u8, p, "/"))) return true;
                } else if (hasComponent(path, p)) return true;
            }
            return false;
        }
    };
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = if (home().len > 0) home() else "/Users/x";
    const extras = [_][]const u8{ "", "build\n~/Projects/secret/\n  /tmp/foo/ \r\n\n~nope\n/\n", "Archive\n/Volumes/Backup", "~", "~/" };
    const paths = [_][]const u8{ "/tmp/foo", "/tmp/foo/a", "/tmp/foobar", "/a/build/b", "/a/builds/b", "/Volumes/Backup/x", "/Volumes/BackupX", "/x/Archive", "/x/node_modules/y", "/x/.git", "/", "/z" };
    for (extras) |extra| {
        const x = try Exclusions.init(a, extra);
        for (paths) |p| try t.expectEqual(old.excluded(p, extra), x.has(p));
        for ([_][]const u8{ "/Library/x", "/Projects/secret", "/Projects/secret/a", "/Projects/secretly", "/Documents/readme", "" }) |tail| {
            const p = try std.fmt.allocPrint(a, "{s}{s}", .{ h, tail });
            try t.expectEqual(old.excluded(p, extra), x.has(p));
            try t.expectEqual(old.excluded(p, extra), excluded(p, extra));
        }
    }
}

test "the icon cache hands out copies and keeps only the last few" {
    const t = std.testing;
    var c: IconCache = .{};
    defer for (c.paths, c.pngs) |p, png| {
        IconCache.gpa.free(p);
        IconCache.gpa.free(png);
    };
    try t.expect(c.get(t.allocator, "/a") == null);
    c.put("/a", "png a");
    const got = c.get(t.allocator, "/a").?;
    defer t.allocator.free(got);
    try t.expectEqualStrings("png a", got);
    for (0..IconCache.size) |i| {
        var buf: [16]u8 = undefined;
        c.put(try std.fmt.bufPrint(&buf, "/{d}", .{i}), "png");
    }
    try t.expect(c.get(t.allocator, "/a") == null);
    const last = c.get(t.allocator, "/23").?;
    t.allocator.free(last);
}
