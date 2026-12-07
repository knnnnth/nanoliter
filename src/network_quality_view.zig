//! Apple's measurements, laid out as a compact result panel.
const network = @import("network_quality.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const pview = @import("view.zig");
const Palette = pview.Palette;
const motions = @import("motions.zig");
const font = @import("font.zig");

const body_h: f32 = 184;
pub const height: f32 = pview.header_h + pview.footer_h + body_h + 2;

pub fn keys(s: *pview.Nanolight, c: *ui.Context) void {
    const ret = !c.input.repeat and (c.input.key == .enter or for (c.input.ops) |op| {
        if (op == .command and op.command == .insert_newline) break true;
    } else false);
    if (s.speed_ignore_return) {
        s.speed_ignore_return = false;
        if (ret) return;
    }
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) {
        s.dismissSpeedTest();
        c.animationFrame();
        return;
    }
    if (s.speed_status == .running) return;
    if (s.speed_status == .complete and !c.input.repeat and c.shortcut(.{ .key = 'c', .cmd = true })) {
        copyResults(s, c);
        return;
    }
    if (ret) {
        s.speed_ignore_return = true;
        s.startSpeedTest();
        c.animationFrame();
    }
}

pub fn panel(c: *ui.Context, s: *pview.Nanolight, p: Palette) void {
    {
        const bar = ui.div(c).row().wFull().h(pview.header_h).px(18).gap(12).itemsCenter();
        defer bar.end();
        const back = ui.div(c).size(28, 28).center().rounded(8).bg(p.tile).control();
        const go_back = back.clicked();
        ui.icon(c, "chevron.left", .{ .size = 13, .color = p.sub });
        back.end();
        if (go_back) {
            s.dismissSpeedTest();
            c.animationFrame();
            return;
        }
        ui.text(c, "Internet Speed Test", .{ .size = 16, .weight = .semibold, .color = p.text });
    }
    ui.div(c).wFull().h(1).bg(p.hair).end();
    {
        const body = ui.div(c).column().wFull().h(body_h).px(20).py(10).gap(8);
        defer body.end();
        status(c, s, p);
        metricCards(c, s, p);
        switch (s.speed_status) {
            .idle => unreachable,
            .running => ui.text(c, "Uses internet data · up to 20 seconds", .{ .size = 12, .color = p.sub.alpha(0.85) }),
            .complete => details(c, p, s.speed_metrics.?),
            .failed => ui.text(c, s.speed_failure.note(), .{ .size = 12.5, .color = p.text, .wrap = true }),
        }
    }
    ui.div(c).wFull().h(1).bg(p.hair).end();
    footer(c, s, p);
}

fn status(c: *ui.Context, s: *pview.Nanolight, p: Palette) void {
    const line = ui.div(c).row().wFull().h(24).gap(8).itemsCenter();
    defer line.end();
    switch (s.speed_status) {
        .idle => unreachable,
        .running => {
            if (motions.reduced(c)) {
                ui.icon(c, "circle.fill", .{ .size = 7, .color = p.sub });
            } else {
                c.animationFrame();
                const phase: f32 = @floatCast(@mod(c.time * 4, 6.2831853));
                const alpha = 0.42 + 0.58 * @abs(@sin(phase));
                ui.icon(c, "circle.fill", .{ .size = 7, .color = p.text.alpha(alpha) });
            }
            ui.text(c, "Testing your connection…", .{ .size = 14, .weight = .medium, .color = p.text });
            ui.spacer(c);
            ui.text(c, "Download + upload", .{ .size = 11.5, .color = p.sub.alpha(0.8) });
        },
        .complete => {
            ui.icon(c, "checkmark.circle.fill", .{ .size = 14, .color = p.text.alpha(0.78) });
            ui.text(c, "Test complete", .{ .size = 14, .weight = .medium, .color = p.text });
            ui.spacer(c);
            ui.text(c, "Decimal Mbps", .{ .size = 11.5, .color = p.sub.alpha(0.8) });
        },
        .failed => {
            ui.icon(c, "exclamationmark.circle", .{ .size = 14, .color = p.sub });
            ui.text(c, "No results", .{ .size = 14, .weight = .medium, .color = p.text });
        },
    }
}

fn metricCards(c: *ui.Context, s: *pview.Nanolight, p: Palette) void {
    const row = ui.div(c).row().wFull().h(80).gap(12);
    defer row.end();
    const m = s.speed_metrics;
    metricCard(c, p, "Download", "arrow.down", if (m) |v| v.download_mbps else null);
    metricCard(c, p, "Upload", "arrow.up", if (m) |v| v.upload_mbps else null);
}

