//! Math typed into the bar, answered as it's typed: + - * / % ^, × and ÷,
//! parentheses, pi and e, and sqrt, sin, cos, tan, ln, log, abs, and
//! percentages as people say them: "20% of 50", "50 + 10%", "200 * 15%".
//! A query counts as math only with an operator or a function in it, so
//! "42", "e" or "10%" alone stay searches.
const std = @import("std");

pub const Error = error{ Syntax, Domain };

const Parser = struct {
    s: []const u8,
    i: usize = 0,
    /// An operator or a function was seen: this is math, not a name.
    math: bool = false,
    /// The term just read was a percentage alone ("10%"), so + and - take
    /// that share of what's before them: 50 + 10% is 55.
    lone_pct: bool = false,

    fn skip(p: *Parser) void {
        while (p.i < p.s.len and p.s[p.i] == ' ') p.i += 1;
    }

    fn peek(p: *Parser) u8 {
        p.skip();
        return if (p.i < p.s.len) p.s[p.i] else 0;
    }

    /// × and ÷ (UTF-8) read as * and /.
    fn op(p: *Parser, comptime ascii: u8, comptime utf8: []const u8) bool {
        p.skip();
        if (p.i < p.s.len and p.s[p.i] == ascii) {
            p.i += 1;
            return true;
        }
        if (utf8.len > 0 and std.mem.startsWith(u8, p.s[p.i..], utf8)) {
            p.i += utf8.len;
            return true;
        }
        return false;
    }

    fn expr(p: *Parser) Error!f64 {
        var v = try p.term();
        while (true) {
            if (p.op('+', "")) {
                p.math = true;
                const t = try p.term();
                v += if (p.lone_pct) v * t else t;
            } else if (p.op('-', "−")) {
                p.math = true;
                const t = try p.term();
                v -= if (p.lone_pct) v * t else t;
            } else return v;
        }
    }

    fn term(p: *Parser) Error!f64 {
        var v = try p.factor();
        var lone = p.lone_pct;
        while (true) {
            if (p.op('*', "×")) {
                p.math = true;
                v *= try p.factor();
            } else if (p.op('/', "÷")) {
                p.math = true;
                const d = try p.factor();
                if (d == 0) return error.Domain;
                v /= d;
            } else if (p.op('%', "")) {
                p.math = true;
                const d = try p.factor();
                if (d == 0) return error.Domain;
                v = @rem(v, d);
            } else if (lone and p.keyword("of")) {
                // "of" only follows a percentage: "20% of 50", never "3 of 4".
                p.math = true;
                v *= try p.factor();
            } else {
                p.lone_pct = lone;
                return v;
            }
            lone = false;
        }
    }

    /// A power, or a percentage of one: "15%" is 0.15. A % with an operand
    /// after it is the remainder ("7 % 3"), which `term` reads.
    fn factor(p: *Parser) Error!f64 {
        const v = try p.power();
        p.lone_pct = false;
        p.skip();
        if (p.i < p.s.len and p.s[p.i] == '%') {
            var j = p.i + 1;
            while (j < p.s.len and p.s[j] == ' ') j += 1;
            const rest = p.s[j..];
            const operand = rest.len > 0 and (std.ascii.isDigit(rest[0]) or rest[0] == '.' or rest[0] == '(' or
                (std.ascii.isAlphabetic(rest[0]) and !startsWord(rest, "of")));
            if (!operand) {
                p.i += 1;
                p.lone_pct = true;
                return v / 100;
            }
        }
        return v;
    }

    /// `w` as a whole word next, taken if so.
    fn keyword(p: *Parser, comptime w: []const u8) bool {
        p.skip();
        if (!startsWord(p.s[p.i..], w)) return false;
        p.i += w.len;
        return true;
    }

    /// Right-associative: 2^3^2 is 2^9.
    fn power(p: *Parser) Error!f64 {
        const base = try p.unary();
        if (p.op('^', "")) {
            p.math = true;
            return std.math.pow(f64, base, try p.power());
        }
        return base;
    }

    fn unary(p: *Parser) Error!f64 {
        if (p.op('-', "−")) return -(try p.unary());
        if (p.op('+', "")) return p.unary();
        return p.primary();
    }

    fn primary(p: *Parser) Error!f64 {
        const ch = p.peek();
        if (ch == '(') {
            p.i += 1;
            const v = try p.expr();
            if (!p.op(')', "")) return error.Syntax;
            return v;
        }
        if (std.ascii.isDigit(ch) or ch == '.') return p.number();
        if (std.ascii.isAlphabetic(ch)) return p.word();
        return error.Syntax;
    }

    fn number(p: *Parser) Error!f64 {
        const start = p.i;
        while (p.i < p.s.len and (std.ascii.isDigit(p.s[p.i]) or p.s[p.i] == '.' or p.s[p.i] == '_')) p.i += 1;
        // 1e3, 2.5E-4
        if (p.i < p.s.len and (p.s[p.i] == 'e' or p.s[p.i] == 'E') and p.i + 1 < p.s.len and
            (std.ascii.isDigit(p.s[p.i + 1]) or ((p.s[p.i + 1] == '-' or p.s[p.i + 1] == '+') and p.i + 2 < p.s.len and std.ascii.isDigit(p.s[p.i + 2]))))
        {
            p.i += 2;
            while (p.i < p.s.len and std.ascii.isDigit(p.s[p.i])) p.i += 1;
        }
        return std.fmt.parseFloat(f64, p.s[start..p.i]) catch error.Syntax;
    }

    fn word(p: *Parser) Error!f64 {
        const start = p.i;
        while (p.i < p.s.len and std.ascii.isAlphabetic(p.s[p.i])) p.i += 1;
        const w = p.s[start..p.i];
        const eq = std.ascii.eqlIgnoreCase;
        if (eq(w, "pi")) return std.math.pi;
        if (eq(w, "e")) return std.math.e;
        const f = std.meta.stringToEnum(Func, w) orelse return error.Syntax;
        p.math = true;
        if (!p.op('(', "")) return error.Syntax;
        const x = try p.expr();
        if (!p.op(')', "")) return error.Syntax;
        return switch (f) {
            .sqrt => if (x < 0) error.Domain else @sqrt(x),
            .sin => @sin(x),
            .cos => @cos(x),
            .tan => @tan(x),
            .ln => if (x <= 0) error.Domain else @log(x),
            .log => if (x <= 0) error.Domain else @log10(x),
            .abs => @abs(x),
        };
    }
};

