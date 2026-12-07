//! Units typed into the bar, converted offline: "5 km to miles", "72 f in
//! c", "5 ft 3 in to cm", "1.5 gb to mb", "10 mph to km/h". Each factor is
//! its definition's own number (an inch is 0.0254 m, a pound 0.45359237 kg),
//! so the only error is an f64's. A query converts only with an amount, its
//! unit and a unit to convert to: "5 m", "ft" or "in" alone stay searches.
//! No unit is a currency code, so "100 cad to cup" is neither.
const std = @import("std");
const calc = @import("calc.zig");

pub const Dim = enum {
    length,
    mass,
    volume,
    area,
    speed,
    temperature,
    data,
    time,
    pressure,
    energy,

    /// The chip under amounts of several units ("5 ft 3 in").
    pub fn label(d: Dim) []const u8 {
        return switch (d) {
            .length => "Length",
            .mass => "Weight",
            .volume => "Volume",
            .area => "Area",
            .speed => "Speed",
            .temperature => "Temperature",
            .data => "Data",
            .time => "Time",
            .pressure => "Pressure",
            .energy => "Energy",
        };
    }
};

pub const Unit = struct {
    dim: Dim,
    /// One of it is `mul / div` of its dimension's base: m, kg, L, m², m/s,
    /// °C, byte, s, Pa, J. A ratio, so 5/9 and 1/3.6 aren't rounded twice.
    mul: f64,
    div: f64 = 1,
    /// Added before scaling: temperatures only (°F's zero is 32 under °C's).
    offset: f64 = 0,
    /// Shown after an amount ("km"); `plural` when the amount isn't 1.
    sym: []const u8,
    plural: []const u8 = "",
    /// The chip under it.
    name: []const u8,
    /// What may be typed for it, lower case, as is.
    abbr: []const []const u8 = &.{},
    /// Words, which may also take an s ("miles", "litres").
    words: []const []const u8 = &.{},
};

// US customary volumes, from the US fluid ounce (1/128 of the US liquid
// gallon of 231 cubic inches = 3.785411784 L; not the imperial 4.54609 L).
const fl_oz: f64 = 0.0295735295625;

