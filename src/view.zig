//! The launcher panel: the query, then what it finds in sections, then a
//! footer naming what Return does. Neutral glass, a hairline rim, 40-point
//! rows, the selection a grey step on its row. Nothing moves
//! while nothing happens: frames come from keys.
const std = @import("std");
const font = @import("font.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const motion = ui.motion;
const Index = @import("apps.zig").Index;
const results = @import("results.zig");
const search = @import("search.zig");
const files = @import("files.zig");
const file_search = @import("file_search.zig");
const files_view = @import("files_view.zig");
const row_window = @import("row_window.zig");
const text = @import("text.zig");
const settings_view = @import("settings_view.zig");
const SettingsHost = @import("settings_host.zig").SettingsHost;
const system = @import("system_commands.zig");
const system_view = @import("system_view.zig");
const carry = @import("carry.zig");
const Row = results.Row;

/// What the panel asks of whatever shows it (the window, or the film).
pub const Host = struct {
    ctx: *anyopaque,
    /// Opens an app's path or a System Settings URL.
    open: *const fn (ctx: *anyopaque, target: []const u8) void,
    hide: *const fn (ctx: *anyopaque) void,
    /// The panel's height changed: a window follows it.
    resize: ?*const fn (ctx: *anyopaque, h: f32) void = null,
    /// Request a currency conversion, returned through `Nanolight.ratesAnswered`.
    rates: ?*const fn (ctx: *anyopaque, amount: f64, from: []const u8, to: []const u8) void = null,
    /// Request a Path completion lookup, returned through `Nanolight.filesAnswered`.
    files: ?*const fn (ctx: *anyopaque, query: []const u8) void = null,
    /// Settings callbacks; without them, changes are not persisted.
    settings: ?*const SettingsHost = null,
    /// Does a command of the computer's own (system_actions.zig).
    system: ?*const fn (ctx: *anyopaque, id: system.Id) void = null,
    /// Starts or cancels the explicitly requested macOS network test.
    speed_test: ?*const fn (ctx: *anyopaque, start: bool) void = null,
    /// Monotonic millisecond clock for File search timers (defaults to UI time in tests).
    now_ms: ?*const fn (ctx: *anyopaque) i64 = null,
    /// Request a File search tick/redraw after `delay_ms` milliseconds.
    schedule: ?*const fn (ctx: *anyopaque, delay_ms: u32) void = null,
};

pub const width: f32 = 680;

/// The app's icon (icon.png, made smaller), for the panel and the film.
pub const icon_png = @embedFile("icon-256.png");

/// The app's icon, `size` points square.
pub fn appIcon(c: *ui.Context, size: f32) void {
    _ = ui.image(c, .{ .key = "nanoliter-icon", .bytes = icon_png, .max_width = size, .max_height = size, .radius = 0, .scale = 2 });
}
pub const header_h = 58;
pub const row_h = 40;
const calc_h = 92;
pub const section_h = 28;
pub const footer_h = 38;
pub const list_pad = 6;
/// The room a window leaves round the panel for its shadow (`Nanolight.margin`).
pub const shadow_margin: f32 = 40;
/// The panel with its rows: one height, whatever they are: eight rows and
/// two section heads, so a full list of apps ends in the search for what was
/// typed and a completion, with no gap under them. A longer list shows the
/// whole rows that fit (row_window.zig).
pub const rows_height: f32 = header_h + footer_h + 2 + list_h;
pub const list_h: f32 = list_pad * 2 + 8 * row_h + 2 * section_h;
/// The tallest the panel gets: Settings. The window is this tall.
pub const max_height: f32 = header_h + footer_h + 2 + list_pad * 2 + results.max_rows * row_h + 3 * section_h;

/// The film's and the promo's spring (motions.zig names every motion).
pub const spring = motions.film_spring;
const motions = @import("motions.zig");

pub const Palette = @import("palette.zig").Palette;
pub const palette = @import("palette.zig").palette;
pub const Theme = @import("palette.zig").Theme;

pub const Nanolight = struct {
    index: *Index,
    query: ui.TextBuffer = .{},
    res: results.Results = .{},
    sel: usize = 0,
    /// The query the rows were built for.
    built: u64 = 1,
    host: ?Host = null,
    /// Draws its own Liquid Glass (over a desktop nanoui painted, as the
    /// film does); otherwise the window's system glass is under it.
    own_glass: bool = false,
    /// Clear room round the panel in its window, for its shadow.
    margin: f32 = 0,
    /// The window fades in as it shows, the system's glass with it
    /// (panel_mac.zig): the panel has no entrance of its own (issue #9).
    window_fades: bool = false,
    /// The panel's tint, chosen in Settings (`nanoliter.theme`).
    theme: Theme = .system,
    /// Each showing gets a new one: the panel comes in again.
    shown: u32 = 0,
    copied_at: f64 = -10,
    kv: ?nanoui.kv.Store = null,
    spans: [results.max_rows][16]ui.Span = undefined,
    last_h: f32 = 0,
    /// Counts the lists shown.
    list_gen: u32 = 0,
    /// The rows of a long list in view.
    in_view: row_window.Window = .{},
    /// The query as it was shown: selected, so no completion after it yet.
    revealed: u64 = 0,
    /// The first-run welcome, drawn while it is active.
    onboard: ?*@import("onboard.zig").Onboard = null,
    /// Path completion rows shown in Root search (`/` and `~`).
    found: files.List = .{},
    /// Explicit File search state machine, entered only from Search Files.
    file_search: file_search.State = .{},
    /// Hash of the query text last observed inside File search.
    fs_built: u64 = 1,
    /// Last monotonic clock reading in milliseconds.
    now_ms: i64 = 0,
    /// Clear the input field on next `reveal()` after a copy action (calc/currency).
    clear_on_reveal: bool = false,
    /// Currency: last answer, cache, and whether a fetch is out / failed.
    fx: ?@import("currency.zig").Answer = null,
    fx_cache: @import("currency.zig").Cache = .{},
    fx_pending: bool = false,
    fx_failed: bool = false,
    /// Settings, drawn in the panel in place of the rows.
    settings_ui: settings_view.Settings = .{},
    /// "Restart?", asked in the panel in place of the rows (system_view.zig).
    confirm: system_view.Confirm = .{},
    /// Apple's speed test, started only when its result row is activated.
    speed_status: @import("network_quality.zig").Status = .idle,
    speed_metrics: ?@import("network_quality.zig").Metrics = null,
    speed_failure: @import("network_quality.zig").Failure = .start_failed,
    speed_copied_at: f64 = -10,
    speed_ignore_return: bool = false,
    /// The last answer taken, by Return or Tab, which the next calculation
    /// can go on from (carry.zig). In memory only: it outlives hiding the
    /// panel, not quitting, and is never written.
    last: ?carry.Last = null,
    /// What the query goes on from: `last` as it was when the query was
    /// typed, so taking an answer doesn't change the one on screen ("* 2" stays 3,072 × 2).
    base: ?carry.Last = null,
    base_for: u64 = 0,
    /// The answer Tab put in the field, as it was put.
    carried: u64 = 0,
    /// The caret was at the end of the query, nothing selected, last frame.
    at_end: bool = false,

    /// Called when the panel hides or loses focus: File search never survives a dismiss.
    pub fn dismiss(s: *Nanolight) void {
        s.dismissSpeedTest();
        s.file_search.dismiss();
        s.settings_ui.hide();
        s.confirm.id = null;
    }

    /// Called as it is shown: always lands in Root search; blank after a positive
    /// action, otherwise keeping the last query selected.
    pub fn reveal(s: *Nanolight) void {
        s.dismiss();
        if (s.clear_on_reveal) {
            s.query.clear();
            s.found.deinit();
            s.clear_on_reveal = false;
        }
        s.shown +%= 1;
        // Suggestions follow what was opened since, and the lift from use
        // has faded to now (one clock read, not one a key).
        s.index.ageNow();
        s.built = 1;
        s.revealed = std.hash.Wyhash.hash(0, s.query.text());
        s.query.want_selection = .{ 0, s.query.text().len };
        s.query.focus();
    }

    pub fn currentTimeMs(s: *const Nanolight, c: ?*const ui.Context) i64 {
        if (s.host) |h| if (h.now_ms) |f| return f(h.ctx);
        if (c) |ctx| return @intFromFloat(@round(ctx.time * 1000.0));
        return s.now_ms;
    }

    pub fn scheduleFileSearch(s: *Nanolight, immediate_ms: ?u32) void {
        const h = s.host orelse return;
        const sched = h.schedule orelse return;
        if (immediate_ms) |ms| {
            sched(h.ctx, ms);
            return;
        }
        const due = s.file_search.nextDeadlineMs() orelse return;
        const rem = due - s.now_ms;
        const delay: u32 = if (rem <= 0) 1 else @intCast(@min(rem, std.math.maxInt(u32)));
        sched(h.ctx, delay);
    }

    pub fn tickFileSearch(s: *Nanolight, now_ms: i64) bool {
        s.now_ms = now_ms;
        const changed = s.file_search.tick(now_ms);
        if (changed) s.scheduleFileSearch(null);
        return changed;
    }

    /// Enter File search from Root search's Search Files row, carrying over text.
    pub fn openFileSearch(s: *Nanolight) void {
        s.file_search.enter(s.query.text(), s.now_ms);
        s.fs_built = std.hash.Wyhash.hash(0, s.query.text());
        const len = s.query.text().len;
        s.query.want_selection = .{ len, len };
        s.query.focus();
        s.scheduleFileSearch(0);
        s.scheduleFileSearch(null);
    }

    /// Return from File search to Root search with the typed text intact.
    pub fn closeFileSearch(s: *Nanolight) void {
        s.file_search.leave();
        s.built = 1;
        s.rebuild();
        const len = s.query.text().len;
        s.query.want_selection = .{ len, len };
        s.query.focus();
    }

    /// Open the selected row in File search and hide the panel.
    pub fn openFileSearchRow(s: *Nanolight) void {
        const p = s.file_search.selectedPath() orelse return;
        var buf: [files.max_path]u8 = undefined;
        if (p.len > buf.len) return;
        @memcpy(buf[0..p.len], p);
        s.go(buf[0..p.len]);
    }

    /// The panel's height for what it shows.
    pub fn height(s: *const Nanolight) f32 {
        if (s.settings_ui.open) return settings_view.height;
        if (s.confirm.id != null) return system_view.height;
        if (s.speed_status != .idle) return @import("network_quality_view.zig").height;
        return rows_height;
    }

    /// The window's view: the panel, `margin` in from the window's edges.
    pub fn view(s: *Nanolight, c: *ui.Context) void {
        ui.key(c, c.print("panel-{d}", .{s.shown}));
        // On the Mac the window fades in instead (panel_mac.zig).
        const f = if (s.window_fades) motion.Frame{} else motions.enter(c, motions.panel_show, motions.panel_from);
        const root = ui.div(c).wFull().p(s.margin).motion(f);
        defer root.end();
        s.panel(c);
    }

    pub fn panel(s: *Nanolight, c: *ui.Context) void {
        const p = palette(c.theme.dark, s.theme);
        const shell = ui.div(c).column().w(width).rounded(s.theme.radius()).border(p.hair).clip();
        if (s.own_glass) {
            _ = shell.glass(.{ .tint = @import("palette.zig").tint(c.theme.dark, s.theme) })
                .shadows(&.{ .{ .color = .{ .a = 0.22 }, .blur = 4, .y = 1 }, .{ .color = .{ .a = 0.28 }, .blur = 40, .y = 18 } });
        } else {
            // The system's shadow is off (its outline drew a black ring
            // round the panel): this one is soft, and outside the panel
            // only, so the glass under it stays clear.
            _ = shell.bg(p.fill).shadows(&.{
                .{ .color = .{ .a = 0.16 }, .blur = 3, .y = 1, .knockout = true },
                .{ .color = .{ .a = 0.24 }, .blur = 28, .y = 12, .knockout = true },
            });
        }
        defer shell.end();
        if (s.onboard) |o| if (o.active) {
            const h = s.follow(o.height());
            const body = ui.div(c).column().wFull().h(h).clip();
            defer body.end();
            o.view(c, s, p);
            return;
        };
        if (s.settings_ui.open) return s.settings_ui.inPanel(c, s, p);
        if (s.confirm.id) |id| return system_view.panel(c, s, p, id);
        var dismissed_speed_test = false;
        if (s.speed_status != .idle) {
            @import("network_quality_view.zig").keys(s, c);
            if (s.speed_status == .idle) {
                // Escape belongs to the test: return to the same focused query,
                // without letting it clear the query or hide the launcher.
                dismissed_speed_test = true;
            } else {
                const h = s.follow(s.height());
                const body = ui.div(c).column().wFull().h(h).clip();
                defer body.end();
                return @import("network_quality_view.zig").panel(c, s, p);
            }
        }
        s.now_ms = s.currentTimeMs(c);
        if (s.file_search.open) {
            if (s.file_search.tick(s.now_ms)) s.scheduleFileSearch(null);
            return files_view.fileSearchInPanel(s, c, p);
        }
        s.drawRoot(c, p, !dismissed_speed_test);
    }

    pub fn drawRoot(s: *Nanolight, c: *ui.Context, p: Palette, handle_keys: bool) void {
        if (handle_keys) {
            s.keys(c);
            if (s.settings_ui.open) return s.settings_ui.inPanel(c, s, p);
            if (s.file_search.open) return files_view.fileSearchInPanel(s, c, p);
        }
        const submitted = s.header(c, p);
        s.rebuild();
        if (submitted) s.activate(c);
        const target_h = if (submitted and s.speed_status != .idle) rows_height else s.height();
        const h = s.follow(target_h);
        if (s.file_search.open) return files_view.fileSearchBody(s, c, p, h - header_h);
        {
            const body = ui.div(c).column().wFull().h(h - header_h).clip();
            defer body.end();
            if (s.res.n > 0) {
                ui.div(c).wFull().h(1).bg(p.hair).end();
                s.list(c, p);
            }
            ui.spacer(c);
            s.footer(c, p);
        }
    }

    /// The panel's height: `target`, at once, as the rows it fits are there
    /// at once (easing to it only made each key wait); a window follows it.
    pub fn follow(s: *Nanolight, target: f32) f32 {
        const h = @min(target, max_height);
        if (s.host) |host| if (host.resize) |f| if (@abs(h - s.last_h) > 0.25) {
            s.last_h = h;
            f(host.ctx, h);
        };
        return h;
    }

    /// Arrows, ^N/^P and Escape, before the field sees them.
    fn keys(s: *Nanolight, c: *ui.Context) void {
        const S = ui.Shortcut;
        // ⌘,: Settings, as on the Mac. The comma never reaches the field.
        if (c.shortcut(.{ .key = ',', .cmd = true })) return s.openSettings();
        // Tab takes the faint completion, as → does; on an answer, both put
        // its number in the field to type on from (no completion is drawn
        // there, so neither key meant anything on it before).
        const more = s.completion();
        if (!files_view.takeOnTab(s, c)) {
            if (s.answer()) |a| {
                if (c.shortcut(.{ .key = S.tab })) s.carryOn(a);
                if (s.rightAtEnd(c)) {
                    c.input.ops = &.{};
                    s.carryOn(a);
                }
            } else if (more.len > 0 and c.shortcut(.{ .key = S.tab })) s.take(more);
        }
        const n = s.res.n;
        if (c.shortcut(.{ .key = S.down }) or c.shortcut(.{ .key = 'n', .ctrl = true })) {
            if (n > 0) s.sel = (s.sel + 1) % n;
        }
        if (c.shortcut(.{ .key = S.up }) or c.shortcut(.{ .key = 'p', .ctrl = true })) {
            if (n > 0) s.sel = (s.sel + n - 1) % n;
        }
        // ⌘1…⌘9: the row of that number, at once.
        for (0..@min(n, 9)) |k| if (c.shortcut(.{ .key = @intCast('1' + k), .cmd = true })) {
            s.sel = k;
            s.activate(c);
        };
        if (c.shortcut(.{ .key = S.escape })) {
            if (s.query.text().len > 0) s.query.clear() else if (s.host) |h| h.hide(h.ctx);
        }
    }

    fn header(s: *Nanolight, c: *ui.Context, p: Palette) bool {
        const bar = ui.div(c).row().wFull().h(header_h).px(18).gap(12).itemsCenter();
        defer bar.end();
        // The theme's glyph, in its hue; System's grey lens otherwise.
        ui.icon(c, s.theme.glyph(), .{ .size = 19, .weight = .medium, .color = s.theme.hue(c.theme.dark) orelse p.sub, .frame = 22 });
        s.rebuild();
        const r = ui.textField(c, &s.query, .{
            .suggestion = s.completion(),
            .bare = true,
            .size = s.theme.fieldSize(),
            .width = .fill,
            .placeholder = "Search apps, do math…",
            .placeholder_color = p.sub.alpha(0.75),
            .color = p.text,
        });
        // As shown the query is all selected (`revealed`): → only collapses it.
        s.at_end = r.caret == s.query.text().len and std.hash.Wyhash.hash(0, s.query.text()) != s.revealed;
        return r.submitted;
    }

    /// The selected row's answer, as it would be carried on: the math row's,
    /// or a currency row's once its rate is in.
    fn answer(s: *const Nanolight) ?carry.Last {
        if (s.res.n == 0) return null;
        return switch (s.res.rows[@min(s.sel, s.res.n - 1)].kind) {
            .calc => s.res.value,
            .currency => if (s.fx) |a| .{ .value = a.value } else null,
            else => null,
        };
    }

    /// → alone this frame, the caret at the end with nothing selected, as
    /// the field takes a completion.
    fn rightAtEnd(s: *const Nanolight, c: *ui.Context) bool {
        const ops = c.input.ops;
        if (!s.at_end or ops.len != 1) return false;
        return switch (ops[0]) {
            .command => |cmd| cmd == .move_right,
            else => false,
        };
    }

    /// The answer's number in the field, as Return copies it, the caret
    /// after it: the next calculation starts from it. It is the last answer now.
    fn carryOn(s: *Nanolight, a: carry.Last) void {
        s.last = a;
        var buf: [64]u8 = undefined;
        const t = carry.plain(&buf, a);
        s.query.set(t);
        s.carried = std.hash.Wyhash.hash(0, t);
    }

    /// `q` goes on from the last answer, or is the answer Tab put there.
    pub fn continues(s: *const Nanolight, q: []const u8) bool {
        return std.hash.Wyhash.hash(0, q) == s.carried or carry.continues(q, s.base);
    }

    /// What the query is the start of, drawn faintly after the caret; →
    /// or Tab takes it. The top app's name when one is listed first ("saf"
    /// → "ari"). Return never takes it: Return is the selected row.
    fn completion(s: *const Nanolight) []const u8 {
        const q = s.query.text();
        if (q.len == 0 or s.res.n == 0 or std.hash.Wyhash.hash(0, q) == s.revealed) return "";
        const r = s.res.rows[0];
        if (r.kind != .app) return "";
        const name = s.index.apps.items[r.app].name;
        if (name.len <= q.len or !text.utf8StartsWithFold(name, q)) return "";
        return name[q.len..];
    }

    fn take(s: *Nanolight, more: []const u8) void {
        var buf: [256]u8 = undefined;
        const q = s.query.text();
        if (q.len + more.len > buf.len) return;
        @memcpy(buf[0..q.len], q);
        @memcpy(buf[q.len..][0..more.len], more);
        const len = q.len + more.len;
        s.query.set(buf[0..len]);
        s.query.want_selection = .{ len, len };
    }

    /// Rebuild changed queries, asking for currency rates when needed.
    pub fn rebuild(s: *Nanolight) void {
        const q = s.query.text();
        const h = std.hash.Wyhash.hash(0, q);
        if (h == s.built) return;
        s.built = h;
        // "Copied" was the last answer's: new words end it at once.
        s.copied_at = -10;
        s.clear_on_reveal = false;
        // New words go on from the newest answer taken; the same words
        // (shown again) from the one they did.
        if (h != s.base_for) {
            s.base = s.last;
            s.base_for = h;
        }
        if (h != s.carried) s.carried = 0;
        files_view.rebuild(s);
        const currency = @import("currency.zig");
        s.fx = null;
        s.fx_pending = false;
        s.fx_failed = false;
        if (currency.parse(q)) |fxq| {
            if (s.fx_cache.get(fxq)) |a| {
                s.fx = a;
            } else if (s.host) |host| {
                if (host.rates) |ask| {
                    s.fx_pending = true;
                    ask(host.ctx, fxq.amount, fxq.fromSlice(), fxq.toSlice());
                } else s.fx_failed = true;
            } else s.fx_failed = true;
        }
        s.fill();
        s.sel = 0;
    }

    pub fn fill(s: *Nanolight) void {
        s.list_gen +%= 1;
        var sug: [results.max_apps]u32 = undefined;
        // Only an empty query lists them (results.zig): not worked out per key.
        const ns = if (std.mem.trim(u8, s.query.text(), " ").len == 0) s.index.suggestions(&sug) else 0;
        s.res.base = s.base;
        s.res.build(s.query.text(), s.index, sug[0..ns], &s.found);
        if (s.res.n > 0 and s.res.rows[0].kind == .currency) {
            if (s.fx) |a| {
                s.res.answer = @import("currency.zig").format(&s.res.answer_buf, a.value, true);
                s.res.hex = @import("currency.zig").note(&s.res.hex_buf, a);
            } else if (s.fx_pending) {
                s.res.answer = "…";
                s.res.hex = "Fetching rates";
            } else {
                s.res.answer = "—";
                s.res.hex = "Rates unavailable";
            }
        }
    }

    pub const filesAnswered = files_view.filesAnswered;

    /// A rate for `amount from→to` landed: keep it and redraw if still typed.
    pub fn ratesAnswered(s: *Nanolight, amount: f64, from: []const u8, to: []const u8, a: @import("currency.zig").Answer) void {
        s.fx_cache.put(a);
        const q = @import("currency.zig").parse(s.query.text()) orelse return;
        if (q.amount != amount or !std.mem.eql(u8, q.fromSlice(), from) or !std.mem.eql(u8, q.toSlice(), to)) return;
        s.fx = a;
        s.fx_pending = false;
        s.fx_failed = false;
        s.fill();
    }

    /// The rate ask failed or was empty: keep an honest empty answer.
    pub fn ratesFailed(s: *Nanolight, amount: f64, from: []const u8, to: []const u8) void {
        const q = @import("currency.zig").parse(s.query.text()) orelse return;
        if (q.amount != amount or !std.mem.eql(u8, q.fromSlice(), from) or !std.mem.eql(u8, q.toSlice(), to)) return;
        s.fx = null;
        s.fx_pending = false;
        s.fx_failed = true;
        s.fill();
    }

    fn list(s: *Nanolight, c: *ui.Context, p: Palette) void {
        const box = ui.div(c).column().wFull().h(list_h).p(list_pad);
        defer box.end();
        const rows = s.res.slice();
        var heights: [results.max_rows]f32 = undefined;
        for (rows, 0..) |r, i| {
            const rh: f32 = if (r.kind == .calc or r.kind == .currency) calc_h else row_h;
            const head: f32 = if (s.res.section(i) != null) section_h else 0;
            heights[i] = rh + head;
        }
        const room = list_h - list_pad * 2;
        // Nothing scrolls here, so the wheel comes to the view.
        c.wants_wheel = true;
        s.in_view.update(heights[0..rows.len], s.sel, s.list_gen, room, c.input.scroll.y, c.input.precise);
        const first = s.in_view.first;
        const after = row_window.end(heights[0..rows.len], first, room);
        for (rows[first..after], first..) |r, i| {
            if (s.res.section(i)) |name| {
                const head = ui.div(c).row().wFull().h(section_h).px(12).pb(6).itemsEnd();
                defer head.end();
                ui.text(c, name, .{ .size = 11.5, .weight = .semibold, .color = p.sub.alpha(0.85) });
            }
            s.row(c, p, i, r);
        }
        // More than fits: where the rows in view are in the list.
        if (after - first < rows.len) {
            const per = room / @as(f32, @floatFromInt(rows.len));
            ui.div(c).absolute().offset(width - list_pad * 2 + 1, per * @as(f32, @floatFromInt(first))).w(3)
                .h(per * @as(f32, @floatFromInt(after - first))).roundedFull().bg(p.sub.alpha(0.35)).end();
        }
    }

    fn row(s: *Nanolight, c: *ui.Context, p: Palette, i: usize, r: Row) void {
        const big = r.kind == .calc or r.kind == .currency;
        const d = ui.div(c).row().wFull().h(if (big) calc_h else row_h).px(10).gap(12).itemsCenter().control();
        defer d.end();
        if (i == s.sel) _ = d.rounded(10).bg(p.sel).border(p.rim);
        if (d.clicked()) {
            s.sel = i;
            s.activate(c);
        }
        if (r.kind == .calc or r.kind == .currency) return s.calcCard(c, p);
        s.tile(c, p, r);
        switch (r.kind) {
            .calc, .currency => unreachable,
            .app => {
                const a = s.index.apps.items[r.app];
                ui.richText(c, a.name, s.highlight(i, r, p), .{ .size = 13.5, .weight = .medium, .color = p.text.alpha(0.82) });
                ui.text(c, a.folder, .{ .size = 12, .color = p.sub.alpha(0.8) });
            },
            .pane => {
                const pane = @import("settings_panes.zig").all[r.app];
                ui.richText(c, pane.name, s.highlight(i, r, p), .{ .size = 13.5, .weight = .medium, .color = p.text.alpha(0.82) });
                ui.text(c, "System Settings", .{ .size = 12, .color = p.sub.alpha(0.8) });
            },
            .system => {
                ui.richText(c, system.all[r.app].name, s.highlight(i, r, p), .{ .size = 13.5, .weight = .medium, .color = p.text.alpha(0.82) });
                ui.text(c, "System", .{ .size = 12, .color = p.sub.alpha(0.8) });
            },
            .speed_test => {
                ui.text(c, "Internet Speed Test", .{ .size = 13.5, .weight = .medium, .color = p.text });
                ui.text(c, "Download, upload & latency · uses internet data", .{ .size = 12, .color = p.sub.alpha(0.8) });
            },
            .file => files_view.row(s, c, p, i, r),
            .settings => {
                ui.text(c, "Nanoliter Settings", .{ .size = 13.5, .weight = .medium, .color = p.text });
                ui.text(c, "Shortcut, theme, preferences", .{ .size = 12, .color = p.sub.alpha(0.8) });
            },
            .search_files => {
                ui.text(c, "Search Files", .{ .size = 13.5, .weight = .medium, .color = p.text });
                ui.text(c, "Find files by name", .{ .size = 12, .color = p.sub.alpha(0.8) });
            },
        }
        ui.spacer(c);
        if (i == s.sel) {
            const act = switch (r.kind) {
                .speed_test => "Run Speed Test",
                .system => "Run",
                else => "Open",
            };
            ui.text(c, act, .{ .size = 12, .weight = .medium, .color = p.sub });
            font.kbd(c, "↩");
        } else if (i < 9) font.keysf(c, .{ .size = 12, .weight = .medium, .color = p.sub.alpha(0.5), .tabular = true }, "{s}{d}", .{ results.mod, i + 1 });
    }

    fn calcCard(s: *Nanolight, c: *ui.Context, p: Palette) void {
        const copied = motions.notice(c, s.copied_at, motions.copied_hold, motions.notice_fade);
        @import("calc_card.zig").draw(c, p, s.query.text(), &s.res, copied);
    }

    /// The row's picture: the app's icon, or a symbol on a quiet tile.
    fn tile(s: *Nanolight, c: *ui.Context, p: Palette, r: Row) void {
        // A pane: System Settings' own icon.
        const app = if (r.kind == .pane) s.index.find("System Settings") else if (r.kind == .app) r.app else null;
        if (app) |a| if (s.index.icon(a)) |png| {
            const box = ui.div(c).size(26, 26).center();
            defer box.end();
            _ = ui.image(c, .{ .key = s.index.apps.items[a].path, .bytes = png, .max_width = 26, .max_height = 26, .radius = 0, .scale = 1 });
            return;
        };
        if (r.kind == .file) return files_view.tile(s, c, p, r);
        const big = r.kind == .calc or r.kind == .currency;
        const side: f32 = if (big) 34 else 26;
        const box = ui.div(c).size(side, side).rounded(if (big) 9 else 7).bg(p.tile).center();
        defer box.end();
        if (r.kind == .system) return ui.icon(c, system.all[r.app].icon, .{ .size = 13, .weight = .medium, .color = p.text });
        ui.icon(c, switch (r.kind) {
            .calc => "plus.forwardslash.minus",
            .currency => "plus.forwardslash.minus",
            .speed_test => "speedometer",
            .settings => "gearshape",
            .search_files => "doc.text.magnifyingglass",
            else => "app.dashed",
        }, .{ .size = if (big) 16 else 13, .weight = .medium, .color = p.text });
    }

    /// The matched letters, full strength and heavier.
    pub fn highlightMatch(s: *Nanolight, i: usize, match: search.Match, p: Palette) []const ui.Span {
        const hits = match.matched();
        var n: usize = 0;
        var k: usize = 0;
        while (k < hits.len and n < s.spans[i].len) {
            var end = k + 1;
            while (end < hits.len and hits[end] == hits[end - 1] + 1) end += 1;
            s.spans[i][n] = .{ .start = hits[k], .end = @as(u32, hits[end - 1]) + 1, .color = p.text, .weight = .semibold };
            n += 1;
            k = end;
        }
        return s.spans[i][0..n];
    }

    pub fn highlight(s: *Nanolight, i: usize, r: Row, p: Palette) []const ui.Span {
        return s.highlightMatch(i, r.match, p);
    }

    fn footer(s: *Nanolight, c: *ui.Context, p: Palette) void {
        ui.div(c).wFull().h(1).bg(p.hair).end();
        const bar = ui.div(c).row().wFull().h(footer_h).px(16).gap(8).itemsCenter();
        defer bar.end();
        appIcon(c, 16);
        ui.textf(c, .{ .size = 12, .weight = .medium, .color = p.sub.alpha(0.8) }, "Nanoliter · {d} apps", .{s.index.apps.items.len});
        ui.spacer(c);
        {
            ui.key(c, "settings-gear");
            const g = ui.div(c).size(26, 26).rounded(7).center().control();
            defer g.end();
            _ = g.bg(motion.hoverBlend(c, "gear", g.hovered(), p.sel.alpha(0), p.sel));
            if (g.clicked()) s.openSettings();
            ui.icon(c, "gearshape", .{ .size = 13, .weight = .medium, .color = p.sub });
            ui.text(c, "Settings", .{ .size = 1, .color = p.sub.alpha(0) });
        }
        if (s.res.n == 0) return;
        ui.text(c, s.res.rows[@min(s.sel, s.res.n - 1)].kind.action(), .{ .size = 12, .weight = .medium, .color = p.text.alpha(0.85) });
        font.kbd(c, "↩");
        ui.div(c).w(1).h(14).bg(p.hair).end();
        if (s.answer() != null) {
            ui.text(c, "Use Answer", .{ .size = 12, .color = p.sub.alpha(0.8) });
            font.kbd(c, "⇥");
            ui.div(c).w(1).h(14).bg(p.hair).end();
        }
        ui.text(c, "Close", .{ .size = 12, .color = p.sub.alpha(0.8) });
        font.kbd(c, "esc");
    }

    /// Return on the selected row.
    pub fn activate(s: *Nanolight, c: *ui.Context) void {
        if (s.res.n == 0) return;
        const r = s.res.rows[@min(s.sel, s.res.n - 1)];
        switch (r.kind) {
            // The panel stays, the calculation on it, and the answer is
            // the last one: the next can go on from it (and reveal clears the bar).
            .calc, .currency => {
                const a = s.answer() orelse return;
                var buf: [64]u8 = undefined;
                c.clipboard.write(c.clipboard.ctx, carry.plain(&buf, a));
                s.last = a;
                s.copied_at = c.time;
                s.clear_on_reveal = true;
                return;
            },
            .app => {
                // Only an app's row teaches what its text meant.
                s.index.picked(r.app, s.query.text(), s.kv);
                s.go(s.index.apps.items[r.app].path);
            },
            .file => s.go(s.found.entries[r.file].path()),
            .settings => {
                s.query.clear();
                s.found.deinit();
                s.built = 1;
                s.clear_on_reveal = false;
                s.openSettings();
            },
            .pane => s.go(@import("settings_panes.zig").urls[r.app]),
            .system => system_view.activate(s, system.all[r.app].id),
            .speed_test => {
                s.speed_ignore_return = c.input.key == .enter or for (c.input.ops) |op| {
                    if (op == .command and op.command == .insert_newline) break true;
                } else false;
                c.animationFrame();
                s.startSpeedTest();
            },
            .search_files => s.openFileSearch(),
        }
    }

    pub fn openSettings(s: *Nanolight) void {
        s.dismissSpeedTest();
        s.settings_ui.show();
    }

    /// Start the selected speed-test row, leaving the query unchanged.
    pub fn startSpeedTest(s: *Nanolight) void {
        if (s.speed_status == .running) return;
        s.speed_metrics = null;
        s.speed_failure = .start_failed;
        s.speed_copied_at = -10;
        s.speed_status = .running;
        const host = s.host orelse {
            s.speedTestFailed(.unavailable);
            return;
        };
        const start = host.speed_test orelse {
            s.speedTestFailed(.unavailable);
            return;
        };
        start(host.ctx, true);
    }

    pub fn speedTestCompleted(s: *Nanolight, metrics: @import("network_quality.zig").Metrics) void {
        if (s.speed_status != .running) return;
        s.speed_metrics = metrics;
        s.speed_status = .complete;
    }

    pub fn speedTestFailed(s: *Nanolight, failure: @import("network_quality.zig").Failure) void {
        if (s.speed_status != .running) return;
        s.speed_metrics = null;
        s.speed_failure = failure;
        s.speed_status = .failed;
    }

    pub fn dismissSpeedTest(s: *Nanolight) void {
        if (s.speed_status == .idle) return;
        s.speed_status = .idle;
        s.speed_metrics = null;
        s.speed_copied_at = -10;
        s.speed_ignore_return = false;
        s.query.focus();
        if (s.host) |h| if (h.speed_test) |stop| stop(h.ctx, false);
    }

    fn go(s: *Nanolight, target: []const u8) void {
        const h = s.host orelse return;
        h.open(h.ctx, target);
        s.query.clear();
        s.found.deinit();
        s.file_search.dismiss();
        s.built = 1;
        s.clear_on_reveal = false;
        h.hide(h.ctx);
    }
};