const Func = enum { sqrt, sin, cos, tan, ln, log, abs };

fn startsWord(s: []const u8, w: []const u8) bool {
    return s.len >= w.len and std.ascii.eqlIgnoreCase(s[0..w.len], w) and
        (s.len == w.len or !std.ascii.isAlphanumeric(s[w.len]));
}

/// The value of `query` if it is math, or null if it isn't math at all.
/// Math that can't be computed (1/0, a dangling operator) is null too.
pub fn eval(query: []const u8) ?f64 {
    var s = std.mem.trim(u8, query, " =?");
    // "what is 20% of 50": the math after the question.
    for ([_][]const u8{ "what is ", "what's ", "whats " }) |ask| {
        if (s.len > ask.len and std.ascii.startsWithIgnoreCase(s, ask)) {
            s = std.mem.trimStart(u8, s[ask.len..], " ");
            break;
        }
    }
    return run(s, true);
}

/// `s` as plain arithmetic, math or a bare number alike ("12", "(2+3)"):
/// an amount for units.zig.
pub fn value(s: []const u8) ?f64 {
    return run(std.mem.trim(u8, s, " "), false);
}

fn run(s: []const u8, want_math: bool) ?f64 {
    if (s.len == 0) return null;
    var p: Parser = .{ .s = s };
    const v = p.expr() catch return null;
    if (p.peek() != 0 or (want_math and !p.math)) return null;
    if (std.math.isNan(v) or std.math.isInf(v)) return null;
    return v;
}

/// The value as the row shows it and the clipboard takes it: whole numbers
/// with thousands separators ("1,048,576"), others to 10 significant digits.
pub fn format(buf: []u8, v: f64, grouped: bool) []const u8 {
    if (@abs(v) < 1e15 and v == @round(v)) {
        const n: i64 = @intFromFloat(v);
        if (!grouped) return std.fmt.bufPrint(buf, "{d}", .{n}) catch "";
        var digits: [24]u8 = undefined;
        const d = std.fmt.bufPrint(&digits, "{d}", .{@abs(n)}) catch return "";
        var o: usize = 0;
        if (n < 0) {
            buf[o] = '-';
            o += 1;
        }
        for (d, 0..) |ch, i| {
            if (i > 0 and (d.len - i) % 3 == 0) {
                buf[o] = ',';
                o += 1;
            }
            buf[o] = ch;
            o += 1;
        }
        return buf[0..o];
    }
    const s = std.fmt.bufPrint(buf, "{d:.10}", .{v}) catch return "";
    // Trailing zeros of the fraction, then a bare point.
    var end = s.len;
    if (std.mem.indexOfScalar(u8, s, '.') != null) {
        while (end > 0 and s[end - 1] == '0') end -= 1;
        if (end > 0 and s[end - 1] == '.') end -= 1;
    }
    return s[0..end];
}