/// Data: k, M, G, T, P are powers of 1000 (1 GB = 10^9 bytes, as macOS and
/// drive makers count), Ki, Mi, Gi, Ti, Pi powers of 1024. Case doesn't
/// matter, so "mb" is a megabyte and "b" a byte; bits are spelt "bit".
pub const all = [_]Unit{
    // Length (m)
    .{ .dim = .length, .mul = 0.001, .sym = "mm", .name = "Millimeters", .abbr = &.{"mm"}, .words = &.{ "millimeter", "millimetre" } },
    .{ .dim = .length, .mul = 0.01, .sym = "cm", .name = "Centimeters", .abbr = &.{"cm"}, .words = &.{ "centimeter", "centimetre" } },
    .{ .dim = .length, .mul = 1, .sym = "m", .name = "Meters", .abbr = &.{"m"}, .words = &.{ "meter", "metre" } },
    .{ .dim = .length, .mul = 1000, .sym = "km", .name = "Kilometers", .abbr = &.{ "km", "kms" }, .words = &.{ "kilometer", "kilometre" } },
    .{ .dim = .length, .mul = 0.0254, .sym = "in", .name = "Inches", .abbr = &.{ "in", "inches", "\"", "″" }, .words = &.{"inch"} },
    .{ .dim = .length, .mul = 0.3048, .sym = "ft", .name = "Feet", .abbr = &.{ "ft", "foot", "feet", "'", "′" } },
    .{ .dim = .length, .mul = 0.9144, .sym = "yd", .name = "Yards", .abbr = &.{ "yd", "yds" }, .words = &.{"yard"} },
    .{ .dim = .length, .mul = 1609.344, .sym = "mi", .name = "Miles", .abbr = &.{"mi"}, .words = &.{"mile"} },
    .{ .dim = .length, .mul = 1852, .sym = "nmi", .name = "Nautical miles", .abbr = &.{"nmi"}, .words = &.{"nautical mile"} },
    // Mass (kg)
    .{ .dim = .mass, .mul = 0.000001, .sym = "mg", .name = "Milligrams", .abbr = &.{"mg"}, .words = &.{ "milligram", "milligramme" } },
    .{ .dim = .mass, .mul = 0.001, .sym = "g", .name = "Grams", .abbr = &.{"g"}, .words = &.{ "gram", "gramme" } },
    .{ .dim = .mass, .mul = 1, .sym = "kg", .name = "Kilograms", .abbr = &.{ "kg", "kgs" }, .words = &.{ "kilogram", "kilogramme", "kilo" } },
    .{ .dim = .mass, .mul = 1000, .sym = "t", .name = "Metric tons", .abbr = &.{"t"}, .words = &.{ "tonne", "metric ton" } },
    .{ .dim = .mass, .mul = 0.028349523125, .sym = "oz", .name = "Ounces", .abbr = &.{"oz"}, .words = &.{"ounce"} },
    .{ .dim = .mass, .mul = 0.45359237, .sym = "lb", .name = "Pounds", .abbr = &.{ "lb", "lbs" }, .words = &.{"pound"} },
    .{ .dim = .mass, .mul = 6.35029318, .sym = "st", .name = "Stone", .abbr = &.{"st"}, .words = &.{"stone"} },
    // Volume (L)
    .{ .dim = .volume, .mul = 0.001, .sym = "mL", .name = "Milliliters", .abbr = &.{"ml"}, .words = &.{ "milliliter", "millilitre" } },
    .{ .dim = .volume, .mul = 0.01, .sym = "cL", .name = "Centiliters", .abbr = &.{"cl"}, .words = &.{ "centiliter", "centilitre" } },
    .{ .dim = .volume, .mul = 0.1, .sym = "dL", .name = "Deciliters", .abbr = &.{"dl"}, .words = &.{ "deciliter", "decilitre" } },
    .{ .dim = .volume, .mul = 1, .sym = "L", .name = "Liters", .abbr = &.{"l"}, .words = &.{ "liter", "litre" } },
    .{ .dim = .volume, .mul = 1000, .sym = "m³", .name = "Cubic meters", .abbr = &.{ "m3", "m³" }, .words = &.{ "cubic meter", "cubic metre" } },
    .{ .dim = .volume, .mul = fl_oz / 6, .sym = "tsp", .name = "US teaspoons", .abbr = &.{"tsp"}, .words = &.{"teaspoon"} },
    .{ .dim = .volume, .mul = fl_oz / 2, .sym = "tbsp", .name = "US tablespoons", .abbr = &.{ "tbsp", "tbs" }, .words = &.{"tablespoon"} },
    .{ .dim = .volume, .mul = fl_oz, .sym = "fl oz", .name = "US fluid ounces", .abbr = &.{ "fl oz", "floz" }, .words = &.{"fluid ounce"} },
    .{ .dim = .volume, .mul = fl_oz * 8, .sym = "cup", .plural = "cups", .name = "US cups", .words = &.{"cup"} },
    .{ .dim = .volume, .mul = fl_oz * 16, .sym = "pt", .name = "US pints", .abbr = &.{"pt"}, .words = &.{"pint"} },
    .{ .dim = .volume, .mul = fl_oz * 32, .sym = "qt", .name = "US quarts", .abbr = &.{"qt"}, .words = &.{"quart"} },
    .{ .dim = .volume, .mul = 3.785411784, .sym = "gal", .name = "US gallons", .abbr = &.{"gal"}, .words = &.{"gallon"} },
    // Area (m²)
    .{ .dim = .area, .mul = 0.0001, .sym = "cm²", .name = "Square centimeters", .abbr = &.{ "cm2", "cm²", "sq cm" }, .words = &.{ "square centimeter", "square centimetre" } },
    .{ .dim = .area, .mul = 1, .sym = "m²", .name = "Square meters", .abbr = &.{ "m2", "m²", "sq m", "sqm" }, .words = &.{ "square meter", "square metre" } },
    .{ .dim = .area, .mul = 1_000_000, .sym = "km²", .name = "Square kilometers", .abbr = &.{ "km2", "km²", "sq km" }, .words = &.{ "square kilometer", "square kilometre" } },
    .{ .dim = .area, .mul = 0.00064516, .sym = "in²", .name = "Square inches", .abbr = &.{ "in2", "in²", "sq in", "square inches" }, .words = &.{"square inch"} },
    .{ .dim = .area, .mul = 0.09290304, .sym = "ft²", .name = "Square feet", .abbr = &.{ "ft2", "ft²", "sq ft", "sqft", "square foot", "square feet" } },
    .{ .dim = .area, .mul = 0.83612736, .sym = "yd²", .name = "Square yards", .abbr = &.{ "yd2", "yd²", "sq yd" }, .words = &.{"square yard"} },
    .{ .dim = .area, .mul = 2_589_988.110336, .sym = "mi²", .name = "Square miles", .abbr = &.{ "mi2", "mi²", "sq mi" }, .words = &.{"square mile"} },
    // The international acre: 43,560 international square feet.
    .{ .dim = .area, .mul = 4046.8564224, .sym = "acre", .plural = "acres", .name = "Acres", .abbr = &.{"ac"}, .words = &.{"acre"} },
    .{ .dim = .area, .mul = 10_000, .sym = "ha", .name = "Hectares", .abbr = &.{"ha"}, .words = &.{"hectare"} },
    // Speed (m/s)
    .{ .dim = .speed, .mul = 1, .sym = "m/s", .name = "Meters per second", .abbr = &.{ "m/s", "mps", "meters per second", "metres per second" } },
    .{ .dim = .speed, .mul = 1000, .div = 3600, .sym = "km/h", .name = "Kilometers per hour", .abbr = &.{ "km/h", "kmh", "kph", "kmph", "km per hour", "kilometers per hour", "kilometres per hour", "kilometer per hour", "kilometre per hour" } },
    .{ .dim = .speed, .mul = 1609.344, .div = 3600, .sym = "mph", .name = "Miles per hour", .abbr = &.{ "mph", "mi/h", "miles per hour", "mile per hour" } },
    .{ .dim = .speed, .mul = 1852, .div = 3600, .sym = "kn", .name = "Knots", .abbr = &.{ "kn", "kt", "kts" }, .words = &.{"knot"} },
    .{ .dim = .speed, .mul = 0.3048, .sym = "ft/s", .name = "Feet per second", .abbr = &.{ "ft/s", "feet per second", "foot per second" } },
    // Temperature (°C)
    .{ .dim = .temperature, .mul = 1, .sym = "°C", .name = "Celsius", .abbr = &.{ "c", "°c", "ºc", "degc", "celsius", "centigrade" } },
    .{ .dim = .temperature, .mul = 5, .div = 9, .offset = -32, .sym = "°F", .name = "Fahrenheit", .abbr = &.{ "f", "°f", "ºf", "degf", "fahrenheit" } },
    .{ .dim = .temperature, .mul = 1, .offset = -273.15, .sym = "K", .name = "Kelvin", .abbr = &.{"k"}, .words = &.{"kelvin"} },
    // Data (byte)
    .{ .dim = .data, .mul = 0.125, .sym = "bit", .plural = "bits", .name = "Bits", .words = &.{"bit"} },
    .{ .dim = .data, .mul = 125, .sym = "kbit", .name = "Kilobits", .abbr = &.{ "kbit", "kbits" }, .words = &.{"kilobit"} },
    .{ .dim = .data, .mul = 125_000, .sym = "Mbit", .name = "Megabits", .abbr = &.{ "mbit", "mbits" }, .words = &.{"megabit"} },
    .{ .dim = .data, .mul = 125_000_000, .sym = "Gbit", .name = "Gigabits", .abbr = &.{ "gbit", "gbits" }, .words = &.{"gigabit"} },
    .{ .dim = .data, .mul = 1, .sym = "B", .name = "Bytes", .abbr = &.{"b"}, .words = &.{"byte"} },
    .{ .dim = .data, .mul = 1e3, .sym = "kB", .name = "Kilobytes", .abbr = &.{"kb"}, .words = &.{"kilobyte"} },
    .{ .dim = .data, .mul = 1e6, .sym = "MB", .name = "Megabytes", .abbr = &.{"mb"}, .words = &.{"megabyte"} },
    .{ .dim = .data, .mul = 1e9, .sym = "GB", .name = "Gigabytes", .abbr = &.{"gb"}, .words = &.{"gigabyte"} },
    .{ .dim = .data, .mul = 1e12, .sym = "TB", .name = "Terabytes", .abbr = &.{"tb"}, .words = &.{"terabyte"} },
    .{ .dim = .data, .mul = 1e15, .sym = "PB", .name = "Petabytes", .abbr = &.{"pb"}, .words = &.{"petabyte"} },
    .{ .dim = .data, .mul = 1024, .sym = "KiB", .name = "Kibibytes", .abbr = &.{"kib"}, .words = &.{"kibibyte"} },
    .{ .dim = .data, .mul = 1024 * 1024, .sym = "MiB", .name = "Mebibytes", .abbr = &.{"mib"}, .words = &.{"mebibyte"} },
    .{ .dim = .data, .mul = 1024 * 1024 * 1024, .sym = "GiB", .name = "Gibibytes", .abbr = &.{"gib"}, .words = &.{"gibibyte"} },
    .{ .dim = .data, .mul = 1024 * 1024 * 1024 * 1024, .sym = "TiB", .name = "Tebibytes", .abbr = &.{"tib"}, .words = &.{"tebibyte"} },
    .{ .dim = .data, .mul = 1024 * 1024 * 1024 * 1024 * 1024, .sym = "PiB", .name = "Pebibytes", .abbr = &.{"pib"}, .words = &.{"pebibyte"} },
    // Time (s). No months or years: their lengths vary.
    .{ .dim = .time, .mul = 0.001, .sym = "ms", .name = "Milliseconds", .abbr = &.{ "ms", "msec", "msecs" }, .words = &.{"millisecond"} },
    .{ .dim = .time, .mul = 1, .sym = "s", .name = "Seconds", .abbr = &.{ "s", "sec", "secs" }, .words = &.{"second"} },
    .{ .dim = .time, .mul = 60, .sym = "min", .name = "Minutes", .abbr = &.{ "min", "mins" }, .words = &.{"minute"} },
    .{ .dim = .time, .mul = 3600, .sym = "h", .name = "Hours", .abbr = &.{ "h", "hr", "hrs" }, .words = &.{"hour"} },
    .{ .dim = .time, .mul = 86_400, .sym = "day", .plural = "days", .name = "Days", .abbr = &.{"d"}, .words = &.{"day"} },
    .{ .dim = .time, .mul = 604_800, .sym = "wk", .plural = "wks", .name = "Weeks", .abbr = &.{ "wk", "wks" }, .words = &.{"week"} },
    // Pressure (Pa)
    .{ .dim = .pressure, .mul = 1, .sym = "Pa", .name = "Pascals", .abbr = &.{"pa"}, .words = &.{"pascal"} },
    .{ .dim = .pressure, .mul = 100, .sym = "hPa", .name = "Hectopascals", .abbr = &.{ "hpa", "mbar" }, .words = &.{ "hectopascal", "millibar" } },
    .{ .dim = .pressure, .mul = 1000, .sym = "kPa", .name = "Kilopascals", .abbr = &.{"kpa"}, .words = &.{"kilopascal"} },
    .{ .dim = .pressure, .mul = 100_000, .sym = "bar", .name = "Bar", .words = &.{"bar"} },
    .{ .dim = .pressure, .mul = 101_325, .sym = "atm", .name = "Atmospheres", .abbr = &.{"atm"}, .words = &.{"atmosphere"} },
    // A pound-force (0.45359237 kg × 9.80665 m/s²) on a square inch.
    .{ .dim = .pressure, .mul = 0.45359237 * 9.80665, .div = 0.00064516, .sym = "psi", .name = "Pounds per square inch", .abbr = &.{"psi"} },
    .{ .dim = .pressure, .mul = 133.322387415, .sym = "mmHg", .name = "Millimeters of mercury", .abbr = &.{"mmhg"} },
    // Energy (J). A calorie is the thermochemical one (4.184 J); food's
    // Calorie is the kcal.
    .{ .dim = .energy, .mul = 1, .sym = "J", .name = "Joules", .abbr = &.{"j"}, .words = &.{"joule"} },
    .{ .dim = .energy, .mul = 1000, .sym = "kJ", .name = "Kilojoules", .abbr = &.{"kj"}, .words = &.{"kilojoule"} },
    .{ .dim = .energy, .mul = 4.184, .sym = "cal", .name = "Calories", .abbr = &.{"cal"}, .words = &.{"calorie"} },
    .{ .dim = .energy, .mul = 4184, .sym = "kcal", .name = "Kilocalories", .abbr = &.{"kcal"}, .words = &.{"kilocalorie"} },
    .{ .dim = .energy, .mul = 3600, .sym = "Wh", .name = "Watt-hours", .abbr = &.{"wh"}, .words = &.{ "watt-hour", "watt hour" } },
    .{ .dim = .energy, .mul = 3_600_000, .sym = "kWh", .name = "Kilowatt-hours", .abbr = &.{"kwh"}, .words = &.{ "kilowatt-hour", "kilowatt hour" } },
    .{ .dim = .energy, .mul = 1055.05585262, .sym = "BTU", .name = "British thermal units", .abbr = &.{"btu"} },
};

