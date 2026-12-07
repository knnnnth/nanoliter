//! Nanoliter: a local launcher for the Mac that opens over everything on
//! ⌘Space, or the key picked in its welcome (onboard.zig), or from its
//! menu bar icon; finds apps as you type (initials too: "ss" is System
//! Settings), answers math and currency conversions, and opens files.
//! Its panel is the system's vibrancy (NSVisualEffectView, as launchers use),
//! nanoui drawing on it. It lives in the menu bar: no Dock icon, nothing
//! drawn while idle.
//! `zig build run`, or `zig build app` and copy zig-out/Nanoliter.app to /Applications.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const mac = builtin.os.tag == .macos;
const apps = @import("apps.zig");
const Index = apps.Index;
const view = @import("view.zig");
const Nanolight = view.Nanolight;
const hotkey = @import("hotkey.zig");
const shortcut = @import("shortcut.zig");
const Onboard = @import("onboard.zig").Onboard;
/// The panel's window and clicks through it: the Mac's own,
/// or Windows' and Linux's (panel_pc.zig, pc_stubs.zig).
const panel = if (mac) @import("panel_mac.zig") else @import("panel_pc.zig");
const single = @import("single.zig");
const ClickThrough = if (mac) @import("clickthrough.zig").ClickThrough else @import("pc_stubs.zig").ClickThrough;
const Recorder = if (mac) @import("recorder.zig").Recorder else @import("pc_stubs.zig").Recorder;
const font = @import("font.zig");
/// "0": no menu bar icon (issue #8).
const menu_bar_key = "nanoliter.menu_bar";

pub fn applyChoice(ctx: *anyopaque, choice: shortcut.Choice) void {
    Live.apply(ctx, choice);
}

pub fn recordKey(ctx: *anyopaque, on: bool) void {
    Live.record(ctx, on);
}

pub fn loginItem(ctx: *anyopaque, set: ?bool) bool {
    return Live.login(ctx, set);
}

