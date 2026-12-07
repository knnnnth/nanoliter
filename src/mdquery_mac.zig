//! In-process macOS CoreServices `MDQuery` adapter for explicit File search (`nanolight-7z9.2`).
//!
//! Executes a fresh scoped asynchronous static `MDQuery` per tier on a dedicated
//! serial dispatch queue. All Spotlight handles (`MDQueryRef`, `CFStringRef`,
//! `CFArrayRef`, owned `MDItemCopyAttribute` values) stay confined to the serial
//! queue; only owned `files.List` snapshots cross back to the caller's `Sink`.
const std = @import("std");
const files = @import("files.zig");
const file_search = @import("file_search.zig");
const search = @import("search.zig");

const CFTypeRef = *const anyopaque;
const CFStringRef = *const anyopaque;
const CFArrayRef = *const anyopaque;
const CFNotificationCenterRef = *const anyopaque;
const CFDictionaryRef = ?*const anyopaque;
const MDQueryRef = *anyopaque;
const MDItemRef = *const anyopaque;
const DispatchQueue = *anyopaque;
const CFArrayCallBacks = opaque {};

const CFIndex = isize;
const CFOptionFlags = usize;
const CFTypeID = usize;
const OptionBits = u32;
const Boolean = u8;

const kCFStringEncodingUTF8: u32 = 0x08000100;
const kCFNotificationSuspensionBehaviorDeliverImmediately: CFIndex = 4;

const CFNotificationCallback = *const fn (
    center: CFNotificationCenterRef,
    observer: ?*anyopaque,
    name: CFStringRef,
    object: ?*const anyopaque,
    user_info: CFDictionaryRef,
) callconv(.c) void;

const DispatchFn = *const fn (ctx: ?*anyopaque) callconv(.c) void;

extern "c" const kCFTypeArrayCallBacks: CFArrayCallBacks;
extern "c" const kMDItemPath: CFStringRef;
extern "c" const kMDQueryDidFinishNotification: CFStringRef;

extern "c" fn CFStringCreateWithBytes(
    alloc: ?*anyopaque,
    bytes: [*]const u8,
    num_bytes: CFIndex,
    encoding: u32,
    is_external: Boolean,
) ?CFStringRef;
extern "c" fn CFStringGetTypeID() CFTypeID;
extern "c" fn CFStringGetCString(
    the_string: CFStringRef,
    buffer: [*]u8,
    buffer_size: CFIndex,
    encoding: u32,
) Boolean;
extern "c" fn CFArrayCreate(
    allocator: ?*anyopaque,
    values: ?[*]const ?CFTypeRef,
    num_values: CFIndex,
    callbacks: ?*const CFArrayCallBacks,
) ?CFArrayRef;
extern "c" fn CFGetTypeID(cf: CFTypeRef) CFTypeID;
extern "c" fn CFRelease(cf: CFTypeRef) void;

extern "c" fn CFNotificationCenterGetLocalCenter() CFNotificationCenterRef;
extern "c" fn CFNotificationCenterAddObserver(
    center: CFNotificationCenterRef,
    observer: ?*const anyopaque,
    callback: CFNotificationCallback,
    name: CFStringRef,
    object: ?*const anyopaque,
    suspension_behavior: CFIndex,
) void;
extern "c" fn CFNotificationCenterRemoveObserver(
    center: CFNotificationCenterRef,
    observer: ?*const anyopaque,
    name: ?CFStringRef,
    object: ?*const anyopaque,
) void;
extern "c" fn CFNotificationCenterRemoveEveryObserver(
    center: CFNotificationCenterRef,
    observer: ?*const anyopaque,
) void;

extern "c" fn MDQueryCreate(
    allocator: ?*anyopaque,
    query_string: CFStringRef,
    value_list_attrs: ?CFArrayRef,
    sorting_attrs: ?CFArrayRef,
) ?MDQueryRef;
extern "c" fn MDQuerySetSearchScope(query: MDQueryRef, scope_directories: CFArrayRef, scope_options: OptionBits) void;
extern "c" fn MDQuerySetMaxCount(query: MDQueryRef, size: CFIndex) void;
extern "c" fn MDQuerySetDispatchQueue(query: MDQueryRef, queue: DispatchQueue) void;
extern "c" fn MDQueryExecute(query: MDQueryRef, option_flags: CFOptionFlags) Boolean;
extern "c" fn MDQueryStop(query: MDQueryRef) void;
extern "c" fn MDQueryDisableUpdates(query: MDQueryRef) void;
extern "c" fn MDQueryEnableUpdates(query: MDQueryRef) void;
extern "c" fn MDQueryGetResultCount(query: MDQueryRef) CFIndex;
extern "c" fn MDQueryGetResultAtIndex(query: MDQueryRef, idx: CFIndex) ?MDItemRef;
extern "c" fn MDItemCopyAttribute(item: MDItemRef, name: CFStringRef) ?CFTypeRef;

