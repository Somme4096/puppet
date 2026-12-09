const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const magic = @import("magic.zig");

pub const PresetId = core.settings.MagicProfile;

fn buildIdleCalmModel() magic.CompactArHmmModel {
    var m: magic.CompactArHmmModel = .{
        .sample_rate_hz = 30.0,
        .dim = magic.max_compact_dim,
        .channel_count = 4,
        .order = 2,
        .state_count = 2,
    };

    m.channels[0] = .{
        .axis_mask = (1 << 0) | (1 << 3) | (1 << 6) | (1 << 11),
        .mean = 0.008,
        .scale = 0.22,
        .minimum = -0.45,
        .maximum = 0.52,
    };
    m.channels[1] = .{
        .axis_mask = (1 << 1) | (1 << 4) | (1 << 7) | (1 << 12),
        .mean = 0.025,
        .scale = 0.14,
        .minimum = -0.25,
        .maximum = 0.35,
    };
    m.channels[2] = .{
        .axis_mask = (1 << 5),
        .mean = 0.0,
        .scale = 0.045,
        .minimum = -0.15,
        .maximum = 0.15,
    };
    m.channels[3] = .{
        .axis_mask = (1 << 8),
        .mean = 0.0,
        .scale = 0.025,
        .minimum = -0.10,
        .maximum = 0.10,
    };

    m.initial_probabilities[0] = 0.75;
    m.initial_probabilities[1] = 0.25;
    m.transition_probabilities[0][0] = 0.94;
    m.transition_probabilities[0][1] = 0.06;
    m.transition_probabilities[1][0] = 0.12;
    m.transition_probabilities[1][1] = 0.88;

    const lag1_s0 = [_]f64{ 1.32, 1.30, 1.26, 1.24 };
    const lag2_s0 = [_]f64{ -0.38, -0.37, -0.34, -0.32 };
    const lag1_s1 = [_]f64{ 1.38, 1.35, 1.30, 1.28 };
    const lag2_s1 = [_]f64{ -0.44, -0.42, -0.38, -0.36 };

    for (0..4) |c| {
        m.states[0].coefficients[1 + c][c] = lag1_s0[c];
        m.states[0].coefficients[1 + 4 + c][c] = lag2_s0[c];
        m.states[1].coefficients[1 + c][c] = lag1_s1[c];
        m.states[1].coefficients[1 + 4 + c][c] = lag2_s1[c];
    }
    m.states[1].coefficients[1 + 0][1] = 0.02;
    m.states[1].coefficients[1 + 1][2] = 0.015;

    const chol_s0 = [_]f64{ 0.08, 0.07, 0.04, 0.03 };
    const chol_s1 = [_]f64{ 0.14, 0.11, 0.06, 0.04 };
    for (0..4) |c| {
        m.states[0].cov_cholesky[c][c] = chol_s0[c];
        m.states[1].cov_cholesky[c][c] = chol_s1[c];
    }
    m.states[0].cov_cholesky[1][0] = 0.012;
    m.states[1].cov_cholesky[1][0] = 0.025;
    m.states[1].cov_cholesky[2][0] = 0.015;

    m.seed_history[0][0] = 0.0;
    m.seed_history[0][1] = 0.1;
    m.seed_history[1][0] = -0.02;
    m.seed_history[1][1] = 0.08;

    return m;
}

