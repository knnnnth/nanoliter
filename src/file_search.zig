//! Pure core state machine for explicit File search (`nanolight-7z9.5`).
//!
//! Decoupled from CoreServices `MDQuery`, OS timers, and `nanoui` rendering
//! behind a small `Backend` seam (`start`, `stop`) and explicit millisecond
//! timestamps (`now_ms` / `tick`). All supersession, debounce, timeout, and
//! stale-epoch delivery rules are verified deterministically in `zig build test`.
const std = @import("std");
const files = @import("files.zig");

pub const debounce_ms: i64 = 90;
pub const timeout_ms: i64 = 2000;
pub const max_rows = files.max_rows;
pub const max_query = 256;

pub const searching_text = "Searching…";
pub const empty_text = "Spotlight found no matching files";
pub const failed_text = "Couldn't search files";
pub const timeout_text = "Spotlight didn't finish in time";

pub const Status = enum {
    idle,
    searching,
    ready,
    empty,
    failed,
    timed_out,
};

/// Adapter seam satisfied by the macOS `MDQuery` runner in production and by
/// deterministic fakes in headless tests.
pub const Backend = struct {
    ctx: *anyopaque,
    /// Begin an asynchronous filename search for `(epoch, query)`.
    /// Returns `false` if the query could not be created or started.
    start: *const fn (ctx: *anyopaque, epoch: u64, query: []const u8) bool,
    /// Stop and release an in-flight search for `epoch`.
    /// When `partial_out` is non-null (2-second timeout), the backend may copy
    /// any matches gathered before stopping into `partial_out`.
    /// Note (`nanolight-7z9.2`): `MDQueryStop` may synchronously re-enter
    /// callbacks; `State` always invalidates `epoch` before calling `stop`.
    stop: *const fn (ctx: *anyopaque, epoch: u64, partial_out: ?*files.List) void,
};