test "math is answered, names are not" {
    const t = std.testing;
    try t.expectEqual(@as(?f64, 7), eval("1 + 2 * 3"));
    try t.expectEqual(@as(?f64, 9), eval("(1+2)*3"));
    try t.expectEqual(@as(?f64, 512), eval("2^3^2"));
    try t.expectEqual(@as(?f64, 3), eval("sqrt(9)"));
    try t.expectEqual(@as(?f64, 12), eval("3 × 4"));
    try t.expectEqual(@as(?f64, 2.5), eval("10 ÷ 4"));
    try t.expectEqual(@as(?f64, -4), eval("-2*2"));
    try t.expectEqual(@as(?f64, 2000), eval("2e3 + 0"));
    try t.expectEqual(@as(?f64, 1), eval("7 % 3 ="));
    try t.expectEqual(@as(?f64, null), eval("42"));
    try t.expectEqual(@as(?f64, null), eval("safari"));
    try t.expectEqual(@as(?f64, null), eval("e"));
    try t.expectEqual(@as(?f64, null), eval("1/0"));
    try t.expectEqual(@as(?f64, null), eval("2 +"));
    try t.expectEqual(@as(?f64, null), eval("sqrt(-1)"));
}

test "percentages read as they're said" {
    const t = std.testing;
    try t.expectEqual(@as(?f64, 10), eval("20% of 50"));
    try t.expectEqual(@as(?f64, 10), eval("20 % OF 50"));
    try t.expectEqual(@as(?f64, 10), eval("What is 20% of 50?"));
    try t.expectEqual(@as(?f64, 55), eval("50 + 10%"));
    try t.expectEqual(@as(?f64, 45), eval("50 - 10%"));
    try t.expectEqual(@as(?f64, 30), eval("200 * 15%"));
    try t.expectEqual(@as(?f64, 30), eval("15% * 200"));
    try t.expectEqual(@as(?f64, 400), eval("60 / 15%"));
    try t.expectEqual(@as(?f64, 110), eval("(50 + 50) + 10%"));
    try t.expectEqual(@as(?f64, 5.1), eval("10% + 5"));
    // A percentage of a percentage, added.
    try t.expectApproxEqAbs(@as(f64, 1.05), eval("1 + 50% of 10%").?, 1e-12);
    // Still a remainder when an operand follows the %.
    try t.expectEqual(@as(?f64, 1), eval("7 % 3"));
    try t.expectEqual(@as(?f64, 1), eval("7%3"));
    try t.expectEqual(@as(?f64, 1), eval("10 % (3)"));
    // A percentage alone, or "of" without one, is no math.
    try t.expectEqual(@as(?f64, null), eval("10%"));
    try t.expectEqual(@as(?f64, null), eval("100 %"));
    try t.expectEqual(@as(?f64, null), eval("3 of 4"));
    try t.expectEqual(@as(?f64, null), eval("20% of"));
    try t.expectEqual(@as(?f64, null), eval("20% off"));
    try t.expectEqual(@as(?f64, null), eval("what is"));
    try t.expectEqual(@as(?f64, null), eval("what is love"));
    try t.expectEqual(@as(?f64, null), eval("what is 42"));
    // An amount, math or not.
    try t.expectEqual(@as(?f64, 12), value("12"));
    try t.expectEqual(@as(?f64, 5), value(" (2+3) "));
    try t.expectEqual(@as(?f64, null), value("km"));
    try t.expectEqual(@as(?f64, null), value(""));
}

test "values read as people write them" {
    var buf: [64]u8 = undefined;
    const t = std.testing;
    try t.expectEqualStrings("1,048,576", format(&buf, 1048576, true));
    try t.expectEqualStrings("1048576", format(&buf, 1048576, false));
    try t.expectEqualStrings("-1,000", format(&buf, -1000, true));
    try t.expectEqualStrings("2.5", format(&buf, 2.5, true));
    try t.expectEqualStrings("0.3333333333", format(&buf, 1.0 / 3.0, true));
}
