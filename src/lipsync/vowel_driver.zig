const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const Vowel = enum(u3) {
    a = 0,
    e = 1,
    i = 2,
    o = 3,
    u = 4,
};

pub const RawViseme = enum {
    a,
    e,
    i,
    o,
    u,
    s,
};

pub const RawVisemeWeights = struct {
    a: f32 = 0.0,
    e: f32 = 0.0,
    i: f32 = 0.0,
    o: f32 = 0.0,
    u: f32 = 0.0,
    s: f32 = 0.0,
};

pub const LipSyncFrame = struct {
    volume: f32 = 0.0,
    weights: RawVisemeWeights = .{},
};

pub const VrmVowelBlendshapes = struct {
    aa: f32 = 0.0,
    ee: f32 = 0.0,
    ih: f32 = 0.0,
    oh: f32 = 0.0,
    ou: f32 = 0.0,

    pub fn fromVowelWeights(weights: core.avatar.VowelWeights) VrmVowelBlendshapes {
        const c = weights.clamped();
        return .{
            .aa = c.a,
            .ee = c.e,
            .ih = c.i,
            .oh = c.o,
            .ou = c.u,
        };
    }

    pub fn isFinite(self: VrmVowelBlendshapes) bool {
        const vals = [_]f32{ self.aa, self.ee, self.ih, self.oh, self.ou };
        for (vals) |v| {
            if (!std.math.isFinite(v)) return false;
        }
        return true;
    }
};

pub const DriverConfig = struct {
    cap: f32 = 0.7,
    volume_scale: f32 = 0.9,
    volume_exponent: f32 = 0.7,
    s_to_i_attenuation: f32 = 0.35,
    runner_scale: f32 = 0.6,
    runner_cap_ratio: f32 = 0.5,
    attack_rate: f32 = 50.0,
    release_rate: f32 = 30.0,
    min_amplitude: f32 = 0.04,
    min_winner_weight: f32 = 0.05,
    silence_hold_ms: f32 = 160.0,
    output_snap_epsilon: f32 = 0.01,
    mouth_update_interval_ms: f32 = 40.0,
    mouth_lerp_window_ms: f32 = 120.0,

    pub fn sanitized(self: DriverConfig) DriverConfig {
        return .{
            .cap = core.avatar.clampRange(self.cap, 0.0, 1.0),
            .volume_scale = core.avatar.clampRange(self.volume_scale, 0.0, 3.0),
            .volume_exponent = core.avatar.clampRange(self.volume_exponent, 0.1, 3.0),
            .s_to_i_attenuation = core.avatar.clampRange(self.s_to_i_attenuation, 0.0, 1.0),
            .runner_scale = core.avatar.clampRange(self.runner_scale, 0.0, 1.0),
            .runner_cap_ratio = core.avatar.clampRange(self.runner_cap_ratio, 0.0, 1.0),
            .attack_rate = core.avatar.clampRange(self.attack_rate, 0.1, 200.0),
            .release_rate = core.avatar.clampRange(self.release_rate, 0.1, 200.0),
            .min_amplitude = core.avatar.clampRange(self.min_amplitude, 0.0, 1.0),
            .min_winner_weight = core.avatar.clampRange(self.min_winner_weight, 0.0, 1.0),
            .silence_hold_ms = core.avatar.clampRange(self.silence_hold_ms, 0.0, 2000.0),
            .output_snap_epsilon = core.avatar.clampRange(self.output_snap_epsilon, 0.0, 0.2),
            .mouth_update_interval_ms = core.avatar.clampRange(self.mouth_update_interval_ms, 0.0, 1000.0),
            .mouth_lerp_window_ms = core.avatar.clampRange(self.mouth_lerp_window_ms, 0.0, 1000.0),
        };
    }
};

