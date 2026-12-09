const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const magic = @import("magic.zig");
pub const presets = @import("presets.zig");
pub const live2d_driver = @import("live2d_driver.zig");

test "var and ar-hmm fitting produce deterministic bounded generators without leaks" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const frame_count: usize = 18;
            const width: usize = 4;
            const phase = @as(f64, @floatFromInt(smith.valueRangeAtMost(i16, -314, 314))) / 100.0;
            const seed = smith.value(u32);

            var storage: [frame_count][width]f64 = undefined;
            var slices: [frame_count][]const f64 = undefined;
            for (0..frame_count) |i| {
                const t = @as(f64, @floatFromInt(i)) * 0.35 + phase;
                const x = 0.5 * @sin(t);
                const y = 0.4 * @cos(t * 0.7);
                storage[i] = .{ x, y, 0.25, x };
                slices[i] = &storage[i];
            }

            var var_model = try magic.fitVarModel(gpa, 30.0, &slices, .{ .order = 1, .ridge = 0.05 });
            defer var_model.deinit(gpa);
            var vg_a = try var_model.toGenerator(gpa, seed);
            defer vg_a.deinit(gpa);
            var vg_b = try var_model.toGenerator(gpa, seed);
            defer vg_b.deinit(gpa);

            var hmm_model = try magic.fitArHmmModel(gpa, 30.0, &slices, .{
                .state_count = 2,
                .order = 1,
                .ridge = 0.05,
                .iterations = 2,
            });
            defer hmm_model.deinit(gpa);
            var hg_a = try hmm_model.toGenerator(gpa, seed);
            defer hg_a.deinit(gpa);
            var hg_b = try hmm_model.toGenerator(gpa, seed);
            defer hg_b.deinit(gpa);

            var fa: [width]f64 = undefined;
            var fb: [width]f64 = undefined;
            var ha: [width]f64 = undefined;
            var hb: [width]f64 = undefined;
            for (0..6) |_| {
                vg_a.nextInto(1.0, &fa);
                vg_b.nextInto(1.0, &fb);
                _ = hg_a.nextInto(1.0, &ha);
                _ = hg_b.nextInto(1.0, &hb);
                for (0..width) |c| {
                    try std.testing.expect(std.math.isFinite(fa[c]));
                    try std.testing.expect(std.math.isFinite(ha[c]));
                    try std.testing.expectEqual(fa[c], fb[c]);
                    try std.testing.expectEqual(ha[c], hb[c]);
                }
                try std.testing.expect(@abs(fa[2] - 0.25) <= 1e-9);
                try std.testing.expect(@abs(fa[3] - fa[0]) <= 1e-9);
                try std.testing.expect(@abs(ha[2] - 0.25) <= 1e-9);
                try std.testing.expect(@abs(ha[3] - ha[0]) <= 1e-9);
            }
        }
    }.property, .{ .trials = 32 });
}

test "driver enforces slew rate limits, finite avatar outputs, and crossfade endpoints" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const seed = smith.value(u32);
            const init_profile = smith.value(presets.PresetId);
            const curve = smith.value(magic.CrossfadeCurve);
            const max_slew = 0.5 + @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 1, 450))) / 100.0;
            const dt = 0.01 + @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 1, 40))) / 1000.0;

            var cf = magic.CrossfadeState.init(4, curve);
            try std.testing.expect(cf.isActive());
            var prev_w: f64 = 0.0;
            for (0..4) |_| {
                const w = cf.advanceWeight();
                try std.testing.expect(w >= prev_w and w <= 1.0);
                prev_w = w;
            }
            try std.testing.expect(!cf.isActive());
            try std.testing.expectEqual(@as(f64, 1.0), prev_w);

            var drv = live2d_driver.MagicLive2dDriver.initStarted(.{
                .profile = init_profile,
                .seed = seed,
                .crossfade_frames = 6,
                .crossfade_curve = curve,
                .filter_options = .{
                    .enabled = true,
                    .smoothing = 0.75,
                    .cutoff = 0.03,
                    .max_slew_rate_per_sec = max_slew,
                },
            });
            var prev_pose = drv.currentPose();
            var avatar_out: core.avatar.AvatarPoseOutput = .{};

            for (0..18) |step_idx| {
                const speech_active = step_idx >= 4 and step_idx < 12;
                const frame_in: core.avatar.AvatarFrameInput = .{
                    .dt = dt,
                    .speech_active = speech_active,
                };
                drv.stepAvatarFrame(frame_in, if (speech_active) 0.95 else 0.0, &avatar_out);
                try std.testing.expect(avatar_out.isFinite());

                const cur_pose = drv.currentPose();
                try std.testing.expect(cur_pose.isWithinBounds());
                const pv = prev_pose.toValues();
                const cv = cur_pose.toValues();
                const limit = max_slew * dt + 1e-5;
                for (0..live2d_driver.axis_count) |i| {
                    try std.testing.expect(@abs(cv[i] - pv[i]) <= limit);
                }
                prev_pose = cur_pose;
            }
        }
    }.property, .{});
}