pub const State = struct {
    allocator: std.mem.Allocator = std.heap.page_allocator,
    backend: ?Backend = null,
    open: bool = false,
    epoch: u64 = 0,
    active: bool = false,
    status: Status = .idle,
    results: files.List = .{},
    sel: usize = 0,
    query_buf: [max_query]u8 = undefined,
    query_len: usize = 0,
    debounce_at_ms: ?i64 = null,
    deadline_ms: ?i64 = null,

    pub fn init(allocator: std.mem.Allocator, backend: ?Backend) State {
        return .{
            .allocator = allocator,
            .backend = backend,
            .results = .{ .allocator = allocator },
        };
    }

    pub fn deinit(s: *State) void {
        s.invalidateAndStop();
        s.open = false;
        s.status = .idle;
        s.sel = 0;
        s.results.deinit();
    }

    pub fn query(s: *const State) []const u8 {
        return s.query_buf[0..s.query_len];
    }

    pub fn statusLine(s: *const State) ?[]const u8 {
        return switch (s.status) {
            .idle, .ready => null,
            .searching => searching_text,
            .empty => empty_text,
            .failed => failed_text,
            .timed_out => timeout_text,
        };
    }

    /// Earliest pending timer deadline (debounce or 2-second timeout), if any.
    pub fn nextDeadlineMs(s: *const State) ?i64 {
        if (!s.open) return null;
        if (s.debounce_at_ms) |d| {
            if (s.deadline_ms) |t| return @min(d, t);
            return d;
        }
        return s.deadline_ms;
    }

    /// Enter File search from Root search's Search Files row, carrying over text.
    pub fn enter(s: *State, raw_query: []const u8, now_ms: i64) void {
        s.invalidateAndStop();
        s.open = true;
        s.sel = 0;
        s.results.deinit();
        s.results.allocator = s.allocator;
        const q = trim(raw_query);
        s.storeQuery(q);
        if (!files.filenameEligible(q)) {
            s.status = .idle;
            return;
        }
        s.beginSearch(now_ms);
    }

    /// Handle text edits while inside File search.
    pub fn onQueryChanged(s: *State, raw_query: []const u8, now_ms: i64) void {
        if (!s.open) return;
        // Invalidate the prior epoch BEFORE stopping the backend (`nanolight-7z9.2`).
        s.invalidateAndStop();
        // Every keystroke selects the first row (`nanolight-7z9.5`).
        s.sel = 0;
        const q = trim(raw_query);
        s.storeQuery(q);
        if (!files.filenameEligible(q)) {
            s.results.deinit();
            s.status = .idle;
            return;
        }
        // In-place filter: rows that no longer match disappear immediately;
        // "Searching…" shows until the new snapshot replaces them in one step.
        s.results.filterNames(q);
        s.status = .searching;
        s.debounce_at_ms = now_ms + debounce_ms;
    }

    /// Advance debounce and 2-second timeout timers at `now_ms`.
    /// Returns `true` when state transitioned (started a search or timed out).
    pub fn tick(s: *State, now_ms: i64) bool {
        if (!s.open) return false;
        var changed = false;
        if (s.debounce_at_ms) |due| if (now_ms >= due) {
            s.debounce_at_ms = null;
            s.beginSearch(now_ms);
            changed = true;
        };
        if (s.active) if (s.deadline_ms) |due| if (now_ms >= due) {
            const old_epoch = s.epoch;
            // Invalidate epoch BEFORE calling backend.stop so re-entrant
            // callbacks fired during stop are ignored.
            s.epoch +%= 1;
            s.active = false;
            s.deadline_ms = null;
            s.debounce_at_ms = null;
            var partial: files.List = .{ .allocator = s.allocator };
            defer partial.deinit();
            if (s.backend) |b| b.stop(b.ctx, old_epoch, &partial);
            s.results.replace(&partial);
            s.sel = 0;
            s.status = .timed_out;
            changed = true;
        };
        return changed;
    }

    /// Deliver a completed result snapshot from the backend for `epoch`.
    /// Stale, inactive, or hidden deliveries are ignored without touching rows
    /// or selection; caller retains ownership of `found` if ignored.
    pub fn onFinished(s: *State, epoch: u64, found: *files.List) void {
        if (!s.open or !s.active or epoch != s.epoch) return;
        s.active = false;
        s.deadline_ms = null;
        s.results.replace(found);
        s.sel = 0;
        s.status = if (s.results.n > 0) .ready else .empty;
    }

    /// Deliver an asynchronous create/start failure from the backend for `epoch`.
    pub fn onFailed(s: *State, epoch: u64) void {
        if (!s.open or !s.active or epoch != s.epoch) return;
        s.active = false;
        s.deadline_ms = null;
        s.results.deinit();
        s.sel = 0;
        s.status = .failed;
    }

    /// Deliver an asynchronous timeout snapshot from the backend for `epoch`.
    pub fn onTimedOut(s: *State, epoch: u64, partial: *files.List) void {
        if (!s.open or !s.active or epoch != s.epoch) return;
        s.active = false;
        s.deadline_ms = null;
        s.results.replace(partial);
        s.sel = 0;
        s.status = .timed_out;
    }

    pub fn moveSelection(s: *State, delta: i8) void {
        if (s.results.n == 0) return;
        if (delta > 0) {
            s.sel = (s.sel + 1) % s.results.n;
        } else if (delta < 0) {
            s.sel = (s.sel + s.results.n - 1) % s.results.n;
        }
    }

    pub fn selectedPath(s: *const State) ?[]const u8 {
        if (s.results.n == 0 or s.sel >= s.results.n) return null;
        return s.results.entries[s.sel].path();
    }

    /// Return to Root search (Esc): stops any active query; caller keeps text.
    pub fn leave(s: *State) void {
        s.invalidateAndStop();
        s.open = false;
        s.status = .idle;
        s.sel = 0;
        s.results.deinit();
    }

    /// Panel dismissed or reopened: never survives a dismiss.
    pub fn dismiss(s: *State) void {
        s.leave();
    }

    fn beginSearch(s: *State, now_ms: i64) void {
        if (!files.filenameEligible(s.query())) {
            s.results.deinit();
            s.status = .idle;
            return;
        }
        s.active = true;
        s.status = .searching;
        s.deadline_ms = now_ms + timeout_ms;
        if (s.backend) |b| {
            if (!b.start(b.ctx, s.epoch, s.query())) {
                s.active = false;
                s.deadline_ms = null;
                s.results.deinit();
                s.sel = 0;
                s.status = .failed;
            }
        }
    }

    fn invalidateAndStop(s: *State) void {
        const was_active = s.active;
        const old_epoch = s.epoch;
        s.epoch +%= 1;
        s.active = false;
        s.debounce_at_ms = null;
        s.deadline_ms = null;
        if (was_active) if (s.backend) |b| b.stop(b.ctx, old_epoch, null);
    }

    fn storeQuery(s: *State, q: []const u8) void {
        if (q.len <= s.query_buf.len) {
            @memcpy(s.query_buf[0..q.len], q);
            s.query_len = q.len;
        } else {
            s.query_len = 0;
        }
    }
};

