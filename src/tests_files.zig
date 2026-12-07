//! Path completion and File search regression coverage.
const std = @import("std");
const font = @import("font.zig");
const ui = @import("nanoui").ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const results = @import("results.zig");
const file_search = @import("file_search.zig");
const tests = @import("tests.zig");

test "Path completion rows fit the original window and Root search ignores non-path file answers" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    for ([_][]const u8{ "Safari", "Mail", "Maps", "Calendar", "Calculator", "System Settings Alpha" }) |name| {
        var buf: [64]u8 = undefined;
        try ix.add(name, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{name}));
    }
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    defer s.found.deinit();
    // Root search ignores non-path file answers.
    s.query.set("settings");
    s.rebuild();
    var non_path: @import("files.zig").List = .{ .allocator = gpa };
    defer non_path.deinit();
    non_path.add("/tmp/settings0", false, .{ .score = 10 });
    s.filesAnswered("settings", &non_path);
    try std.testing.expectEqual(@as(usize, 0), s.found.n);
    for (s.res.slice()) |row| try std.testing.expect(row.kind != .file);

    // Path completion in Root search accepts path answers without any toggle.
    s.query.set("/tmp/settings");
    s.rebuild();
    for ([_]bool{ false, true }) |exact| {
        var found: @import("files.zig").List = .{ .allocator = gpa, .exact = exact };
        defer found.deinit();
        for (0..@import("files.zig").max_rows) |i| {
            var path: [64]u8 = undefined;
            found.add(try std.fmt.bufPrint(&path, "/tmp/settings{d}", .{i}), false, .{ .score = 0 });
        }
        s.filesAnswered("/tmp/settings", &found);
        try std.testing.expect(s.height() <= view.max_height);
        var file_heads: usize = 0;
        var search_files_rows: usize = 0;
        for (s.res.slice(), 0..) |row, i| {
            if (row.kind == .search_files) search_files_rows += 1;
            if (s.res.section(i)) |head| {
                if (std.mem.eql(u8, head, "Files")) file_heads += 1;
            }
        }
        try std.testing.expectEqual(@as(usize, 1), file_heads);
        try std.testing.expectEqual(@as(usize, 0), search_files_rows);
        if (exact) try std.testing.expectEqual(results.Kind.file, s.res.rows[0].kind);
    }
}

test "file tiers merge duplicates and keep exact names against many subsequences" {
    const files = @import("files.zig");
    const search = @import("search.zig");
    var found: files.List = .{};
    // The first tier's exact name must survive a later, much larger tier.
    const exact = "/files/README";
    found.add(exact, false, search.score("readme", "README").?);
    var buf: [128]u8 = undefined;
    for (0..600) |i| {
        const path = try std.fmt.bufPrint(&buf, "/files/r-e-a-d-m-e-{d}", .{i});
        found.add(path, false, search.score("readme", std.fs.path.basename(path)).?);
    }
    const prefix = "/files/README.md";
    found.add(prefix, false, search.score("readme", "README.md").?);
    // Both prefix and subsequence Spotlight queries can return earlier paths.
    found.add(exact, false, search.score("readme", "README").?);
    found.add(prefix, false, search.score("readme", "README.md").?);
    try std.testing.expectEqual(@as(usize, files.max_rows), found.n);
    try std.testing.expectEqualStrings(exact, found.entries[0].path());
    try std.testing.expectEqualStrings(prefix, found.entries[1].path());
    for (found.entries[0..found.n], 0..) |*entry, i| {
        for (found.entries[i + 1 .. found.n]) |*other| {
            try std.testing.expect(!std.mem.eql(u8, entry.path(), other.path()));
        }
    }
    // A high-ranked entry also replaces an already-full weak tier.
    var late: files.List = .{};
    for (0..600) |i| {
        const path = try std.fmt.bufPrint(&buf, "/files/r-e-a-d-m-e-{d}", .{i});
        late.add(path, false, search.score("readme", std.fs.path.basename(path)).?);
    }
    try std.testing.expectEqual(@as(usize, files.max_rows), late.n);
    late.add(exact, false, search.score("readme", "README").?);
    try std.testing.expectEqualStrings(exact, late.entries[0].path());
}