extern "c" fn dispatch_queue_create(label: [*:0]const u8, attr: ?*const anyopaque) ?DispatchQueue;
extern "c" fn dispatch_async_f(queue: DispatchQueue, context: ?*anyopaque, work: DispatchFn) void;
extern "c" fn dispatch_sync_f(queue: DispatchQueue, context: ?*anyopaque, work: DispatchFn) void;
extern "c" fn dispatch_release(object: *anyopaque) void;

/// Candidate cap passed to `MDQuerySetMaxCount` (distinct from the 8-row UI cap).
const exact_max_candidates: CFIndex = 64;
const tier_max_candidates: CFIndex = 256;
const max_subsequence_codepoints: usize = 24;

const tiers = [_]files.Tier{ .exact, .prefix, .word, .contains, .subsequence };

/// Bounded local error log formatter: records subsystem, operation, error code,
/// and optional coarse duration. Never logs query text, file paths, or clipboard.
pub fn formatFailureLog(buf: []u8, op: []const u8, code: []const u8, duration_ms: ?i64) []const u8 {
    if (duration_ms) |ms| {
        return std.fmt.bufPrint(buf, "nanoliter.file_search: op={s} code={s} duration_ms={d}", .{ op, code, ms }) catch
            "nanoliter.file_search: op=unknown code=log_truncated";
    }
    return std.fmt.bufPrint(buf, "nanoliter.file_search: op={s} code={s}", .{ op, code }) catch
        "nanoliter.file_search: op=unknown code=log_truncated";
}

pub const LogSink = struct {
    ctx: *anyopaque,
    emit: *const fn (ctx: *anyopaque, line: []const u8) void,
};

fn logFailure(sink: ?LogSink, op: []const u8, code: []const u8, duration_ms: ?i64) void {
    var buf: [192]u8 = undefined;
    const msg = formatFailureLog(&buf, op, code, duration_ms);
    if (sink) |s| {
        s.emit(s.ctx, msg);
    } else {
        std.log.warn("{s}", .{msg});
    }
}

/// Optional preference strings loaded for a search execution.
pub const Prefs = struct {
    locations: ?[]u8 = null,
    exclusions: ?[]u8 = null,

    pub fn deinit(p: *Prefs, gpa: std.mem.Allocator) void {
        if (p.locations) |v| gpa.free(v);
        if (p.exclusions) |v| gpa.free(v);
        p.* = .{};
    }
};

pub const PrefsFn = *const fn (ctx: *anyopaque, gpa: std.mem.Allocator) Prefs;

/// Delivery sink invoked from the serial queue when an epoch finishes or fails.
pub const Sink = struct {
    ctx: *anyopaque,
    /// Receives owned `results`; sink may take ownership via `replace` or leave
    /// it for the caller to `deinit`.
    on_finished: *const fn (ctx: *anyopaque, epoch: u64, results: *files.List) void,
    /// Invoked on actionable `MDQueryCreate` / `MDQueryExecute` failure.
    on_failed: *const fn (ctx: *anyopaque, epoch: u64) void,
};

const ActiveJob = struct {
    runner: *Runner,
    epoch: u64,
    query_buf: [file_search.max_query]u8 = undefined,
    query_len: usize = 0,
    tier_idx: usize = 0,
    md_query: ?MDQueryRef = null,
    stopped: bool = false,
    started_ms: i64 = 0,
    roots: files.RootScope,
    exclusions: ?[]u8 = null,
    accum: files.List,

    fn query(j: *const ActiveJob) []const u8 {
        return j.query_buf[0..j.query_len];
    }

    fn exclusionText(j: *const ActiveJob) []const u8 {
        return j.exclusions orelse "";
    }

    fn destroy(j: *ActiveJob) void {
        const gpa = j.runner.gpa;
        if (j.exclusions) |ex| gpa.free(ex);
        j.roots.deinit();
        j.accum.deinit();
        gpa.destroy(j);
    }
};

