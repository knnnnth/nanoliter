//! The panel's window on the Mac: a popover the shadow's margin bigger than
//! the panel, never resized (a window resized as it searched shook:
//! AppKit's new frame and Metal's next drawable don't land together);
//! only the system's vibrancy under the panel follows its height. A menu
//! bar app: no Dock icon.
const std = @import("std");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
const view = @import("view.zig");

/// The system's glass under the panel, which the window's views keep.
var glass: ?objc.Object = null;
/// What moves with the next frame shown: the height the glass goes to.
var wanted: ?f32 = null;
/// Window waiting for its first fresh Metal drawable before fading in, so
/// the previous showing's cached frame is never seen at alpha > 0.
var fade_pending: ?*nanoui.Window = null;
/// True while the window is fading out before `orderOut:`.
var hiding: bool = false;
/// Monotonic show/hide counter so earlier fade timers never interfere with
/// a newer show or hide.
var show_gen: u64 = 0;
var fallback_gen: u64 = 0;
var hide_gen: u64 = 0;
/// One-shot observer for `NSApplicationDidFinishLaunchingNotification` so the
/// initial show waits until AppKit finishes launching and stays non-activating.
var launch_observer: ?objc.Object = null;
var launch_show: ?struct { ctx: *anyopaque, func: *const fn (*anyopaque) void } = null;

pub fn adjust(o: *nanoui.WindowOptions, is_hidden: bool, h: f32) void {
    o.width = if (is_hidden) view.width else view.width + 2 * view.shadow_margin;
    o.height = if (is_hidden) h else view.max_height + 2 * view.shadow_margin;
    o.title_bar = .popover;
}

pub fn setup(app: *nanoui.App, w: *nanoui.Window, s: *view.Nanolight, h: f32) void {
    // A menu bar app: no Dock icon, no menu bar of its own.
    _ = objc.msg(objc.BOOL, app.nsapp, "setActivationPolicy:", .{@as(objc.NSInteger, 1)});
    // Skip nanoui's `activateIgnoringOtherApps:` on launch: the panel is a
    // non-activating NSPanel, so keeping Nanoliter inactive leaves the
    // underlying app active and restores keyboard focus as soon as the panel
    // hides.
    app.quiet = true;
    // The panel's own shadow, not the system's: a shadowed window in dark
    // mode gets a hard black outline round its pixels.
    s.margin = view.shadow_margin;
    s.window_fades = true;
    // The NSPanel is already created as a non-activating popover; clear
    // `title_bar` afterward so nanoui delegates resign-key hiding to our
    // `keyChanged` callback, letting clicks outside fade out too.
    w.title_bar = .default;
    objc.msg(void, w.nswindow, "setHasShadow:", .{objc.NO});
    glass = backdrop(w, s.theme.radius(), h);
    watchAppearance(app, w);
    if (w.surface) |surface| {
        surface.after_frame = afterFrame;
        // Pinyin's candidates over the panel, not behind it (#39).
        _ = @import("ime_level.zig").answerWindowLevel(surface.nsview);
    }
}

/// Shows the panel once AppKit finishes launching: calling `makeKeyAndOrderFront:`
/// before `finishLaunching` activates the app even on a non-activating NSPanel,
/// leaving the previously focused app deactivated after the first dismiss.
pub fn showOnLaunch(app: *nanoui.App, ctx: *anyopaque, func: *const fn (*anyopaque) void) void {
    const pool = objc.Pool.push();
    defer pool.pop();
    launch_show = .{ .ctx = ctx, .func = func };
    const nc = objc.msg(objc.Object, objc.class("NSNotificationCenter"), "defaultCenter", .{});
    const Hook = struct {
        fn launched(_: *nanoui.App, _: objc.Object) void {
            _ = nanoui.App.onMain(null, struct {
                fn run(_: ?*anyopaque) callconv(.c) void {
                    if (launch_observer) |obs| {
                        launch_observer = null;
                        const center = objc.msg(objc.Object, objc.class("NSNotificationCenter"), "defaultCenter", .{});
                        objc.msg(void, center, "removeObserver:", .{obs});
                        objc.release(obs);
                    }
                    if (launch_show) |cb| {
                        launch_show = null;
                        cb.func(cb.ctx);
                    }
                }
            }.run);
        }
    };
    var blk = objc.Block(nanoui.App, &.{objc.Object}).init(app, Hook.launched);
    const obs = objc.msg(objc.Object, nc, "addObserverForName:object:queue:usingBlock:", .{
        objc.nsString("NSApplicationDidFinishLaunchingNotification"),
        app.nsapp,
        @as(?objc.Object, null),
        @as(*anyopaque, @ptrCast(&blk)),
    });
    launch_observer = objc.retain(obs);
}

/// The glass's corners to the theme's, as the panel's follow it.
pub fn corners(radius: f32) void {
    const g = glass orelse return;
    const layer = objc.msg(?objc.Object, g, "layer", .{}) orelse return;
    objc.msg(void, layer, "setCornerRadius:", .{@as(f64, radius)});
}

