const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const queue_capacity: usize = 512;

pub const Vowel = enum(u3) {
    a = 0,
    e = 1,
    i = 2,
    o = 3,
    u = 4,
};

pub const CadencePulse = struct {
    vowel: ?Vowel = null,
    duration_sec: f32 = 0.085,
    intensity: f32 = 0.85,
};

pub const CadenceConfig = struct {
    cap: f32 = 0.7,
    gain: f32 = 0.9,
    syllable_duration_sec: f32 = 0.085,
    short_pause_sec: f32 = 0.14,
    long_pause_sec: f32 = 0.28,
    word_gap_sec: f32 = 0.035,
    attack_rate: f32 = 42.0,
    release_rate: f32 = 26.0,
    snap_epsilon: f32 = 0.01,

    pub fn sanitized(self: CadenceConfig) CadenceConfig {
        return .{
            .cap = core.avatar.clampRange(self.cap, 0.0, 1.0),
            .gain = core.avatar.clampRange(self.gain, 0.0, 3.0),
            .syllable_duration_sec = core.avatar.clampRange(self.syllable_duration_sec, 0.02, 0.5),
            .short_pause_sec = core.avatar.clampRange(self.short_pause_sec, 0.02, 1.0),
            .long_pause_sec = core.avatar.clampRange(self.long_pause_sec, 0.04, 2.0),
            .word_gap_sec = core.avatar.clampRange(self.word_gap_sec, 0.01, 0.5),
            .attack_rate = core.avatar.clampRange(self.attack_rate, 0.1, 200.0),
            .release_rate = core.avatar.clampRange(self.release_rate, 0.1, 200.0),
            .snap_epsilon = core.avatar.clampRange(self.snap_epsilon, 0.0, 0.2),
        };
    }
};

