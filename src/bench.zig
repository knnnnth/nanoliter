//! `zig build bench`: what one keystroke costs the matcher, in ns per
//! ranking call. Built ReleaseFast whatever -Doptimize says. The names
//! are made up here, so the numbers don't depend on what this machine
//! has installed.
const std = @import("std");
const search = @import("search.zig");
const apps = @import("apps.zig");

/// A Mac's worth of plausible app names, a few with CJK names and pinyin.
pub const app_names = [_][]const u8{
    "Safari",                   "Mail",                   "Notes",                "Calendar",                "Contacts",
    "Reminders",                "Maps",                   "Photos",               "Messages",                "FaceTime",
    "Music",                    "Podcasts",               "TV",                   "News",                    "Stocks",
    "Weather",                  "Clock",                  "Calculator",           "Preview",                 "TextEdit",
    "Finder",                   "System Settings",        "App Store",            "Books",                   "Home",
    "Freeform",                 "Shortcuts",              "Font Book",            "Chess",                   "Dictionary",
    "Image Capture",            "Mission Control",        "Launchpad",            "Photo Booth",             "QuickTime Player",
    "Stickies",                 "Time Machine",           "Voice Memos",          "Find My",                 "Automator",
    "Activity Monitor",         "AirPort Utility",        "Audio MIDI Setup",     "Bluetooth File Exchange", "Boot Camp Assistant",
    "ColorSync Utility",        "Console",                "Digital Color Meter",  "Disk Utility",            "Grapher",
    "Keychain Access",          "Migration Assistant",    "Screenshot",           "Script Editor",           "System Information",
    "Terminal",                 "VoiceOver Utility",      "Xcode",                "Instruments",             "Simulator",
    "Accessibility Inspector",  "FileMerge",              "Reality Composer",     "Create ML",               "TestFlight",
    "Google Chrome",            "Firefox",                "Microsoft Edge",       "Brave Browser",           "Arc",
    "Opera",                    "Vivaldi",                "Orion",                "Tor Browser",             "DuckDuckGo",
    "Visual Studio Code",       "Cursor",                 "Zed",                  "Sublime Text",            "Nova",
    "BBEdit",                   "CotEditor",              "IntelliJ IDEA",        "PyCharm",                 "WebStorm",
    "GoLand",                   "CLion",                  "RustRover",            "DataGrip",                "Rider",
    "Android Studio",           "Fleet",                  "iTerm",                "Warp",                    "Ghostty",
    "Alacritty",                "kitty",                  "WezTerm",              "Hyper",                   "Tower",
    "GitHub Desktop",           "Fork",                   "Sourcetree",           "Kaleidoscope",            "Postman",
    "Insomnia",                 "Paw",                    "Proxyman",             "Charles",                 "Wireshark",
    "Docker",                   "OrbStack",               "UTM",                  "Parallels Desktop",       "VMware Fusion",
    "VirtualBox",               "TablePlus",              "Sequel Ace",           "Postico",                 "DBeaver",
    "MongoDB Compass",          "Redis Insight",          "Dash",                 "SF Symbols",              "Icon Composer",
    "Slack",                    "Discord",                "Zoom",                 "Microsoft Teams",         "Skype",
    "Telegram",                 "WhatsApp",               "Signal",               "Messenger",               "Element",
    "Webex",                    "Loom",                   "Around",               "Tuple",                   "Pop",
    "Notion",                   "Obsidian",               "Bear",                 "Craft",                   "Evernote",
    "Logseq",                   "Roam Research",          "Ulysses",              "iA Writer",               "Typora",
    "Drafts",                   "Agenda",                 "Things 3",             "OmniFocus",               "Todoist",
    "TickTick",                 "Fantastical",            "BusyCal",              "Cron",                    "Linear",
    "Jira",                     "Trello",                 "Asana",                "ClickUp",                 "Monday",
    "Microsoft Word",           "Microsoft Excel",        "Microsoft PowerPoint", "Microsoft Outlook",       "Microsoft OneNote",
    "OneDrive",                 "Pages",                  "Numbers",              "Keynote",                 "LibreOffice",
    "Google Drive",             "Dropbox",                "Box",                  "pCloud Drive",            "Sync",
    "Adobe Photoshop 2025",     "Adobe Illustrator 2025", "Adobe InDesign 2025",  "Adobe Lightroom Classic", "Adobe Premiere Pro 2025",
    "Adobe After Effects 2025", "Adobe Acrobat Reader",   "Adobe Creative Cloud", "Adobe Bridge 2025",       "Adobe XD",
    "Figma",                    "Sketch",                 "Affinity Designer 2",  "Affinity Photo 2",        "Affinity Publisher 2",
    "Pixelmator Pro",           "Acorn",                  "Procreate Dreams",     "Blender",                 "Cinema 4D",
    "Final Cut Pro",            "Logic Pro",              "GarageBand",           "iMovie",                  "Motion",
    "Compressor",               "MainStage",              "DaVinci Resolve",      "HandBrake",               "OBS",
    "ScreenFlow",               "CleanShot X",            "Kap",                  "Gifox",                   "Audacity",
    "Spotify",                  "Apple Music",            "VLC",                  "IINA",                    "Infuse",
    "Plex",                     "Audio Hijack",           "Loopback",             "SoundSource",             "Fission",
    "1Password",                "Bitwarden",              "KeePassXC",            "Authy",                   "NordVPN",
    "Mullvad VPN",              "Tailscale",              "WireGuard",            "Little Snitch",           "LuLu",
    "Raycast",                  "Alfred 5",               "Bartender 5",          "Ice",                     "Rectangle",
    "Magnet",                   "Moom",                   "BetterTouchTool",      "Karabiner-Elements",      "Hammerspoon",
    "AltTab",                   "Amphetamine",            "Caffeine",             "AppCleaner",              "The Unarchiver",
    "Keka",                     "BetterZip 5",            "DaisyDisk",            "CleanMyMac X",            "Onyx",
    "iStat Menus",              "Stats",                  "Menu Weather",         "Itsycal",                 "Dato",
    "Steam",                    "Epic Games Launcher",    "Battle.net",           "Minecraft",               "League of Legends",
    "CrossOver",                "Whisky",                 "OpenEmu",              "Dolphin",                 "RetroArch",
    "Kindle",                   "Calibre",                "NetNewsWire",          "Reeder",                  "Pocket",
    "Instapaper",               "Feedly",                 "Readwise",             "Zotero",                  "Mendeley Reference Manager",
    "Anki",                     "Duolingo",               "Grammarly Desktop",    "DeepL",                   "Translate",
    "ChatGPT",                  "Claude",                 "Perplexity",           "LM Studio",               "Ollama",
    "Transmit 5",               "Cyberduck",              "FileZilla",            "ForkLift",                "Path Finder",
    "Commander One",            "Hazel",                  "Default Folder X",     "Yoink",                   "Dropover",
    "PDF Expert",               "PDFpen",                 "Skim",                 "Highlights",              "MarginNote 4",
    "Microsoft Remote Desktop", "TeamViewer",             "AnyDesk",              "Screens 5",               "Jump Desktop",
    "Pastebot",                 "Paste",                  "Maccy",                "CopyClip",                "TextExpander",
    "Typinator",                "Espanso",                "PopClip",              "Keyboard Maestro",        "Shottr",
    "Numi",                     "Soulver 3",              "PCalc",                "Calca",                   "Tot",
    "Day One",                  "Journey",                "Streaks",              "Gentler Streak",          "HabitKit",
    "微信",
    "网易云音乐",
    "钉钉",
    "飞书",
    "QQ音乐",
};

