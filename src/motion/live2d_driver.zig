const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const magic = @import("magic.zig");
const presets = @import("presets.zig");

pub const axis_count: usize = magic.max_compact_dim;

pub const Pose = struct {
    eye_x: f32 = 0.0,
    eye_y: f32 = 0.0,
    eye_squint: f32 = 0.0,
    head_x: f32 = 0.0,
    head_y: f32 = 0.0,
    head_z: f32 = 0.0,
    body_x: f32 = 0.0,
    body_y: f32 = 0.0,
    body_z: f32 = 0.0,
    mouth_form: f32 = 0.0,
    mouth_open: f32 = 0.0,
    offset_x: f32 = 0.0,
    offset_y: f32 = 0.0,

    pub fn toValues(self: Pose) [axis_count]f32 {
        return .{
            self.eye_x,
            self.eye_y,
            self.eye_squint,
            self.head_x,
            self.head_y,
            self.head_z,
            self.body_x,
            self.body_y,
            self.body_z,
            self.mouth_form,
            self.mouth_open,
            self.offset_x,
            self.offset_y,
        };
    }

    pub fn fromValues(values: [axis_count]f32) Pose {
        return .{
            .eye_x = values[0],
            .eye_y = values[1],
            .eye_squint = values[2],
            .head_x = values[3],
            .head_y = values[4],
            .head_z = values[5],
            .body_x = values[6],
            .body_y = values[7],
            .body_z = values[8],
            .mouth_form = values[9],
            .mouth_open = values[10],
            .offset_x = values[11],
            .offset_y = values[12],
        };
    }

    pub fn fromSliceF64(values: []const f64) Pose {
        var out: [axis_count]f32 = @splat(0);
        const count = @min(axis_count, values.len);
        for (0..count) |i| {
            out[i] = @floatCast(values[i]);
        }
        return fromValues(out);
    }

    pub fn clamped(self: Pose) Pose {
        return .{
            .eye_x = core.avatar.clampRange(self.eye_x, -1.0, 1.0),
            .eye_y = core.avatar.clampRange(self.eye_y, -1.0, 1.0),
            .eye_squint = core.avatar.clamp01(self.eye_squint),
            .head_x = core.avatar.clampRange(self.head_x, -1.0, 1.0),
            .head_y = core.avatar.clampRange(self.head_y, -1.0, 1.0),
            .head_z = core.avatar.clampRange(self.head_z, -1.0, 1.0),
            .body_x = core.avatar.clampRange(self.body_x, -1.0, 1.0),
            .body_y = core.avatar.clampRange(self.body_y, -1.0, 1.0),
            .body_z = core.avatar.clampRange(self.body_z, -1.0, 1.0),
            .mouth_form = core.avatar.clampRange(self.mouth_form, -1.0, 1.0),
            .mouth_open = core.avatar.clamp01(self.mouth_open),
            .offset_x = core.avatar.clampRange(self.offset_x, -1.0, 1.0),
            .offset_y = core.avatar.clampRange(self.offset_y, -1.0, 1.0),
        };
    }

    pub fn isFinite(self: Pose) bool {
        const vals = self.toValues();
        for (vals) |v| {
            if (!std.math.isFinite(v)) return false;
        }
        return true;
    }

    pub fn isWithinBounds(self: Pose) bool {
        if (!self.isFinite()) return false;
        if (self.eye_x < -1.0 or self.eye_x > 1.0) return false;
        if (self.eye_y < -1.0 or self.eye_y > 1.0) return false;
        if (self.eye_squint < 0.0 or self.eye_squint > 1.0) return false;
        if (self.head_x < -1.0 or self.head_x > 1.0) return false;
        if (self.head_y < -1.0 or self.head_y > 1.0) return false;
        if (self.head_z < -1.0 or self.head_z > 1.0) return false;
        if (self.body_x < -1.0 or self.body_x > 1.0) return false;
        if (self.body_y < -1.0 or self.body_y > 1.0) return false;
        if (self.body_z < -1.0 or self.body_z > 1.0) return false;
        if (self.mouth_form < -1.0 or self.mouth_form > 1.0) return false;
        if (self.mouth_open < 0.0 or self.mouth_open > 1.0) return false;
        if (self.offset_x < -1.0 or self.offset_x > 1.0) return false;
        if (self.offset_y < -1.0 or self.offset_y > 1.0) return false;
        return true;
    }

    pub fn blend(from: Pose, to: Pose, weight: f32) Pose {
        const a = from.toValues();
        const b = to.toValues();
        var out: [axis_count]f32 = undefined;
        magic.blendValuesF32(&a, &b, weight, .linear, &out);
        return fromValues(out);
    }

    pub fn applyToAvatarPose(self: Pose, dst: *core.avatar.AvatarPoseOutput, skip_mouth_open: bool) void {
        const b = self.clamped();
        dst.head_x = b.head_x;
        dst.head_y = b.head_y;
        dst.head_z = b.head_z;
        dst.body_x = b.body_x;
        dst.body_y = b.body_y;
        dst.body_z = b.body_z;
        dst.eye_x = b.eye_x;
        dst.eye_y = b.eye_y;
        if (!skip_mouth_open) {
            dst.mouth_open = b.mouth_open;
        }
    }
};