fn trim(raw: []const u8) []const u8 {
    return std.mem.trim(u8, raw, " \t\r\n");
}

// ----- Deterministic headless unit tests -----

const FakeBackend = struct {
    starts: usize = 0,
    stops: usize = 0,
    last_epoch: u64 = 0,
    last_stopped_epoch: u64 = 0,
    last_query_buf: [max_query]u8 = undefined,
    last_query_len: usize = 0,
    fail_start: bool = false,
    /// Optional re-entrant callback triggered inside `stop` (simulating MDQueryStop).
    reenter_state: ?*State = null,
    /// Optional partial rows copied on timeout stop.
    timeout_paths: []const []const u8 = &.{},

    fn backend(f: *FakeBackend) Backend {
        return .{ .ctx = f, .start = start, .stop = stop };
    }

    fn lastQuery(f: *const FakeBackend) []const u8 {
        return f.last_query_buf[0..f.last_query_len];
    }

    fn start(ctx: *anyopaque, epoch: u64, q: []const u8) bool {
        const f: *FakeBackend = @ptrCast(@alignCast(ctx));
        f.starts += 1;
        f.last_epoch = epoch;
        const n = @min(q.len, f.last_query_buf.len);
        @memcpy(f.last_query_buf[0..n], q[0..n]);
        f.last_query_len = n;
        return !f.fail_start;
    }

    fn stop(ctx: *anyopaque, epoch: u64, partial_out: ?*files.List) void {
        const f: *FakeBackend = @ptrCast(@alignCast(ctx));
        f.stops += 1;
        f.last_stopped_epoch = epoch;
        if (f.reenter_state) |st| {
            // Simulate MDQueryStop synchronously firing a late finish callback
            // for `epoch` while stop is running.
            var late: files.List = .{ .allocator = st.allocator };
            defer late.deinit();
            late.add("/tmp/reentrant-stale.txt", false, .{ .score = 500 });
            st.onFinished(epoch, &late);
        }
        if (partial_out) |out| {
            for (f.timeout_paths, 0..) |p, idx| {
                out.add(p, false, .{ .score = @intCast(100 - idx) });
            }
        }
    }
};

fn makeList(allocator: std.mem.Allocator, paths: []const []const u8) files.List {
    var list: files.List = .{ .allocator = allocator };
    for (paths, 0..) |p, idx| {
        list.add(p, false, .{ .score = @intCast(200 - idx) });
    }
    return list;
}

