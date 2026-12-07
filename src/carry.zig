//! The last answer taken (copied with Return, or put in the field with
//! Tab) carried into the next calculation: "* 2" or "- 10%" go on from it,
//! "ans" names it anywhere ("sqrt(ans)", "ans km to mi"), and after a
//! conversion "to ft" takes its amount on to another unit. It is kept in
//! memory only (view.zig's `Nanolight.last`): never written, never synced,
//! gone when the app quits. Without one, every query reads as it always has.
const std = @import("std");
const calc = @import("calc.zig");
const units = @import("units.zig");

pub const Last = struct {
    value: f64,
    /// What a conversion's answer is in, so "to ft" can go on from it;
    /// null for a plain number (math, percentages, currency).
    unit: ?*const units.Unit = null,
};

/// The answer as the clipboard and the field take it: the number as shown,
/// ungrouped, without its unit ("3072", "3.107").
pub fn plain(buf: []u8, l: Last) []const u8 {
    return if (l.unit != null) units.format(buf, l.value, false) else calc.format(buf, l.value, false);
}

/// As the card shows it: grouped ("3,072").
fn shown(buf: []u8, l: Last) []const u8 {
    return if (l.unit != null) units.format(buf, l.value, true) else calc.format(buf, l.value, true);
}

pub const Answer = union(enum) {
    math: f64,
    conversion: units.Conversion,
};

pub const Carried = struct {
    answer: Answer,
    /// The math the card shows on its left, the last answer written in
    /// ("3,072 × 2"); empty for a conversion, whose card reads its amount back.
    expr: []const u8 = "",
};

const ops = [_][]const u8{ "+", "-", "*", "/", "^", "×", "÷", "−" };

/// The operator `s` starts with, if any.
fn opAt(s: []const u8) ?[]const u8 {
    for (ops) |o| if (std.mem.startsWith(u8, s, o)) return o;
    return null;
}

/// Starts with an operator that can only go on from something: + * / ^ × ÷,
/// or a minus with a space after it ("- 5"). These continue even where the
/// rest would be math alone ("+ 5 * 2"). A minus against its number ("-5",
/// "-2*2", "-40 c to f") is a negative number first, and continues only
/// when it is no answer by itself ("-5", "-10%").
pub fn leads(query: []const u8) bool {
    const s = std.mem.trim(u8, query, " ");
    const o = opAt(s) orelse return false;
    if (o[0] != '-' and !std.mem.eql(u8, o, "−")) return true;
    return s.len > o.len and s[o.len] == ' ';
}

/// `query` as a continuation of `last`, or null when it isn't one; `buf`
/// holds the card's expression. Allocation-free, as the calculator is.
pub fn resolve(query: []const u8, last: Last, buf: []u8) ?Carried {
    const s = std.mem.trim(u8, query, " =?");
    if (s.len == 0) return null;
    // The value exactly, for the math: shortest round-trip, in parentheses
    // so a negative one is still one number ("(-5e0)^2").
    var exact_buf: [40]u8 = undefined;
    const exact = std.fmt.bufPrint(&exact_buf, "({e})", .{last.value}) catch return null;
    var seen_buf: [48]u8 = undefined;
    const seen = shown(&seen_buf, last);
    var math_buf: [256]u8 = undefined;
    // "* 2": the last answer, then what was typed.
    if (opAt(s)) |o| {
        const m = std.fmt.bufPrint(&math_buf, "{s} {s}", .{ exact, s }) catch return null;
        const v = calc.eval(m) orelse return null;
        const pretty = if (std.mem.eql(u8, o, "*")) "×" else if (std.mem.eql(u8, o, "/")) "÷" else if (std.mem.eql(u8, o, "-")) "−" else o;
        const rest = std.mem.trim(u8, s[o.len..], " ");
        const e = std.fmt.bufPrint(buf, "{s} {s} {s}", .{ seen, pretty, rest }) catch return null;
        return .{ .answer = .{ .math = v }, .expr = e };
    }
    // "sqrt(ans)", "ans km to mi": the word as the number.
    if (named(s)) {
        const m = substitute(&math_buf, s, exact) orelse return null;
        if (calc.eval(m)) |v| {
            const e = substitute(buf, s, seen) orelse return null;
            return .{ .answer = .{ .math = v }, .expr = e };
        }
        if (units.parse(m)) |cv| return .{ .answer = .{ .conversion = cv } };
        return null;
    }
    // "to ft", after a conversion: its amount on to another unit.
    const u = last.unit orelse return null;
    const cv = units.onward(s, last.value, u) orelse return null;
    return .{ .answer = .{ .conversion = cv } };
}

/// Whether `query` goes on from a last answer (so isn't asked of Google or
/// searched for in files).
pub fn continues(query: []const u8, last: ?Last) bool {
    var buf: [128]u8 = undefined;
    return resolve(query, last orelse return false, &buf) != null;
}

/// "ans" at `s[i..]` as a whole word.
fn ansAt(s: []const u8, i: usize) bool {
    if (s.len < i + 3 or !std.ascii.eqlIgnoreCase(s[i..][0..3], "ans")) return false;
    if (i > 0 and (std.ascii.isAlphanumeric(s[i - 1]) or s[i - 1] == '_')) return false;
    return s.len == i + 3 or !(std.ascii.isAlphanumeric(s[i + 3]) or s[i + 3] == '_');
}

