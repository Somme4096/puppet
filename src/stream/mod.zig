const std = @import("std");
const prop = @import("prop");

pub const primitives = @import("primitives.zig");
pub const presence_bubble = @import("presence_bubble.zig");
pub const beat_sync = @import("beat_sync.zig");

test "stream module integrates primitives, presence bubble, and beat sync" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var tracker = primitives.SequenceTracker.init(1);
            defer tracker.deinit(gpa);
            try std.testing.expect(try tracker.accept(gpa, 1));

            var state: presence_bubble.PresenceBubbleState = .{};
            state.setSnippet("stream ready");
            var advancer: presence_bubble.PresenceBubbleAdvancer = .{};
            const head: presence_bubble.HeadBox = .{
                .x = @floatFromInt(smith.valueRangeAtMost(u16, 40, 200)),
                .y = @floatFromInt(smith.valueRangeAtMost(u16, 80, 300)),
                .width = 80.0,
                .height = 90.0,
            };
            const frame = advancer.advance(&state, 16, true, 640.0, 480.0, 96.0, 36.0, head);
            try std.testing.expect(frame != null);
            const cover = beat_sync.coverFit(.{ .width = 640.0, .height = 480.0 }, .{ .width = 1000.0, .height = 1000.0 });
            try std.testing.expect(cover.width >= 640.0 and cover.height >= 480.0);
        }
    }.property, .{});
}