pub const neutral_pose: Pose = .{};

pub const OutputFilterOptions = struct {
    enabled: bool = true,
    smoothing: f32 = 0.8,
    cutoff: f32 = 0.0575,
    max_slew_rate_per_sec: f32 = 4.0,
    default_dt: f32 = 1.0 / 30.0,

    pub fn sanitized(self: OutputFilterOptions) OutputFilterOptions {
        return .{
            .enabled = self.enabled,
            .smoothing = core.avatar.clampRange(self.smoothing, 0.0, 0.999),
            .cutoff = core.avatar.clamp01(self.cutoff),
            .max_slew_rate_per_sec = if (std.math.isFinite(self.max_slew_rate_per_sec))
                @max(0.0, @min(100.0, self.max_slew_rate_per_sec))
            else
                4.0,
            .default_dt = core.avatar.clampRange(self.default_dt, 1.0 / 240.0, 1.0),
        };
    }
};

pub const OutputFilterFrame = struct {
    input_pose: Pose,
    pose: Pose,
    input_change_mean_abs: f32,
    output_change_mean_abs: f32,
    cutoff_track_count: usize,
};

fn meanAbsoluteDifference(left: Pose, right: Pose) f32 {
    const l = left.toValues();
    const r = right.toValues();
    var total: f32 = 0.0;
    for (0..axis_count) |i| {
        total += @abs(l[i] - r[i]);
    }
    return total / @as(f32, @floatFromInt(axis_count));
}