/// The app around the panel: its window, shown and hidden (panel_mac.zig,
/// panel_pc.zig), its key, and its menu.
pub const Live = struct {
    app: *nanoui.App,
    s: *Nanolight,
    o: *Onboard,
    kv: nanoui.kv.Store,
    choice: shortcut.Choice = .cmd_space,
    window: ?*nanoui.Window = null,
    /// Clicks outside the panel go to what is under it (clickthrough.zig).
    through: ClickThrough = .{},
    /// A key of one's own, being recorded in Settings (recorder.zig).
    recorder: Recorder = .{},
    files: @import("files_live.zig").State = .{},
    /// macOS's explicit, cancellable networkQuality run.
    network: if (mac) @import("network_quality_live.zig").Runner else void = if (mac) .{} else {},
    tray: ?*nanoui.Tray = null,
    env: ?*const std.process.Environ.Map = null,

    fn host(l: *Live) view.Host {
        const bind = @import("settings_bind.zig");
        bind.box.ctx = l;
        return .{
            .ctx = l,
            .open = open,
            .hide = hide,
            .resize = resize,
            .rates = askRates,
            .files = if (mac) @import("files_live.zig").askFiles else null,
            .settings = &bind.box,
            .system = systemCommand,
            .speed_test = if (mac) speedTest else null,
            .now_ms = nowMs,
            .schedule = schedule,
        };
    }

    fn speedTest(ctx: *anyopaque, start: bool) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (comptime mac) {
            if (start) l.network.start(l) else l.network.stop();
        }
    }

    /// A system command's row (system_actions.zig does it).
    fn systemCommand(ctx: *anyopaque, id: @import("system_commands.zig").Id) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        @import("system_actions.zig").run(l.app.io, id);
    }

    fn nowMs(ctx: *anyopaque) i64 {
        const l: *Live = @ptrCast(@alignCast(ctx));
        return std.Io.Clock.awake.now(l.app.io).toMilliseconds();
    }

    fn schedule(ctx: *anyopaque, delay_ms: u32) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (delay_ms == 0) {
            nanoui.App.after(0, l, struct {
                fn f(c: ?*anyopaque) callconv(.c) void {
                    const live: *Live = @ptrCast(@alignCast(c.?));
                    if (live.window) |w| w.redraw();
                }
            }.f);
            return;
        }
        nanoui.App.after(delay_ms, l, struct {
            fn f(c: ?*anyopaque) callconv(.c) void {
                const live: *Live = @ptrCast(@alignCast(c.?));
                if (live.s.tickFileSearch(nowMs(live))) {
                    if (live.window) |w| w.redraw();
                }
            }
        }.f);
    }

    fn open(ctx: *anyopaque, target: []const u8) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (apps.isUrl(target)) {
            _ = nanoui.shell.openUrl(target);
        } else if (single.isSelf(target)) {
            // Nanoliter is already open: the panel comes back, empty,
            // rather than macOS starting a second copy.
            l.s.query.clear();
            nanoui.App.after(60, l, struct {
                fn f(c: ?*anyopaque) callconv(.c) void {
                    toggle(c.?);
                }
            }.f);
        } else {
            _ = apps.launch(l.app.io, target);
        }
    }

    /// Currency is asked once typing pauses.
    fn askRates(ctx: *anyopaque, amount: f64, from: []const u8, to: []const u8) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (from.len != 3 or to.len != 3) return;
        const job = l.app.gpa.create(AskRates) catch return l.s.ratesFailed(amount, from, to);
        job.* = .{ .live = l, .amount = amount };
        @memcpy(job.from[0..3], from[0..3]);
        @memcpy(job.to[0..3], to[0..3]);
        nanoui.App.after(@import("currency.zig").pause_ms, job, struct {
            fn f(c: ?*anyopaque) callconv(.c) void {
                const pending: *AskRates = @ptrCast(@alignCast(c.?));
                pending.send();
            }
        }.f);
    }

    /// Whether the menu bar icon shows; `set` shows or hides it. Hidden,
    /// Nanolight is its key alone: Settings stays in the panel (⌘,), and
    /// opening the app again shows the panel. The status item stays, only
    /// unseen (nanoui's App keeps its trays until it quits).
    pub fn menuBar(l: *Live, set: ?bool) bool {
        if (comptime !mac) return false;
        const objc = nanoui.objc;
        const t = l.tray orelse return false;
        if (set) |on| {
            l.kv.set(menu_bar_key, if (on) "1" else "0") catch {};
            objc.msg(void, t.item, "setVisible:", .{if (on) objc.YES else objc.NO});
        }
        return objc.msg(objc.BOOL, t.item, "isVisible", .{});
    }

    /// The menu bar icon's menu.
    fn menu(l: *Live) void {
        // No tray icon in nanoui on Windows and Linux yet: Settings has it all.
        if (comptime !mac) return;
        const t = l.tray orelse return;
        t.setMenu("Nanoliter", &.{
            .{ .label = "Settings…", .accelerator = "Cmd+,", .click = .of(l, Live.menuSettings) },
            .{ .label = "Open Nanoliter", .click = .of(l, Live.menuShow) },
            .{ .label = "Welcome…", .click = .of(l, Live.welcome) },
            .separator,
            .{ .label = "Quit Nanoliter", .role = .quit },
        }) catch {};
    }

    /// The panel became, or stopped being, the key window (it hides as it
    /// stops).
    fn keyChanged(ctx: *anyopaque, w: *nanoui.Window) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (w.isFocused()) return;
        l.s.dismiss();
        if (l.recorder.active()) record(l, false);
        l.through.stop();
        if (w.isVisible()) panel.hide(w) else panel.hidden();
        l.scheduleRecheck();
    }

    fn hide(ctx: *anyopaque) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        l.s.dismiss();
        l.through.stop();
        if (l.window) |w| panel.hide(w) else panel.hidden();
        l.scheduleRecheck();
    }

    /// Every few minutes a full look at the apps once the panel is away, for
    /// what folder timestamps can't tell (localized name or bundle rename).
    fn scheduleRecheck(l: *Live) void {
        if (!l.app.flags.hidden and l.s.index.due(l.app.io)) nanoui.App.after(1000, l, recheck);
    }

    fn recheck(ctx: ?*anyopaque) callconv(.c) void {
        const l: *Live = @ptrCast(@alignCast(ctx.?));
        if (l.window) |w| if (w.isVisible()) return;
        l.rescanApps(null);
    }

    /// The window (or the Mac's glass under the panel) to its height.
    fn resize(ctx: *anyopaque, h: f32) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        // The panel grew or shrank under a still pointer.
        l.through.update();
        if (l.window) |w| panel.resize(w, h);
    }

    /// As the panel opens: only rescan when a watched folder/file changed.
    fn refreshApps(l: *Live) void {
        if (!l.s.index.stale(l.app.io)) return;
        l.rescanApps(l.s.index);
    }

    fn rescanApps(l: *Live, prior: ?*const Index) void {
        const env = l.env orelse return;
        var fresh: Index = .init(l.app.gpa);
        apps.collect(&fresh, l.app.io, env, prior);
        fresh.sort();
        fresh.load(l.kv);
        if (l.s.index.same(&fresh)) {
            l.s.index.took(&fresh);
            fresh.deinit();
            return;
        }
        fresh.keepIcons(l.s.index);
        l.s.index.deinit();
        l.s.index.* = fresh;
        l.s.built = 1;
        l.s.rebuild();
    }

    fn toggle(ctx: *anyopaque) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        const w = l.window orelse return;
        const showing = w.isVisible() and panel.focused(w) and !panel.isHiding();
        l.o.pressed(showing);
        if (showing) {
            l.s.dismiss();
            l.through.stop();
            panel.hide(w);
            l.scheduleRecheck();
            return;
        }
        // Freed a key in System Settings, quit a launcher: look again.
        if (l.o.active) l.o.refresh();
        panel.place(w);
        l.refreshApps();
        l.s.reveal();
        l.s.rebuild();
        w.show();
        panel.shown(w);
        l.through.start();
        w.redraw();
    }

    fn showInitial(ctx: *anyopaque) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        const w = l.window orelse return;
        if (!w.isVisible()) toggle(l);
    }

    fn hooks(l: *Live) @import("onboard.zig").Hooks {
        return .{ .ctx = l, .apply = apply, .fix = fix, .login = login, .done = done };
    }

    fn useKey(l: *Live, choice: shortcut.Choice) void {
        l.choice = choice;
        hotkey.register(choice, .{ .ctx = l, .func = toggle }) catch |e|
            std.log.warn("nanoliter: {f} can't be registered ({s}); open it from the menu bar", .{ choice, @errorName(e) });
    }

    /// Settings records a key: until it has one, keys pressed go to it,
    /// and the current key is let go (pressed, it is recorded too).
    pub fn record(ctx: *anyopaque, on: bool) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (on) {
            hotkey.unregister();
            l.recorder.start(.{ .ctx = l, .func = recorded });
            return;
        }
        l.recorder.stop();
        l.s.settings_ui.recording = false;
        l.useKey(l.choice);
    }

    fn recorded(ctx: *anyopaque, r: shortcut.Recorded) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        l.s.settings_ui.took(l.s, r);
        if (l.window) |w| w.redraw();
    }

    pub fn apply(ctx: *anyopaque, choice: shortcut.Choice) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        shortcut.save(l.kv, choice);
        l.useKey(choice);
    }

    fn fix(ctx: *anyopaque, clash: shortcut.Clash) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (clash.system != null) {
            _ = nanoui.shell.openUrl("x-apple.systempreferences:com.apple.Keyboard-Settings.extension");
        } else for (clash.launchers) |name| shortcut.quit(name);
        // A launcher takes a moment to quit: then the panel looks again.
        nanoui.App.after(900, l, struct {
            fn f(c: ?*anyopaque) callconv(.c) void {
                const live: *Live = @ptrCast(@alignCast(c.?));
                live.o.refresh();
                if (live.window) |w| w.redraw();
            }
        }.f);
    }

    /// Open at login (login.zig).
    pub fn login(_: *anyopaque, set: ?bool) bool {
        return @import("login.zig").login(set);
    }

    /// `nanolight --toggle`, or a newer copy starting (single.zig).
    fn command(ctx: *anyopaque, cmd: single.Command) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        switch (cmd) {
            .toggle => toggle(l),
            .quit => l.app.quit(),
        }
    }

    fn done(ctx: *anyopaque) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        shortcut.setOnboarded(l.kv);
    }

    fn welcome(l: *Live, item: *nanoui.menu.Item) void {
        l.o.start(l.choice);
        panel.hidden();
        if (l.window) |w| if (w.isVisible()) w.hide();
        l.menuShow(item);
    }

    /// The menu opens the panel straight into Settings.
    fn menuSettings(l: *Live, _: *nanoui.menu.Item) void {
        nanoui.App.after(50, l, struct {
            fn f(ctx: ?*anyopaque) callconv(.c) void {
                const live: *Live = @ptrCast(@alignCast(ctx.?));
                const w = live.window orelse return;
                if (!(w.isVisible() and w.isFocused() and !panel.isHiding())) toggle(live);
                live.o.active = false;
                live.s.openSettings();
                w.redraw();
            }
        }.f);
    }

    fn menuShow(l: *Live, _: *nanoui.menu.Item) void {
        // The menu closes first; then the panel takes the keys.
        nanoui.App.after(50, l, struct {
            fn f(ctx: ?*anyopaque) callconv(.c) void {
                toggle(ctx.?);
            }
        }.f);
    }
};