fn buildSpeakingExcitedModel() magic.CompactArHmmModel {
    var m: magic.CompactArHmmModel = .{
        .sample_rate_hz = 30.0,
        .dim = magic.max_compact_dim,
        .channel_count = 5,
        .order = 2,
        .state_count = 2,
    };

    m.channels[0] = .{
        .axis_mask = (1 << 0) | (1 << 3) | (1 << 11),
        .mean = -0.04,
        .scale = 0.28,
        .minimum = -0.68,
        .maximum = 0.55,
    };
    m.channels[1] = .{
        .axis_mask = (1 << 1) | (1 << 4) | (1 << 7) | (1 << 12),
        .mean = -0.02,
        .scale = 0.24,
        .minimum = -0.45,
        .maximum = 0.42,
    };
    m.channels[2] = .{
        .axis_mask = (1 << 5),
        .mean = 0.0,
        .scale = 0.22,
        .minimum = -1.0,
        .maximum = 1.0,
    };
    m.channels[3] = .{
        .axis_mask = (1 << 6),
        .mean = 0.0,
        .scale = 0.20,
        .minimum = -0.55,
        .maximum = 1.0,
    };
    m.channels[4] = .{
        .axis_mask = (1 << 8),
        .mean = 0.0,
        .scale = 0.08,
        .minimum = -0.35,
        .maximum = 0.35,
    };

    m.initial_probabilities[0] = 0.45;
    m.initial_probabilities[1] = 0.55;
    m.transition_probabilities[0][0] = 0.86;
    m.transition_probabilities[0][1] = 0.14;
    m.transition_probabilities[1][0] = 0.10;
    m.transition_probabilities[1][1] = 0.90;

    const lag1_s0 = [_]f64{ 1.24, 1.22, 1.18, 1.20, 1.16 };
    const lag2_s0 = [_]f64{ -0.34, -0.33, -0.30, -0.31, -0.28 };
    const lag1_s1 = [_]f64{ 1.18, 1.16, 1.14, 1.15, 1.12 };
    const lag2_s1 = [_]f64{ -0.32, -0.31, -0.28, -0.29, -0.26 };

    for (0..5) |c| {
        m.states[0].coefficients[1 + c][c] = lag1_s0[c];
        m.states[0].coefficients[1 + 5 + c][c] = lag2_s0[c];
        m.states[1].coefficients[1 + c][c] = lag1_s1[c];
        m.states[1].coefficients[1 + 5 + c][c] = lag2_s1[c];
    }
    m.states[1].coefficients[1 + 0][3] = 0.04;
    m.states[1].coefficients[1 + 1][2] = 0.03;

    const chol_s0 = [_]f64{ 0.16, 0.15, 0.14, 0.12, 0.08 };
    const chol_s1 = [_]f64{ 0.26, 0.24, 0.22, 0.18, 0.12 };
    for (0..5) |c| {
        m.states[0].cov_cholesky[c][c] = chol_s0[c];
        m.states[1].cov_cholesky[c][c] = chol_s1[c];
    }
    m.states[0].cov_cholesky[1][0] = 0.03;
    m.states[0].cov_cholesky[3][0] = 0.04;
    m.states[1].cov_cholesky[1][0] = 0.05;
    m.states[1].cov_cholesky[2][1] = 0.04;
    m.states[1].cov_cholesky[3][0] = 0.06;

    m.seed_history[0][0] = 0.12;
    m.seed_history[0][1] = -0.15;
    m.seed_history[1][0] = 0.08;
    m.seed_history[1][1] = -0.10;

    return m;
}

pub const idle_calm: magic.CompactArHmmModel = buildIdleCalmModel();
pub const speaking_excited: magic.CompactArHmmModel = buildSpeakingExcitedModel();

pub fn presetForProfile(profile: PresetId) *const magic.CompactArHmmModel {
    return switch (profile) {
        .idle_calm => &idle_calm,
        .speaking_excited => &speaking_excited,
    };
}

pub const SpeechActivity = enum {
    idle,
    speaking,
};

pub const SpeechActivityOptions = struct {
    attack_ms: f32 = 150.0,
    release_ms: f32 = 900.0,
    enter_level: f32 = 0.45,
    exit_level: f32 = 0.30,

    pub fn sanitized(self: SpeechActivityOptions) SpeechActivityOptions {
        const attack = core.avatar.clampRange(self.attack_ms, 1.0, 60000.0);
        const release = core.avatar.clampRange(self.release_ms, 1.0, 60000.0);
        const enter = core.avatar.clamp01(self.enter_level);
        const exit = @min(enter, core.avatar.clamp01(self.exit_level));
        return .{
            .attack_ms = attack,
            .release_ms = release,
            .enter_level = enter,
            .exit_level = exit,
        };
    }
};