/// "5 ft 3 in": at most this many amounts are summed.
pub const max_parts = 4;

pub const Part = struct { amount: f64, unit: *const Unit };

pub const Conversion = struct {
    parts: [max_parts]Part = undefined,
    n: usize = 0,
    to: *const Unit,
    /// The answer, in `to`.
    value: f64,

    pub fn slice(cv: *const Conversion) []const Part {
        return cv.parts[0..cv.n];
    }

    /// The chip under what was typed: its unit's name, or what several
    /// measure ("Length").
    pub fn fromName(cv: *const Conversion) []const u8 {
        return if (cv.n == 1) cv.parts[0].unit.name else cv.parts[0].unit.dim.label();
    }
};

/// The connecting words, as currency.zig takes them, and arrows.
const joins = [_][]const u8{ "into", "to", "in", "as", "->", "→" };

/// The longest unit named at the start of `s`, and how many bytes name it.
/// A name must end where a word does: "m" isn't the start of "meow".
fn unitAt(s: []const u8) ?struct { unit: *const Unit, len: usize } {
    var best: ?*const Unit = null;
    var best_len: usize = 0;
    for (&all) |*u| {
        for (u.abbr) |a| {
            if (a.len > best_len and named(s, a, false)) {
                best = u;
                best_len = a.len;
            }
        }
        for (u.words) |w| {
            if (w.len + 1 > best_len and named(s, w, true)) {
                best = u;
                best_len = w.len + 1;
            } else if (w.len > best_len and named(s, w, false)) {
                best = u;
                best_len = w.len;
            }
        }
    }
    const u = best orelse return null;
    return .{ .unit = u, .len = best_len };
}

