//! Live's answers to Settings. The box is one, its context set to the
//! Live that is showing the panel (one Nanoliter runs).
const nanoui = @import("nanoui");
const shortcut = @import("shortcut.zig");
const SettingsHost = @import("settings_host.zig").SettingsHost;
const palette = @import("palette.zig");
const Theme = palette.Theme;
pub var box: SettingsHost = .{
    .ctx = undefined,
    .choice = choice,
    .apply = @import("main.zig").applyChoice,
    .record = @import("main.zig").recordKey,
    .login = @import("main.zig").loginItem,
    .suggest = suggest,
    .searches_out = searchesOut,
    .theme = theme,
    .menu_bar = menuBar,
    .welcome = welcome,
    .quit = quit,
};

const Live = @import("main.zig").Live;

fn l(ctx: *anyopaque) *Live {
    return @ptrCast(@alignCast(ctx));
}

fn choice(ctx: *anyopaque) shortcut.Choice {
    return l(ctx).choice;
}

fn suggest(ctx: *anyopaque, on: bool) void {
    var item: nanoui.menu.Item = undefined;
    item.checked = on;
    l(ctx).toggleSuggest(&item);
}

fn searchesOut(ctx: *anyopaque, on: bool) void {
    l(ctx).setSearchesOut(on);
}

/// The panel's tint: a `Theme`'s name ("system" when unset).
const theme_key = palette.theme_key;

fn theme(ctx: *anyopaque, t: Theme) void {
    const live = l(ctx);
    live.s.theme = t;
    live.kv.set(theme_key, @tagName(t)) catch {};
    // The glass's corners and the menu bar icon follow the theme too.
    (if (@import("builtin").os.tag == .macos) @import("panel_mac.zig") else @import("panel_pc.zig")).corners(t.radius());
    if (live.tray) |tray| tray.setSymbol(t.glyph());
    if (live.window) |w| w.redraw();
}

/// What Settings keeps on this machine alone, at launch.
pub fn load(s: *@import("view.zig").Nanolight, kv: nanoui.kv.Store, gpa: @import("std").mem.Allocator) void {
    s.theme = palette.loadTheme(kv, gpa);
    s.claude_on = @import("settings_view.zig").loadClaude(kv, gpa);
}

fn menuBar(ctx: *anyopaque, set: ?bool) bool {
    return l(ctx).menuBar(set);
}

fn welcome(ctx: *anyopaque) void {
    const live = l(ctx);
    live.o.start(live.choice);
    if (live.window) |w| if (w.isVisible()) w.redraw();
}

fn quit(ctx: *anyopaque) void {
    l(ctx).app.quit();
}