/// Pinyin keys for the CJK names above, in order.
const pinyin_keys = [_]struct { []const u8, []const u8 }{
    .{ "微信", "weixin" },
    .{ "网易云音乐", "wangyiyunyinle" },
    .{ "钉钉", "dingding" },
    .{ "飞书", "feishu" },
    .{ "QQ音乐", "qqyinle" },
};

/// Vendors that multiply the list toward 5,000 (a big Linux or Windows menu).
const vendors = [_][]const u8{
    "Adobe",  "Microsoft", "Google", "JetBrains", "Apple",  "Mozilla",  "GNOME", "KDE",
    "Corel",  "Autodesk",  "Oracle", "Intel",     "NVIDIA", "Logitech", "HP",    "Canon",
    "Elgato",
};

const app_queries = [_]struct { []const u8, []const u8 }{
    .{ "1 letter", "s" },
    .{ "3-letter prefix", "saf" },
    .{ "word start", "code" },
    .{ "initials", "vsc" },
    .{ "5-letter subseq", "phtsp" },
    .{ "6-letter typo", "chorme" },
    .{ "8-letter typo", "calandar" },
    .{ "no match", "zqxjv" },
    .{ "non-ASCII", "微信" },
    .{ "pinyin", "weixin" },
};

pub fn buildApps(gpa: std.mem.Allocator, ix: *apps.Index, want: usize) !void {
    const a = ix.arena.allocator();
    var n: usize = 0;
    outer: for (0..vendors.len + 1) |v| {
        for (app_names) |base| {
            if (n == want) break :outer;
            const name = if (v == 0) base else try std.fmt.allocPrint(a, "{s} {s}", .{ vendors[v - 1], base });
            var py: []const u8 = "";
            for (pinyin_keys) |k| if (std.mem.eql(u8, k[0], base)) {
                py = k[1];
            };
            try ix.apps.append(gpa, .{ .name = name, .path = "/Applications/x.app", .folder = "Applications", .pinyin = py });
            try ix.names.append(gpa, name);
            try ix.launches.append(gpa, @intCast((n * 7) % 5));
            try ix.warm.append(gpa, 0);
            try ix.boost.append(gpa, 0);
            n += 1;
        }
    }
    // The counts as kept before recency, carried over (apps.zig `settle`):
    // they lift as they did.
    _ = ix.settle(bench_now);
}

