const std = @import("std");
const prop = @import("prop");

pub const avatar = @import("avatar.zig");
pub const dynlib = @import("dynlib.zig");
pub const toml = @import("toml.zig");
pub const settings = @import("settings.zig");

test "core exports avatar and settings consistently" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var s = settings.AppSettings.default();
            s.model.kind = smith.value(avatar.AvatarModelType);
            s.sanitize();
            try std.testing.expect(s.performance.idle_fps <= s.performance.active_fps);
        }
    }.property, .{});
}