/// Whether `s` starts with `name` (ASCII case folded), plus an s when
/// `plural`, as a whole word.
fn named(s: []const u8, name: []const u8, plural: bool) bool {
    const n = name.len + @intFromBool(plural);
    if (s.len < n or !std.ascii.eqlIgnoreCase(s[0..name.len], name)) return false;
    if (plural and std.ascii.toLower(s[name.len]) != 's') return false;
    return s.len == n or !std.ascii.isAlphabetic(s[n]);
}

/// Where a unit's name may begin, ending an amount.
fn unitStart(s: []const u8) bool {
    if (s.len == 0) return false;
    if (std.ascii.isAlphabetic(s[0]) or s[0] == '\'' or s[0] == '"') return true;
    for ([_][]const u8{ "°", "º", "′", "″" }) |m| if (std.mem.startsWith(u8, s, m)) return true;
    return false;
}

/// The amount at the start of `s` ("5", "-40", "1,000", "1.5e3", "(2+3)"),
/// and its length: everything up to a unit's name.
fn amountAt(s: []const u8) ?struct { value: f64, len: usize } {
    var i: usize = 0;
    while (i < s.len and !unitStart(s[i..])) : (i += 1) {
        // 1.5e3: an exponent, not a unit.
        if (i + 1 < s.len and (s[i + 1] == 'e' or s[i + 1] == 'E') and std.ascii.isDigit(s[i]) and i + 2 < s.len and
            (std.ascii.isDigit(s[i + 2]) or ((s[i + 2] == '-' or s[i + 2] == '+') and i + 3 < s.len and std.ascii.isDigit(s[i + 3]))))
            i += 2;
    }
    const text = std.mem.trim(u8, s[0..i], " \t");
    if (text.len == 0) return null;
    // Thousands' commas, as currency.zig reads them.
    var buf: [64]u8 = undefined;
    var n: usize = 0;
    for (text) |ch| {
        if (ch == ',') continue;
        if (n == buf.len) return null;
        buf[n] = ch;
        n += 1;
    }
    const v = calc.value(buf[0..n]) orelse return null;
    return .{ .value = v, .len = i };
}

