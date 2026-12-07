//! A command of the computer's own, from its row (system_commands.zig):
//! the host does it at once, or, for one that can't be undone (Restart,
//! Shut Down, Log Out, Empty Trash), the panel asks first:
//! Return does it, Escape or the back button goes back to the rows.
const std = @import("std");
const font = @import("font.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const pview = @import("view.zig");
const system = @import("system_commands.zig");
const motions = @import("motions.zig");
const Palette = pview.Palette;

/// The panel while it asks: as tall as the question.
pub const height: f32 = pview.header_h + pview.footer_h + 2 + 128;

/// The command being asked about (`Nanolight.confirm`).
pub const Confirm = struct {
    id: ?system.Id = null,
    /// Each question comes in again (motions.zig).
    gen: u32 = 0,
    /// A frame without Return has passed since it asked: the Return that
    /// asked is never the yes.
    armed: bool = false,
};

/// Return on a command's row.
pub fn activate(s: *pview.Nanolight, id: system.Id) void {
    const cmd = system.get(id);
    if (cmd.confirm) {
        s.confirm = .{ .id = id, .gen = s.confirm.gen +% 1 };
        return;
    }
    run(s, id);
}

/// Does it: the host's, then the panel goes (a volume step stays, to
/// step again).
fn run(s: *pview.Nanolight, id: system.Id) void {
    // The rows, and the search's keys, are back for the next time.
    if (s.confirm.id != null) s.query.focus();
    s.confirm.id = null;
    const h = s.host orelse return;
    system.ran(id, s.kv);
    if (h.system) |f| f(h.ctx, id);
    if (!system.get(id).keep_open) {
        s.query.clear();
        s.found.deinit();
        s.built = 1;
        s.clear_on_reveal = false;
        h.hide(h.ctx);
    }
}

fn cancel(s: *pview.Nanolight) void {
    s.confirm.id = null;
    s.query.focus();
}

/// The question, in the panel in place of the rows.
pub fn panel(c: *ui.Context, s: *pview.Nanolight, p: Palette, id: system.Id) void {
    const cmd = system.get(id);
    const h = s.follow(height);
    ui.key(c, c.print("sys-confirm-{d}", .{s.confirm.gen}));
    const in = motions.enter(c, motions.command_in, motions.command_from);
    const body = ui.div(c).column().wFull().h(h).clip().motion(in);
    defer body.end();
    const S = ui.Shortcut;
    // A held Return's repeats are not a yes: only a new press is.
    const ret = !c.input.repeat and (c.input.key == .enter or for (c.input.ops) |op| {
        if (op == .command and op.command == .insert_newline) break true;
    } else false);
    if (c.shortcut(.{ .key = S.escape })) return cancel(s);
    if (ret and s.confirm.armed) return run(s, id);
    if (!ret) s.confirm.armed = true;
    {
        const bar = ui.div(c).row().wFull().h(pview.header_h).px(18).gap(12).itemsCenter();
        defer bar.end();
        const back = ui.div(c).size(26, 26).center().rounded(7).bg(p.tile).control();
        if (back.clicked()) cancel(s);
        ui.icon(c, "chevron.left", .{ .size = 13, .weight = .semibold, .color = p.sub });
        back.end();
        ui.text(c, cmd.name, .{ .size = 17, .weight = .semibold, .color = p.text, .truncate = .ellipsis });
        ui.spacer(c);
    }
    ui.div(c).wFull().h(1).bg(p.hair).end();
    {
        const col = ui.div(c).column().wFull().px(26).py(18).gap(10).grow();
        defer col.end();
        ui.text(c, c.print("{s}?", .{cmd.name}), .{ .size = 19, .weight = .semibold, .color = p.text });
        ui.text(c, cmd.note, .{ .size = 14, .color = p.text, .wrap = true });
    }
    ui.div(c).wFull().h(1).bg(p.hair).end();
    const bar = ui.div(c).row().wFull().h(pview.footer_h).px(16).gap(8).itemsCenter();
    defer bar.end();
    ui.icon(c, cmd.icon, .{ .size = 12, .weight = .medium, .color = p.sub, .frame = 16 });
    ui.text(c, "System", .{ .size = 12, .color = p.sub.alpha(0.8) });
    ui.spacer(c);
    ui.text(c, cmd.name, .{ .size = 12, .weight = .medium, .color = p.text.alpha(0.85) });
    font.kbd(c, "↩");
    ui.div(c).w(1).h(14).bg(p.hair).end();
    ui.text(c, "Cancel", .{ .size = 12, .color = p.sub.alpha(0.8) });
    font.kbd(c, "esc");
}
