const std = @import("std");
const prop = @import("prop");

pub const primitives = @import("primitives.zig");
pub const beat_sync = @import("beat_sync.zig");

test "stream module integrates primitives and beat sync" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var tracker = primitives.SequenceTracker.init(1);
            defer tracker.deinit(gpa);
            try std.testing.expect(try tracker.accept(gpa, 1));

            const box_w: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 120, 1280));
            const box_h: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 120, 960));
            const cover = beat_sync.coverFit(.{ .width = box_w, .height = box_h }, .{ .width = 1000.0, .height = 1000.0 });
            try std.testing.expect(cover.width >= box_w - 0.01 and cover.height >= box_h - 0.01);
        }
    }.property, .{});
}