const PartialStopCtx = struct {
    runner: *Runner,
    epoch: u64,
    partial_out: *files.List,
};

/// Serial owner of in-process macOS `MDQuery` searches implementing `file_search.Backend`.
pub const Runner = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    sink: Sink,
    prefs_ctx: ?*anyopaque = null,
    load_prefs: ?PrefsFn = null,
    load_icons: bool = true,
    log_sink: ?LogSink = null,
    queue: ?DispatchQueue = null,
    /// Published atomically on the main thread BEFORE stopping or starting queries.
    has_active: std.atomic.Value(bool) = .init(false),
    active_epoch: std.atomic.Value(u64) = .init(0),
    /// Accessed exclusively on `queue`.
    active_job: ?*ActiveJob = null,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, sink: Sink, prefs_ctx: ?*anyopaque, load_prefs: ?PrefsFn) Runner {
        return .{
            .gpa = gpa,
            .io = io,
            .sink = sink,
            .prefs_ctx = prefs_ctx,
            .load_prefs = load_prefs,
            .queue = dispatch_queue_create("com.knnnnth.nanoliter.mdquery", null),
        };
    }

    pub fn deinit(r: *Runner) void {
        r.has_active.store(false, .release);
        if (r.queue) |q| {
            dispatch_sync_f(q, r, teardownOnQueue);
            dispatch_release(q);
            r.queue = null;
        }
    }

    pub fn backend(r: *Runner) file_search.Backend {
        return .{ .ctx = r, .start = startCb, .stop = stopCb };
    }

    fn isCurrentEpoch(r: *const Runner, epoch: u64) bool {
        return r.has_active.load(.acquire) and r.active_epoch.load(.acquire) == epoch;
    }

    fn startCb(ctx: *anyopaque, epoch: u64, raw_query: []const u8) bool {
        const r: *Runner = @ptrCast(@alignCast(ctx));
        return r.start(epoch, raw_query);
    }

    fn stopCb(ctx: *anyopaque, epoch: u64, partial_out: ?*files.List) void {
        const r: *Runner = @ptrCast(@alignCast(ctx));
        r.stop(epoch, partial_out);
    }

    /// Validate query & scope synchronously, publish `epoch`, and schedule execution
    /// on the dedicated serial dispatch queue. Returns `false` on immediate actionable
    /// failure (unencodable query, unusable scope, missing queue, or OOM).
    pub fn start(r: *Runner, epoch: u64, query_text: []const u8) bool {
        const q = r.queue orelse {
            logFailure(r.log_sink, "create_queue", "queue_init_failed", null);
            return false;
        };
        if (query_text.len > file_search.max_query) {
            logFailure(r.log_sink, "validate_query", "query_too_long", null);
            return false;
        }
        // Reject input that cannot be encoded literally before starting Spotlight.
        var pred_check: [2048]u8 = undefined;
        if (files.predicate(&pred_check, query_text, .exact) == null) {
            logFailure(r.log_sink, "validate_query", "unencodable_query", null);
            return false;
        }
        const prefs: Prefs = if (r.load_prefs) |f| f(r.prefs_ctx.?, r.gpa) else .{};
        defer if (prefs.locations) |loc| r.gpa.free(loc);

        var roots = files.resolveRoots(r.gpa, prefs.locations orelse "") catch |err| {
            if (prefs.exclusions) |ex| r.gpa.free(ex);
            logFailure(r.log_sink, "resolve_scope", switch (err) {
                error.NoUsableRoots => "no_usable_roots",
                error.OutOfMemory => "out_of_memory",
            }, null);
            return false;
        };

        const job = r.gpa.create(ActiveJob) catch {
            roots.deinit();
            if (prefs.exclusions) |ex| r.gpa.free(ex);
            logFailure(r.log_sink, "alloc_job", "out_of_memory", null);
            return false;
        };
        job.* = .{
            .runner = r,
            .epoch = epoch,
            .query_len = query_text.len,
            .started_ms = std.Io.Clock.awake.now(r.io).toMilliseconds(),
            .roots = roots,
            .exclusions = prefs.exclusions,
            .accum = .{ .allocator = r.gpa },
        };
        @memcpy(job.query_buf[0..query_text.len], query_text);

        r.active_epoch.store(epoch, .release);
        r.has_active.store(true, .release);
        dispatch_async_f(q, job, startOnQueue);
        return true;
    }

    /// Invalidate the active epoch BEFORE removing observers and calling `MDQueryStop`.
    /// When `partial_out == null`, teardown runs asynchronously so UI keystrokes never stall.
    /// When `partial_out != null` (2-second timeout), freezes the query and harvests partial hits.
    pub fn stop(r: *Runner, epoch: u64, partial_out: ?*files.List) void {
        r.has_active.store(false, .release);
        const q = r.queue orelse return;
        if (partial_out) |out| {
            var ctx: PartialStopCtx = .{ .runner = r, .epoch = epoch, .partial_out = out };
            dispatch_sync_f(q, &ctx, stopPartialOnQueue);
        } else {
            dispatch_async_f(q, r, stopAsyncOnQueue);
        }
    }

    fn teardownOnQueue(ctx: ?*anyopaque) callconv(.c) void {
        const r: *Runner = @ptrCast(@alignCast(ctx.?));
        r.stopActiveOnQueue(null);
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetLocalCenter(), r);
    }

    fn stopAsyncOnQueue(ctx: ?*anyopaque) callconv(.c) void {
        const r: *Runner = @ptrCast(@alignCast(ctx.?));
        if (r.active_job) |job| {
            if (!r.isCurrentEpoch(job.epoch)) r.stopActiveOnQueue(null);
        }
    }

    fn stopPartialOnQueue(ctx: ?*anyopaque) callconv(.c) void {
        const p: *PartialStopCtx = @ptrCast(@alignCast(ctx.?));
        const r = p.runner;
        if (r.active_job) |job| {
            if (job.epoch == p.epoch) {
                r.stopActiveOnQueue(p.partial_out);
                return;
            }
        }
        r.stopActiveOnQueue(null);
    }

    fn startOnQueue(ctx: ?*anyopaque) callconv(.c) void {
        const job: *ActiveJob = @ptrCast(@alignCast(ctx.?));
        const r = job.runner;
        r.stopActiveOnQueue(null);
        if (!r.isCurrentEpoch(job.epoch)) {
            job.destroy();
            return;
        }
        r.active_job = job;
        r.launchNextTierOnQueue(job);
    }

    fn stopActiveOnQueue(r: *Runner, partial_out: ?*files.List) void {
        const job = r.active_job orelse return;
        // Mark inactive and clear `active_job` BEFORE removing observers and
        // calling `MDQueryStop`, so any synchronous re-entrant callback during
        // `MDQueryStop` sees no active job and exits immediately (`nanolight-7z9.2`).
        job.stopped = true;
        r.active_job = null;
        if (job.md_query) |mdq| {
            job.md_query = null;
            CFNotificationCenterRemoveObserver(CFNotificationCenterGetLocalCenter(), r, kMDQueryDidFinishNotification, mdq);
            MDQueryStop(mdq);
            if (partial_out != null) {
                harvestQuery(r.io, mdq, job.query(), job.exclusionText(), &job.accum);
            }
            CFRelease(mdq);
        }
        if (partial_out) |out| {
            if (r.load_icons and job.accum.n > 0) job.accum.icons();
            out.replace(&job.accum);
        }
        job.destroy();
    }

    fn launchNextTierOnQueue(r: *Runner, job: *ActiveJob) void {
        while (job.tier_idx < tiers.len) {
            if (!r.isCurrentEpoch(job.epoch)) {
                r.stopActiveOnQueue(null);
                return;
            }
            const tier = tiers[job.tier_idx];
            job.tier_idx += 1;

            if (tier == .subsequence) {
                const cp = files.utf8Count(job.query()) orelse 0;
                if (cp > max_subsequence_codepoints) break;
            }

            var pred_buf: [2048]u8 = undefined;
            const pred = files.predicate(&pred_buf, job.query(), tier) orelse {
                if (tier == .subsequence and job.tier_idx > 1) break;
                logFailure(r.log_sink, "build_predicate", "unencodable_query", r.elapsedMs(job));
                r.failActiveOnQueue(job);
                return;
            };

            const cf_pred = CFStringCreateWithBytes(null, pred.ptr, @intCast(pred.len), kCFStringEncodingUTF8, 0) orelse {
                logFailure(r.log_sink, "create_query", "cfstring_create_null", r.elapsedMs(job));
                r.failActiveOnQueue(job);
                return;
            };
            defer CFRelease(cf_pred);

            const mdq = MDQueryCreate(null, cf_pred, null, null) orelse {
                logFailure(r.log_sink, "create_query", "mdquery_create_null", r.elapsedMs(job));
                if (job.accum.n == 0) {
                    r.failActiveOnQueue(job);
                    return;
                }
                break;
            };

            const scope_array = createScopeArray(r.gpa, job.roots.items.items) orelse {
                CFRelease(mdq);
                logFailure(r.log_sink, "set_scope", "cfarray_create_null", r.elapsedMs(job));
                r.failActiveOnQueue(job);
                return;
            };
            defer CFRelease(scope_array);

            // Configure all roots in ONE call, set candidate cap, bind serial dispatch
            // queue, and register finish observer BEFORE executing (`nanolight-7z9.2`).
            MDQuerySetSearchScope(mdq, scope_array, 0);
            MDQuerySetMaxCount(mdq, if (tier == .exact) exact_max_candidates else tier_max_candidates);
            MDQuerySetDispatchQueue(mdq, r.queue.?);

            job.md_query = mdq;
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetLocalCenter(),
                r,
                onQueryNotification,
                kMDQueryDidFinishNotification,
                mdq,
                kCFNotificationSuspensionBehaviorDeliverImmediately,
            );

            // Asynchronous static gather (0 = no synchronous block, no live updates).
            if (MDQueryExecute(mdq, 0) == 0) {
                job.md_query = null;
                CFNotificationCenterRemoveObserver(CFNotificationCenterGetLocalCenter(), r, kMDQueryDidFinishNotification, mdq);
                CFRelease(mdq);
                logFailure(r.log_sink, "execute_query", "mdquery_execute_false", r.elapsedMs(job));
                if (job.accum.n == 0) {
                    r.failActiveOnQueue(job);
                    return;
                }
                break;
            }
            // Wait asynchronously for `kMDQueryDidFinishNotification` on `r.queue`.
            return;
        }
        r.finishActiveOnQueue(job);
    }

    fn onQueryNotification(
        _: CFNotificationCenterRef,
        observer: ?*anyopaque,
        _: CFStringRef,
        object: ?*const anyopaque,
        _: CFDictionaryRef,
    ) callconv(.c) void {
        const r: *Runner = @ptrCast(@alignCast(observer orelse return));
        const job = r.active_job orelse return;
        const mdq = job.md_query orelse return;
        if (job.stopped or @as(*const anyopaque, @ptrCast(mdq)) != object) return;
        if (!r.isCurrentEpoch(job.epoch)) {
            r.stopActiveOnQueue(null);
            return;
        }

        // Detach finished tier query before harvesting and stopping it.
        job.md_query = null;
        CFNotificationCenterRemoveObserver(CFNotificationCenterGetLocalCenter(), r, kMDQueryDidFinishNotification, mdq);
        harvestQuery(r.io, mdq, job.query(), job.exclusionText(), &job.accum);
        MDQueryStop(mdq);
        CFRelease(mdq);

        if (!r.isCurrentEpoch(job.epoch)) {
            r.stopActiveOnQueue(null);
            return;
        }

        const finished_tier = tiers[job.tier_idx - 1];
        if (tierEnough(finished_tier, &job.accum)) {
            r.finishActiveOnQueue(job);
            return;
        }
        r.launchNextTierOnQueue(job);
    }

    fn finishActiveOnQueue(r: *Runner, job: *ActiveJob) void {
        r.active_job = null;
        const epoch = job.epoch;
        if (!r.isCurrentEpoch(epoch)) {
            job.destroy();
            return;
        }
        if (r.load_icons and job.accum.n > 0) job.accum.icons();
        if (!r.isCurrentEpoch(epoch)) {
            job.destroy();
            return;
        }
        var results: files.List = .{ .allocator = r.gpa };
        defer results.deinit();
        results.replace(&job.accum);
        job.destroy();
        r.sink.on_finished(r.sink.ctx, epoch, &results);
    }

    fn failActiveOnQueue(r: *Runner, job: *ActiveJob) void {
        r.active_job = null;
        const epoch = job.epoch;
        job.destroy();
        if (!r.isCurrentEpoch(epoch)) return;
        r.sink.on_failed(r.sink.ctx, epoch);
    }

    fn elapsedMs(r: *const Runner, job: *const ActiveJob) i64 {
        const now = std.Io.Clock.awake.now(r.io).toMilliseconds();
        return @max(0, now - job.started_ms);
    }
};