/// `query` as a conversion, or null. Forms:
///   5 km to miles     5km in mi      72 f in c      10 mph km/h
///   5 ft 3 in to cm   5'3" in cm     (2+3) km to mi
pub fn parse(query: []const u8) ?Conversion {
    var rest = std.mem.trim(u8, query, " \t=?");
    var cv: Conversion = .{ .to = undefined, .value = 0 };
    while (cv.n < max_parts) {
        const a = amountAt(rest) orelse return null;
        rest = rest[a.len..];
        const u = unitAt(rest) orelse return null;
        if (cv.n > 0 and u.unit.dim != cv.parts[0].unit.dim) return null;
        cv.parts[cv.n] = .{ .amount = a.value, .unit = u.unit };
        cv.n += 1;
        rest = std.mem.trim(u8, rest[u.len..], " \t");
        if (rest.len == 0) return null;
        // What it's converted to: after a join ("in cm"), or alone ("cm").
        var to = target(rest) orelse continue;
        // "12 oz to ml": an ounce beside a volume is a fluid ounce.
        if (cv.n == 1 and to.dim != cv.parts[0].unit.dim) {
            if (to.dim == .volume) cv.parts[0].unit = fluid(cv.parts[0].unit);
            if (cv.parts[0].unit.dim == .volume) to = fluid(to);
        }
        const from = cv.parts[0].unit;
        if (to.dim != from.dim) return null;
        // Temperatures don't add up: "5 c 3 f" is no amount.
        if (cv.n > 1 and from.dim == .temperature) return null;
        if (cv.n == 1 and to == from) return null;
        cv.to = to;
        cv.value = convert(cv.slice(), to);
        if (std.math.isNan(cv.value) or std.math.isInf(cv.value)) return null;
        return cv;
    }
    return null;
}

/// `amount` of `from`, an answer already had, taken on to the unit `query`
/// names after a join: "to ft", "in cm", "→ km". The join is needed: "ft"
/// alone stays a search.
pub fn onward(query: []const u8, amount_in: f64, from_in: *const Unit) ?Conversion {
    const s = std.mem.trim(u8, query, " \t=?");
    const rest = for (joins) |w| {
        if (s.len <= w.len or !std.ascii.eqlIgnoreCase(s[0..w.len], w)) continue;
        if (std.ascii.isAlphabetic(w[0]) and s[w.len] != ' ' and s[w.len] != '\t') continue;
        break std.mem.trim(u8, s[w.len..], " \t");
    } else return null;
    var to = whole(rest) orelse return null;
    var from = from_in;
    if (to.dim != from.dim) {
        if (to.dim == .volume) from = fluid(from);
        if (from.dim == .volume) to = fluid(to);
    }
    if (to.dim != from.dim or to == from) return null;
    var cv: Conversion = .{ .to = to, .value = 0 };
    cv.parts[0] = .{ .amount = amount_in, .unit = from };
    cv.n = 1;
    cv.value = convert(cv.slice(), to);
    if (std.math.isNan(cv.value) or std.math.isInf(cv.value)) return null;
    return cv;
}

/// `s` as the unit converted to, all of it: "cm", "in cm", "to km/h".
fn target(s: []const u8) ?*const Unit {
    for (joins) |w| {
        if (s.len <= w.len or !std.ascii.eqlIgnoreCase(s[0..w.len], w)) continue;
        // A word needs a space after it; an arrow doesn't.
        if (std.ascii.isAlphabetic(w[0]) and s[w.len] != ' ' and s[w.len] != '\t') continue;
        if (whole(std.mem.trim(u8, s[w.len..], " \t"))) |u| return u;
    }
    return whole(s);
}