test "acceptance sequence: type A -> type B -> dismiss/reopen and delete/retype" {
    const t = std.testing;
    var fake: FakeBackend = .{};
    var fs = State.init(t.allocator, fake.backend());
    defer fs.deinit();
    fake.reenter_state = &fs;

    // Step 2: Choose Search Files with "alpha".
    fs.enter("alpha", 1000);
    try t.expect(fs.open);
    try t.expectEqual(Status.searching, fs.status);
    try t.expectEqualStrings(searching_text, fs.statusLine().?);
    try t.expectEqual(@as(usize, 1), fake.starts);
    try t.expectEqualStrings("alpha", fake.lastQuery());
    const epoch_alpha = fake.last_epoch;

    // Both alpha files arrive at once, first selected.
    var alpha_res = makeList(t.allocator, &.{ "/Users/me/alpha-one.txt", "/Users/me/alpha-two.txt" });
    defer alpha_res.deinit();
    fs.onFinished(epoch_alpha, &alpha_res);
    try t.expectEqual(Status.ready, fs.status);
    try t.expect(fs.statusLine() == null);
    try t.expectEqual(@as(usize, 2), fs.results.n);
    try t.expectEqual(@as(usize, 0), fs.sel);
    try t.expectEqualStrings("/Users/me/alpha-one.txt", fs.selectedPath().?);

    // Step 3: Arrow to second file and wait 3 s; stale earlier deliveries do nothing.
    fs.moveSelection(1);
    try t.expectEqual(@as(usize, 1), fs.sel);
    try t.expectEqualStrings("/Users/me/alpha-two.txt", fs.selectedPath().?);
    var stale_earlier = makeList(t.allocator, &.{"/Users/me/a-early.txt"});
    defer stale_earlier.deinit();
    fs.onFinished(epoch_alpha - 1, &stale_earlier);
    try t.expect(!fs.tick(4000));
    try t.expectEqual(@as(usize, 1), fs.sel);
    try t.expectEqual(@as(usize, 2), fs.results.n);
    try t.expectEqualStrings("/Users/me/alpha-two.txt", fs.selectedPath().?);

    // Step 4: Select all and quickly type "beta".
    // Alpha rows disappear at once; "Searching…" shows; selection resets to 0.
    fs.onQueryChanged("beta", 4100);
    try t.expectEqual(@as(usize, 0), fs.results.n);
    try t.expectEqual(@as(usize, 0), fs.sel);
    try t.expectEqual(Status.searching, fs.status);
    try t.expectEqualStrings(searching_text, fs.statusLine().?);
    // Still waiting for 90 ms debounce.
    try t.expect(!fs.tick(4189));
    try t.expectEqual(@as(usize, 1), fake.starts);
    try t.expect(fs.tick(4190));
    try t.expectEqual(@as(usize, 2), fake.starts);
    try t.expectEqualStrings("beta", fake.lastQuery());
    const epoch_beta = fake.last_epoch;

    // Late alpha result never returns.
    var late_alpha = makeList(t.allocator, &.{"/Users/me/alpha-one.txt"});
    defer late_alpha.deinit();
    fs.onFinished(epoch_alpha, &late_alpha);
    try t.expectEqual(@as(usize, 0), fs.results.n);
    try t.expectEqual(Status.searching, fs.status);

    // Beta arrives in one step, first selected.
    var beta_res = makeList(t.allocator, &.{ "/Users/me/beta-one.txt", "/Users/me/beta-two.txt" });
    defer beta_res.deinit();
    fs.onFinished(epoch_beta, &beta_res);
    try t.expectEqual(Status.ready, fs.status);
    try t.expectEqual(@as(usize, 2), fs.results.n);
    try t.expectEqual(@as(usize, 0), fs.sel);
    try t.expectEqualStrings("/Users/me/beta-one.txt", fs.selectedPath().?);

    // Step 5: Type "alpha" again and dismiss before results show.
    fs.onQueryChanged("alpha", 5000);
    try t.expect(fs.tick(5090));
    const epoch_alpha2 = fake.last_epoch;
    try t.expect(fs.active);
    fs.dismiss();
    try t.expect(!fs.open);
    try t.expect(!fs.active);
    try t.expectEqual(epoch_alpha2, fake.last_stopped_epoch);
    // Delivery arriving while hidden is dropped.
    var hidden_alpha = makeList(t.allocator, &.{"/Users/me/alpha-one.txt"});
    defer hidden_alpha.deinit();
    fs.onFinished(epoch_alpha2, &hidden_alpha);
    try t.expectEqual(@as(usize, 0), fs.results.n);

    // Step 6: Choose Search Files again ("alpha"), delete last letter ("alph"),
    // and retype it ("alpha"). Only newest search's rows appear; earlier "alpha"
    // epoch is dropped even though the text is identical.
    fs.enter("alpha", 6000);
    const epoch_first_same_text = fake.last_epoch;
    fs.onQueryChanged("alph", 6020);
    try t.expectEqual(epoch_first_same_text, fake.last_stopped_epoch);
    fs.onQueryChanged("alpha", 6040);
    try t.expect(fs.tick(6130));
    const epoch_newest_same_text = fake.last_epoch;
    try t.expect(epoch_newest_same_text != epoch_first_same_text);

    var stale_same_text = makeList(t.allocator, &.{"/Users/me/alpha-stale.txt"});
    defer stale_same_text.deinit();
    fs.onFinished(epoch_first_same_text, &stale_same_text);
    try t.expectEqual(Status.searching, fs.status);
    try t.expectEqual(@as(usize, 0), fs.results.n);

    var fresh_same_text = makeList(t.allocator, &.{ "/Users/me/alpha-one.txt", "/Users/me/alpha-two.txt" });
    defer fresh_same_text.deinit();
    fs.onFinished(epoch_newest_same_text, &fresh_same_text);
    try t.expectEqual(Status.ready, fs.status);
    try t.expectEqual(@as(usize, 2), fs.results.n);
    try t.expectEqualStrings("/Users/me/alpha-one.txt", fs.selectedPath().?);
}