pub const CadenceGenerator = struct {
    config: CadenceConfig = .{},
    queue: [queue_capacity]CadencePulse = undefined,
    head: usize = 0,
    len: usize = 0,
    smooth: [5]f32 = @splat(0.0),
    last_vowel: ?Vowel = null,
    consonant_run: u8 = 0,
    last_was_gap: bool = true,

    pub fn init(config: CadenceConfig) CadenceGenerator {
        return .{
            .config = config.sanitized(),
        };
    }

    pub fn fromMotionSettings(motion: core.settings.MotionSettings) CadenceGenerator {
        return init(.{
            .cap = motion.lipsync_cap,
            .gain = motion.lipsync_gain,
        });
    }

    pub fn reset(self: *CadenceGenerator) void {
        self.head = 0;
        self.len = 0;
        self.smooth = @splat(0.0);
        self.last_vowel = null;
        self.consonant_run = 0;
        self.last_was_gap = true;
    }

    pub fn queuedCount(self: *const CadenceGenerator) usize {
        return self.len;
    }

    pub fn remainingDurationSec(self: *const CadenceGenerator) f32 {
        var total: f32 = 0.0;
        for (0..self.len) |offset| {
            const idx = (self.head + offset) % queue_capacity;
            total += @max(0.0, self.queue[idx].duration_sec);
        }
        return total;
    }

    pub fn isSpeaking(self: *const CadenceGenerator) bool {
        if (self.len > 0) return true;
        const cfg = self.config.sanitized();
        for (self.smooth) |val| {
            if (val > cfg.snap_epsilon) return true;
        }
        return false;
    }

    pub fn pushText(self: *CadenceGenerator, utf8_chunk: []const u8) void {
        const cfg = self.config.sanitized();
        var idx: usize = 0;
        while (idx < utf8_chunk.len) {
            const cp = nextUtf8Codepoint(utf8_chunk, &idx);
            self.ingestCodepoint(cp, cfg);
        }
    }

    pub fn update(self: *CadenceGenerator, delta_seconds: f32) core.avatar.VowelWeights {
        const cfg = self.config.sanitized();
        const dt = if (std.math.isFinite(delta_seconds) and delta_seconds > 0.0) delta_seconds else 0.0;

        var rem = dt;
        while (rem > 0.0 and self.len > 0) {
            const front = &self.queue[self.head];
            if (front.duration_sec <= rem) {
                rem -= @max(0.0, front.duration_sec);
                self.head = (self.head + 1) % queue_capacity;
                self.len -= 1;
            } else {
                front.duration_sec -= rem;
                rem = 0.0;
            }
        }

        var target: [5]f32 = @splat(0.0);
        if (self.len > 0) {
            const active = self.queue[self.head];
            if (active.vowel) |v| {
                const raw_target = active.intensity * cfg.gain * cfg.cap;
                target[@backingInt(v)] = core.avatar.clampRange(raw_target, 0.0, cfg.cap);
            }
        }

        for (0..5) |v_idx| {
            const from = self.smooth[v_idx];
            const to = target[v_idx];
            const coeff = if (to > from) cfg.attack_rate else cfg.release_rate;
            const rate = 1.0 - @exp(-coeff * dt);
            self.smooth[v_idx] = core.avatar.clampRange(from + (to - from) * rate, 0.0, cfg.cap);
        }

        return self.currentWeights();
    }

    pub fn currentWeights(self: *const CadenceGenerator) core.avatar.VowelWeights {
        const cfg = self.config.sanitized();
        return .{
            .a = if (self.smooth[0] <= cfg.snap_epsilon) 0.0 else self.smooth[0],
            .e = if (self.smooth[1] <= cfg.snap_epsilon) 0.0 else self.smooth[1],
            .i = if (self.smooth[2] <= cfg.snap_epsilon) 0.0 else self.smooth[2],
            .o = if (self.smooth[3] <= cfg.snap_epsilon) 0.0 else self.smooth[3],
            .u = if (self.smooth[4] <= cfg.snap_epsilon) 0.0 else self.smooth[4],
        };
    }

    pub fn mouthOpen(self: *const CadenceGenerator) f32 {
        return self.currentWeights().maxWeight();
    }

    fn enqueue(self: *CadenceGenerator, pulse: CadencePulse) void {
        if (self.len >= queue_capacity) return;
        const tail = (self.head + self.len) % queue_capacity;
        self.queue[tail] = pulse;
        self.len += 1;
    }

    fn ingestCodepoint(self: *CadenceGenerator, cp: u21, cfg: CadenceConfig) void {
        if (isLongPauseCodepoint(cp)) {
            self.consonant_run = 0;
            self.last_vowel = null;
            if (!self.last_was_gap) {
                self.enqueue(.{ .vowel = null, .duration_sec = cfg.long_pause_sec, .intensity = 0.0 });
                self.last_was_gap = true;
            }
            return;
        }

        if (isShortPauseCodepoint(cp)) {
            self.consonant_run = 0;
            self.last_vowel = null;
            if (!self.last_was_gap) {
                self.enqueue(.{ .vowel = null, .duration_sec = cfg.short_pause_sec, .intensity = 0.0 });
                self.last_was_gap = true;
            }
            return;
        }

        if (isWhitespaceCodepoint(cp)) {
            self.consonant_run = 0;
            self.last_vowel = null;
            if (!self.last_was_gap) {
                self.enqueue(.{ .vowel = null, .duration_sec = cfg.word_gap_sec, .intensity = 0.0 });
                self.last_was_gap = true;
            }
            return;
        }

        if (latinVowelFromCodepoint(cp)) |v| {
            self.consonant_run = 0;
            self.last_was_gap = false;
            if (self.last_vowel == v) {
                self.enqueue(.{ .vowel = v, .duration_sec = cfg.syllable_duration_sec * 0.55, .intensity = 0.65 });
            } else {
                self.enqueue(.{ .vowel = v, .duration_sec = cfg.syllable_duration_sec, .intensity = 0.88 });
                self.last_vowel = v;
            }
            return;
        }

        if (isLatinConsonant(cp)) {
            self.last_vowel = null;
            self.last_was_gap = false;
            self.consonant_run +|= 1;
            if (self.consonant_run >= 3) {
                self.consonant_run = 0;
                const fallback_vowel: Vowel = if ((cp & 1) == 0) .e else .i;
                self.enqueue(.{ .vowel = fallback_vowel, .duration_sec = cfg.syllable_duration_sec * 0.7, .intensity = 0.45 });
            }
            return;
        }

        if (kanaVowelFromCodepoint(cp)) |kana| {
            self.consonant_run = 0;
            self.last_vowel = kana;
            self.last_was_gap = kana == null;
            if (kana) |v| {
                self.enqueue(.{ .vowel = v, .duration_sec = cfg.syllable_duration_sec, .intensity = 0.9 });
            } else {
                self.enqueue(.{ .vowel = null, .duration_sec = cfg.word_gap_sec, .intensity = 0.0 });
            }
            return;
        }

        if (isCjkOrHangulCodepoint(cp)) {
            self.consonant_run = 0;
            self.last_was_gap = false;
            const vowels = [_]Vowel{ .a, .o, .i, .e, .u };
            const v = vowels[@intCast(cp % vowels.len)];
            self.last_vowel = v;
            self.enqueue(.{ .vowel = v, .duration_sec = cfg.syllable_duration_sec * 1.05, .intensity = 0.85 });
            return;
        }

        if (cp >= '0' and cp <= '9') {
            self.consonant_run = 0;
            self.last_was_gap = false;
            const digit_vowels = [_]Vowel{ .o, .a, .u, .a, .o, .u, .u, .a, .a, .u };
            const v = digit_vowels[@intCast(cp - '0')];
            self.last_vowel = v;
            self.enqueue(.{ .vowel = v, .duration_sec = cfg.syllable_duration_sec, .intensity = 0.8 });
        }
    }
};