/// Whether the already-filled top 8 rows cannot be beaten by any remaining lower tier.
fn tierEnough(finished_tier: files.Tier, accum: *const files.List) bool {
    if (accum.n < files.max_rows) return false;
    const worst = accum.entries[files.max_rows - 1].match.score;
    return switch (finished_tier) {
        .exact => worst >= 1000,
        .prefix => worst >= 840,
        .word => worst >= 800,
        .contains => worst >= 750,
        .subsequence => true,
    };
}

fn createScopeArray(gpa: std.mem.Allocator, roots: []const []u8) ?CFArrayRef {
    if (roots.len == 0) return null;
    const cf_strings = gpa.alloc(?CFTypeRef, roots.len) catch return null;
    defer gpa.free(cf_strings);
    var created: usize = 0;
    defer for (cf_strings[0..created]) |s| if (s) |ref| CFRelease(ref);

    for (roots, 0..) |root, i| {
        const s = CFStringCreateWithBytes(null, root.ptr, @intCast(root.len), kCFStringEncodingUTF8, 0) orelse return null;
        cf_strings[i] = s;
        created += 1;
    }
    return CFArrayCreate(null, cf_strings.ptr, @intCast(created), &kCFTypeArrayCallBacks);
}

/// Snapshot owned `kMDItemPath` rows out of `mdq` inside a balanced
/// `MDQueryDisableUpdates` / `MDQueryEnableUpdates` window. Never retains or
/// releases borrowed `MDItemRef` values; releases every copied CF attribute.
fn harvestQuery(io: std.Io, mdq: MDQueryRef, query_text: []const u8, exclusions: []const u8, out: *files.List) void {
    MDQueryDisableUpdates(mdq);
    defer MDQueryEnableUpdates(mdq);

    const raw_count = MDQueryGetResultCount(mdq);
    if (raw_count <= 0) return;
    const count: usize = @intCast(@min(raw_count, tier_max_candidates));
    const str_type = CFStringGetTypeID();

    var ex_arena: std.heap.ArenaAllocator = .init(out.allocator);
    defer ex_arena.deinit();
    const ex = files.Exclusions.init(ex_arena.allocator(), exclusions) catch return;
    const q_prepared: search.Query = .init(query_text);

    var path_buf: [files.max_path]u8 = undefined;
    for (0..count) |i| {
        const item = MDQueryGetResultAtIndex(mdq, @intCast(i)) orelse continue;
        const attr = MDItemCopyAttribute(item, kMDItemPath) orelse continue;
        defer CFRelease(attr);
        if (CFGetTypeID(attr) != str_type) continue;
        if (CFStringGetCString(attr, &path_buf, path_buf.len, kCFStringEncodingUTF8) == 0) continue;
        const path = std.mem.sliceTo(&path_buf, 0);
        if (path.len == 0 or path[0] != '/' or ex.has(path)) continue;

        var dup = false;
        for (out.entries[0..out.n]) |*e| {
            if (std.mem.eql(u8, e.path(), path)) {
                dup = true;
                break;
            }
        }
        if (dup) continue;

        // Spotlight also folds diacritics, which the ASCII matcher does not.
        // Keep those matches below the tiers it can score and highlight.
        const m = search.scoreQueryStrict(q_prepared, std.fs.path.basename(path)) orelse search.Match{ .score = 0 };
        if (out.n == files.max_rows and m.score <= out.entries[out.n - 1].match.score) continue;

        const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch continue;
        out.add(path, st.kind == .directory, m);
    }
}