/// A fifth of the way down the main screen, centered.
pub fn place(w: *nanoui.Window) void {
    const screen = objc.msg(?objc.Object, objc.class("NSScreen"), "mainScreen", .{}) orelse return;
    const f = objc.msg(objc.CGRect, screen, "frame", .{});
    const screens = objc.msg(objc.Object, objc.class("NSScreen"), "screens", .{});
    const primary = objc.msg(objc.Object, screens, "objectAtIndex:", .{@as(objc.NSUInteger, 0)});
    const ph = objc.msg(objc.CGRect, primary, "frame", .{}).size.height;
    const top = ph - (f.origin.y + f.size.height);
    // The panel there; the window is the shadow's margin bigger.
    w.setPosition(f.origin.x + (f.size.width - view.width) / 2 - view.shadow_margin, top + f.size.height * 0.2 - view.shadow_margin);
    // Unseen as it orders in: it still holds the frame it hid with, until
    // the next one is drawn (issue #9). `shown` + `afterFrame` fade it in
    // only after the fresh drawable lands.
    hiding = false;
    fade_pending = null;
    show_gen +%= 1;
    objc.msg(void, w.nswindow, "setIgnoresMouseEvents:", .{objc.NO});
    setAlpha(w, 0, 0);
    objc.msg(void, w.nswindow, "setAlphaValue:", .{@as(f64, 0)});
}

/// Immediately cancel any pending fade-in or fade-out state.
pub fn hidden() void {
    hiding = false;
    fade_pending = null;
    show_gen +%= 1;
}

/// Whether the window is currently animating its fade-out.
pub fn isHiding() bool {
    return hiding;
}

/// Fade the panel out smoothly, letting clicks pass through at once, then order out.
pub fn hide(w: *nanoui.Window) void {
    if (!w.isVisible() or hiding) return;
    hiding = true;
    fade_pending = null;
    show_gen +%= 1;
    hide_gen = show_gen;
    if (w.surface) |s| s.is_visible = false;
    objc.msg(void, w.nswindow, "setIgnoresMouseEvents:", .{objc.YES});
    setAlpha(w, 0, fade_s);
    nanoui.App.after(@intFromFloat(fade_s * 1000 + 15), w, struct {
        fn f(ctx: ?*anyopaque) callconv(.c) void {
            if (hide_gen != show_gen) return;
            const win: *nanoui.Window = @ptrCast(@alignCast(ctx.?));
            hiding = false;
            objc.msg(void, win.nswindow, "setIgnoresMouseEvents:", .{objc.NO});
            win.hide();
        }
    }.f);
}

/// The glass to the panel's height, in the frame that shows it: a key's
/// frame only builds the panel, and its pixels come with the display's next
/// refresh. Moved sooner, the glass stood a frame or two without the panel,
/// or the panel's rows hung off the glass.
pub fn resize(_: *nanoui.Window, h: f32) void {
    wanted = h;
}

const Step = enum { wait, ask, move };

/// What a built frame does about a height still wanted: a frame with a
/// drawable is shown now, so everything moves with it; a visible one
/// without asks for one; a hidden window waits, drawing nothing, to show.
fn stepFor(has_drawable: bool, visible: bool) Step {
    if (has_drawable) return .move;
    return if (visible) .ask else .wait;
}

/// True when native views moved or a fresh show started fading in: nanoui
/// then presents this frame in the same transaction so the new Metal drawable
/// is committed before alpha rises above 0.
fn afterFrame(_: ?*anyopaque, s: *nanoui.Surface) bool {
    var sync_present = false;
    const step = stepFor(s.renderer.given_drawable != null, s.visible());
    if (wanted != null) {
        switch (step) {
            .wait => {},
            .ask => s.requestFrame(),
            .move => {
                // The glass's own layers would otherwise ease to their new size.
                objc.msg(void, objc.class("CATransaction"), "setDisableActions:", .{objc.YES});
                if (wanted) |h| {
                    if (glass) |g| objc.msg(void, g, "setFrame:", .{glassFrame(h)});
                }
                wanted = null;
                sync_present = true;
            },
        }
    }
    if (fade_pending) |w| {
        switch (step) {
            .wait => {},
            .ask => s.requestFrame(),
            .move => {
                fade_pending = null;
                fadeIn(w);
                sync_present = true;
            },
        }
    }
    return sync_present;
}

/// Not while hidden: a showing draws everything anyway.
fn requestFrame(w: *nanoui.Window) void {
    if (w.isVisible()) if (w.surface) |surface| surface.requestFrame();
}

/// The window the system's light or dark mode redraws.
var themed_window: ?*nanoui.Window = null;

