//! macOS's built-in `networkQuality`: exact speed-test queries and its JSON.
const std = @import("std");

pub const max_bytes = 64 * 1024;

pub const Status = enum { idle, running, complete, failed };

pub const Failure = enum {
    unavailable,
    start_failed,
    test_failed,
    invalid_output,

    pub fn note(failure: Failure) []const u8 {
        return switch (failure) {
            .unavailable => "Apple's networkQuality tool isn't available on this Mac.",
            .start_failed => "The network test couldn't be started.",
            .test_failed => "Apple's networkQuality test failed. Check your connection and try again.",
            .invalid_output => "Apple's network test returned incomplete results. Try again.",
        };
    }
};

pub const Metrics = struct {
    /// Apple reports bits per second; shown as decimal megabits per second.
    download_mbps: f64,
    upload_mbps: f64,
    /// Missing fields stay absent; Apple may omit these scores.
    idle_ms: ?f64 = null,
    responsiveness_rpm: ?f64 = null,

    /// A short, paste-ready report with only the metrics macOS returned.
    pub fn summary(m: Metrics, buf: []u8) []const u8 {
        var len = (std.fmt.bufPrint(buf, "Download: {d:.1} Mbps\nUpload: {d:.1} Mbps", .{ m.download_mbps, m.upload_mbps }) catch unreachable).len;
        if (m.idle_ms) |v| len += (std.fmt.bufPrint(buf[len..], "\nIdle latency: {d:.1} ms", .{v}) catch unreachable).len;
        if (m.responsiveness_rpm) |v| len += (std.fmt.bufPrint(buf[len..], "\nResponsiveness while busy: {d:.0} RPM", .{v}) catch unreachable).len;
        return buf[0..len];
    }
};

/// Only an explicit, exact speed-test query on macOS starts this tool.
pub fn matchesOn(os: std.Target.Os.Tag, query: []const u8) bool {
    if (os != .macos) return false;
    const q = std.mem.trim(u8, query, " \t\r\n");
    inline for (.{ "speedtest", "speed test", "internet speed test", "networkquality", "network quality" }) |alias| {
        if (std.ascii.eqlIgnoreCase(q, alias)) return true;
    }
    return false;
}

/// Apple's `networkQuality -c` JSON. Extra fields are allowed; failed or
/// incomplete reports are not mistaken for a successful test.
pub fn decode(body: []const u8, out: *Metrics) bool {
    if (body.len == 0 or body.len > max_bytes) return false;
    var parsed = std.json.parseFromSlice(std.json.Value, std.heap.page_allocator, body, .{}) catch return false;
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    const object = parsed.value.object;
    if (object.contains("error_code") or object.contains("error_domain")) return false;
    const download = number(object.get("dl_throughput") orelse return false) orelse return false;
    const upload = number(object.get("ul_throughput") orelse return false) orelse return false;
    const idle = optionalNumber(object.get("base_rtt")) orelse return false;
    const rpm = optionalNumber(object.get("responsiveness")) orelse return false;
    out.* = .{
        .download_mbps = download / 1_000_000,
        .upload_mbps = upload / 1_000_000,
        .idle_ms = idle,
        .responsiveness_rpm = rpm,
    };
    return true;
}

fn optionalNumber(value: ?std.json.Value) ??f64 {
    const v = value orelse return @as(?f64, null);
    return number(v) orelse return null;
}

fn number(value: std.json.Value) ?f64 {
    const n: f64 = switch (value) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        .number_string => |v| std.fmt.parseFloat(f64, v) catch return null,
        else => return null,
    };
    if (!std.math.isFinite(n) or n < 0) return null;
    return n;
}

test "speed-test matches are exact and macOS-only" {
    const t = std.testing;
    inline for (.{ "speedtest", "Speed Test", " internet speed test ", "networkquality", "Network Quality" }) |q|
        try t.expect(matchesOn(.macos, q));
    inline for (.{ "speedtest now", "speed", "network", "internet speed test near me" }) |q|
        try t.expect(!matchesOn(.macos, q));
    try t.expect(!matchesOn(.windows, "speedtest"));
    try t.expect(!matchesOn(.linux, "speed test"));
}

test "networkQuality's bit rates decode to decimal Mbps and optional scores" {
    const t = std.testing;
    const body =
        \\{"dl_throughput":125000000.0,"ul_throughput":42000000,"base_rtt":17.4,"responsiveness":825,"interface_name":"en0"}
    ;
    var m: Metrics = undefined;
    try t.expect(decode(body, &m));
    try t.expectEqual(@as(f64, 125), m.download_mbps);
    try t.expectEqual(@as(f64, 42), m.upload_mbps);
    try t.expectEqual(@as(?f64, 17.4), m.idle_ms);
    try t.expectEqual(@as(?f64, 825), m.responsiveness_rpm);
    try t.expect(decode("{\"dl_throughput\":1,\"ul_throughput\":2}", &m));
    try t.expectEqual(@as(?f64, null), m.idle_ms);
    try t.expectEqual(@as(?f64, null), m.responsiveness_rpm);
}

test "networkQuality rejects failed, incomplete, invalid and oversized reports" {
    const t = std.testing;
    var m: Metrics = undefined;
    inline for (.{
        "not json",
        "{}",
        "{\"dl_throughput\":1}",
        "{\"dl_throughput\":-1,\"ul_throughput\":2}",
        "{\"dl_throughput\":1,\"ul_throughput\":\"fast\"}",
        "{\"dl_throughput\":1,\"ul_throughput\":2,\"base_rtt\":-1}",
        "{\"dl_throughput\":1,\"ul_throughput\":2,\"error_code\":1}",
    }) |body| try t.expect(!decode(body, &m));
    try t.expect(!decode(&@as([max_bytes + 1]u8, @splat(' ')), &m));
}

test "networkQuality summary includes only reported metrics" {
    const t = std.testing;
    var buf: [192]u8 = undefined;
    const full = Metrics{ .download_mbps = 125, .upload_mbps = 42, .idle_ms = 17.4, .responsiveness_rpm = 825 };
    try t.expectEqualStrings("Download: 125.0 Mbps\nUpload: 42.0 Mbps\nIdle latency: 17.4 ms\nResponsiveness while busy: 825 RPM", full.summary(&buf));
    const base = Metrics{ .download_mbps = 1.2, .upload_mbps = 3.4 };
    try t.expectEqualStrings("Download: 1.2 Mbps\nUpload: 3.4 Mbps", base.summary(&buf));
}