// ----- macOS MDQuery lifecycle, ownership, and hygiene tests -----

const DispatchSemaphore = *anyopaque;
extern "c" fn dispatch_semaphore_create(value: isize) ?DispatchSemaphore;
extern "c" fn dispatch_semaphore_signal(sema: DispatchSemaphore) isize;
extern "c" fn dispatch_semaphore_wait(sema: DispatchSemaphore, timeout: u64) isize;
extern "c" fn dispatch_time(when: u64, delta: i64) u64;

const TestSink = struct {
    sema: DispatchSemaphore,
    finished_count: std.atomic.Value(usize) = .init(0),
    failed_count: std.atomic.Value(usize) = .init(0),
    last_epoch: std.atomic.Value(u64) = .init(0),
    results: files.List,

    fn init(gpa: std.mem.Allocator) TestSink {
        return .{
            .sema = dispatch_semaphore_create(0).?,
            .results = .{ .allocator = gpa },
        };
    }

    fn deinit(ts: *TestSink) void {
        ts.results.deinit();
        dispatch_release(ts.sema);
    }

    fn sink(ts: *TestSink) Sink {
        return .{ .ctx = ts, .on_finished = onFinished, .on_failed = onFailed };
    }

    fn onFinished(ctx: *anyopaque, epoch: u64, res: *files.List) void {
        const ts: *TestSink = @ptrCast(@alignCast(ctx));
        ts.results.replace(res);
        ts.last_epoch.store(epoch, .release);
        _ = ts.finished_count.fetchAdd(1, .release);
        _ = dispatch_semaphore_signal(ts.sema);
    }

    fn onFailed(ctx: *anyopaque, epoch: u64) void {
        const ts: *TestSink = @ptrCast(@alignCast(ctx));
        ts.last_epoch.store(epoch, .release);
        _ = ts.failed_count.fetchAdd(1, .release);
        _ = dispatch_semaphore_signal(ts.sema);
    }

    fn wait(ts: *TestSink, seconds: i64) bool {
        return dispatch_semaphore_wait(ts.sema, dispatch_time(0, seconds * std.time.ns_per_s)) == 0;
    }
};

