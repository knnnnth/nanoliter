//! The math row: the expression, an arrow, the answer, each over a small
//! label; the answer's says Copied once it is. A unit conversion shows the
//! amount typed and the answer, each over its unit's name; math that goes
//! on from the last answer, the whole of it ("3,072 × 2").
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;

const width: f32 = 680;
const list_pad: f32 = 6;

/// `res`: results.Results, its answer and what to show beside it.
/// `copied`: "Copied" fading in and out in place of the result's chip,
/// which then fades back (motions.notice).
pub fn draw(c: *ui.Context, p: anytype, query: []const u8, res: anytype, copied: @import("motions.zig").Notice) void {
    const half = (width - list_pad * 2 - 20 - 32 - 24) / 2;
    const units = res.from.len > 0;
    {
        const l = ui.div(c).column().w(half).itemsCenter().gap(6);
        defer l.end();
        // Math that went on from the last answer shows it written in.
        const typed = if (units) res.from else if (res.expr.len > 0) res.expr else std.mem.trim(u8, query, " =");
        ui.text(c, typed, .{ .size = fit(typed, 20), .weight = .medium, .color = p.text.alpha(0.8), .tabular = true });
        chip(c, p, if (units) res.from_name else "Expression", null, 1);
    }
    {
        const arrow = ui.div(c).size(32, 32).roundedFull().bg(p.tile).center();
        defer arrow.end();
        ui.icon(c, "arrow.right", .{ .size = 13, .weight = .semibold, .color = p.sub });
    }
    const r = ui.div(c).column().w(half).itemsCenter().gap(6);
    defer r.end();
    ui.text(c, res.answer, .{ .size = fit(res.answer, 28), .weight = .semibold, .color = p.text, .tabular = true, .tracking = -0.3 });
    if (copied.on) {
        chip(c, p, "Copied", c.theme.success, copied.opacity);
    } else if (units) {
        chip(c, p, res.hex, null, copied.opacity);
    } else chip(c, p, if (res.hex.len > 0) c.print("Result · {s}", .{res.hex}) else "Result", null, copied.opacity);
}

/// A size at which `s` fits its half of the row: smaller as it grows long
/// ("8,796,093,022,208 bits"), so nothing runs under the arrow.
fn fit(s: []const u8, size: f32) f32 {
    // A digit is about 0.6 of the size wide; the half is 296 points.
    const most = 296 / (0.6 * @as(f32, @floatFromInt(@max(s.len, 1))));
    return @max(13, @min(size, @floor(most)));
}

fn chip(c: *ui.Context, p: anytype, str: []const u8, tone: ?ui.Color, opacity: f32) void {
    const d = ui.div(c).row().gap(4).px(8).h(20).itemsCenter().rounded(6).bg(if (tone) |t| t.alpha(0.16) else p.tile).opacity(opacity);
    defer d.end();
    if (tone) |t| ui.icon(c, "checkmark", .{ .size = 10, .weight = .bold, .color = t });
    ui.text(c, str, .{ .size = 11, .weight = .medium, .color = tone orelse p.sub, .tabular = true });
}
