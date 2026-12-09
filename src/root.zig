const std = @import("std");
pub const prop = @import("prop");
pub const core = @import("core/mod.zig");

pub const version = "0.0.0";

test "version string is non-empty for any prefix check" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const idx = smith.valueRangeAtMost(u8, 0, @intCast(version.len - 1));
            try std.testing.expect(version[idx] != 0);
        }
    }.property, .{});
}