test "Spotlight predicates prioritize literal names before subsequences and reject unencodable input" {
    const files = @import("files.zig");
    var buf: [2048]u8 = undefined;
    try std.testing.expectEqualStrings("kMDItemFSName == \"readme\"cd", files.predicate(&buf, "readme", .exact).?);
    try std.testing.expectEqualStrings("kMDItemFSName == \"readme*\"cd", files.predicate(&buf, "readme", .prefix).?);
    try std.testing.expectEqualStrings("kMDItemFSName == \"* readme*\"cd", files.predicate(&buf, "readme", .word).?);
    try std.testing.expectEqualStrings("kMDItemFSName == \"*readme*\"cd", files.predicate(&buf, "readme", .contains).?);
    try std.testing.expectEqualStrings("kMDItemFSName == \"*r*e*a*d*m*e*\"cd", files.predicate(&buf, "readme", .subsequence).?);
    try std.testing.expectEqualStrings("kMDItemFSName == \"a\\*\\?\\\"\\\\*\"cd", files.predicate(&buf, "a*?\"\\", .prefix).?);
    // Reject invalid UTF-8, control chars, too-short queries, and tiny output buffers instead of broadening.
    try std.testing.expect(files.predicate(&buf, "a", .exact) == null);
    try std.testing.expect(files.predicate(&buf, "ab\ncd", .exact) == null);
    try std.testing.expect(files.predicate(&buf, "ab\x00cd", .exact) == null);
    try std.testing.expect(files.predicate(&buf, "\xff\xfe", .exact) == null);
    var tiny: [8]u8 = undefined;
    try std.testing.expect(files.predicate(&tiny, "readme", .exact) == null);
}

test "root scope defaults to home when blank and never falls back to unscoped when explicit list is unusable" {
    const t = std.testing;
    const files = @import("files.zig");
    // Blank locations -> home default.
    var blank = try files.resolveRootsWithDefault(t.allocator, "  \n\t ", "/Users/alice/");
    defer blank.deinit();
    try t.expectEqual(@as(usize, 1), blank.items.items.len);
    try t.expectEqualStrings("/Users/alice", blank.items.items[0]);

    // Explicit list expands `~`, trims slashes, deduplicates, and ignores unusable lines if at least one is valid.
    var multi = try files.resolveRootsWithDefault(t.allocator, "~/Documents/\n/Applications\n~/Documents\nrelative/skip", "/Users/alice");
    defer multi.deinit();
    try t.expectEqual(@as(usize, 2), multi.items.items.len);
    try t.expectEqualStrings("/Users/alice/Documents", multi.items.items[0]);
    try t.expectEqualStrings("/Applications", multi.items.items[1]);

    // Explicit list yielding zero usable roots returns error.NoUsableRoots (never unscoped).
    try t.expectError(error.NoUsableRoots, files.resolveRootsWithDefault(t.allocator, "relative/only\n~bob/dir", "/Users/alice"));
    // Blank locations with empty home also fails safely.
    try t.expectError(error.NoUsableRoots, files.resolveRootsWithDefault(t.allocator, "", ""));
}

test "name search excludes the home Library subtree by default" {
    const files = @import("files.zig");
    if (files.home().len == 0) return;
    var buf: [files.max_path]u8 = undefined;
    for ([_][]const u8{ "Library", "Library/Application Support/App/readme", "Library/Logs/readme", "Library/WebKit/readme", "Library/HTTPStorages/readme", "Library/Application Scripts/readme", "Library/Caches/readme" }) |part| {
        const path = try std.fmt.bufPrint(&buf, "{s}/{s}", .{ files.home(), part });
        try std.testing.expect(files.excluded(path, ""));
    }
    const lookalike = try std.fmt.bufPrint(&buf, "{s}/LibraryWork/readme", .{files.home()});
    try std.testing.expect(!files.excluded(lookalike, ""));
}