/// A currency conversion on its way: amount and the two codes.
const AskRates = struct {
    live: *Live,
    amount: f64,
    from: [3]u8 = undefined,
    to: [3]u8 = undefined,

    fn send(a: *AskRates) void {
        const l = a.live;
        const currency = @import("currency.zig");
        const q = currency.parse(l.s.query.text()) orelse {
            l.app.gpa.destroy(a);
            return;
        };
        if (q.amount != a.amount or !std.mem.eql(u8, q.fromSlice(), a.from[0..3]) or !std.mem.eql(u8, q.toSlice(), a.to[0..3])) {
            l.app.gpa.destroy(a);
            return;
        }
        var buf: [256]u8 = undefined;
        const u = currency.url(&buf, a.amount, a.from[0..3], a.to[0..3]);
        if (u.len == 0) {
            l.app.gpa.destroy(a);
            return l.s.ratesFailed(a.amount, a.from[0..3], a.to[0..3]);
        }
        nanoui.http.fetch(l.app.gpa, .{
            .url = u,
            .headers = &.{.{ .name = "Accept", .value = "application/json" }},
            .timeout = 6,
        }, a, AskRates.done);
    }

    fn done(a: *AskRates, r: nanoui.http.Response) void {
        const l = a.live;
        defer l.app.gpa.destroy(a);
        defer if (l.window) |w| w.redraw();
        const currency = @import("currency.zig");
        var ans: currency.Answer = .{};
        if (r.status != 200 or !currency.decode(r.body, .{ .amount = a.amount, .from = a.from, .to = a.to }, &ans)) {
            return l.s.ratesFailed(a.amount, a.from[0..3], a.to[0..3]);
        }
        l.s.ratesAnswered(a.amount, a.from[0..3], a.to[0..3], ans);
    }
};