/// The fluid ounce for an ounce, else `u`.
fn fluid(u: *const Unit) *const Unit {
    if (!std.mem.eql(u8, u.sym, "oz")) return u;
    for (&all) |*f| if (std.mem.eql(u8, f.sym, "fl oz")) return f;
    unreachable;
}

fn whole(s: []const u8) ?*const Unit {
    const u = unitAt(s) orelse return null;
    return if (u.len == s.len) u.unit else null;
}

fn convert(parts: []const Part, to: *const Unit) f64 {
    var base: f64 = 0;
    for (parts) |p| base += (p.amount + p.unit.offset) * p.unit.mul / p.unit.div;
    return base * to.div / to.mul - to.offset;
}

/// `v` as the card shows it (grouped) or the clipboard takes it: as many
/// digits as say it exactly, up to 12 (1 mi = 1.609344 km), else four
/// significant ones (5 km = 3.107 mi), whole parts never cut; the tiny and
/// the huge as 1.25e-13.
pub fn format(buf: []u8, v: f64, grouped: bool) []const u8 {
    const a = @abs(v);
    if (a == 0) return "0";
    if (a < 1e-6 or a >= 1e15) {
        var e: i32 = @intFromFloat(@floor(std.math.log10(a)));
        var m = a / std.math.pow(f64, 10, @floatFromInt(e));
        // 9.99996e5 reads 1e6, not 10e5.
        if (std.mem.eql(u8, plain(buf, m, false), "10")) {
            m /= 10;
            e += 1;
        }
        var mb: [32]u8 = undefined;
        const ms = plain(&mb, m, false);
        return std.fmt.bufPrint(buf, "{s}{s}e{d}", .{ if (v < 0) "-" else "", ms, e }) catch "";
    }
    if (v < 0) {
        if (buf.len < 2) return "";
        buf[0] = '-';
        return buf[0 .. 1 + plain(buf[1..], a, grouped).len];
    }
    return plain(buf, a, grouped);
}

/// `a` (above 0, below 10^15) with the digits `format` keeps.
fn plain(buf: []u8, a: f64, grouped: bool) []const u8 {
    const e: i32 = @intFromFloat(@floor(std.math.log10(a)));
    var dec: i32 = @max(0, 3 - e);
    var d: i32 = 0;
    // Exact: within a few of an f64's last bits of a short decimal.
    while (d <= 17 and e + 1 + d <= 12) : (d += 1) {
        const p = std.math.pow(f64, 10, @floatFromInt(d));
        if (@abs(@round(a * p) / p - a) <= a * 1e-14) {
            dec = d;
            break;
        }
    }
    const p = std.math.pow(f64, 10, @floatFromInt(dec));
    const scaled: u64 = @intFromFloat(@round(a * p));
    const unit: u64 = @intFromFloat(p);
    const whole_part = calc.format(buf, @floatFromInt(scaled / unit), grouped);
    var o = whole_part.len;
    var frac = scaled % unit;
    if (frac == 0) return buf[0..o];
    // The fraction, zero-padded to `dec` digits, its trailing zeros dropped.
    var digits: [20]u8 = undefined;
    var k: usize = @intCast(dec);
    while (k > 0) : (k -= 1) {
        digits[k - 1] = '0' + @as(u8, @intCast(frac % 10));
        frac /= 10;
    }
    var len: usize = @intCast(dec);
    while (len > 0 and digits[len - 1] == '0') len -= 1;
    if (o + 1 + len > buf.len) return buf[0..o];
    buf[o] = '.';
    @memcpy(buf[o + 1 ..][0..len], digits[0..len]);
    o += 1 + len;
    return buf[0..o];
}

/// An amount and its unit, as written: "3.107 mi", "22.22°C", "2 cups".
pub fn amount(buf: []u8, v: f64, u: *const Unit) []const u8 {
    var nb: [48]u8 = undefined;
    const n = format(&nb, v, true);
    const sym = if (u.plural.len > 0 and !std.mem.eql(u8, n, "1")) u.plural else u.sym;
    const glued = std.mem.startsWith(u8, sym, "°");
    return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ n, if (glued) "" else " ", sym }) catch "";
}

/// What was typed, read back: "5 ft 3 in", "72°F".
pub fn source(buf: []u8, cv: *const Conversion) []const u8 {
    var o: usize = 0;
    for (cv.slice(), 0..) |p, i| {
        if (i > 0) {
            if (o == buf.len) break;
            buf[o] = ' ';
            o += 1;
        }
        o += amount(buf[o..], p.amount, p.unit).len;
    }
    return buf[0..o];
}

/// The answer as the clipboard takes it: the number, ungrouped, as shown.
pub fn copy(buf: []u8, query: []const u8) ?[]const u8 {
    const cv = parse(query) orelse return null;
    return format(buf, cv.value, false);
}

