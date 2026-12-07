//! Runs Apple's networkQuality off the panel's draw path, with cancellable output.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const network = @import("network_quality.zig");
const Live = @import("main.zig").Live;

pub const Runner = struct {
    job: ?*Job = null,
    generation: u64 = 0,

    pub fn start(r: *Runner, live: *Live) void {
        if (builtin.os.tag != .macos or r.job != null) return;
        const gpa = live.app.gpa;
        const job = gpa.create(Job) catch return r.failed(live, .start_failed);
        job.* = .{ .runner = r, .live = live, .generation = r.generation };
        job.child = std.process.spawn(live.app.io, .{
            .argv = &.{ "/usr/bin/networkQuality", "-M", "20", "-c" },
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
        }) catch {
            gpa.destroy(job);
            return r.failed(live, .unavailable);
        };
        job.watch = nanoui.fdwatch.readable(job.child.stdout.?.handle, job, readable) catch null;
        if (job.watch == null) {
            job.child.kill(live.app.io);
            _ = job.child.wait(live.app.io) catch {};
            gpa.destroy(job);
            return r.failed(live, .start_failed);
        }
        r.job = job;
    }

    pub fn stop(r: *Runner) void {
        r.generation +%= 1;
        const job = r.job orelse return;
        r.job = null;
        if (job.watch) |watch| watch.cancel();
        job.watch = null;
        job.child.kill(job.live.app.io);
        _ = job.child.wait(job.live.app.io) catch {};
        job.live.app.gpa.destroy(job);
    }

    pub fn deinit(r: *Runner) void {
        r.stop();
    }

    fn failed(_: *Runner, live: *Live, failure: network.Failure) void {
        live.s.speedTestFailed(failure);
        if (live.window) |window| window.redraw();
    }
};

const Job = struct {
    runner: *Runner,
    live: *Live,
    generation: u64,
    child: std.process.Child = undefined,
    watch: ?nanoui.fdwatch.Watch = null,
    output: [network.max_bytes]u8 = undefined,
    len: usize = 0,
    overflow: bool = false,
};

fn readable(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Job = @ptrCast(@alignCast(ctx.?));
    if (job.runner.job != job or job.generation != job.runner.generation) return;
    var buf: [8192]u8 = undefined;
    const n = std.c.read(job.child.stdout.?.handle, &buf, buf.len);
    if (n <= 0) return ended(job);
    const len: usize = @intCast(n);
    const room = network.max_bytes - job.len;
    const take = @min(room, len);
    @memcpy(job.output[job.len..][0..take], buf[0..take]);
    job.len += take;
    if (take < len) job.overflow = true;
}

fn ended(job: *Job) void {
    const runner = job.runner;
    if (job.watch) |watch| watch.cancel();
    job.watch = null;
    const term = job.child.wait(job.live.app.io) catch null;
    if (runner.job != job or job.generation != runner.generation) return;
    runner.job = null;
    defer job.live.app.gpa.destroy(job);
    if (term == null or !term.?.success()) return runner.failed(job.live, .test_failed);
    if (job.overflow) return runner.failed(job.live, .invalid_output);
    var metrics: network.Metrics = undefined;
    if (!network.decode(job.output[0..job.len], &metrics)) return runner.failed(job.live, .invalid_output);
    job.live.s.speedTestCompleted(metrics);
    if (job.live.window) |window| window.redraw();
}
