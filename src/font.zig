//! Nanoliter's typeface: Nanosans 0.0.3, Geist with softened corners
//! (github.com/justrach/nanofont; SIL Open Font License 1.1, src/fonts/OFL.txt).
//! Its four upright weights are in the binary, registered for this process
//! alone; what it has no glyph for (⌘ ⌥ ⌃ ⌫) comes from the system's fonts,
//! and monospaced text stays the system's.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;

pub const family = "Nanosans";

const faces = [_][]const u8{
    @embedFile("fonts/Nanosans-Regular.ttf"),
    @embedFile("fonts/Nanosans-Medium.ttf"),
    @embedFile("fonts/Nanosans-SemiBold.ttf"),
    @embedFile("fonts/Nanosans-Bold.ttf"),
};

var registered = false;

/// Registers the faces, once: before the window, or a Tester, draws.
pub fn register() void {
    if (registered) return;
    registered = true;
    for (faces) |f| if (!ui.registerFont(f)) std.log.warn("nanoliter: a Nanosans face didn't register", .{});
}

/// `t` in Nanosans, unless it names a font of its own (Linux's theme.json).
pub fn themed(t: ui.Theme) ui.Theme {
    register();
    var out = t;
    if (out.font == null) out.font = family;
    return out;
}

/// The system's theme as it is now, light or dark, in Nanosans: what the
/// window's view picks (`c.theme_chosen`), as nanoui would without a font.
pub fn system() ui.Theme {
    return themed(if (nanoui.isDark()) .dark_theme else .light);
}

/// A key's symbol: ⌘ ⌥ ⌃ ⇧ ↩ ⌫ ⇥ ⎋ ␣ and the arrows. Drawn by the system's
/// font, as the Mac draws its keys: Nanosans has some of them (↩ ⇧ →), in
/// shapes of its own that don't read as keys beside the system's ⌘.
pub fn isKeySymbol(cp: u21) bool {
    return (cp >= 0x2190 and cp <= 0x21ff) or (cp >= 0x2300 and cp <= 0x23ff) or cp == 0x2423;
}

/// The runs of `s` that are key symbols, in the system's font, into `buf`.
pub fn keySpans(s: []const u8, buf: []ui.Span) []ui.Span {
    var n: usize = 0;
    var it = (std.unicode.Utf8View.init(s) catch return buf[0..0]).iterator();
    var at: usize = 0;
    while (it.nextCodepoint()) |cp| {
        const end = it.i;
        defer at = end;
        if (!isKeySymbol(cp)) continue;
        if (n > 0 and buf[n - 1].end == at) {
            buf[n - 1].end = @intCast(end);
        } else if (n < buf.len) {
            buf[n] = .{ .start = @intCast(at), .end = @intCast(end), .family = "system-ui" };
            n += 1;
        }
    }
    return buf[0..n];
}

/// `s` as `ui.text` draws it, its key symbols in the system's font: one
/// line, one baseline. Symbols alone are the system's font through and
/// through, as they were before Nanosans.
pub fn keys(c: *ui.Context, s: []const u8, style: ui.TextStyle) void {
    var buf: [16]ui.Span = undefined;
    const spans = keySpans(s, &buf);
    if (spans.len == 0) return ui.text(c, s, style);
    if (spans.len == 1 and spans[0].start == 0 and spans[0].end == s.len) {
        var all = style;
        all.system_font = true;
        return ui.text(c, s, all);
    }
    ui.richText(c, s, spans, style);
}

/// `keys`, formatted into the frame (`ui.textf`).
pub fn keysf(c: *ui.Context, style: ui.TextStyle, comptime fmt: []const u8, args: anytype) void {
    keys(c, c.print(fmt, args), style);
}

/// A key cap as `ui.kbd` draws one, its symbols in the system's font.
pub fn kbd(c: *ui.Context, s: []const u8) void {
    const th = c.theme;
    _ = c.open(.{ .padding = .xy(5, 1), .radius = 4, .background = th.text.alpha(0.06), .border = th.text.alpha(0.12), .min_width = 18, .align_items = .center }, null);
    defer c.end();
    keys(c, s, .{ .size = 10.5, .weight = .medium, .color = th.muted });
}

const testing = std.testing;

const Blank = struct {
    fn view(_: *Blank, _: *ui.Context) void {}
};