fn isLongPauseCodepoint(cp: u21) bool {
    return cp == '.' or cp == '!' or cp == '?' or cp == '\n' or cp == '\r' or
        cp == 0x3002 or cp == 0xFF01 or cp == 0xFF1F;
}

fn isShortPauseCodepoint(cp: u21) bool {
    return cp == ',' or cp == ';' or cp == ':' or cp == '-' or cp == '(' or cp == ')' or
        cp == 0x3001 or cp == 0xFF0C or cp == 0xFF1B or cp == 0xFF1A;
}

fn isWhitespaceCodepoint(cp: u21) bool {
    return cp == ' ' or cp == '\t' or cp == 0x3000;
}

fn latinVowelFromCodepoint(cp: u21) ?Vowel {
    return switch (cp) {
        'a', 'A' => .a,
        'e', 'E' => .e,
        'i', 'I', 'y', 'Y' => .i,
        'o', 'O' => .o,
        'u', 'U' => .u,
        else => null,
    };
}

fn isLatinConsonant(cp: u21) bool {
    if ((cp >= 'a' and cp <= 'z') or (cp >= 'A' and cp <= 'Z')) {
        return latinVowelFromCodepoint(cp) == null;
    }
    return false;
}

fn isCjkOrHangulCodepoint(cp: u21) bool {
    return (cp >= 0x4E00 and cp <= 0x9FFF) or
        (cp >= 0x3400 and cp <= 0x4DBF) or
        (cp >= 0xAC00 and cp <= 0xD7AF);
}

const kana_table = [84]?Vowel{
    .a, .a, .i,   .i, .u,   .u, .e, .e, .o, .o,
    .a, .a, .i,   .i, .u,   .u, .e, .e, .o, .o,
    .a, .a, .i,   .i, .u,   .u, .e, .e, .o, .o,
    .a, .a, .i,   .i, null, .u, .u, .e, .e, .o,
    .o, .a, .i,   .u, .e,   .o, .a, .a, .a, .i,
    .i, .i, .u,   .u, .u,   .e, .e, .e, .o, .o,
    .o, .a, .i,   .u, .e,   .o, .a, .a, .u, .u,
    .o, .o, .a,   .i, .u,   .e, .o, .a, .a, .i,
    .e, .o, null, .u,
};

fn kanaVowelFromCodepoint(cp: u21) ??Vowel {
    if (cp >= 0x3041 and cp <= 0x3094) {
        return kana_table[@intCast(cp - 0x3041)];
    }
    if (cp >= 0x30A1 and cp <= 0x30F4) {
        return kana_table[@intCast(cp - 0x30A1)];
    }
    if (cp == 0x30FC) {
        return .a;
    }
    return null;
}

