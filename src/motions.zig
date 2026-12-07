//! Nanoliter's motion, by name: which of nanoui's catalog tokens
//! (`ui.motion.catalog`) each interaction uses, so the design is retuned
//! here and not hunted for through the views.
//!
//! Typing never moves anything. The rows, the selection, the section
//! heads and the panel's height land with the key that changed them
//! (view.zig; tests_panel.zig and tests_prefs.zig hold them to it), and so
//! do Settings opening and closing (⌘, and esc are keys in the field).
//! Motion is for what arrives otherwise: the panel showing, a notice,
//! a switch flipped, the welcome's steps.
//! With the system's Reduce Motion every one of them lands at once.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const motion = ui.motion;
const catalog = motion.catalog;
pub const Spec = catalog.MotionSpec;

/// The panel showing. Off the Mac its content drops in and fades; on the
/// Mac the window fades (panel_mac.zig).
pub const panel_show = catalog.menu_in;
pub const panel_from: motion.Target = .{ .opacity = 0, .y = -6, .scale = 0.985 };
/// The panel going, in the film's stage.
pub const panel_hide = catalog.menu_out;
pub const panel_to: motion.Target = .{ .opacity = 0, .scale = 0.985 };

/// An in-panel sub-screen (confirmation, speed test), coming in in place of the rows.
pub const command_in = catalog.tab_slide;
pub const command_from: motion.Target = .{ .opacity = 0, .x = 12 };

/// The math card's "Copied" notice: in, held, out, then what it stood in for back.
pub const notice_fade = catalog.fade_quick;
pub const copied_hold: f64 = 1.4;
pub const note_hold: f64 = 2.5;

/// Settings: a switch's knob and track, the theme's ring.
pub const toggle = catalog.hover_fade;
pub const swatch = catalog.hover_fade;
/// The pointer over a control: `motion.hoverBlend` (the gear, the
/// welcome's rows), whose pace nanoui fixes at catalog.hover_fade; named
/// here for the record, not read.
pub const hover = catalog.hover_fade;

/// The welcome: a step comes in from the right, its dot widens.
pub const step_in = catalog.tab_slide;
pub const step_from: motion.Target = .{ .opacity = 0, .x = 14 };
pub const dots = catalog.tab_slide;
/// A tick done pops in; both shown a moment before the last step.
pub const tick_pop = catalog.dialog_in;
pub const tick_from: motion.Target = .{ .opacity = 0.4, .scale = 0.85 };
pub const tick_hold: f64 = 0.75;
/// The key caps pressed for real: a spring, as a key is.
pub const cap_press: motion.Spring = .{ .stiffness = 600, .damping = 40 };

/// The film's own pieces (captions, its intro and outro): snappy, a touch
/// under critical damping.
pub const film_spring: motion.Spring = .{ .stiffness = 320, .damping = 32 };

/// Reduce Motion, by either of nanoui's flags.
pub fn reduced(c: *const ui.Context) bool {
    return c.reduced_motion or c.reduce_motion;
}

/// The next box (keyed first) entering from `from` to rest by `spec`.
pub fn enter(c: *ui.Context, spec: Spec, from: motion.Target) motion.Frame {
    return motion.frame(c, spec.animate(from, .{}));
}

/// For `motion.present`: in from nothing by `spec`, and, when `out`,
/// back to nothing as it goes (else gone at once).
pub fn fade(spec: Spec, out: bool) motion.Motion {
    var m = spec.animate(.{ .opacity = 0 }, .{});
    if (out) m.exit = .{ .opacity = 0 };
    return m;
}

/// `on` as 0 or 1, easing between by `spec`, keyed `key` under the box open.
pub fn amount(c: *ui.Context, key: []const u8, on: bool, spec: Spec) f32 {
    return motion.number(c, key, if (on) 1 else 0, spec.transition());
}

/// What a notice shows this frame: it (`on`) or what it stood in for, and
/// how strongly.
pub const Notice = struct { on: bool = false, opacity: f32 = 1 };

/// A notice shown `hold` seconds from `at`, fading in and out by `spec`,
/// then what it stood in for fading back. Frames are drawn while it fades;
/// while it is held, one wake is set for when it starts to go, so a notice
/// held a second and a half draws a handful of frames, not ninety.
pub fn notice(c: *ui.Context, at: f64, hold: f64, spec: Spec) Notice {
    const e = c.time - at;
    const d = spec.total();
    if (e < 0 or e >= hold + d) return .{};
    if (reduced(c)) {
        if (e >= hold) return .{};
        c.frameIn(@floatCast(hold - e));
        return .{ .on = true };
    }
    if (e >= hold) {
        c.animationFrame();
        return .{ .opacity = spec.progress(@floatCast((e - hold) / d)) };
    }
    if (e < d) {
        c.animationFrame();
        return .{ .on = true, .opacity = spec.progress(@floatCast(e / d)) };
    }
    const going = hold - d;
    if (e >= going) {
        c.animationFrame();
        return .{ .on = true, .opacity = 1 - spec.progress(@floatCast((e - going) / d)) };
    }
    c.frameIn(@floatCast(going - e));
    return .{ .on = true };
}

/// Progress through a closing that started at `since`, by `spec`: 1 once
/// it is over (or never started, or Reduce Motion).
pub fn closing(c: *const ui.Context, since: f64, spec: Spec) f32 {
    if (reduced(c)) return 1;
    const e = c.time - since;
    if (e < 0) return 1;
    return spec.progress(@floatCast(e / spec.total()));
}

test "a notice fades in, holds without frames, fades out, and hands back" {
    var c: ui.Context = undefined;
    c.reduced_motion = false;
    c.reduce_motion = false;
    c.animating = false;
    c.frame_in = null;
    c.time = 0.05;
    var n = notice(&c, 0, 1.4, notice_fade);
    try std.testing.expect(n.on and n.opacity > 0 and n.opacity < 1 and c.animating);
    c.animating = false;
    c.time = 0.7;
    n = notice(&c, 0, 1.4, notice_fade);
    try std.testing.expect(n.on and n.opacity == 1 and !c.animating);
    try std.testing.expectApproxEqAbs(@as(f32, 0.55), c.frame_in.?, 1e-4);
    c.frame_in = null;
    c.time = 1.3;
    n = notice(&c, 0, 1.4, notice_fade);
    try std.testing.expect(n.on and n.opacity < 1 and c.animating);
    c.animating = false;
    c.time = 1.45;
    n = notice(&c, 0, 1.4, notice_fade);
    try std.testing.expect(!n.on and n.opacity < 1 and c.animating);
    c.animating = false;
    c.time = 2;
    n = notice(&c, 0, 1.4, notice_fade);
    try std.testing.expect(!n.on and n.opacity == 1 and !c.animating and c.frame_in == null);
    // Reduce Motion: there at once, gone at once, one wake between.
    c.reduce_motion = true;
    c.time = 0.01;
    n = notice(&c, 0, 1.4, notice_fade);
    try std.testing.expect(n.on and n.opacity == 1 and !c.animating);
    try std.testing.expectApproxEqAbs(@as(f32, 1.39), c.frame_in.?, 1e-4);
}