fn metricCard(c: *ui.Context, p: Palette, label: []const u8, symbol: []const u8, value: ?f64) void {
    const tile = ui.div(c).column().grow().h(80).px(14).py(9).gap(5).rounded(10).bg(p.tile);
    defer tile.end();
    {
        const heading = ui.div(c).row().wFull().h(16).gap(6).itemsCenter();
        defer heading.end();
        ui.icon(c, symbol, .{ .size = 11, .color = p.sub });
        ui.text(c, label, .{ .size = 11.5, .weight = .medium, .color = p.sub });
    }
    {
        const value_row = ui.div(c).row().wFull().itemsEnd().gap(6);
        defer value_row.end();
        if (value) |v| {
            ui.textf(c, .{ .size = 25, .weight = .semibold, .color = p.text, .tabular = true }, "{d:.1}", .{v});
        } else {
            ui.text(c, "—", .{ .size = 25, .weight = .semibold, .color = p.text.alpha(0.7), .tabular = true });
        }
        ui.text(c, "Mbps", .{ .size = 11.5, .color = p.sub });
        ui.spacer(c);
    }
}

fn details(c: *ui.Context, p: Palette, m: network.Metrics) void {
    if (m.idle_ms == null and m.responsiveness_rpm == null) return;
    const line = ui.div(c).row().wFull().h(18).gap(16).itemsCenter();
    defer line.end();
    if (m.idle_ms) |v| ui.textf(c, .{ .size = 11.5, .color = p.sub }, "Idle latency · {d:.1} ms", .{v});
    if (m.responsiveness_rpm) |v| ui.textf(c, .{ .size = 11.5, .color = p.sub }, "Responsiveness while busy · {d:.0} RPM", .{v});
}

fn footer(c: *ui.Context, s: *pview.Nanolight, p: Palette) void {
    const bar = ui.div(c).row().wFull().h(pview.footer_h).px(16).gap(8).itemsCenter();
    defer bar.end();
    ui.icon(c, "speedometer", .{ .size = 13, .color = p.sub });
    ui.text(c, "Apple networkQuality", .{ .size = 11.5, .color = p.sub.alpha(0.78) });
    ui.spacer(c);
    switch (s.speed_status) {
        .idle => unreachable,
        .running => {
            if (button(c, p, "Cancel", null)) {
                s.dismissSpeedTest();
                c.animationFrame();
                return;
            }
            font.kbd(c, "esc");
        },
        .failed => {
            if (button(c, p, "Run Again", "arrow.clockwise")) runAgain(s, c);
            font.kbd(c, "↩");
            if (button(c, p, "Back", "chevron.left")) {
                s.dismissSpeedTest();
                c.animationFrame();
                return;
            }
            font.kbd(c, "esc");
        },
        .complete => {
            const copied = motions.notice(c, s.speed_copied_at, motions.copied_hold, motions.notice_fade).on;
            if (button(c, p, if (copied) "Copied" else "Copy Results", "doc.on.doc")) copyResults(s, c);
            font.kbd(c, "⌘C");
            if (button(c, p, "Run Again", "arrow.clockwise")) runAgain(s, c);
            font.kbd(c, "↩");
            if (button(c, p, "Back", "chevron.left")) {
                s.dismissSpeedTest();
                c.animationFrame();
                return;
            }
            font.kbd(c, "esc");
        },
    }
}

fn button(c: *ui.Context, p: Palette, label: []const u8, symbol: ?[]const u8) bool {
    const control = ui.div(c).row().h(28).px(9).gap(5).itemsCenter().rounded(8).bg(p.tile).border(p.rim).control();
    const clicked = control.clicked();
    if (symbol) |name| ui.icon(c, name, .{ .size = 11, .color = p.sub });
    ui.text(c, label, .{ .size = 11.5, .weight = .medium, .color = p.text });
    control.end();
    return clicked;
}

fn runAgain(s: *pview.Nanolight, c: *ui.Context) void {
    s.speed_ignore_return = false;
    s.startSpeedTest();
    c.animationFrame();
}

fn copyResults(s: *pview.Nanolight, c: *ui.Context) void {
    const metrics = s.speed_metrics orelse return;
    var buf: [192]u8 = undefined;
    c.clipboard.write(c.clipboard.ctx, metrics.summary(&buf));
    s.speed_copied_at = c.time;
    c.animationFrame();
}