fn nextUtf8Codepoint(bytes: []const u8, idx: *usize) u21 {
    const i = idx.*;
    const b0 = bytes[i];
    if (b0 < 0x80) {
        idx.* = i + 1;
        return b0;
    }
    if ((b0 & 0xE0) == 0xC0 and i + 1 < bytes.len) {
        const b1 = bytes[i + 1];
        if ((b1 & 0xC0) == 0x80) {
            const cp: u21 = (@as(u21, b0 & 0x1F) << 6) | @as(u21, b1 & 0x3F);
            if (cp >= 0x80) {
                idx.* = i + 2;
                return cp;
            }
        }
    } else if ((b0 & 0xF0) == 0xE0 and i + 2 < bytes.len) {
        const b1 = bytes[i + 1];
        const b2 = bytes[i + 2];
        if ((b1 & 0xC0) == 0x80 and (b2 & 0xC0) == 0x80) {
            const cp: u21 = (@as(u21, b0 & 0x0F) << 12) | (@as(u21, b1 & 0x3F) << 6) | @as(u21, b2 & 0x3F);
            if (cp >= 0x800 and !(cp >= 0xD800 and cp <= 0xDFFF)) {
                idx.* = i + 3;
                return cp;
            }
        }
    } else if ((b0 & 0xF8) == 0xF0 and i + 3 < bytes.len) {
        const b1 = bytes[i + 1];
        const b2 = bytes[i + 2];
        const b3 = bytes[i + 3];
        if ((b1 & 0xC0) == 0x80 and (b2 & 0xC0) == 0x80 and (b3 & 0xC0) == 0x80) {
            const cp: u21 = (@as(u21, b0 & 0x07) << 18) | (@as(u21, b1 & 0x3F) << 12) | (@as(u21, b2 & 0x3F) << 6) | @as(u21, b3 & 0x3F);
            if (cp >= 0x10000 and cp <= 0x10FFFF) {
                idx.* = i + 4;
                return cp;
            }
        }
    }
    idx.* = i + 1;
    return 0xFFFD;
}

test "cadence generator handles arbitrary UTF-8 chunks within cap bounds and drains to silence" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const cap = 0.25 + 0.75 * @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;
            var gen = CadenceGenerator.init(.{ .cap = cap });

            var raw: [96]u8 = undefined;
            const len: usize = smith.valueRangeAtMost(u8, 0, @intCast(raw.len));
            smith.bytes(raw[0..len]);
            gen.pushText(raw[0..len]);

            gen.pushText("Hello! こんにちは世界。");
            try std.testing.expect(gen.queuedCount() > 0);
            try std.testing.expect(gen.remainingDurationSec() > 0.0);

            const total_sec = gen.remainingDurationSec() + 1.0;
            var elapsed: f32 = 0.0;
            var last: core.avatar.VowelWeights = .{};
            while (elapsed < total_sec) {
                const step: f32 = 0.016;
                last = gen.update(step);
                elapsed += step;
                try std.testing.expect(last.a >= 0.0 and last.a <= cap + 1.0e-5);
                try std.testing.expect(last.e >= 0.0 and last.e <= cap + 1.0e-5);
                try std.testing.expect(last.i >= 0.0 and last.i <= cap + 1.0e-5);
                try std.testing.expect(last.o >= 0.0 and last.o <= cap + 1.0e-5);
                try std.testing.expect(last.u >= 0.0 and last.u <= cap + 1.0e-5);
                try std.testing.expect(gen.mouthOpen() >= 0.0 and gen.mouthOpen() <= cap + 1.0e-5);
            }

            try std.testing.expectEqual(@as(usize, 0), gen.queuedCount());
            try std.testing.expectEqual(@as(f32, 0.0), last.a);
            try std.testing.expectEqual(@as(f32, 0.0), last.e);
            try std.testing.expectEqual(@as(f32, 0.0), last.i);
            try std.testing.expectEqual(@as(f32, 0.0), last.o);
            try std.testing.expectEqual(@as(f32, 0.0), last.u);
            try std.testing.expect(!gen.isSpeaking());
        }
    }.property, .{});
}