const StaticPrefs = struct {
    locations: []const u8 = "",
    exclusions: []const u8 = "",

    fn load(ctx: *anyopaque, gpa: std.mem.Allocator) Prefs {
        const sp: *const StaticPrefs = @ptrCast(@alignCast(ctx));
        return .{
            .locations = if (sp.locations.len > 0) gpa.dupe(u8, sp.locations) catch null else null,
            .exclusions = if (sp.exclusions.len > 0) gpa.dupe(u8, sp.exclusions) catch null else null,
        };
    }
};

const LogCapture = struct {
    lines: [8][192]u8 = undefined,
    lens: [8]usize = @splat(0),
    count: usize = 0,

    fn sink(lc: *LogCapture) LogSink {
        return .{ .ctx = lc, .emit = emit };
    }

    fn emit(ctx: *anyopaque, line: []const u8) void {
        const lc: *LogCapture = @ptrCast(@alignCast(ctx));
        if (lc.count >= lc.lines.len) return;
        const n = @min(line.len, lc.lines[lc.count].len);
        @memcpy(lc.lines[lc.count][0..n], line[0..n]);
        lc.lens[lc.count] = n;
        lc.count += 1;
    }

    fn lineAt(lc: *const LogCapture, i: usize) []const u8 {
        return lc.lines[i][0..lc.lens[i]];
    }
};

