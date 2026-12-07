//! Path completion rows in Root search and the explicit File search screen.
const std = @import("std");
const font = @import("font.zig");
const ui = @import("nanoui").ui;
const files = @import("files.zig");
const search = @import("search.zig");
const results = @import("results.zig");
const view = @import("view.zig");
const Nanolight = view.Nanolight;
const Palette = @import("palette.zig").Palette;
const Row = results.Row;

pub fn takeFile(s: *Nanolight, i: usize) void {
    const e = &s.found.entries[i];
    var buf: [files.max_path + 1]u8 = undefined;
    const path = e.path();
    const text = std.fmt.bufPrint(&buf, "{s}{s}", .{ path, if (e.folder and !std.mem.endsWith(u8, path, "/")) "/" else "" }) catch return;
    s.query.set(text);
    s.query.want_selection = .{ text.len, text.len };
}

/// A Path completion answer lands only for the path query still in the field.
pub fn filesAnswered(s: *Nanolight, typed: []const u8, found: *files.List) void {
    if (!files.isPath(typed) or !std.mem.eql(u8, typed, std.mem.trim(u8, s.query.text(), " \t\r\n"))) return;
    const was: ?Row = if (s.sel < s.res.n) s.res.rows[s.sel] else null;
    var path: [files.max_path]u8 = undefined;
    var path_len: usize = 0;
    if (was) |r| if (r.kind == .file) {
        const p = s.found.entries[r.file].path();
        @memcpy(path[0..p.len], p);
        path_len = p.len;
    };
    s.found.replace(found);
    s.fill();
    s.sel = 0;
    const r = was orelse return;
    for (s.res.slice(), 0..) |now, i| {
        if (now.kind != r.kind) continue;
        const same = switch (r.kind) {
            .app, .pane => now.app == r.app,
            .file => std.mem.eql(u8, s.found.entries[now.file].path(), path[0..path_len]),
            else => true,
        };
        if (same) {
            s.sel = i;
            return;
        }
    }
}

pub fn entryRow(s: *Nanolight, c: *ui.Context, p: Palette, i: usize, e: *const files.Entry, match: search.Match) void {
    ui.richText(c, e.name(), s.highlightMatch(i, match, p), .{ .size = 13.5, .weight = .medium, .color = p.text.alpha(0.82) });
    var buf: [files.max_path]u8 = undefined;
    // text() borrows until layout, after row() returns. A home-relative
    // parent lives in buf, so snapshot it in the frame arena first (#42).
    ui.textf(c, .{ .size = 12, .color = p.sub.alpha(0.8), .truncate = .ellipsis }, "{s}", .{files.parent(&buf, e.path())});
    ui.text(c, if (e.folder) "Folder" else "File", .{ .size = 11.5, .color = p.sub });
}

pub fn entryTile(c: *ui.Context, p: Palette, e: *const files.Entry) void {
    if (e.png.len > 0) {
        const box = ui.div(c).size(26, 26).center();
        defer box.end();
        _ = ui.image(c, .{ .key = e.path(), .bytes = e.png, .max_width = 26, .max_height = 26, .radius = 0, .scale = 1 });
        return;
    }
    const box = ui.div(c).size(26, 26).rounded(7).bg(p.tile).center();
    defer box.end();
    ui.icon(c, if (e.folder) "folder" else "doc", .{ .size = 13, .weight = .medium, .color = p.text });
}

pub fn row(s: *Nanolight, c: *ui.Context, p: Palette, i: usize, r: Row) void {
    entryRow(s, c, p, i, &s.found.entries[r.file], r.match);
}

pub fn tile(s: *Nanolight, c: *ui.Context, p: Palette, r: Row) void {
    entryTile(c, p, &s.found.entries[r.file]);
}

/// Retain matching Path completion rows while the worker answers the new query.
/// Root search never searches files by name.
pub fn rebuild(s: *Nanolight) void {
    const q = std.mem.trim(u8, s.query.text(), " \t\r\n");
    if (@import("builtin").os.tag == .macos and files.isPath(q)) {
        s.found.filter(q);
        if (s.host) |host| if (host.files) |ask| ask(host.ctx, q);
    } else s.found.deinit();
}

pub fn takeOnTab(s: *Nanolight, c: *ui.Context) bool {
    if (s.sel >= s.res.n or s.res.rows[s.sel].kind != .file or !files.isPath(s.query.text())) return false;
    if (c.shortcut(.{ .key = ui.Shortcut.tab })) takeFile(s, s.res.rows[s.sel].file);
    return true;
}