/// A fixed "now" (unix seconds), so runs compare.
pub const bench_now: i64 = 1_800_000_000;

var sink: usize = 0;

/// ns per call: the fastest and the median of several timed batches, each
/// long enough (~25 ms) for the clock not to matter.
fn time(io: std.Io, ctx: anytype, comptime f: fn (@TypeOf(ctx)) usize) [2]f64 {
    var iters: usize = 1;
    while (true) : (iters *= 2) {
        const t0 = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| sink +%= f(ctx);
        const ns = t0.untilNow(io, .awake).toNanoseconds();
        if (ns > 25 * std.time.ns_per_ms) break;
    }
    var runs: [9]f64 = undefined;
    for (&runs) |*out| {
        const t0 = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| sink +%= f(ctx);
        const ns = t0.untilNow(io, .awake).toNanoseconds();
        out.* = @as(f64, @floatFromInt(ns)) / @as(f64, @floatFromInt(iters));
    }
    std.mem.sort(f64, &runs, {}, std.sort.asc(f64));
    return .{ runs[0], runs[runs.len / 2] };
}

const AppCase = struct { q: []const u8, ix: *const apps.Index };
fn runApps(c: AppCase) usize {
    var out: [6]search.Ranked = undefined;
    const n = search.rankApps(c.q, c.ix, c.ix.boost.items, &out);
    var h: usize = n;
    for (out[0..n]) |r| h +%= r.index +% @as(usize, @bitCast(@as(isize, r.match.score)));
    return h;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    std.debug.print("{s:<34} {s:>12} {s:>12}  top hit\n", .{ "case", "min ns/op", "median" });
    for ([_]usize{ app_names.len, 5000 }) |size| {
        var ix = apps.Index.init(gpa);
        defer ix.deinit();
        try buildApps(gpa, &ix, size);
        for (app_queries) |c| try benchApp(io, &ix, c[0], c[1]);
        // A full table of picks (learn.zig), the second row picked for the
        // text typed: the lookup, the look for an entry named exactly that
        // ("TV"), the lift.
        var buf: [16]u8 = undefined;
        for (0..60) |k| ix.picks.teach(gpa, try std.fmt.bufPrint(&buf, "zz{d}", .{k}), "/p", @intCast(k));
        const picked = [_][]const u8{ "saf", "code", "tv" };
        for (picked) |q| {
            var out: [6]search.Ranked = undefined;
            if (search.rankApps(q, &ix, ix.boost.items, &out) > 1) ix.picks.teach(gpa, q, "/Applications/x.app", out[1].index);
        }
        for (picked) |q| try benchApp(io, &ix, "2nd picked", q);
    }
    // The file rows' 4 KB inline paths, at their worst for one tier: 256
    // paths each better than the last (every one shifts the rows), then the
    // answer handed over (a whole list copied).
    const r = time(io, @as(u8, 0), runFileRows);
    std.debug.print("{s:<34} {d:>12.0} {d:>12.0}\n", .{ "files: 256 adds + replace", r[0], r[1] });
    std.mem.doNotOptimizeAway(sink);
}

fn benchApp(io: std.Io, ix: *const apps.Index, what: []const u8, q: []const u8) !void {
    const r = time(io, AppCase{ .q = q, .ix = ix }, runApps);
    var out: [6]search.Ranked = undefined;
    const n = search.rankApps(q, ix, ix.boost.items, &out);
    var label_buf: [64]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buf, "apps {d}: {s} \"{s}\"", .{ ix.names.items.len, what, q });
    std.debug.print("{s:<34} {d:>12.0} {d:>12.0}  {s}\n", .{ label, r[0], r[1], if (n > 0) ix.names.items[out[0].index] else "-" });
}

const files = @import("files.zig");
var paths: [256][32]u8 = undefined;
var lists: [2]files.List = .{ .{}, .{} };
fn runFileRows(_: u8) usize {
    const found = &lists[0];
    for (0..256) |i| {
        const p = std.fmt.bufPrint(&paths[i], "/Users/me/Documents/readme{d}.md", .{i}) catch unreachable;
        found.add(p, false, .{ .score = @intCast(i) });
    }
    lists[1].replace(found);
    return lists[1].n + lists[1].entries[0].len;
}
