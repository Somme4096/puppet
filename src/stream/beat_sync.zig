const std = @import("std");
const prop = @import("prop");

pub const input_analyser_fft_size: usize = 1024;
pub const energy_history_len: usize = 43;

pub const Size = struct {
    width: f32,
    height: f32,
};

pub const CoverRect = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,
};

pub fn coverFit(box: Size, content: Size) CoverRect {
    if (content.width <= 0.0 or content.height <= 0.0 or !std.math.isFinite(content.width) or !std.math.isFinite(content.height)) {
        return .{ .x = 0.0, .y = 0.0, .width = box.width, .height = box.height };
    }
    const scale = @max(box.width / content.width, box.height / content.height);
    const width = content.width * scale;
    const height = content.height * scale;
    return .{
        .x = (box.width - width) * 0.5,
        .y = (box.height - height) * 0.5,
        .width = width,
        .height = height,
    };
}

pub const BeatDetectorConfig = struct {
    energy_threshold: f32 = 1.35,
    min_energy: f32 = 0.002,
    min_beat_interval_ms: u64 = 220,
    smoothing: f32 = 0.8,
    decay_tau_ms: f32 = 180.0,
};

pub const BeatEvent = struct {
    detected: bool = false,
    strength: f32 = 0.0,
    energy: f32 = 0.0,
    avg_energy: f32 = 0.0,
    bpm_estimate: f32 = 0.0,
    timestamp_ms: u64 = 0,
};

pub const BeatDetector = struct {
    config: BeatDetectorConfig = .{},
    active: bool = false,
    history: [energy_history_len]f32 = @splat(0.0),
    history_idx: usize = 0,
    history_count: usize = 0,
    smoothed_energy: f32 = 0.0,
    pulse: f32 = 0.0,
    elapsed_ms: u64 = 0,
    last_beat_ms: ?u64 = null,
    bpm_estimate: f32 = 0.0,

    pub fn init(config: BeatDetectorConfig) BeatDetector {
        return .{ .config = config };
    }

    pub fn setActive(self: *BeatDetector, enabled: bool) void {
        self.active = enabled;
        if (!enabled) {
            self.pulse = 0.0;
        }
    }

    pub fn reset(self: *BeatDetector) void {
        self.history = @splat(0.0);
        self.history_idx = 0;
        self.history_count = 0;
        self.smoothed_energy = 0.0;
        self.pulse = 0.0;
        self.elapsed_ms = 0;
        self.last_beat_ms = null;
        self.bpm_estimate = 0.0;
    }

    pub fn pulseValue(self: *const BeatDetector) f32 {
        return @max(0.0, @min(1.0, self.pulse));
    }

    pub fn processFrame(self: *BeatDetector, samples: []const f32, dt_ms: u64) BeatEvent {
        self.elapsed_ms +|= dt_ms;
        if (dt_ms > 0 and self.config.decay_tau_ms > 0.0) {
            const decay = @exp(-@as(f32, @floatFromInt(dt_ms)) / self.config.decay_tau_ms);
            self.pulse *= decay;
        }

        if (!self.active or samples.len == 0) {
            return .{ .timestamp_ms = self.elapsed_ms };
        }

        var sum_sq: f32 = 0.0;
        for (samples) |s| {
            if (std.math.isFinite(s)) {
                sum_sq += s * s;
            }
        }
        const instant_energy = sum_sq / @as(f32, @floatFromInt(samples.len));
        const alpha = @max(0.0, @min(0.99, self.config.smoothing));
        self.smoothed_energy = self.smoothed_energy * alpha + instant_energy * (1.0 - alpha);

        var avg_energy: f32 = 0.0;
        if (self.history_count > 0) {
            var total: f32 = 0.0;
            for (self.history[0..self.history_count]) |v| total += v;
            avg_energy = total / @as(f32, @floatFromInt(self.history_count));
        }

        self.history[self.history_idx] = instant_energy;
        self.history_idx = (self.history_idx + 1) % energy_history_len;
        if (self.history_count < energy_history_len) self.history_count += 1;

        const cooldown_ok = if (self.last_beat_ms) |prev|
            self.elapsed_ms -| prev >= self.config.min_beat_interval_ms
        else
            true;

        var detected = false;
        var strength: f32 = 0.0;
        if (cooldown_ok and instant_energy >= self.config.min_energy and avg_energy > 0.0) {
            const ratio = instant_energy / avg_energy;
            if (ratio >= self.config.energy_threshold) {
                detected = true;
                strength = @min(1.0, (ratio - 1.0) / 2.0);
                self.pulse = @max(self.pulse, @max(0.25, strength));
                if (self.last_beat_ms) |prev| {
                    const interval = self.elapsed_ms -| prev;
                    if (interval > 0) {
                        const inst_bpm = 60000.0 / @as(f32, @floatFromInt(interval));
                        self.bpm_estimate = if (self.bpm_estimate > 0.0)
                            self.bpm_estimate * 0.7 + inst_bpm * 0.3
                        else
                            inst_bpm;
                    }
                }
                self.last_beat_ms = self.elapsed_ms;
            }
        }

        return .{
            .detected = detected,
            .strength = strength,
            .energy = instant_energy,
            .avg_energy = avg_energy,
            .bpm_estimate = self.bpm_estimate,
            .timestamp_ms = self.elapsed_ms,
        };
    }
};

test "coverFit covers target box centered without leaving gaps" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const bw: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 10, 2000));
            const bh: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 10, 2000));
            const cw: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 0, 2000));
            const ch: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 0, 2000));

            const rect = coverFit(.{ .width = bw, .height = bh }, .{ .width = cw, .height = ch });
            try std.testing.expect(rect.width >= bw - 0.01);
            try std.testing.expect(rect.height >= bh - 0.01);
            try std.testing.expect(rect.x <= 0.01);
            try std.testing.expect(rect.y <= 0.01);
        }
    }.property, .{});
}

test "beat detector outputs finite bounded pulses and detects energy spikes" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var detector = BeatDetector.init(.{});
            detector.setActive(true);

            var quiet: [64]f32 = @splat(0.05);
            for (0..8) |_| {
                const ev = detector.processFrame(&quiet, 20);
                try std.testing.expect(std.math.isFinite(ev.energy));
                try std.testing.expect(detector.pulseValue() >= 0.0 and detector.pulseValue() <= 1.0);
            }

            const amp = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 40, 100))) / 100.0;
            var spike: [64]f32 = @splat(amp);
            const ev = detector.processFrame(&spike, 300);
            try std.testing.expect(ev.detected);
            try std.testing.expect(detector.pulseValue() > 0.0 and detector.pulseValue() <= 1.0);
        }
    }.property, .{});
}