/// File search inside the fixed-height panel: back chevron, carried-over query,
/// status line / up to 8 filename matches, and Esc back to Root search.
pub fn fileSearchInPanel(s: *Nanolight, c: *ui.Context, p: Palette) void {
    const S = ui.Shortcut;
    if (c.shortcut(.{ .key = ',', .cmd = true })) {
        s.file_search.leave();
        s.openSettings();
        return s.settings_ui.inPanel(c, s, p);
    }
    if (c.shortcut(.{ .key = S.escape })) {
        if (s.query.text().len > 0) {
            s.query.clear();
            s.fs_built = std.hash.Wyhash.hash(0, "");
            s.file_search.onQueryChanged("", s.now_ms);
            s.query.focus();
        } else {
            s.closeFileSearch();
            return s.drawRoot(c, p, false);
        }
    }
    if (c.shortcut(.{ .key = S.down }) or c.shortcut(.{ .key = 'n', .ctrl = true })) {
        s.file_search.moveSelection(1);
    }
    if (c.shortcut(.{ .key = S.up }) or c.shortcut(.{ .key = 'p', .ctrl = true })) {
        s.file_search.moveSelection(-1);
    }
    for (0..@min(s.file_search.results.n, 8)) |k| if (c.shortcut(.{ .key = @intCast('1' + k), .cmd = true })) {
        s.file_search.sel = k;
        s.openFileSearchRow();
    };

    const submitted = fileSearchHeader(s, c, p);
    const q = s.query.text();
    const qh = std.hash.Wyhash.hash(0, q);
    if (qh != s.fs_built) {
        s.fs_built = qh;
        s.file_search.onQueryChanged(q, s.now_ms);
        s.scheduleFileSearch(null);
    }
    if (submitted) s.openFileSearchRow();
    const h = s.follow(s.height());
    fileSearchBody(s, c, p, h - view.header_h);
}

fn fileSearchHeader(s: *Nanolight, c: *ui.Context, p: Palette) bool {
    const bar = ui.div(c).row().wFull().h(view.header_h).px(18).gap(10).itemsCenter();
    defer bar.end();
    {
        ui.key(c, "file-search-back");
        const back = ui.div(c).size(26, 26).rounded(7).center().control().hover(p.sel);
        defer back.end();
        if (back.clicked()) {
            s.closeFileSearch();
            s.scheduleFileSearch(0);
        }
        ui.icon(c, "chevron.left", .{ .size = 14, .weight = .semibold, .color = p.sub });
    }
    const r = ui.textField(c, &s.query, .{
        .bare = true,
        .size = s.theme.fieldSize(),
        .width = .fill,
        .placeholder = "Search files…",
        .placeholder_color = p.sub.alpha(0.75),
        .color = p.text,
    });
    return r.submitted;
}

pub fn fileSearchBody(s: *Nanolight, c: *ui.Context, p: Palette, body_h: f32) void {
    const body = ui.div(c).column().wFull().h(body_h).clip();
    defer body.end();
    ui.div(c).wFull().h(1).bg(p.hair).end();
    const fs = &s.file_search;
    {
        const box = ui.div(c).column().wFull().h(view.list_h).p(view.list_pad);
        defer box.end();
        if (fs.results.n > 0) {
            const head = ui.div(c).row().wFull().h(view.section_h).px(12).pb(6).itemsEnd();
            ui.text(c, fs.statusLine() orelse "Files", .{ .size = 11.5, .weight = .semibold, .color = p.sub.alpha(0.85) });
            head.end();
            for (0..fs.results.n) |i| {
                const e = &fs.results.entries[i];
                const d = ui.div(c).row().wFull().h(view.row_h).px(10).gap(12).itemsCenter().control();
                defer d.end();
                if (i == fs.sel) _ = d.rounded(10).bg(p.sel).border(p.rim);
                if (d.clicked()) {
                    fs.sel = i;
                    s.openFileSearchRow();
                }
                entryTile(c, p, e);
                entryRow(s, c, p, i, e, e.match);
                ui.spacer(c);
                if (i == fs.sel) {
                    ui.text(c, "Open", .{ .size = 12, .weight = .medium, .color = p.sub });
                    font.kbd(c, "↩");
                } else {
                    font.keysf(c, .{ .size = 12, .weight = .medium, .color = p.sub.alpha(0.5), .tabular = true }, "{s}{d}", .{ results.mod, i + 1 });
                }
            }
        } else if (fs.statusLine()) |line| {
            const msg = ui.div(c).row().wFull().h(view.section_h).px(12).pb(6).itemsEnd();
            ui.text(c, line, .{ .size = 12, .weight = .medium, .color = p.sub.alpha(0.85) });
            msg.end();
        }
    }
    ui.spacer(c);
    fileSearchFooter(s, c, p);
}

fn fileSearchFooter(s: *Nanolight, c: *ui.Context, p: Palette) void {
    ui.div(c).wFull().h(1).bg(p.hair).end();
    const bar = ui.div(c).row().wFull().h(view.footer_h).px(16).gap(8).itemsCenter();
    defer bar.end();
    view.appIcon(c, 16);
    ui.text(c, "Nanoliter · File search", .{ .size = 12, .weight = .medium, .color = p.sub.alpha(0.8) });
    ui.spacer(c);
    if (s.file_search.results.n > 0) {
        ui.text(c, "Open", .{ .size = 12, .weight = .medium, .color = p.text.alpha(0.85) });
        font.kbd(c, "↩");
        ui.div(c).w(1).h(14).bg(p.hair).end();
    }
    ui.text(c, if (s.query.text().len > 0) "Clear" else "Back", .{ .size = 12, .color = p.sub.alpha(0.8) });
    font.kbd(c, "esc");
}