pub const SpeechActivityDetector = struct {
    options: SpeechActivityOptions,
    activity: SpeechActivity = .idle,
    envelope: f32 = 0.0,
    last_at_ms: ?f64 = null,

    pub fn init(options: SpeechActivityOptions) SpeechActivityDetector {
        return .{
            .options = options.sanitized(),
        };
    }

    pub fn reset(self: *SpeechActivityDetector) void {
        self.activity = .idle;
        self.envelope = 0.0;
        self.last_at_ms = null;
    }

    pub fn currentProfile(self: SpeechActivityDetector) PresetId {
        return switch (self.activity) {
            .idle => .idle_calm,
            .speaking => .speaking_excited,
        };
    }

    pub fn updateAtMs(self: *SpeechActivityDetector, level: f32, at_ms: f64) bool {
        if (!std.math.isFinite(at_ms)) return false;
        const elapsed_ms = if (self.last_at_ms) |prev| @max(0.0, at_ms - prev) else 0.0;
        self.last_at_ms = at_ms;
        return self.updateElapsedMs(level, elapsed_ms);
    }

    pub fn updateDt(self: *SpeechActivityDetector, level: f32, dt_sec: f32) bool {
        const safe_dt: f64 = if (std.math.isFinite(dt_sec)) @max(0.0, @as(f64, dt_sec)) else 0.0;
        const elapsed_ms = safe_dt * 1000.0;
        if (self.last_at_ms) |prev| {
            self.last_at_ms = prev + elapsed_ms;
        } else {
            self.last_at_ms = elapsed_ms;
        }
        return self.updateElapsedMs(level, elapsed_ms);
    }

    fn updateElapsedMs(self: *SpeechActivityDetector, level: f32, elapsed_ms: f64) bool {
        const clamped_level = core.avatar.clamp01(level);
        const tau_ms = if (clamped_level > self.envelope) self.options.attack_ms else self.options.release_ms;
        const ratio: f32 = @floatCast(@max(0.0, elapsed_ms) / @as(f64, tau_ms));
        const alpha: f32 = 1.0 - @exp(-ratio);
        self.envelope += (clamped_level - self.envelope) * alpha;
        if (!std.math.isFinite(self.envelope) or self.envelope < 0.001) {
            self.envelope = 0.0;
        }

        const next: SpeechActivity = switch (self.activity) {
            .idle => if (self.envelope >= self.options.enter_level) .speaking else .idle,
            .speaking => if (self.envelope <= self.options.exit_level) .idle else .speaking,
        };
        const changed = next != self.activity;
        self.activity = next;
        return changed;
    }
};

test "built-in presets are valid and yield bounded deterministic poses" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            try std.testing.expect(idle_calm.isValid());
            try std.testing.expect(speaking_excited.isValid());

            const profile = smith.value(PresetId);
            const seed = smith.value(u32);
            const model = presetForProfile(profile);
            var gen_a = model.toGenerator(seed);
            var gen_b = model.toGenerator(seed);

            for (0..12) |_| {
                const fa = gen_a.nextFrame(1.0);
                const fb = gen_b.nextFrame(1.0);
                for (0..magic.max_compact_dim) |i| {
                    try std.testing.expect(std.math.isFinite(fa[i]));
                    try std.testing.expect(fa[i] >= -1.0 and fa[i] <= 1.0);
                    try std.testing.expectEqual(fa[i], fb[i]);
                }
            }
        }
    }.property, .{});
}

test "speech activity detector enforces attack release hysteresis" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var det = SpeechActivityDetector.init(.{});
            const low = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 250))) / 1000.0;
            for (0..10) |_| {
                _ = det.updateDt(low, 0.1);
                try std.testing.expectEqual(SpeechActivity.idle, det.activity);
            }

            var triggered = false;
            for (0..20) |_| {
                _ = det.updateDt(0.95, 0.05);
                if (det.activity == .speaking) triggered = true;
            }
            try std.testing.expect(triggered);
            try std.testing.expectEqual(PresetId.speaking_excited, det.currentProfile());

            for (0..40) |_| {
                _ = det.updateDt(0.0, 0.1);
            }
            try std.testing.expectEqual(SpeechActivity.idle, det.activity);
            try std.testing.expectEqual(PresetId.idle_calm, det.currentProfile());
        }
    }.property, .{});
}