test "cached path rows are filtered without directory IO" {
    const files = @import("files.zig");
    var found: files.List = .{};
    found.add("/folder", true, .{ .score = 2000 });
    found.add("/folder/README.md", false, .{ .score = 900 });
    found.add("/folder/Report", true, .{ .score = 850 });
    found.add("/elsewhere/README.md", false, .{ .score = 800 });
    found.add("/folder/.hidden", false, .{ .score = 700 });
    found.filter("/folder/");
    try std.testing.expect(found.exact);
    try std.testing.expectEqual(@as(usize, 3), found.n);
    try std.testing.expectEqualStrings("/folder", found.entries[0].path());
    found.filter("/folder/Rea");
    try std.testing.expect(!found.exact);
    try std.testing.expectEqual(@as(usize, 1), found.n);
    try std.testing.expectEqualStrings("/folder/README.md", found.entries[0].path());
    found.filter("/other/");
    try std.testing.expectEqual(@as(usize, 0), found.n);
}

test "apps, panes, and Search Files share the window budget" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const t = std.testing;
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    for (0..results.max_apps) |i| {
        var name: [64]u8 = undefined;
        var path: [128]u8 = undefined;
        try ix.add(try std.fmt.bufPrint(&name, "Login {d}", .{i}), try std.fmt.bufPrint(&path, "/Applications/Login {d}.app", .{i}));
    }
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    defer s.found.deinit();
    s.query.set("login");
    s.rebuild();
    var heads: usize = 0;
    var apps = false;
    var panes = false;
    var search_files = false;
    var file_rows = false;
    for (s.res.slice(), 0..) |row, i| {
        if (s.res.section(i) != null) heads += 1;
        switch (row.kind) {
            .app => apps = true,
            .pane => panes = true,
            .search_files => search_files = true,
            .file => file_rows = true,
            else => {},
        }
    }
    try t.expect(apps and panes and search_files and !file_rows);
    try t.expectEqual(@as(usize, 3), heads);
    try t.expect(s.res.n <= results.max_rows);
    try t.expect(s.height() <= view.max_height);
}

test "file icon allocations survive filtering, eviction and owning replacement" {
    const t = std.testing;
    const files = @import("files.zig");
    var found: files.List = .{ .allocator = t.allocator };
    defer found.deinit();
    // Keeping paths inline is intentional; the 32 KiB icons must stay out of rows.
    try t.expect(@sizeOf(files.Entry) < files.max_path + 1024);
    for (0..files.max_rows) |i| {
        var path: [64]u8 = undefined;
        found.add(try std.fmt.bufPrint(&path, "/tmp/keep{d}", .{i}), false, .{ .score = @intCast(100 - i) });
        found.entries[i].png = try t.allocator.dupe(u8, "icon");
    }
    found.add("/tmp/keep-new", false, .{ .score = 200 });
    found.entries[0].png = try t.allocator.dupe(u8, "new icon");
    found.filter("/tmp/keep0");
    try t.expectEqual(@as(usize, 1), found.n);
    try t.expectEqualStrings("icon", found.entries[0].png);
    var destination: files.List = .{ .allocator = t.allocator };
    defer destination.deinit();
    destination.add("/tmp/old", false, .{ .score = 1 });
    destination.entries[0].png = try t.allocator.dupe(u8, "old icon");
    destination.replace(&found);
    found.deinit();
    try t.expectEqual(@as(usize, 0), found.n);
    try t.expectEqualStrings("icon", destination.entries[0].png);
    destination.filter("nothing matches");
    try t.expectEqual(@as(usize, 0), destination.n);
}

