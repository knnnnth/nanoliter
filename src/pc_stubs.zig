//! What the Mac has and Windows and Linux don't yet: clicks passing through
//! the window round the panel (clickthrough.zig; there the window is the
//! panel's size, so there is nothing to pass), and recording a key of one's
//! own (recorder.zig; there the four offered are the choice).
const nanoui = @import("nanoui");

pub const ClickThrough = struct {
    window: ?*nanoui.Window = null,
    height: ?*const f32 = null,
    pub fn start(_: *ClickThrough) void {}
    pub fn stop(_: *ClickThrough) void {}
    pub fn update(_: *ClickThrough) void {}
};

pub const Recorder = struct {
    pub const Got = struct { ctx: *anyopaque, func: *const fn (ctx: *anyopaque, r: @import("shortcut.zig").Recorded) void };
    pub fn active(_: *const Recorder) bool {
        return false;
    }
    pub fn start(_: *Recorder, _: Got) void {}
    pub fn stop(_: *Recorder) void {}
};
