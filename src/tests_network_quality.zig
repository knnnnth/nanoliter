//! Matching, result ordering and the explicit speed-test panel; no network is run.
const std = @import("std");
const font = @import("font.zig");
const network = @import("network_quality.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const results = @import("results.zig");
const press = @import("tests.zig").press;

const Stub = struct {
    starts: usize = 0,
    stops: usize = 0,

    fn host(st: *Stub) view.Host {
        return .{ .ctx = st, .open = open, .hide = hide, .speed_test = speedTest };
    }

    fn open(_: *anyopaque, _: []const u8) void {}
    fn hide(_: *anyopaque) void {}

    fn speedTest(ctx: *anyopaque, start: bool) void {
        const st: *Stub = @ptrCast(@alignCast(ctx));
        if (start) st.starts += 1 else st.stops += 1;
    }
};

test "speedtest is first on Mac and leaves Search Files available" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var r: results.Results = .{};
    r.build("speedtest", &ix, &.{}, &.{});
    if (@import("builtin").os.tag == .macos) {
        try std.testing.expectEqual(results.Kind.speed_test, r.rows[0].kind);
        try std.testing.expectEqualStrings("Network", r.section(0).?);
        var has_search_files = false;
        for (r.slice()) |row| has_search_files = has_search_files or row.kind == .search_files;
        try std.testing.expect(has_search_files);
    } else {
        for (r.slice()) |row| try std.testing.expect(row.kind != .speed_test);
    }
}

test "the Mac speed-test row runs only on Return; results copy, retry and Escape" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var stub: Stub = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.host = stub.host();
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .theme = font.themed(.dark_theme) });
    defer t.deinit();
    t.settle(1);

    press(&t, &.{.{ .insert = "speedtest" }});
    try std.testing.expectEqual(results.Kind.speed_test, s.res.rows[0].kind);
    try std.testing.expectEqual(@as(usize, 0), stub.starts);
    try std.testing.expect(t.hasText("Run Speed Test"));
    try std.testing.expect(t.hasText("Download, upload & latency · uses internet data"));

    press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqual(@as(usize, 1), stub.starts);
    try std.testing.expectEqual(network.Status.running, s.speed_status);
    try std.testing.expect(t.hasText("Testing your connection…"));
    try std.testing.expect(t.hasText("Cancel"));
    try std.testing.expectEqualStrings("speedtest", s.query.text());
    press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqual(@as(usize, 1), stub.starts);

    s.speedTestCompleted(.{ .download_mbps = 125.0, .upload_mbps = 42.0, .idle_ms = 17.4, .responsiveness_rpm = 825 });
    t.settle(1);
    try std.testing.expectEqual(network.Status.complete, s.speed_status);
    try std.testing.expect(t.hasText("Internet Speed Test"));
    try std.testing.expect(t.hasText("125.0"));
    try std.testing.expect(t.hasText("42.0"));
    try std.testing.expect(t.hasText("Idle latency · 17.4 ms"));
    try std.testing.expect(t.hasText("Responsiveness while busy · 825 RPM"));
    try std.testing.expect(t.hasText("Copy Results"));
    try std.testing.expect(t.hasText("Run Again"));
    try std.testing.expect(t.hasText("Back"));
    try t.clickText("Copy Results");
    try std.testing.expectEqualStrings("Download: 125.0 Mbps\nUpload: 42.0 Mbps\nIdle latency: 17.4 ms\nResponsiveness while busy: 825 RPM", t.clipboard.items);
    try std.testing.expect(t.hasText("Copied"));
    _ = t.shortcut(.{ .key = 'c', .cmd = true });
    try std.testing.expectEqualStrings("Download: 125.0 Mbps\nUpload: 42.0 Mbps\nIdle latency: 17.4 ms\nResponsiveness while busy: 825 RPM", t.clipboard.items);

    press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqual(@as(usize, 2), stub.starts);
    try std.testing.expectEqual(network.Status.running, s.speed_status);
    press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqual(@as(usize, 2), stub.starts);
    s.speedTestFailed(.test_failed);
    t.settle(1);
    try std.testing.expectEqual(network.Status.failed, s.speed_status);
    try std.testing.expect(t.hasText("Apple's networkQuality test failed. Check your connection and try again."));
    try std.testing.expect(t.hasText("Run Again"));

    try t.clickText("Run Again");
    try std.testing.expectEqual(@as(usize, 3), stub.starts);
    try std.testing.expectEqual(network.Status.running, s.speed_status);
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    t.settle(1);
    try std.testing.expectEqual(@as(usize, 1), stub.stops);
    try std.testing.expectEqual(network.Status.idle, s.speed_status);
    try std.testing.expectEqualStrings("speedtest", s.query.text());
    try std.testing.expect(t.hasText("Run Speed Test"));
    press(&t, &.{.{ .insert = " again" }});
    try std.testing.expectEqualStrings("speedtest again", s.query.text());
    try std.testing.expectEqual(@as(usize, 3), stub.starts);
    press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "speedtest" } });
    try std.testing.expectEqual(@as(usize, 3), stub.starts);
    try t.clickText("Internet Speed Test");
    try std.testing.expectEqual(@as(usize, 4), stub.starts);
    try std.testing.expectEqual(network.Status.running, s.speed_status);
    try t.clickText("Cancel");
    try std.testing.expectEqual(@as(usize, 2), stub.stops);
    try std.testing.expectEqual(network.Status.idle, s.speed_status);
    try std.testing.expectEqualStrings("speedtest", s.query.text());
}

// Real Nanoliter view rendered by the headless Tester; every result is synthetic.
test "speed-test visual previews" {
    const dir = std.c.getenv("NANOLIGHT_SPEED_SHOTS") orelse return error.SkipZigTest;
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    const sample: network.Metrics = .{ .download_mbps = 125.0, .upload_mbps = 42.0, .idle_ms = 17.4, .responsiveness_rpm = 825 };
    {
        var stub: Stub = .{};
        var s: view.Nanolight = .{ .index = &ix };
        defer s.query.deinit();
        s.host = stub.host();
        s.reveal();
        var t: ui.Tester = undefined;
        try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .theme = font.themed(.dark_theme) });
        defer t.deinit();
        press(&t, &.{.{ .insert = "speedtest" }});
        try speedShot(&t, &s, dir, "launcher-dark.png");
        press(&t, &.{.{ .command = .insert_newline }});
        try speedShot(&t, &s, dir, "running-dark.png");
        s.speedTestCompleted(sample);
        try speedShot(&t, &s, dir, "results-dark.png");
        s.startSpeedTest();
        s.speedTestFailed(.test_failed);
        try speedShot(&t, &s, dir, "failure-dark.png");
    }
    {
        var s: view.Nanolight = .{ .index = &ix, .speed_status = .complete, .speed_metrics = sample };
        defer s.query.deinit();
        s.reveal();
        s.speed_status = .complete;
        s.speed_metrics = sample;
        var t: ui.Tester = undefined;
        try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .theme = font.themed(.light) });
        defer t.deinit();
        try speedShot(&t, &s, dir, "results-light.png");
    }
}

fn speedShot(t: *ui.Tester, s: *view.Nanolight, dir: [*:0]const u8, name: []const u8) !void {
    t.resize(view.width, s.height());
    t.settle(2);
    var path: [512]u8 = undefined;
    try t.screenshot(try std.fmt.bufPrint(&path, "{s}/{s}", .{ std.mem.span(dir), name }));
}