pub const OutputFilter = struct {
    options: OutputFilterOptions,
    initialized: bool = false,
    previous_input: Pose = neutral_pose,
    accepted_pose: Pose = neutral_pose,
    output_pose: Pose = neutral_pose,

    pub fn init(options: OutputFilterOptions) OutputFilter {
        return .{
            .options = options.sanitized(),
        };
    }

    pub fn reset(self: *OutputFilter) void {
        self.initialized = false;
        self.previous_input = neutral_pose;
        self.accepted_pose = neutral_pose;
        self.output_pose = neutral_pose;
    }

    pub fn setOptions(self: *OutputFilter, next_options: OutputFilterOptions) void {
        const clean = next_options.sanitized();
        if (clean.enabled != self.options.enabled) {
            self.reset();
        }
        self.options = clean;
    }

    pub fn process(self: *OutputFilter, input: Pose) OutputFilterFrame {
        return self.processWithDt(input, self.options.default_dt);
    }

    pub fn processWithDt(self: *OutputFilter, input: Pose, dt_sec: f32) OutputFilterFrame {
        const input_pose = input.clamped();
        if (!self.initialized) {
            self.initialized = true;
            self.previous_input = input_pose;
            self.accepted_pose = input_pose;
            self.output_pose = input_pose;
            return .{
                .input_pose = input_pose,
                .pose = input_pose,
                .input_change_mean_abs = 0.0,
                .output_change_mean_abs = 0.0,
                .cutoff_track_count = 0,
            };
        }

        const prev_output = self.output_pose;
        const input_change = meanAbsoluteDifference(input_pose, self.previous_input);
        self.previous_input = input_pose;

        if (!self.options.enabled) {
            self.accepted_pose = input_pose;
            self.output_pose = input_pose;
            return .{
                .input_pose = input_pose,
                .pose = input_pose,
                .input_change_mean_abs = input_change,
                .output_change_mean_abs = meanAbsoluteDifference(input_pose, prev_output),
                .cutoff_track_count = 0,
            };
        }

        const in_vals = input_pose.toValues();
        const acc_vals = self.accepted_pose.toValues();
        const prev_out_vals = self.output_pose.toValues();
        var next_acc = acc_vals;
        var next_out: [axis_count]f32 = undefined;
        var cutoff_count: usize = 0;

        const safe_dt: f32 = if (std.math.isFinite(dt_sec)) @max(0.0, dt_sec) else 0.0;
        const max_delta = self.options.max_slew_rate_per_sec * safe_dt;

        for (0..axis_count) |i| {
            const change = @abs(in_vals[i] - acc_vals[i]);
            if (change >= self.options.cutoff) {
                next_acc[i] = in_vals[i];
            } else if (change > 0.0) {
                cutoff_count += 1;
            }
            const ema = prev_out_vals[i] * self.options.smoothing + next_acc[i] * (1.0 - self.options.smoothing);
            const delta = core.avatar.clampRange(ema - prev_out_vals[i], -max_delta, max_delta);
            next_out[i] = prev_out_vals[i] + delta;
        }

        self.accepted_pose = Pose.fromValues(next_acc);
        self.output_pose = Pose.fromValues(next_out).clamped();

        return .{
            .input_pose = input_pose,
            .pose = self.output_pose,
            .input_change_mean_abs = input_change,
            .output_change_mean_abs = meanAbsoluteDifference(self.output_pose, prev_output),
            .cutoff_track_count = cutoff_count,
        };
    }
};

pub const DriverOptions = struct {
    profile: presets.PresetId = .idle_calm,
    seed: u32 = 0x12345678,
    noise_scale: f32 = 1.0,
    skip_mouth_open: bool = true,
    crossfade_frames: usize = 18,
    crossfade_curve: magic.CrossfadeCurve = .cosine,
    filter_options: OutputFilterOptions = .{},
    speech_options: presets.SpeechActivityOptions = .{},
};