/// The view picks the window's theme (main.zig's `windowView`, for the
/// font), so nanoui sets the window's appearance to it and AppKit stops
/// telling the window of the system's: the app's appearance (KVO) says
/// when the system's changes. A shown panel redraws; a hidden one waits,
/// drawing nothing, and is drawn as it is now when it shows.
fn watchAppearance(app: *nanoui.App, w: *nanoui.Window) void {
    themed_window = w;
    const pool = objc.Pool.push();
    defer pool.pop();
    const cls = objc.defineClass(.{
        .name = "NanoliterAppearanceWatch",
        .methods = &.{.{ .name = "observeValueForKeyPath:ofObject:change:context:", .imp = &appearanceChanged, .types = "v@:@@@^v" }},
    });
    const watcher = objc.msg(objc.Object, cls, "new", .{});
    objc.msg(void, app.nsapp, "addObserver:forKeyPath:options:context:", .{ watcher, objc.nsString("effectiveAppearance"), @as(objc.NSUInteger, 0), @as(?*anyopaque, null) });
}

fn appearanceChanged(_: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, _: ?objc.Object, _: ?*anyopaque) callconv(.c) void {
    if (themed_window) |w| requestFrame(w);
}

/// Whether the panel has the keys.
pub fn focused(w: *nanoui.Window) bool {
    return w.isFocused();
}

/// After `show`: arm the fade-in to begin in `afterFrame` once the first fresh
/// Metal drawable is ready, so the cached frame from the previous session is
/// never visible for even a single frame.
pub fn shown(w: *nanoui.Window) void {
    fade_pending = w;
    fallback_gen = show_gen;
    // Whole once the fade is over (or if no drawable arrived): a launcher
    // left see-through would be worse than one that didn't fade.
    nanoui.App.after(@intFromFloat(fade_s * 1000 + 60), w, struct {
        fn f(ctx: ?*anyopaque) callconv(.c) void {
            if (fallback_gen != show_gen) return;
            const win: *nanoui.Window = @ptrCast(@alignCast(ctx.?));
            fade_pending = null;
            if (win.isVisible()) objc.msg(void, win.nswindow, "setAlphaValue:", .{@as(f64, 1)});
        }
    }.f);
}

fn fadeIn(w: *nanoui.Window) void {
    setAlpha(w, 1, fade_s);
}

fn setAlpha(w: *nanoui.Window, alpha: f64, duration: f64) void {
    const pool = objc.Pool.push();
    defer pool.pop();
    const cls = objc.class("NSAnimationContext");
    objc.msg(void, cls, "beginGrouping", .{});
    objc.msg(void, objc.msg(objc.Object, cls, "currentContext", .{}), "setDuration:", .{duration});
    objc.msg(void, objc.msg(objc.Object, w.nswindow, "animator", .{}), "setAlphaValue:", .{alpha});
    objc.msg(void, cls, "endGrouping", .{});
}

const fade_s: f64 = 0.02;

/// Puts the system's vibrancy under the panel (NSVisualEffectView, as
/// launchers use), `height` tall, the shadow's margin in. Not
/// NSGlassEffectView: on macOS 27 it draws an opaque 1-pixel black line
/// just outside its sides, which read as black edges round the panel.
fn backdrop(w: *nanoui.Window, radius: f64, height: f32) ?objc.Object {
    const surface = w.surface orelse return null;
    const pool = objc.Pool.push();
    defer pool.pop();
    const b = objc.msg(objc.CGRect, surface.nsview, "bounds", .{});
    const v = objc.msg(objc.Object, objc.alloc("NSVisualEffectView"), "initWithFrame:", .{b});
    // Popover: light or dark with the system, as the panel's colors are.
    objc.msg(void, v, "setMaterial:", .{@as(objc.NSInteger, 6)});
    objc.msg(void, v, "setBlendingMode:", .{@as(objc.NSInteger, 0)}); // behind the window
    objc.msg(void, v, "setState:", .{@as(objc.NSInteger, 1)}); // always active
    // Rounded as the panel is.
    objc.msg(void, v, "setWantsLayer:", .{objc.YES});
    if (objc.msg(?objc.Object, v, "layer", .{})) |layer| {
        objc.msg(void, layer, "setCornerRadius:", .{radius});
        objc.msg(void, layer, "setMasksToBounds:", .{objc.YES});
    }
    surface.attachBackdrop(v);
    objc.release(v);
    // In a flipped host view, from the top; the window never resizes.
    objc.msg(void, v, "setAutoresizingMask:", .{@as(objc.NSUInteger, 0)});
    objc.msg(void, v, "setFrame:", .{glassFrame(height)});
    return v;
}

/// Where the glass goes: under the panel, the shadow's margin in.
fn glassFrame(h: f32) objc.CGRect {
    const m = view.shadow_margin;
    return .{ .origin = .{ .x = m, .y = m }, .size = .{ .width = view.width, .height = h } };
}

test "the glass moves only with a frame that is being shown" {
    try std.testing.expectEqual(Step.move, stepFor(true, true));
    try std.testing.expectEqual(Step.ask, stepFor(false, true));
    // Hidden, nothing asks for frames: an idle Nanolight stays idle.
    try std.testing.expectEqual(Step.wait, stepFor(false, false));
}