test "Path completion answers move icons only for the current path query" {
    const t = std.testing;
    const files = @import("files.zig");
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    defer s.found.deinit();
    // Non-path queries never accept answers in Root search.
    s.query.set("report");
    s.rebuild();
    var found: files.List = .{ .allocator = t.allocator };
    defer found.deinit();
    found.add("/tmp/report", false, .{ .score = 100 });
    found.entries[0].png = try t.allocator.dupe(u8, "worker icon");
    const bytes = found.entries[0].png.ptr;
    s.filesAnswered("report", &found);
    try t.expectEqual(@as(usize, 1), found.n);
    try t.expectEqual(@as(usize, 0), s.found.n);

    // Path completion works directly in Root search without any toggle.
    s.query.set("/tmp/report");
    s.rebuild();
    s.filesAnswered("/tmp/stale", &found);
    try t.expectEqual(@as(usize, 1), found.n);
    try t.expectEqual(@as(usize, 0), s.found.n);
    s.filesAnswered("/tmp/report", &found);
    try t.expectEqual(@as(usize, 0), found.n);
    try t.expectEqual(bytes, s.found.entries[0].png.ptr);
    found.deinit();
    try t.expectEqualStrings("worker icon", s.found.entries[0].png);
    var replacement: files.List = .{ .allocator = t.allocator };
    defer replacement.deinit();
    replacement.add("/tmp/report2", false, .{ .score = 100 });
    replacement.entries[0].png = try t.allocator.dupe(u8, "replacement");
    s.filesAnswered("/tmp/report", &replacement);
    try t.expectEqualStrings("replacement", s.found.entries[0].png);
    s.query.clear();
    s.rebuild();
    try t.expectEqual(@as(usize, 0), s.found.n);
}

test "file parent labels own a frame snapshot before deferred layout" {
    const files_view = @import("files_view.zig");
    const t = std.testing;
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.found.deinit();
    defer s.query.deinit();
    const path = "/nanolight-synthetic-parent/document.txt";
    const expected = "/nanolight-synthetic-parent";
    s.found.add(path, false, .{ .score = 1 });
    // Build nodes only: text is measured after row() has returned. No
    // TextSystem is needed until layout, which this ownership test avoids.
    var c: ui.Context = .init(t.allocator, undefined);
    defer c.deinit();
    c.begin();
    files_view.row(&s, &c, @import("palette.zig").palette(false, .system), 0, .{ .kind = .file, .file = 0 });
    var parent: ?[]const u8 = null;
    for (c.nodes.items) |n| switch (n.content) {
        .text => |text| if (std.mem.eql(u8, text.str, expected)) {
            parent = text.str;
        },
        else => {},
    };
    const label = parent orelse return error.MissingParentLabel;
    // Not a borrowed slice of the file entry (or, for home-relative
    // labels on macOS, the helper's temporary stack buffer).
    try t.expect(label.ptr != s.found.entries[0].path().ptr);
    @memset(s.found.entries[0].bytes[0..expected.len], 'x');
    try t.expectEqualStrings(expected, label);
}

test "home-relative file parents survive multiple rows and native text layout" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const files = @import("files.zig");
    const t = std.testing;
    const home = files.home();
    if (home.len == 0) return error.SkipZigTest;
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.found.deinit();
    defer s.query.deinit();
    // Synthetic paths only: nothing is read from the home directory.
    for ([_][]const u8{ "/NanolightTestOne/document.txt", "/NanolightTestTwo/document.txt" }) |suffix| {
        var path: [files.max_path]u8 = undefined;
        s.found.add(try std.fmt.bufPrint(&path, "{s}{s}", .{ home, suffix }), false, .{ .score = 1 });
    }
    const Build = struct {
        fn draw(state: *view.Nanolight, c: *ui.Context) void {
            const col = ui.div(c).column().wFull();
            defer col.end();
            for (0..state.found.n) |i| {
                const row = ui.div(c).row().wFull().h(40);
                defer row.end();
                @import("files_view.zig").row(state, c, @import("palette.zig").palette(false, .system), i, .{ .kind = .file, .file = @intCast(i) });
            }
        }
    };
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, Build.draw), .{ .width = 680, .height = 160 });
    defer tester.deinit();
    for (0..4) |_| {
        try t.expect(tester.hasText("~/NanolightTestOne"));
        try t.expect(tester.hasText("~/NanolightTestTwo"));
        tester.frame();
    }
}

test "file preference keys are scoped under nanoliter.* and files toggle is removed" {
    const t = std.testing;
    const files = @import("files.zig");
    try t.expect(!@hasDecl(files, "enabled_key"));
    try t.expectEqualStrings("nanoliter.files.locations", files.locations_key);
    try t.expectEqualStrings("nanoliter.files.exclusions", files.exclusions_key);
}