pub const MagicLive2dDriver = struct {
    playing: bool = false,
    active_profile: presets.PresetId,
    seed: u32,
    noise_scale: f32,
    skip_mouth_open: bool,
    crossfade_frames: usize,
    crossfade_curve: magic.CrossfadeCurve,
    current_gen: magic.CompactArHmmGenerator,
    outgoing_gen: ?magic.CompactArHmmGenerator = null,
    crossfade: magic.CrossfadeState,
    filter: OutputFilter,
    speech_detector: presets.SpeechActivityDetector,
    accumulated_sec: f32 = 0.0,
    latest_raw_pose: Pose = neutral_pose,
    latest_frame: ?OutputFilterFrame = null,
    transition_count: u32 = 0,

    pub fn init(options: DriverOptions) MagicLive2dDriver {
        const clean_noise = if (std.math.isFinite(options.noise_scale)) @max(0.0, options.noise_scale) else 1.0;
        const model = presets.presetForProfile(options.profile);
        return .{
            .playing = false,
            .active_profile = options.profile,
            .seed = options.seed,
            .noise_scale = clean_noise,
            .skip_mouth_open = options.skip_mouth_open,
            .crossfade_frames = options.crossfade_frames,
            .crossfade_curve = options.crossfade_curve,
            .current_gen = model.toGenerator(options.seed),
            .outgoing_gen = null,
            .crossfade = magic.CrossfadeState.init(0, options.crossfade_curve),
            .filter = OutputFilter.init(options.filter_options),
            .speech_detector = presets.SpeechActivityDetector.init(options.speech_options),
        };
    }

    pub fn initStarted(options: DriverOptions) MagicLive2dDriver {
        var driver = init(options);
        driver.start(options.profile, options.seed);
        return driver;
    }

    pub fn start(self: *MagicLive2dDriver, profile: presets.PresetId, seed: u32) void {
        self.playing = true;
        self.active_profile = profile;
        self.seed = seed;
        self.transition_count = 0;
        self.accumulated_sec = 0.0;
        self.outgoing_gen = null;
        self.crossfade = magic.CrossfadeState.init(0, self.crossfade_curve);
        self.current_gen = presets.presetForProfile(profile).toGenerator(seed);
        self.filter.reset();
        self.speech_detector.reset();
        self.latest_raw_pose = self.generateRawPose();
        self.applyFilteredPose(self.latest_raw_pose, self.filter.options.default_dt);
    }

    pub fn stop(self: *MagicLive2dDriver) void {
        self.playing = false;
        self.outgoing_gen = null;
        self.accumulated_sec = 0.0;
        self.filter.reset();
        self.latest_frame = null;
    }

    pub fn switchProfile(self: *MagicLive2dDriver, next_profile: presets.PresetId) void {
        if (next_profile == self.active_profile) return;
        self.transition_count +%= 1;
        const derived_seed = self.seed ^ (self.transition_count *% 0x9E3779B9);
        self.outgoing_gen = self.current_gen;
        self.current_gen = presets.presetForProfile(next_profile).toGenerator(derived_seed);
        self.crossfade = magic.CrossfadeState.init(self.crossfade_frames, self.crossfade_curve);
        self.active_profile = next_profile;
    }

    pub fn setFilterOptions(self: *MagicLive2dDriver, options: OutputFilterOptions) void {
        self.filter.setOptions(options);
    }

    pub fn resetFilter(self: *MagicLive2dDriver) void {
        self.filter.reset();
        self.latest_frame = null;
        if (self.playing) {
            self.applyFilteredPose(self.latest_raw_pose, self.filter.options.default_dt);
        }
    }

    pub fn currentPose(self: *const MagicLive2dDriver) Pose {
        if (self.latest_frame) |f| return f.pose;
        return neutral_pose;
    }

    pub fn step(self: *MagicLive2dDriver, dt_sec: f32, speech_level: ?f32) Pose {
        if (!self.playing) return neutral_pose;

        const safe_dt: f32 = if (std.math.isFinite(dt_sec)) @max(0.0, dt_sec) else 0.0;
        if (speech_level) |level| {
            _ = self.speech_detector.updateDt(level, safe_dt);
            const target_profile = self.speech_detector.currentProfile();
            if (target_profile != self.active_profile) {
                self.switchProfile(target_profile);
            }
        }

        const clamped_dt = @min(@as(f32, 0.25), safe_dt);
        self.accumulated_sec += clamped_dt;
        const frame_interval_sec: f32 = @floatCast(1.0 / self.current_gen.model.sample_rate_hz);

        while (self.accumulated_sec >= frame_interval_sec) {
            self.latest_raw_pose = self.generateRawPose();
            self.accumulated_sec -= frame_interval_sec;
        }

        self.applyFilteredPose(self.latest_raw_pose, safe_dt);
        return self.currentPose();
    }

    pub fn stepAvatarFrame(
        self: *MagicLive2dDriver,
        input: core.avatar.AvatarFrameInput,
        speech_level: f32,
        out: *core.avatar.AvatarPoseOutput,
    ) void {
        const effective_level = if (input.speech_active and speech_level < 0.8) @as(f32, 0.8) else speech_level;
        const pose = self.step(input.dt, effective_level);
        pose.applyToAvatarPose(out, self.skip_mouth_open);
    }

    fn generateRawPose(self: *MagicLive2dDriver) Pose {
        const noise = @as(f64, self.noise_scale);
        var cur_vals = self.current_gen.nextFrame(noise);
        if (self.outgoing_gen) |*out_gen| {
            if (self.crossfade.isActive()) {
                const out_vals = out_gen.nextFrame(noise);
                const weight = self.crossfade.advanceWeight();
                var blended: [axis_count]f64 = undefined;
                magic.blendValues(&out_vals, &cur_vals, weight, self.crossfade.curve, &blended);
                if (!self.crossfade.isActive()) {
                    self.outgoing_gen = null;
                }
                return Pose.fromSliceF64(&blended).clamped();
            }
            self.outgoing_gen = null;
        }
        return Pose.fromSliceF64(&cur_vals).clamped();
    }

    fn applyFilteredPose(self: *MagicLive2dDriver, raw_pose: Pose, dt_sec: f32) void {
        var frame = self.filter.processWithDt(raw_pose, dt_sec);
        if (self.skip_mouth_open) {
            frame.pose.mouth_open = neutral_pose.mouth_open;
        }
        self.latest_frame = frame;
    }
};

