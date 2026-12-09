const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const vowel_driver = @import("vowel_driver.zig");
pub const cadence = @import("cadence.zig");

test "lipsync module enforces bounds, smoothing stability, silence decay, and queue drainage" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var motion = core.settings.MotionSettings{};
            motion.lipsync_cap = 0.2 + 0.8 * @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;
            motion.lipsync_gain = 0.5 + 1.5 * @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;

            var driver = vowel_driver.VowelDriver.fromMotionSettings(motion);
            const active = driver.update(.{
                .volume = 0.9,
                .weights = .{ .a = 0.9, .o = 0.3 },
            }, 0.05);
            const vrm = driver.vrmBlendshapes();
            try std.testing.expect(active.a >= 0.0 and active.a <= motion.lipsync_cap + 1.0e-5);
            try std.testing.expectEqual(active.a, vrm.aa);
            try std.testing.expectEqual(active.e, vrm.ee);
            try std.testing.expectEqual(active.i, vrm.ih);
            try std.testing.expectEqual(active.o, vrm.oh);
            try std.testing.expectEqual(active.u, vrm.ou);

            var gen = cadence.CadenceGenerator.fromMotionSettings(motion);
            gen.pushText("Testing ACP streaming, あいうえお.");
            try std.testing.expect(gen.queuedCount() > 0);
            const drain_time = gen.remainingDurationSec() + 0.8;
            var t: f32 = 0.0;
            var prev_mouth: f32 = 0.0;
            while (t < drain_time) : (t += 0.02) {
                const w = gen.update(0.02);
                const m = w.maxWeight();
                try std.testing.expect(m >= 0.0 and m <= motion.lipsync_cap + 1.0e-5);
                try std.testing.expect(@abs(m - prev_mouth) <= motion.lipsync_cap + 1.0e-5);
                prev_mouth = m;
            }
            try std.testing.expectEqual(@as(usize, 0), gen.queuedCount());
            try std.testing.expectEqual(@as(f32, 0.0), gen.mouthOpen());
        }
    }.property, .{});
}
