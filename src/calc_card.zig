//! The math row: the expression, an arrow, the answer, each over a small
//! label; the answer's says Copied once it is.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;

const width: f32 = 680;
const list_pad: f32 = 6;

/// `copied`: "Copied" fading in and out in place of the result's chip,
/// which then fades back (motions.notice).
pub fn draw(c: *ui.Context, p: anytype, query: []const u8, answer: []const u8, hex: []const u8, copied: @import("motions.zig").Notice) void {
    const half = (width - list_pad * 2 - 20 - 32 - 24) / 2;
    {
        const l = ui.div(c).column().w(half).itemsCenter().gap(6);
        defer l.end();
        ui.text(c, std.mem.trim(u8, query, " ="), .{ .size = 20, .weight = .medium, .color = p.text.alpha(0.8), .tabular = true });
        chip(c, p, "Expression", null, 1);
    }
    {
        const arrow = ui.div(c).size(32, 32).roundedFull().bg(p.tile).center();
        defer arrow.end();
        ui.icon(c, "arrow.right", .{ .size = 13, .weight = .semibold, .color = p.sub });
    }
    const r = ui.div(c).column().w(half).itemsCenter().gap(6);
    defer r.end();
    ui.text(c, answer, .{ .size = 28, .weight = .semibold, .color = p.text, .tabular = true, .tracking = -0.3 });
    if (copied.on) {
        chip(c, p, "Copied", c.theme.success, copied.opacity);
    } else chip(c, p, if (hex.len > 0) c.print("Result · {s}", .{hex}) else "Result", null, copied.opacity);
}

fn chip(c: *ui.Context, p: anytype, str: []const u8, tone: ?ui.Color, opacity: f32) void {
    const d = ui.div(c).row().gap(4).px(8).h(20).itemsCenter().rounded(6).bg(if (tone) |t| t.alpha(0.16) else p.tile).opacity(opacity);
    defer d.end();
    if (tone) |t| ui.icon(c, "checkmark", .{ .size = 10, .weight = .bold, .color = t });
    ui.text(c, str, .{ .size = 11, .weight = .medium, .color = tone orelse p.sub, .tabular = true });
}