const version = @import("build_options").version;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

/// The window's view: the panel, in Nanosans and light or dark as the
/// system is now (nanoui's own pick of the system's theme has no font).
/// A window that names its theme (Linux's theme.json) keeps it.
fn windowView(s: *Nanolight, c: *nanoui.ui.Context) void {
    c.theme_chosen = font.system();
    s.view(c);
}

pub fn main(init: std.process.Init) !void {
    // `nanoliter --toggle`: the running copy's panel (Wayland's shortcut);
    // `--version`: print the version and exit.
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    for (try init.minimal.args.toSlice(arena.allocator())) |arg| {
        if (std.mem.eql(u8, arg, "--version")) {
            var out: [64]u8 = undefined;
            var w = std.Io.File.stdout().writer(init.io, &out);
            try w.interface.print("nanoliter {s}\n", .{version});
            return w.interface.flush();
        }
        if (std.mem.eql(u8, arg, "--toggle")) {
            if (single.send(.toggle)) return;
            break;
        }
    }
    // Linux: GTK 3, where a window can be put somewhere (GTK 4 lets only
    // the compositor place one), unless the user asked for another.
    if (builtin.os.tag == .linux and std.c.getenv("NANOUI_GTK") == null) _ = setenv("NANOUI_GTK", "3", 0);
    const app = try nanoui.App.create(init, .{ .name = "Nanoliter", .quit_on_last_window_closed = false });
    defer app.destroy();
    var index: Index = .init(init.gpa);
    defer index.deinit();
    apps.scanSystem(&index, init.io, init.environ_map);
    const kv = nanoui.kv.standard();
    index.load(kv);
    var o: Onboard = .{};
    var s: Nanolight = .{ .index = &index, .kv = kv, .onboard = &o, .file_search = .init(init.gpa, null) };
    defer s.query.deinit();
    defer s.found.deinit();
    var live: Live = .{
        .app = app,
        .s = &s,
        .o = &o,
        .kv = kv,
        .choice = shortcut.load(kv, init.gpa),
        .env = init.environ_map,
    };
    s.host = live.host();
    defer if (mac) live.network.deinit();
    @import("files_live.zig").initFileSearch(&live);
    defer @import("files_live.zig").deinitFileSearch(&live);
    @import("settings_bind.zig").load(&s, kv, init.gpa);
    @import("system_commands.zig").load(kv, init.gpa);
    s.reveal();
    // The rows first, so a snapshot is as tall as the panel.
    s.rebuild();
    var options: nanoui.WindowOptions = .{
        .title = "Nanoliter",
        .resizable = false,
        .visible = false,
        .on_key = .{ .ctx = &live, .func = Live.keyChanged },
        .content = .{ .view = .init(&s, windowView) },
    };
    panel.adjust(&options, app.flags.hidden, s.height());
    font.register();
    live.window = try app.newWindow(options);
    if (app.flags.hidden) return app.run();
    // The newest launch is the one that stays; it hears `--toggle` (single.zig).
    if (single.claim(.{ .ctx = &live, .func = Live.command }) > 0) std.log.info("nanoliter: asked an older copy to quit", .{});
    panel.setup(app, live.window.?, &s, if (o.active) o.height() else s.height());
    live.useKey(live.choice);
    live.through = .{ .window = live.window, .height = &s.last_h };
    o.hooks = live.hooks();
    // The first run: the welcome, in the panel.
    if (!shortcut.onboarded(kv)) o.start(live.choice);
    if (mac) live.tray = try app.newTray(.{ .symbol = s.theme.glyph(), .tooltip = "Nanoliter" });
    // The menu bar icon, unless Settings took it away.
    if (kv.get(init.gpa, menu_bar_key) catch null) |v| {
        defer init.gpa.free(v);
        if (std.mem.eql(u8, v, "0")) _ = live.menuBar(false);
    }
    live.menu();
    panel.showOnLaunch(app, &live, Live.showInitial);
    try app.run();
}