pub const VowelDriver = struct {
    config: DriverConfig = .{},
    smooth: [5]f32 = @splat(0.0),
    silence_elapsed_ms: f32 = 0.0,
    has_seen_active: bool = false,
    last_raw_mouth_open: f32 = 0.0,
    mouth_interval_acc_ms: f32 = 0.0,
    mouth_primed: bool = false,
    smoothed_mouth_open: f32 = 0.0,

    pub fn init(config: DriverConfig) VowelDriver {
        return .{
            .config = config.sanitized(),
        };
    }

    pub fn fromMotionSettings(motion: core.settings.MotionSettings) VowelDriver {
        return init(.{
            .cap = motion.lipsync_cap,
            .volume_scale = motion.lipsync_gain,
        });
    }

    pub fn reset(self: *VowelDriver) void {
        self.smooth = @splat(0.0);
        self.silence_elapsed_ms = 0.0;
        self.has_seen_active = false;
        self.last_raw_mouth_open = 0.0;
        self.mouth_interval_acc_ms = 0.0;
        self.mouth_primed = false;
        self.smoothed_mouth_open = 0.0;
    }

    pub fn update(self: *VowelDriver, frame: LipSyncFrame, delta_seconds: f32) core.avatar.VowelWeights {
        const cfg = self.config.sanitized();
        const dt = if (std.math.isFinite(delta_seconds) and delta_seconds > 0.0) delta_seconds else 0.0;

        const raw_vol = sanitizeNonNeg(frame.volume);
        const scaled_vol = @min(raw_vol * cfg.volume_scale, 1.0);
        const amplitude: f32 = if (scaled_vol <= 0.0) 0.0 else std.math.pow(f32, scaled_vol, cfg.volume_exponent);

        const s_projected = sanitizeNonNeg(frame.weights.s) * cfg.s_to_i_attenuation * amplitude;
        const projected = [5]f32{
            sanitizeNonNeg(frame.weights.a) * amplitude,
            sanitizeNonNeg(frame.weights.e) * amplitude,
            @max(sanitizeNonNeg(frame.weights.i) * amplitude, s_projected),
            sanitizeNonNeg(frame.weights.o) * amplitude,
            sanitizeNonNeg(frame.weights.u) * amplitude,
        };

        var winner_idx: usize = @backingInt(Vowel.i);
        var runner_idx: usize = @backingInt(Vowel.e);
        var winner_w: f32 = -std.math.inf(f32);
        var runner_w: f32 = -std.math.inf(f32);

        for (projected, 0..) |weight, idx| {
            if (weight > winner_w) {
                runner_w = winner_w;
                runner_idx = winner_idx;
                winner_w = weight;
                winner_idx = idx;
            } else if (weight > runner_w) {
                runner_w = weight;
                runner_idx = idx;
            }
        }

        var silent = amplitude < cfg.min_amplitude or winner_w < cfg.min_winner_weight;
        if (!silent) {
            self.silence_elapsed_ms = 0.0;
            self.has_seen_active = true;
        } else {
            self.silence_elapsed_ms += dt * 1000.0;
        }
        if (!self.has_seen_active or self.silence_elapsed_ms > cfg.silence_hold_ms) {
            silent = true;
        }

        var target: [5]f32 = @splat(0.0);
        if (!silent) {
            target[winner_idx] = @min(cfg.cap, winner_w);
            target[runner_idx] = @min(cfg.cap * cfg.runner_cap_ratio, runner_w * cfg.runner_scale);
        }

        var out: [5]f32 = @splat(0.0);
        for (0..5) |idx| {
            const from = self.smooth[idx];
            const to = target[idx];
            const coeff = if (to > from) cfg.attack_rate else cfg.release_rate;
            const rate = 1.0 - @exp(-coeff * dt);
            const next_val = core.avatar.clampRange(from + (to - from) * rate, 0.0, cfg.cap);
            self.smooth[idx] = next_val;
            out[idx] = if (next_val <= cfg.output_snap_epsilon) 0.0 else @min(cfg.cap, next_val * cfg.cap);
        }

        const weights: core.avatar.VowelWeights = .{
            .a = out[0],
            .e = out[1],
            .i = out[2],
            .o = out[3],
            .u = out[4],
        };

        const raw_mouth = weights.maxWeight();
        const dt_ms = dt * 1000.0;
        if (!self.mouth_primed) {
            self.last_raw_mouth_open = raw_mouth;
            self.smoothed_mouth_open = raw_mouth;
            self.mouth_interval_acc_ms = 0.0;
            self.mouth_primed = true;
        } else {
            self.mouth_interval_acc_ms += dt_ms;
            if (cfg.mouth_update_interval_ms <= 0.0 or self.mouth_interval_acc_ms >= cfg.mouth_update_interval_ms) {
                self.last_raw_mouth_open = raw_mouth;
                self.mouth_interval_acc_ms = 0.0;
            }
            if (cfg.mouth_lerp_window_ms <= 0.0) {
                self.smoothed_mouth_open = self.last_raw_mouth_open;
            } else {
                const alpha = @min(1.0, dt_ms / cfg.mouth_lerp_window_ms);
                const next_mouth = self.smoothed_mouth_open + (self.last_raw_mouth_open - self.smoothed_mouth_open) * alpha;
                self.smoothed_mouth_open = core.avatar.clampRange(next_mouth, 0.0, cfg.cap);
            }
        }

        return weights;
    }

    pub fn currentWeights(self: *const VowelDriver) core.avatar.VowelWeights {
        const cfg = self.config.sanitized();
        return .{
            .a = if (self.smooth[0] <= cfg.output_snap_epsilon) 0.0 else @min(cfg.cap, self.smooth[0] * cfg.cap),
            .e = if (self.smooth[1] <= cfg.output_snap_epsilon) 0.0 else @min(cfg.cap, self.smooth[1] * cfg.cap),
            .i = if (self.smooth[2] <= cfg.output_snap_epsilon) 0.0 else @min(cfg.cap, self.smooth[2] * cfg.cap),
            .o = if (self.smooth[3] <= cfg.output_snap_epsilon) 0.0 else @min(cfg.cap, self.smooth[3] * cfg.cap),
            .u = if (self.smooth[4] <= cfg.output_snap_epsilon) 0.0 else @min(cfg.cap, self.smooth[4] * cfg.cap),
        };
    }

    pub fn mouthOpen(self: *const VowelDriver) f32 {
        return self.smoothed_mouth_open;
    }

    pub fn vrmBlendshapes(self: *const VowelDriver) VrmVowelBlendshapes {
        return VrmVowelBlendshapes.fromVowelWeights(self.currentWeights());
    }
};