test "output filter enforces bounds and slew rate limits on arbitrary inputs" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const max_slew = 0.5 + @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 1, 500))) / 100.0;
            const dt = 0.005 + @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 1, 100))) / 1000.0;
            var filter = OutputFilter.init(.{
                .enabled = true,
                .smoothing = 0.65,
                .cutoff = 0.02,
                .max_slew_rate_per_sec = max_slew,
            });

            var prev = filter.processWithDt(.{ .head_x = 0.0 }, dt).pose;
            try std.testing.expect(prev.isWithinBounds());

            for (0..12) |_| {
                const raw: Pose = .{
                    .eye_x = if (smith.value(bool)) std.math.nan(f32) else @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -2500, 2500))) / 1000.0,
                    .eye_y = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -2500, 2500))) / 1000.0,
                    .eye_squint = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 1500))) / 1000.0,
                    .head_x = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -2500, 2500))) / 1000.0,
                    .head_y = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -2500, 2500))) / 1000.0,
                    .head_z = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -2500, 2500))) / 1000.0,
                    .body_x = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -2500, 2500))) / 1000.0,
                    .body_y = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -2500, 2500))) / 1000.0,
                    .body_z = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -2500, 2500))) / 1000.0,
                    .mouth_open = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 1500))) / 1000.0,
                };
                const cur = filter.processWithDt(raw, dt).pose;
                try std.testing.expect(cur.isWithinBounds());

                const pv = prev.toValues();
                const cv = cur.toValues();
                const limit = max_slew * dt + 1e-5;
                for (0..axis_count) |i| {
                    try std.testing.expect(@abs(cv[i] - pv[i]) <= limit);
                }
                prev = cur;
            }
        }
    }.property, .{});
}

test "magic live2d driver replays deterministically and crossfades on speech" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const seed = smith.value(u32);
            var drv_a = MagicLive2dDriver.initStarted(.{
                .profile = .idle_calm,
                .seed = seed,
                .crossfade_frames = 10,
                .crossfade_curve = .cosine,
            });
            var drv_b = MagicLive2dDriver.initStarted(.{
                .profile = .idle_calm,
                .seed = seed,
                .crossfade_frames = 10,
                .crossfade_curve = .cosine,
            });

            for (0..25) |step_idx| {
                const level: f32 = if (step_idx >= 5 and step_idx < 18) 0.9 else 0.0;
                const pa = drv_a.step(1.0 / 30.0, level);
                const pb = drv_b.step(1.0 / 30.0, level);
                try std.testing.expect(pa.isWithinBounds());
                try std.testing.expectEqual(pa, pb);
                try std.testing.expectEqual(@as(f32, 0.0), pa.mouth_open);
            }
            try std.testing.expect(drv_a.transition_count >= 1);
        }
    }.property, .{});
}
