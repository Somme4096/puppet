const std = @import("std");
const prop = @import("prop");

pub const AvatarModelType = enum {
    live2d,
    vrm,
};

pub const Emotion = enum {
    neutral,
    happy,
    sad,
    angry,
    surprised,
    think,
    awkward,
    question,
    curious,

    pub fn toName(self: Emotion) []const u8 {
        return switch (self) {
            .neutral => "neutral",
            .happy => "happy",
            .sad => "sad",
            .angry => "angry",
            .surprised => "surprised",
            .think => "think",
            .awkward => "awkward",
            .question => "question",
            .curious => "curious",
        };
    }

    pub fn toLive2dMotionName(self: Emotion) []const u8 {
        return switch (self) {
            .neutral => "Idle",
            .happy => "Happy",
            .sad => "Sad",
            .angry => "Angry",
            .surprised => "Surprise",
            .think => "Think",
            .awkward => "Awkward",
            .question => "Question",
            .curious => "Curious",
        };
    }

    pub fn toVrmExpressionName(self: Emotion) ?[]const u8 {
        return switch (self) {
            .happy => "happy",
            .sad => "sad",
            .angry => "angry",
            .surprised, .curious => "surprised",
            .neutral, .think, .awkward, .question => null,
        };
    }

    pub fn fromString(raw: []const u8) ?Emotion {
        if (std.ascii.eqlIgnoreCase(raw, "neutral") or std.ascii.eqlIgnoreCase(raw, "idle")) return .neutral;
        if (std.ascii.eqlIgnoreCase(raw, "happy")) return .happy;
        if (std.ascii.eqlIgnoreCase(raw, "sad")) return .sad;
        if (std.ascii.eqlIgnoreCase(raw, "angry")) return .angry;
        if (std.ascii.eqlIgnoreCase(raw, "surprised") or std.ascii.eqlIgnoreCase(raw, "surprise")) return .surprised;
        if (std.ascii.eqlIgnoreCase(raw, "think")) return .think;
        if (std.ascii.eqlIgnoreCase(raw, "awkward")) return .awkward;
        if (std.ascii.eqlIgnoreCase(raw, "question")) return .question;
        if (std.ascii.eqlIgnoreCase(raw, "curious")) return .curious;
        return null;
    }
};

pub const ActivityState = enum {
    idle,
    thinking,
    talking,
    working,
    alert,
    notice,
};

pub const VowelWeights = struct {
    a: f32 = 0.0,
    e: f32 = 0.0,
    i: f32 = 0.0,
    o: f32 = 0.0,
    u: f32 = 0.0,

    pub fn clamped(self: VowelWeights) VowelWeights {
        return .{
            .a = clamp01(self.a),
            .e = clamp01(self.e),
            .i = clamp01(self.i),
            .o = clamp01(self.o),
            .u = clamp01(self.u),
        };
    }

    pub fn maxWeight(self: VowelWeights) f32 {
        const c = self.clamped();
        return @max(@max(c.a, c.e), @max(c.i, @max(c.o, c.u)));
    }

    pub fn isSilent(self: VowelWeights, threshold: f32) bool {
        return self.maxWeight() <= threshold;
    }
};

pub const GazeTarget = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,
    active: bool = false,

    pub fn clamped(self: GazeTarget) GazeTarget {
        return .{
            .x = clampRange(self.x, -1.0, 1.0),
            .y = clampRange(self.y, -1.0, 1.0),
            .active = self.active,
        };
    }
};

pub const TouchHitZone = enum {
    none,
    head,
    face,
    body,
};

pub const AvatarModelRef = struct {
    id: []const u8,
    display_model_id: []const u8,
    kind: AvatarModelType,
};

pub const AvatarFrameInput = struct {
    dt: f32 = 1.0 / 60.0,
    emotion: Emotion = .neutral,
    activity: ActivityState = .idle,
    vowels: VowelWeights = .{},
    gaze: GazeTarget = .{},
    beat_pulse: f32 = 0.0,
    speech_active: bool = false,
};