pub fn live2dRawWeights(config: DriverConfig, frame: LipSyncFrame) core.avatar.VowelWeights {
    const cfg = config.sanitized();
    const raw_vol = sanitizeNonNeg(frame.volume);
    const scaled_vol = @min(raw_vol * cfg.volume_scale, 1.0);
    const amp: f32 = if (scaled_vol <= 0.0) 0.0 else std.math.pow(f32, scaled_vol, cfg.volume_exponent);
    const s_att = @min(cfg.cap, sanitizeNonNeg(frame.weights.s) * cfg.s_to_i_attenuation * amp);
    return .{
        .a = @min(cfg.cap, sanitizeNonNeg(frame.weights.a) * amp),
        .e = @min(cfg.cap, sanitizeNonNeg(frame.weights.e) * amp),
        .i = @max(@min(cfg.cap, sanitizeNonNeg(frame.weights.i) * amp), s_att),
        .o = @min(cfg.cap, sanitizeNonNeg(frame.weights.o) * amp),
        .u = @min(cfg.cap, sanitizeNonNeg(frame.weights.u) * amp),
    };
}

pub fn live2dMouthOpen(weights: core.avatar.VowelWeights) f32 {
    return weights.maxWeight();
}

fn sanitizeNonNeg(value: f32) f32 {
    if (!std.math.isFinite(value) or value <= 0.0) return 0.0;
    return value;
}

test "vowel driver matches upstream projection and respects cap bounds across arbitrary frames" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const cap = 0.2 + 0.8 * @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;
            var driver = VowelDriver.init(.{ .cap = cap });

            const steps = smith.valueRangeAtMost(u8, 1, 24);
            for (0..steps) |_| {
                const vol: f32 = if (smith.valueRangeAtMost(u8, 0, 12) == 0)
                    std.math.nan(f32)
                else
                    @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 2500))) / 1000.0;

                const frame: LipSyncFrame = .{
                    .volume = vol,
                    .weights = .{
                        .a = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 1500))) / 1000.0,
                        .e = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 1500))) / 1000.0,
                        .i = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 1500))) / 1000.0,
                        .o = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 1500))) / 1000.0,
                        .u = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 1500))) / 1000.0,
                        .s = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 1500))) / 1000.0,
                    },
                };
                const dt = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -10, 200))) / 1000.0;
                const w = driver.update(frame, dt);

                try std.testing.expect(w.a >= 0.0 and w.a <= cap + 1.0e-5);
                try std.testing.expect(w.e >= 0.0 and w.e <= cap + 1.0e-5);
                try std.testing.expect(w.i >= 0.0 and w.i <= cap + 1.0e-5);
                try std.testing.expect(w.o >= 0.0 and w.o <= cap + 1.0e-5);
                try std.testing.expect(w.u >= 0.0 and w.u <= cap + 1.0e-5);
                try std.testing.expect(driver.mouthOpen() >= 0.0 and driver.mouthOpen() <= cap + 1.0e-5);
                try std.testing.expect(driver.vrmBlendshapes().isFinite());
            }

            var ref_driver = VowelDriver.init(.{});
            const ref_out = ref_driver.update(.{
                .volume = 1.0,
                .weights = .{ .a = 0.8, .i = 0.2 },
            }, 1.0);
            try std.testing.expect(@abs(ref_out.a - 0.49) < 0.01);
            try std.testing.expect(@abs(ref_out.i - 0.078) < 0.01);
            try std.testing.expectEqual(@as(f32, 0.0), ref_out.e);
        }
    }.property, .{});
}

test "vowel driver attenuates S to I and decays cleanly to zero during silence" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var driver = VowelDriver.init(.{});
            const s_val = 0.4 + 0.6 * @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;

            const active = driver.update(.{
                .volume = 1.0,
                .weights = .{ .s = s_val },
            }, 0.2);
            const raw_full = live2dRawWeights(.{ .s_to_i_attenuation = 1.0 }, .{
                .volume = 1.0,
                .weights = .{ .s = s_val },
            });
            try std.testing.expect(active.i <= raw_full.i);
            try std.testing.expect(active.i > 0.0);

            var last = active;
            for (0..40) |_| {
                last = driver.update(.{ .volume = 0.0, .weights = .{} }, 0.05);
            }
            try std.testing.expectEqual(@as(f32, 0.0), last.a);
            try std.testing.expectEqual(@as(f32, 0.0), last.e);
            try std.testing.expectEqual(@as(f32, 0.0), last.i);
            try std.testing.expectEqual(@as(f32, 0.0), last.o);
            try std.testing.expectEqual(@as(f32, 0.0), last.u);
            try std.testing.expect(driver.mouthOpen() <= 0.005);
        }
    }.property, .{});
}