fn expectConverts(q: []const u8, want: []const u8) !void {
    const cv = parse(q) orelse {
        std.debug.print("not a conversion: {s}\n", .{q});
        return error.TestExpectedEqual;
    };
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(want, amount(&buf, cv.value, cv.to));
}

test "conversions answer with their definitions' numbers" {
    // Length
    try expectConverts("5 km to miles", "3.107 mi");
    try expectConverts("5km in mi", "3.107 mi");
    try expectConverts("1 mi to km", "1.609344 km");
    try expectConverts("1 inch to cm", "2.54 cm");
    try expectConverts("12 inches in ft", "1 ft");
    try expectConverts("3 feet to m", "0.9144 m");
    try expectConverts("1 yard in inches", "36 in");
    try expectConverts("1 nautical mile to m", "1,852 m");
    try expectConverts("2 nautical miles to km", "3.704 km");
    try expectConverts("1000 MM IN M", "1 m");
    try expectConverts("1 kilometre to metres", "1,000 m");
    try expectConverts("1 kilometer to meters", "1,000 m");
    // Mass
    try expectConverts("1 lb to kg", "0.45359237 kg");
    try expectConverts("1 kg to lbs", "2.205 lb");
    try expectConverts("16 oz to lb", "1 lb");
    try expectConverts("1 st to lb", "14 lb");
    try expectConverts("2.5 t to kg", "2,500 kg");
    try expectConverts("500 mg in g", "0.5 g");
    try expectConverts("1 kilo to grams", "1,000 g");
    // Volume, US customary
    try expectConverts("1 gal to l", "3.785411784 L");
    try expectConverts("1 gallon to liters", "3.785411784 L");
    try expectConverts("1 cup to ml", "236.5882365 mL");
    try expectConverts("3 tsp to tbsp", "1 tbsp");
    try expectConverts("2 pints in quarts", "1 qt");
    try expectConverts("4 qt to gal", "1 gal");
    try expectConverts("1 l to cups", "4.227 cups");
    try expectConverts("250 ml to cup", "1.057 cups");
    try expectConverts("1 litre to millilitres", "1,000 mL");
    try expectConverts("8 fl oz to cups", "1 cup");
    // An ounce beside a volume is a fluid one; beside a weight, a weight.
    try expectConverts("12 oz to ml", "354.88235475 mL");
    try expectConverts("1 cup to oz", "8 fl oz");
    try expectConverts("1 oz to g", "28.349523125 g");
    try expectConverts("100 g to oz", "3.527 oz");
    // Area
    try expectConverts("1 acre to m2", "4,046.8564224 m²");
    try expectConverts("43560 sq ft to acres", "1 acre");
    try expectConverts("1 ha to acres", "2.471 acres");
    try expectConverts("100 sq ft to m²", "9.290304 m²");
    try expectConverts("1 km² in ha", "100 ha");
    try expectConverts("1 square mile to acres", "640 acres");
    try expectConverts("1 m2 to square feet", "10.76 ft²");
    // Speed
    try expectConverts("10 mph to km/h", "16.09344 km/h");
    try expectConverts("100 kph to mph", "62.14 mph");
    try expectConverts("1 m/s in km/h", "3.6 km/h");
    try expectConverts("1 knot to km/h", "1.852 km/h");
    try expectConverts("36 km/h to m/s", "10 m/s");
    // Time
    try expectConverts("90 min to h", "1.5 h");
    try expectConverts("1 week in hours", "168 h");
    try expectConverts("1 day to s", "86,400 s");
    try expectConverts("1500 ms to s", "1.5 s");
    try expectConverts("48 h to days", "2 days");
    // Pressure, energy
    try expectConverts("1 atm to kpa", "101.325 kPa");
    try expectConverts("30 psi to bar", "2.068 bar");
    try expectConverts("1 kwh to j", "3,600,000 J");
    try expectConverts("1 kcal to kj", "4.184 kJ");
}

test "temperatures keep their offsets" {
    try expectConverts("72 f in c", "22.22°C");
    try expectConverts("-40 c to f", "-40°F");
    try expectConverts("-40 f to c", "-40°C");
    try expectConverts("100 c to f", "212°F");
    try expectConverts("32 F to C", "0°C");
    try expectConverts("0 c to k", "273.15 K");
    try expectConverts("0 k to c", "-273.15°C");
    try expectConverts("0 kelvin to fahrenheit", "-459.67°F");
    try expectConverts("98.6 °F to °C", "37°C");
    try expectConverts("20 celsius to fahrenheit", "68°F");
    // Temperatures don't add up.
    try std.testing.expect(parse("5 c 3 f to k") == null);
}