test "failure log format contains subsystem, op, code, and never leaks queries or paths" {
    const t = std.testing;
    var buf: [192]u8 = undefined;
    const a = formatFailureLog(&buf, "execute_query", "mdquery_execute_false", 42);
    try t.expectEqualStrings("nanoliter.file_search: op=execute_query code=mdquery_execute_false duration_ms=42", a);
    const b = formatFailureLog(&buf, "resolve_scope", "no_usable_roots", null);
    try t.expectEqualStrings("nanoliter.file_search: op=resolve_scope code=no_usable_roots", b);
}

test "unusable explicit locations and unencodable queries fail synchronously with privacy-safe logs" {
    const t = std.testing;
    const io = std.Io.Threaded.global_single_threaded.io();
    var ts = TestSink.init(t.allocator);
    defer ts.deinit();
    var logs: LogCapture = .{};

    var bad_prefs: StaticPrefs = .{ .locations = "relative/secret-dir\n~otheruser/private-docs" };
    var runner = Runner.init(t.allocator, io, ts.sink(), &bad_prefs, StaticPrefs.load);
    defer runner.deinit();
    runner.load_icons = false;
    runner.log_sink = logs.sink();

    // Wired through file_search.State: unusable scope transitions immediately to `.failed`.
    var fs = file_search.State.init(t.allocator, runner.backend());
    defer fs.deinit();
    fs.enter("secret-payroll-2026", 100);
    try t.expectEqual(file_search.Status.failed, fs.status);
    try t.expectEqualStrings(file_search.failed_text, fs.statusLine().?);
    try t.expectEqual(@as(usize, 0), ts.finished_count.load(.acquire));

    var good_prefs: StaticPrefs = .{ .locations = "/System/Applications" };
    var runner2 = Runner.init(t.allocator, io, ts.sink(), &good_prefs, StaticPrefs.load);
    defer runner2.deinit();
    runner2.load_icons = false;
    runner2.log_sink = logs.sink();

    // Invalid UTF-8, control char, and 1-char query are rejected before MDQueryCreate.
    try t.expect(!runner2.start(2, "secret-\xff\xfe"));
    try t.expect(!runner2.start(3, "secret\nquery"));
    try t.expect(!runner2.start(4, "a"));

    // Verify bounded structured logs contain subsystem/op/code and ZERO queries or paths.
    try t.expectEqual(@as(usize, 4), logs.count);
    try t.expectEqualStrings("nanoliter.file_search: op=resolve_scope code=no_usable_roots", logs.lineAt(0));
    try t.expectEqualStrings("nanoliter.file_search: op=validate_query code=unencodable_query", logs.lineAt(1));
    for (0..logs.count) |i| {
        const line = logs.lineAt(i);
        try t.expect(std.mem.indexOf(u8, line, "secret") == null);
        try t.expect(std.mem.indexOf(u8, line, "payroll") == null);
        try t.expect(std.mem.indexOf(u8, line, "private-docs") == null);
        try t.expect(std.mem.indexOf(u8, line, "/System/Applications") == null);
    }
}