const FakeFileBackend = struct {
    starts: usize = 0,
    stops: usize = 0,
    last_epoch: u64 = 0,
    last_stopped_epoch: u64 = 0,
    last_query_buf: [file_search.max_query]u8 = undefined,
    last_query_len: usize = 0,
    fail_start: bool = false,
    timeout_paths: []const []const u8 = &.{},

    fn backend(f: *FakeFileBackend) file_search.Backend {
        return .{ .ctx = f, .start = start, .stop = stop };
    }

    fn lastQuery(f: *const FakeFileBackend) []const u8 {
        return f.last_query_buf[0..f.last_query_len];
    }

    fn start(ctx: *anyopaque, epoch: u64, q: []const u8) bool {
        const f: *FakeFileBackend = @ptrCast(@alignCast(ctx));
        f.starts += 1;
        f.last_epoch = epoch;
        const n = @min(q.len, f.last_query_buf.len);
        @memcpy(f.last_query_buf[0..n], q[0..n]);
        f.last_query_len = n;
        return !f.fail_start;
    }

    fn stop(ctx: *anyopaque, epoch: u64, partial_out: ?*(@import("files.zig").List)) void {
        const f: *FakeFileBackend = @ptrCast(@alignCast(ctx));
        f.stops += 1;
        f.last_stopped_epoch = epoch;
        if (partial_out) |out| {
            for (f.timeout_paths, 0..) |p, idx| {
                out.add(p, false, .{ .score = @intCast(100 - idx) });
            }
        }
    }
};

fn makeResultList(gpa: std.mem.Allocator, paths: []const []const u8) @import("files.zig").List {
    var list: @import("files.zig").List = .{ .allocator = gpa };
    for (paths, 0..) |p, idx| {
        list.add(p, false, .{ .score = @intCast(200 - idx) });
    }
    return list;
}