test "data counts 1000s and 1024s as named" {
    try expectConverts("1.5 gb to mb", "1,500 MB");
    try expectConverts("1 gib to mib", "1,024 MiB");
    try expectConverts("1 GiB to MB", "1,073.741824 MB");
    try expectConverts("1 tb to gib", "931.3 GiB");
    try expectConverts("1 byte to bits", "8 bits");
    try expectConverts("1 bit to bytes", "0.125 B");
    try expectConverts("100 mbit to mb", "12.5 MB");
    try expectConverts("1 kib to kb", "1.024 kB");
    try expectConverts("1 bit to tb", "1.25e-13 TB");
    try expectConverts("1 pib to bits", "9.007e15 bits");
}

test "amounts may be in parts, or worked out" {
    try expectConverts("5 ft 3 in to cm", "160.02 cm");
    try expectConverts("5ft 3in in cm", "160.02 cm");
    try expectConverts("5'3\" in cm", "160.02 cm");
    try expectConverts("6 ft 1 in to m", "1.8542 m");
    try expectConverts("1 lb 8 oz to kg", "0.680388555 kg");
    try expectConverts("1 h 30 min to min", "90 min");
    try expectConverts("(2+3) km to mi", "3.107 mi");
    try expectConverts("2*5 kg to lb", "22.05 lb");
    try expectConverts("1,000 ft to m", "304.8 m");
    try expectConverts("1e3 m to km", "1 km");
    // No join: "50 EUR GBP" as currency.zig takes it.
    try expectConverts("10 in cm", "25.4 cm");
    try expectConverts("5 ft in", "60 in");
    // Parts read back, and named for what they measure.
    const cv = parse("5 ft 3 in to cm").?;
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("5 ft 3 in", source(&buf, &cv));
    try std.testing.expectEqualStrings("Length", cv.fromName());
    const one = parse("72 f in c").?;
    try std.testing.expectEqualStrings("72°F", source(&buf, &one));
    try std.testing.expectEqualStrings("Fahrenheit", one.fromName());
    try std.testing.expectEqualStrings("Celsius", one.to.name);
    try std.testing.expectEqualStrings("3.107", copy(&buf, "5 km to mi").?);
    try std.testing.expectEqualStrings("3600000", copy(&buf, "1 kwh to j").?);
}

test "searches stay searches" {
    for ([_][]const u8{
        "",               "5 m",            "in",          "ft",          "c",          "f",
        "safari",         "100",            "10 in",       "5 km",        "5 km to",    "5 km to m/",
        "Meter",          "meter",          "km to mi",    "in to cm",    "mail",       "music",
        "maps",           "calendar",       "1password",   "2 in 1",      "3 in 1 printer",
        "7 days to die",  "4 min abs",      "10 to 1",     "1 g to 5 g",  "5 km to km", "1 m to meters",
        "5 m s",          "3 l g",          "5 c 3 f",     "100 USD to EUR", "100 cad to cup",
        "100 usd to c",   "5 km to mi please", "e",        "pi",          "2+2",        "20% of 50",
        "tb",             "gb",             "1 gb",        "m/s",         "sq ft",      "100 sq ft",
        "60 s to minutes ago", "1 x to y",  "5 mm to",     "- km to mi",  "km 5 to mi", "5 km mi km",
    }) |q| {
        if (parse(q) != null) {
            std.debug.print("a conversion: {s}\n", .{q});
            return error.TestUnexpectedResult;
        }
    }
}

test "no unit is named like a currency" {
    const currency = @import("currency.zig");
    for (&all) |*u| {
        for (u.abbr) |a| try std.testing.expect(!currency.isCode(a));
        for (u.words) |w| try std.testing.expect(!currency.isCode(w));
    }
}

test "numbers read as people write them" {
    var buf: [64]u8 = undefined;
    const t = std.testing;
    try t.expectEqualStrings("3.107", format(&buf, 3.1068559611866697, true));
    try t.expectEqualStrings("1,609.344", format(&buf, 1609.344, true));
    try t.expectEqualStrings("1609.344", format(&buf, 1609.344, false));
    // Short decimals are exact and shown whole; the rest to four digits.
    try t.expectEqualStrings("12,345.678", format(&buf, 12345.678, true));
    try t.expectEqualStrings("12,346", format(&buf, 12345.678901234, true));
    try t.expectEqualStrings("0.0003107", format(&buf, 0.000310685596118667, true));
    try t.expectEqualStrings("-17.78", format(&buf, -160.0 / 9.0, true));
    try t.expectEqualStrings("1.25e-13", format(&buf, 1.25e-13, true));
    try t.expectEqualStrings("-3.333e-9", format(&buf, -1.0 / 3.0 * 1e-8, true));
    try t.expectEqualStrings("1e18", format(&buf, 1e18, true));
    try t.expectEqualStrings("1e-7", format(&buf, (1.0 - 1e-13) * 1e-7, true));
    try t.expectEqualStrings("10", format(&buf, 9.99996123456789, true));
    try t.expectEqualStrings("0.333", format(&buf, 0.333, true));
    try t.expectEqualStrings("0.3333", format(&buf, 1.0 / 3.0, true));
    try t.expectEqualStrings("0", format(&buf, 0, true));
    try t.expectEqualStrings("999,999,999,999,999", format(&buf, 999_999_999_999_999, true));
}