test "in-process MDQuery scoped search completes cleanly with owned rows and icons" {
    const t = std.testing;
    const io = std.Io.Threaded.global_single_threaded.io();
    var ts = TestSink.init(t.allocator);
    defer ts.deinit();

    var prefs: StaticPrefs = .{ .locations = "/System/Applications" };
    var runner = Runner.init(t.allocator, io, ts.sink(), &prefs, StaticPrefs.load);
    defer runner.deinit();

    var fs = file_search.State.init(t.allocator, runner.backend());
    defer fs.deinit();
    fs.enter("Calculator", 0);
    try t.expectEqual(file_search.Status.searching, fs.status);
    try t.expect(ts.wait(5));
    try t.expectEqual(@as(usize, 0), ts.failed_count.load(.acquire));
    try t.expectEqual(@as(usize, 1), ts.finished_count.load(.acquire));

    fs.onFinished(ts.last_epoch.load(.acquire), &ts.results);
    // When Spotlight has indexed /System/Applications, Calculator.app is returned with its icon.
    if (fs.results.n > 0) {
        try t.expectEqual(file_search.Status.ready, fs.status);
        var found_calc = false;
        for (fs.results.entries[0..fs.results.n]) |*e| {
            try t.expect(std.mem.startsWith(u8, e.path(), "/System/Applications/"));
            try t.expect(e.png.len > 0);
            if (std.mem.eql(u8, e.path(), "/System/Applications/Calculator.app")) found_calc = true;
        }
        try t.expect(found_calc);
    } else {
        try t.expectEqual(file_search.Status.empty, fs.status);
    }
}

test "in-process MDQuery rapid supersession and timeout partial stop leave zero leaks" {
    const t = std.testing;
    const io = std.Io.Threaded.global_single_threaded.io();
    var ts = TestSink.init(t.allocator);
    defer ts.deinit();

    var prefs: StaticPrefs = .{ .locations = "/System/Applications" };
    var runner = Runner.init(t.allocator, io, ts.sink(), &prefs, StaticPrefs.load);
    defer runner.deinit();
    runner.load_icons = false;

    // Rapid supersession: stop each superseded epoch before starting the next.
    for (1..15) |i| {
        const ep: u64 = @intCast(i);
        try t.expect(runner.start(ep, "Safari"));
        runner.stop(ep, null);
    }
    // Final epoch runs to completion.
    try t.expect(runner.start(99, "Calculator"));
    while (ts.last_epoch.load(.acquire) != 99) {
        try t.expect(ts.wait(5));
    }
    try t.expectEqual(@as(u64, 99), ts.last_epoch.load(.acquire));

    // Synchronous partial stop (simulating 2-second timeout) completes cleanly without hanging.
    try t.expect(runner.start(100, "Safari"));
    var partial: files.List = .{ .allocator = t.allocator };
    defer partial.deinit();
    runner.stop(100, &partial);
}
