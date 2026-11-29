//! Path completion lookups run off the main thread; answers move their icons
//! to the view. Root search never starts a filename search.
const std = @import("std");
const nanoui = @import("nanoui");
const files = @import("files.zig");
const Live = @import("main.zig").Live;
const mac = @import("builtin").os.tag == .macos;
const pause_ms = 90;

/// Path completion lookups pause briefly while typing and keep at most one worker.
pub fn askFiles(ctx: *anyopaque, q: []const u8) void {
    if (!mac or q.len >= files.max_path or !files.isPath(q)) return;
    const l: *Live = @ptrCast(@alignCast(ctx));
    @memcpy(l.files.query[0..q.len], q);
    l.files.len = q.len;
    l.files.epoch +%= 1;
    l.files.waiting += 1;
    nanoui.App.after(pause_ms, l, struct {
        fn f(c: ?*anyopaque) callconv(.c) void {
            const live: *Live = @ptrCast(@alignCast(c.?));
            live.files.waiting -= 1;
            if (live.files.waiting == 0) sendFiles(live);
        }
    }.f);
}

fn sendFiles(l: *Live) void {
    if (!mac or l.files.busy or l.files.waiting > 0 or l.files.sent == l.files.epoch) return;
    const q = l.files.query[0..l.files.len];
    if (!files.isPath(q)) return;
    if (!std.mem.eql(u8, q, std.mem.trim(u8, l.s.query.text(), " \t\r\n"))) return;
    const a = l.app.gpa.create(FileAsk) catch return;
    a.* = .{ .live = l, .len = q.len, .epoch = l.files.epoch, .found = .{ .allocator = l.app.gpa } };
    @memcpy(a.text[0..q.len], q);
    l.files.busy = true;
    l.files.sent = l.files.epoch;
    const thread = std.Thread.spawn(.{}, FileAsk.run, .{a}) catch {
        l.files.busy = false;
        a.destroy();
        return;
    };
    thread.detach();
}

/// One Path completion lookup, with filesystem and icon work off the UI thread.
const FileAsk = struct {
    live: *Live,
    text: [files.max_path]u8 = undefined,
    len: usize,
    epoch: u64,
    found: files.List = .{},
    ok: bool = false,

    fn run(a: *FileAsk) void {
        const q = a.text[0..a.len];
        if (files.isPath(q)) {
            files.complete(a.live.app.io, q, &a.found);
            a.ok = true;
        }
        if (a.ok) a.found.icons();
        nanoui.App.after(0, a, done);
    }

    fn done(ctx: ?*anyopaque) callconv(.c) void {
        const a: *FileAsk = @ptrCast(@alignCast(ctx.?));
        const l = a.live;
        defer a.destroy();
        l.files.busy = false;
        if (a.ok and a.epoch == l.files.epoch) {
            l.s.filesAnswered(a.text[0..a.len], &a.found);
            if (l.window) |w| w.redraw();
        }
        sendFiles(l);
    }

    fn destroy(a: *FileAsk) void {
        const gpa = a.live.app.gpa;
        a.found.deinit();
        gpa.destroy(a);
    }
};

pub const State = struct {
    query: [files.max_path]u8 = undefined,
    len: usize = 0,
    waiting: u32 = 0,
    epoch: u64 = 0,
    sent: u64 = 0,
    busy: bool = false,
};
