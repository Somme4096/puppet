const std = @import("std");
const prop = @import("prop");

pub const pcm = @import("pcm.zig");
pub const tts = @import("tts.zig");
pub const player = @import("player.zig");

comptime {
    _ = tts;
    _ = player;
}

test "audio module exports pcm utilities and handles non-finite samples safely" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var samples: [32]f32 = undefined;
            for (&samples) |*slot| {
                const choice = smith.valueRangeAtMost(u8, 0, 5);
                slot.* = switch (choice) {
                    0 => std.math.nan(f32),
                    1 => std.math.inf(f32),
                    2 => -std.math.inf(f32),
                    else => @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -32768, 32767))) / 32768.0,
                };
            }
            const feats = pcm.extractFrameFeatures(&samples, 16000);
            try std.testing.expect(feats.isFinite());
            try std.testing.expect(feats.raw_visemes.isBounded01());
        }
    }.property, .{});
}