test "end-to-end Root search -> Search Files -> File search panel acceptance check" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const expect = std.testing.expect;
    const expectEqual = std.testing.expectEqual;
    const expectEqualStrings = std.testing.expectEqualStrings;

    var ix: Index = .init(gpa);
    defer ix.deinit();
    try ix.add("Safari", "/Applications/Safari.app");

    var fake: FakeFileBackend = .{};
    var probe: tests.Probe = .{};
    var s: view.Nanolight = .{ .index = &ix, .file_search = .init(gpa, fake.backend()) };
    defer s.query.deinit();
    defer s.found.deinit();
    defer s.file_search.deinit();
    s.host = .{
        .ctx = &probe,
        .open = struct {
            fn f(ctx: *anyopaque, target: []const u8) void {
                const p: *tests.Probe = @ptrCast(@alignCast(ctx));
                @memcpy(p.opened[0..target.len], target);
                p.opened_len = target.len;
            }
        }.f,
        .hide = struct {
            fn f(ctx: *anyopaque) void {
                const p: *tests.Probe = @ptrCast(@alignCast(ctx));
                p.hidden = true;
            }
        }.f,
    };
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .theme = font.themed(.dark_theme) });
    defer t.deinit();
    t.settle(1);

    // Step 1: Typing in Root search never runs a filename search.
    // Top app keeps selection when matching; Search Files is appended under Use "<text>" with….
    tests.press(&t, &.{.{ .insert = "saf" }});
    try expectEqual(@as(usize, 0), fake.starts);
    try expectEqual(results.Kind.app, s.res.rows[0].kind);
    try expectEqual(@as(usize, 0), s.sel);
    try expectEqual(results.Kind.search_files, s.res.rows[1].kind);
    try expect(t.hasText("Use \"saf\" with…"));
    try expect(t.hasText("Search Files"));

    // Paths in Root search never offer Search Files.
    tests.press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "/tmp" } });
    try expectEqual(@as(usize, 0), fake.starts);
    try expect(!t.hasText("Search Files"));

    // Step 1 (continued): Type "alpha" in Root search -> Search Files is first and selected;
    // still zero filename searches started.
    tests.press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "alpha" } });
    try expectEqual(@as(usize, 0), fake.starts);
    try expectEqual(@as(usize, 1), s.res.n);
    try expectEqual(results.Kind.search_files, s.res.rows[0].kind);
    try expect(t.hasText("Use \"alpha\" with…"));

    // Step 2: Press Return on Search Files -> enters File search in same fixed window,
    // shows "Searching…", starts backend immediately.
    tests.press(&t, &.{.{ .command = .insert_newline }});
    try expect(s.file_search.open);
    try expectEqual(view.rows_height, s.height());
    try expectEqual(@as(usize, 1), fake.starts);
    try expectEqualStrings("alpha", fake.lastQuery());
    try expect(t.hasText(file_search.searching_text));
    const epoch_alpha = fake.last_epoch;

    // Deliver both alpha rows at once; first selected.
    var alpha_res = makeResultList(gpa, &.{ "/tmp/alpha-one.txt", "/tmp/alpha-two.txt" });
    defer alpha_res.deinit();
    s.file_search.onFinished(epoch_alpha, &alpha_res);
    t.frame();
    try expect(t.hasText("alpha-one.txt"));
    try expect(t.hasText("alpha-two.txt"));
    try expect(!t.hasText(file_search.searching_text));
    try expectEqual(@as(usize, 0), s.file_search.sel);

    // Step 3: Arrow down to second file and wait 3 seconds -> stays on second file.
    try expect(t.shortcut(.{ .key = ui.Shortcut.down }));
    try expectEqual(@as(usize, 1), s.file_search.sel);
    t.advance(3.0);
    t.frame();
    var stale_early = makeResultList(gpa, &.{"/tmp/early-a.txt"});
    defer stale_early.deinit();
    s.file_search.onFinished(epoch_alpha - 1, &stale_early);
    t.frame();
    try expectEqual(@as(usize, 1), s.file_search.sel);
    try expect(t.hasText("alpha-two.txt"));
    try expect(!t.hasText("early-a.txt"));

    // Step 4: Select all and type "beta" -> alpha disappears immediately, "Searching…" shows,
    // 90 ms debounce gates backend start, late alpha delivery is dropped, beta arrives at once.
    t.textOps(&.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "beta" } });
    t.frame();
    try expect(!t.hasText("alpha-one.txt"));
    try expect(!t.hasText("alpha-two.txt"));
    try expect(t.hasText(file_search.searching_text));
    try expectEqual(@as(usize, 0), s.file_search.sel);
    try expectEqual(@as(usize, 1), fake.starts);
    t.advance(0.05);
    t.frame();
    try expectEqual(@as(usize, 1), fake.starts);
    t.advance(0.05);
    t.frame();
    try expectEqual(@as(usize, 2), fake.starts);
    try expectEqualStrings("beta", fake.lastQuery());
    const epoch_beta = fake.last_epoch;

    var late_alpha = makeResultList(gpa, &.{"/tmp/alpha-one.txt"});
    defer late_alpha.deinit();
    s.file_search.onFinished(epoch_alpha, &late_alpha);
    t.frame();
    try expect(!t.hasText("alpha-one.txt"));

    var beta_res = makeResultList(gpa, &.{ "/tmp/beta-one.txt", "/tmp/beta-two.txt" });
    defer beta_res.deinit();
    s.file_search.onFinished(epoch_beta, &beta_res);
    t.frame();
    try expect(t.hasText("beta-one.txt"));
    try expect(t.hasText("beta-two.txt"));
    try expectEqual(@as(usize, 0), s.file_search.sel);

    // Step 5: Type "alpha" again, dismiss before results arrive, deliver while hidden (dropped),
    // reopen -> lands in Root search with "alpha" kept and selected.
    t.textOps(&.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "alpha" } });
    t.advance(0.1);
    t.frame();
    const epoch_alpha2 = fake.last_epoch;
    try expect(s.file_search.active);
    s.dismiss();
    try expect(!s.file_search.open);
    try expectEqual(epoch_alpha2, fake.last_stopped_epoch);

    var hidden_alpha = makeResultList(gpa, &.{"/tmp/alpha-hidden.txt"});
    defer hidden_alpha.deinit();
    s.file_search.onFinished(epoch_alpha2, &hidden_alpha);
    s.reveal();
    t.settle(1);
    try expect(!s.file_search.open);
    try expectEqualStrings("alpha", s.query.text());
    try expect(t.hasText("Use \"alpha\" with…"));
    try expect(!t.hasText("alpha-hidden.txt"));

    // Step 6: Enter Search Files again ("alpha"), delete last letter ("alph"), retype ("alpha").
    // Earlier same-text epoch is dropped; newest epoch lands.
    tests.press(&t, &.{.{ .command = .insert_newline }});
    try expect(s.file_search.open);
    const epoch_same_1 = fake.last_epoch;
    t.textOps(&.{.{ .command = .delete_backward }});
    t.frame();
    try expectEqualStrings("alph", s.query.text());
    try expectEqual(epoch_same_1, fake.last_stopped_epoch);
    t.textOps(&.{.{ .insert = "a" }});
    t.advance(0.1);
    t.frame();
    const epoch_same_2 = fake.last_epoch;
    try expect(epoch_same_2 != epoch_same_1);

    var stale_same = makeResultList(gpa, &.{"/tmp/alpha-stale.txt"});
    defer stale_same.deinit();
    s.file_search.onFinished(epoch_same_1, &stale_same);
    t.frame();
    try expect(!t.hasText("alpha-stale.txt"));

    var fresh_same = makeResultList(gpa, &.{"/tmp/alpha-fresh.txt"});
    defer fresh_same.deinit();
    s.file_search.onFinished(epoch_same_2, &fresh_same);
    t.frame();
    try expect(t.hasText("alpha-fresh.txt"));

    // First Esc in File search clears the input field and stays in File search;
    // second Esc on an empty field pops back to Root search.
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    t.frame();
    try expect(s.file_search.open);
    try expectEqualStrings("", s.query.text());
    try expectEqual(@as(usize, 0), s.file_search.results.n);
    try expect(t.hasText("Back"));
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    t.frame();
    try expect(!s.file_search.open);
    try expectEqualStrings("", s.query.text());

    // Re-enter File search with "alpha", deliver a result, and press Return: opens the file,
    // hides the panel, and clears the field so the next open starts blank.
    tests.press(&t, &.{.{ .insert = "alpha" }});
    tests.press(&t, &.{.{ .command = .insert_newline }});
    var open_res = makeResultList(gpa, &.{"/tmp/alpha-open.txt"});
    defer open_res.deinit();
    s.file_search.onFinished(fake.last_epoch, &open_res);
    t.frame();
    probe = .{};
    t.textOps(&.{.{ .command = .insert_newline }});
    try expectEqualStrings("/tmp/alpha-open.txt", probe.opened[0..probe.opened_len]);
    try expect(probe.hidden);
    try expectEqualStrings("", s.query.text());
    s.reveal();
    t.settle(1);
    try expect(!s.file_search.open);
    try expectEqualStrings("", s.query.text());

    // Honest empty, failure, and 2-second timeout with partial results.
    tests.press(&t, &.{.{ .insert = "alpha" }});
    tests.press(&t, &.{.{ .command = .insert_newline }});
    var empty_res: @import("files.zig").List = .{ .allocator = gpa };
    defer empty_res.deinit();
    s.file_search.onFinished(fake.last_epoch, &empty_res);
    t.frame();
    try expect(t.hasText(file_search.empty_text));

    fake.fail_start = true;
    t.textOps(&.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "broken" } });
    t.advance(0.1);
    t.frame();
    try expect(t.hasText(file_search.failed_text));

    fake.fail_start = false;
    fake.timeout_paths = &.{"/tmp/partial-hit.txt"};
    t.textOps(&.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "slow" } });
    t.advance(0.1);
    t.frame();
    t.advance(2.1);
    t.frame();
    try expect(t.hasText(file_search.timeout_text));
    try expect(t.hasText("partial-hit.txt"));
}
