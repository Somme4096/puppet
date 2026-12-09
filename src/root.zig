const std = @import("std");
pub const prop = @import("prop");
pub const core = @import("core/mod.zig");
pub const audio = @import("audio/mod.zig");
pub const lipsync = @import("lipsync/mod.zig");
pub const motion = @import("motion/mod.zig");
pub const live2d = @import("live2d/mod.zig");
pub const vrm = @import("vrm/mod.zig");
pub const stream = @import("stream/mod.zig");
pub const acp = @import("acp/mod.zig");
pub const gui = @import("gui/mod.zig");
pub const desktop = @import("desktop/mod.zig");

pub const version = "0.0.0";

comptime {
    _ = core;
    _ = audio;
    _ = lipsync;
    _ = motion;
    _ = live2d;
    _ = vrm;
    _ = stream;
    _ = acp;
    _ = gui;
    _ = desktop;
}

test "version string is non-empty for any prefix check" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const idx = smith.valueRangeAtMost(u8, 0, @intCast(version.len - 1));
            try std.testing.expect(version[idx] != 0);
        }
    }.property, .{});
}