test "in-place filter keeps matching rows while searching and resets selection" {
    const t = std.testing;
    var fake: FakeBackend = .{};
    var fs = State.init(t.allocator, fake.backend());
    defer fs.deinit();

    fs.enter("alpha", 100);
    var res = makeList(t.allocator, &.{ "/Users/me/alpha-one.txt", "/Users/me/alpha-two.txt" });
    defer res.deinit();
    fs.onFinished(fake.last_epoch, &res);
    fs.moveSelection(1);
    try t.expectEqual(@as(usize, 1), fs.sel);

    // Narrow to "alpha-tw": alpha-one disappears at once, alpha-two stays while Searching…,
    // and selection resets to row 0.
    fs.onQueryChanged("alpha-tw", 200);
    try t.expectEqual(Status.searching, fs.status);
    try t.expectEqualStrings(searching_text, fs.statusLine().?);
    try t.expectEqual(@as(usize, 1), fs.results.n);
    try t.expectEqual(@as(usize, 0), fs.sel);
    try t.expectEqualStrings("/Users/me/alpha-two.txt", fs.selectedPath().?);

    // Below 2 chars clears list and stops searching.
    fs.onQueryChanged("a", 250);
    try t.expectEqual(Status.idle, fs.status);
    try t.expect(fs.statusLine() == null);
    try t.expectEqual(@as(usize, 0), fs.results.n);
    try t.expect(fs.nextDeadlineMs() == null);
}

test "paths typed inside File search are searched as filenames" {
    const t = std.testing;
    var fake: FakeBackend = .{};
    var fs = State.init(t.allocator, fake.backend());
    defer fs.deinit();

    fs.enter("alpha", 100);
    fs.onQueryChanged("/etc", 200);
    try t.expectEqual(Status.searching, fs.status);
    try t.expect(fs.tick(290));
    try t.expectEqualStrings("/etc", fake.lastQuery());
}

test "honest empty, create/start failure, and 2-second timeout with partial results" {
    const t = std.testing;
    var fake: FakeBackend = .{};
    var fs = State.init(t.allocator, fake.backend());
    defer fs.deinit();

    // 1. Finished with zero results -> honest empty copy.
    fs.enter("zzzz-none", 0);
    var empty_list: files.List = .{ .allocator = t.allocator };
    defer empty_list.deinit();
    fs.onFinished(fake.last_epoch, &empty_list);
    try t.expectEqual(Status.empty, fs.status);
    try t.expectEqualStrings(empty_text, fs.statusLine().?);
    try t.expectEqual(@as(usize, 0), fs.results.n);

    // 2. Synchronous create/start failure -> honest failure copy.
    fake.fail_start = true;
    fs.onQueryChanged("broken", 100);
    try t.expect(fs.tick(190));
    try t.expectEqual(Status.failed, fs.status);
    try t.expectEqualStrings(failed_text, fs.statusLine().?);
    try t.expect(!fs.active);

    // 3. 2-second timeout stops query and displays partial matches + timeout line.
    fake.fail_start = false;
    fake.timeout_paths = &.{ "/Users/me/partial-1.txt", "/Users/me/partial-2.txt" };
    fs.onQueryChanged("slow", 1000);
    try t.expect(fs.tick(1090));
    try t.expect(fs.active);
    const slow_epoch = fake.last_epoch;
    try t.expect(!fs.tick(3089));
    try t.expect(fs.active);
    try t.expectEqual(Status.searching, fs.status);
    try t.expect(fs.tick(3090));
    try t.expect(!fs.active);
    try t.expectEqual(slow_epoch, fake.last_stopped_epoch);
    try t.expectEqual(Status.timed_out, fs.status);
    try t.expectEqualStrings(timeout_text, fs.statusLine().?);
    try t.expectEqual(@as(usize, 2), fs.results.n);
    try t.expectEqual(@as(usize, 0), fs.sel);
    try t.expectEqualStrings("/Users/me/partial-1.txt", fs.selectedPath().?);
}

test "up to 8 rows are retained in File search" {
    const t = std.testing;
    var fake: FakeBackend = .{};
    var fs = State.init(t.allocator, fake.backend());
    defer fs.deinit();

    fs.enter("doc", 0);
    var many: files.List = .{ .allocator = t.allocator };
    defer many.deinit();
    for (0..10) |i| {
        var buf: [64]u8 = undefined;
        many.add(try std.fmt.bufPrint(&buf, "/Users/me/doc-{d}.txt", .{i}), false, .{ .score = @intCast(100 - i) });
    }
    fs.onFinished(fake.last_epoch, &many);
    try t.expectEqual(@as(usize, 8), fs.results.n);
}