pub const AvatarPoseOutput = struct {
    head_x: f32 = 0.0,
    head_y: f32 = 0.0,
    head_z: f32 = 0.0,
    body_x: f32 = 0.0,
    body_y: f32 = 0.0,
    body_z: f32 = 0.0,
    eye_x: f32 = 0.0,
    eye_y: f32 = 0.0,
    eye_blink_l: f32 = 1.0,
    eye_blink_r: f32 = 1.0,
    mouth_open: f32 = 0.0,
    vowels: VowelWeights = .{},
    breath: f32 = 0.0,

    pub fn isFinite(self: AvatarPoseOutput) bool {
        const vals = [_]f32{
            self.head_x,
            self.head_y,
            self.head_z,
            self.body_x,
            self.body_y,
            self.body_z,
            self.eye_x,
            self.eye_y,
            self.eye_blink_l,
            self.eye_blink_r,
            self.mouth_open,
            self.vowels.a,
            self.vowels.e,
            self.vowels.i,
            self.vowels.o,
            self.vowels.u,
            self.breath,
        };
        for (vals) |v| {
            if (!std.math.isFinite(v)) return false;
        }
        return true;
    }
};

pub fn clamp01(value: f32) f32 {
    return clampRange(value, 0.0, 1.0);
}

pub fn clampRange(value: f32, lo: f32, hi: f32) f32 {
    if (!std.math.isFinite(value)) return lo;
    return @max(lo, @min(hi, value));
}

fn smithScaledFloat(smith: *std.testing.Smith, lo: i16, hi: i16, scale: f32) f32 {
    return @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, lo, hi))) / scale;
}

test "emotion string roundtrip and model naming mappings hold across variants" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const emotion = smith.value(Emotion);
            const name = emotion.toName();
            try std.testing.expectEqual(emotion, Emotion.fromString(name).?);
            try std.testing.expect(emotion.toLive2dMotionName().len > 0);
            if (emotion == .happy or emotion == .sad or emotion == .angry or emotion == .surprised or emotion == .curious) {
                try std.testing.expect(emotion.toVrmExpressionName() != null);
            } else {
                try std.testing.expect(emotion.toVrmExpressionName() == null);
            }
            try std.testing.expectEqual(@as(?Emotion, null), Emotion.fromString("unknown_emotion_token"));
        }
    }.property, .{});
}

test "vowel weights and gaze targets clamp arbitrary finite and non-finite inputs" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const raw: VowelWeights = .{
                .a = if (smith.value(bool)) std.math.nan(f32) else smithScaledFloat(smith, -2000, 2000, 1000.0),
                .e = smithScaledFloat(smith, -2000, 2000, 1000.0),
                .i = smithScaledFloat(smith, -2000, 2000, 1000.0),
                .o = smithScaledFloat(smith, -2000, 2000, 1000.0),
                .u = smithScaledFloat(smith, -2000, 2000, 1000.0),
            };
            const c = raw.clamped();
            const m = raw.maxWeight();
            try std.testing.expect(c.a >= 0.0 and c.a <= 1.0);
            try std.testing.expect(c.e >= 0.0 and c.e <= 1.0);
            try std.testing.expect(c.i >= 0.0 and c.i <= 1.0);
            try std.testing.expect(c.o >= 0.0 and c.o <= 1.0);
            try std.testing.expect(c.u >= 0.0 and c.u <= 1.0);
            try std.testing.expect(m >= 0.0 and m <= 1.0);
            try std.testing.expectEqual(m <= 0.05, raw.isSilent(0.05));

            const gaze: GazeTarget = .{
                .x = if (smith.value(bool)) std.math.inf(f32) else smithScaledFloat(smith, -3000, 3000, 1000.0),
                .y = smithScaledFloat(smith, -3000, 3000, 1000.0),
                .active = smith.value(bool),
            };
            const gc = gaze.clamped();
            try std.testing.expect(gc.x >= -1.0 and gc.x <= 1.0);
            try std.testing.expect(gc.y >= -1.0 and gc.y <= 1.0);
            try std.testing.expect((AvatarPoseOutput{}).isFinite());
        }
    }.property, .{});
}