// A family that isn't found falls back to the system's font without a
// word (CoreText answers with another family): each weight must be
// Nanosans's own face, told apart by its W (945, 968, 991 and 1015 units).
test "the panel's text is Nanosans, each weight its own face" {
    var b: Blank = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&b, Blank.view), .{ .theme = themed(.dark_theme) });
    defer t.deinit();
    t.frame();
    const weights = [_]ui.Weight{ .regular, .medium, .semibold, .bold };
    const w_width = [_]f32{ 94.5, 96.8, 99.1, 101.5 };
    for (weights, w_width) |w, want| {
        var buf: [64]u8 = undefined;
        try testing.expectEqualStrings(family, t.text.familyName(.{ .size = 14, .weight = w }, &buf));
        try testing.expectApproxEqAbs(want, t.text.width("W", .{ .size = 100, .weight = w }), 0.2);
    }
    // Monospaced text stays the system's.
    var buf: [64]u8 = undefined;
    try testing.expect(!std.mem.eql(u8, family, t.text.familyName(.{ .size = 14, .mono = true }, &buf)));
    // The calculator's digits line up: tabular ones are all as wide.
    const tab: ui.TextStyle = .{ .size = 20, .tabular = true };
    try testing.expectApproxEqAbs(t.text.width("11111", tab), t.text.width("00000", tab), 0.01);
    try testing.expect(t.text.width("11111", .{ .size = 20 }) < t.text.width("00000", .{ .size = 20 }) - 1);
}

test "keys Nanosans has no glyph for still draw, from the system's fonts" {
    // Off the Mac, which fonts are installed is the machine's business.
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    var b: Blank = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&b, Blank.view), .{ .theme = themed(.light) });
    defer t.deinit();
    t.frame();
    for ([_][]const u8{ "a⌘", "a⌥", "a⌃", "a⌫", "a⇧", "a↩" }) |s| {
        const l = t.text.layout(s, .{ .size = 13, .weight = .medium });
        try testing.expectEqual(@as(usize, 2), l.glyphs.len);
        try testing.expect(l.glyphs[1].glyph != 0);
    }
    // ⌘ isn't Nanosans's: it comes from another font.
    const l = t.text.layout("a⌘", .{ .size = 13 });
    try testing.expect(l.glyphs[0].font != l.glyphs[1].font);
}

test "a key's symbols are runs of their own, its words not" {
    var buf: [8]ui.Span = undefined;
    const spans = keySpans("⇧↩ Open ⌘K", &buf);
    try testing.expectEqual(@as(usize, 2), spans.len);
    try testing.expectEqual([2]u32{ 0, 6 }, [2]u32{ spans[0].start, spans[0].end });
    try testing.expectEqual([2]u32{ 12, 15 }, [2]u32{ spans[1].start, spans[1].end });
    try testing.expectEqualStrings("system-ui", spans[0].family.?);
    try testing.expectEqual(@as(usize, 0), keySpans("Open Application", &buf).len);
    try testing.expectEqual(@as(usize, 0), keySpans("Ctrl+K", &buf).len);
}

// Nanosans has ↩ and ⇧ of its own: a key cap must still draw the system's
// (the Mac's key shapes, as beside ⌘), and the letter beside it Nanosans.
test "in a key cap ↩ and ⇧ are the system's, the letters Nanosans" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    var b: Blank = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&b, Blank.view), .{ .theme = themed(.light) });
    defer t.deinit();
    t.frame();
    var name: [64]u8 = undefined;
    try testing.expect(!std.mem.eql(u8, family, t.text.familyName(.{ .size = 10.5, .family = "system-ui" }, &name)));
    const style: ui.TextStyle = .{ .size = 13 };
    var sys = style;
    sys.system_font = true;
    inline for (.{ "↩", "⇧" }) |k| {
        // Nanosans's and the system's differ, or this would show nothing.
        try testing.expect(@abs(t.text.width(k, style) - t.text.width(k, sys)) > 0.1);
        var buf: [4]ui.Span = undefined;
        const s = "K" ++ k;
        const line = t.text.oneLine(s, style, keySpans(s, &buf), 1000) orelse return error.NoLine;
        try testing.expectApproxEqAbs(t.text.width("K", style) + t.text.width(k, sys), line.width, 0.05);
        // Drawn alone, a symbol is the system's font through and through.
        const alone = t.text.layout(k, sys);
        const nanosans = t.text.layout(k, style);
        try testing.expect(alone.glyphs[0].font != nanosans.glyphs[0].font);
    }
}