fn named(s: []const u8) bool {
    for (0..s.len) |i| if (ansAt(s, i)) return true;
    return false;
}

/// `s` with each "ans" as `with`, into `buf`; null if it doesn't fit.
fn substitute(buf: []u8, s: []const u8, with: []const u8) ?[]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    var i: usize = 0;
    while (i < s.len) {
        if (ansAt(s, i)) {
            w.writeAll(with) catch return null;
            i += 3;
        } else {
            w.writeByte(s[i]) catch return null;
            i += 1;
        }
    }
    return w.buffered();
}

fn unit(sym: []const u8) *const units.Unit {
    for (&units.all) |*u| if (std.mem.eql(u8, u.sym, sym)) return u;
    unreachable;
}

fn expectMath(q: []const u8, last: Last, want: f64, expr: []const u8) !void {
    var buf: [128]u8 = undefined;
    const c = resolve(q, last, &buf) orelse {
        std.debug.print("not a continuation: {s}\n", .{q});
        return error.TestExpectedEqual;
    };
    try std.testing.expectApproxEqAbs(want, c.answer.math, 1e-9);
    try std.testing.expectEqualStrings(expr, c.expr);
}

test "an operator goes on from the last answer" {
    const l: Last = .{ .value = 3072 };
    try expectMath("* 2", l, 6144, "3,072 × 2");
    try expectMath("*2", l, 6144, "3,072 × 2");
    try expectMath("+ 5", l, 3077, "3,072 + 5");
    try expectMath("/ 4", l, 768, "3,072 ÷ 4");
    try expectMath("^ 2", l, 9437184, "3,072 ^ 2");
    try expectMath("- 10%", l, 2764.8, "3,072 − 10%");
    try expectMath("+ 5 * 2", l, 3082, "3,072 + 5 * 2");
    try expectMath("× 3", l, 9216, "3,072 × 3");
    try expectMath("-5", l, 3067, "3,072 − 5");
    // A negative answer stays one number: (-5)^2, not -(5^2).
    try expectMath("^ 2", .{ .value = -5 }, 25, "-5 ^ 2");
    // The exact value, not the one shown.
    try expectMath("* 3", .{ .value = 1.0 / 3.0 }, 1, "0.3333333333 × 3");
    var buf: [128]u8 = undefined;
    for ([_][]const u8{ "+", "* safari", "- ", "+1 555 123 4567", "/ 0" }) |q| {
        try std.testing.expect(resolve(q, l, &buf) == null);
    }
}

test "a minus is a negative number first" {
    try std.testing.expect(leads("+ 5"));
    try std.testing.expect(leads("*2"));
    try std.testing.expect(leads("- 5"));
    try std.testing.expect(leads("− 5"));
    try std.testing.expect(!leads("-5"));
    try std.testing.expect(!leads("-2*2"));
    try std.testing.expect(!leads("-40 c to f"));
    try std.testing.expect(!leads("5 + 5"));
    try std.testing.expect(!leads("safari"));
}

test "ans names the last answer" {
    const l: Last = .{ .value = 3072 };
    try expectMath("ans * 1.08", l, 3317.76, "3,072 * 1.08");
    try expectMath("sqrt(ans)", .{ .value = 16 }, 4, "sqrt(16)");
    try expectMath("ANS / 2 + ans", l, 4608, "3,072 / 2 + 3,072");
    var buf: [128]u8 = undefined;
    const c = resolve("ans km to mi", .{ .value = 5 }, &buf).?;
    var ab: [64]u8 = undefined;
    try std.testing.expectEqualStrings("3.107 mi", units.amount(&ab, c.answer.conversion.value, c.answer.conversion.to));
    try std.testing.expectEqualStrings("5 km", units.source(&ab, &c.answer.conversion));
    // Alone, or inside another word, it is no math.
    for ([_][]const u8{ "ans", "answers * 2", "fans * 2", "ans km" }) |q| {
        try std.testing.expect(resolve(q, l, &buf) == null);
    }
}

test "after a conversion, a unit takes its amount onward" {
    const mi = unit("mi");
    const l: Last = .{ .value = units.parse("5 km to miles").?.value, .unit = mi };
    var buf: [128]u8 = undefined;
    var ab: [64]u8 = undefined;
    const c = resolve("to ft", l, &buf).?;
    try std.testing.expectEqualStrings("16,404 ft", units.amount(&ab, c.answer.conversion.value, c.answer.conversion.to));
    try std.testing.expectEqualStrings("3.107 mi", units.source(&ab, &c.answer.conversion));
    try std.testing.expect(resolve("in km", l, &buf) != null);
    try std.testing.expect(resolve("→ m", l, &buf) != null);
    // A cup goes on to fluid ounces, as "1 cup to oz" does.
    const cup = resolve("to oz", .{ .value = 1, .unit = unit("cup") }, &buf).?;
    try std.testing.expectEqualStrings("8 fl oz", units.amount(&ab, cup.answer.conversion.value, cup.answer.conversion.to));
    // A unit alone, another dimension, the same unit, or a plain number: none.
    for ([_][]const u8{ "ft", "to kg", "to mi", "to", "to safari" }) |q| {
        try std.testing.expect(resolve(q, l, &buf) == null);
    }
    try std.testing.expect(resolve("to ft", .{ .value = 5 }, &buf) == null);
    try std.testing.expect(!continues("to ft", null));
    try std.testing.expect(continues("to ft", l));
}
