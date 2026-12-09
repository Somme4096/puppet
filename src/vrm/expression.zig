const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const ExpressionTarget = struct {
    name: []const u8,
    value: f32,
};

pub const EmotionStateSpec = struct {
    expressions: []const ExpressionTarget,
    blend_duration: f32 = 0.3,
};

pub const StringFloatEntry = struct {
    key: []u8,
    value: f32,
};

pub const StringFloatMap = struct {
    entries: std.ArrayList(StringFloatEntry) = .empty,

    pub fn deinit(self: *StringFloatMap, gpa: std.mem.Allocator) void {
        self.clear(gpa);
        self.entries.deinit(gpa);
    }

    pub fn clear(self: *StringFloatMap, gpa: std.mem.Allocator) void {
        for (self.entries.items) |entry| {
            gpa.free(entry.key);
        }
        self.entries.clearRetainingCapacity();
    }

    pub fn count(self: *const StringFloatMap) usize {
        return self.entries.items.len;
    }

    pub fn get(self: *const StringFloatMap, key: []const u8) ?f32 {
        for (self.entries.items) |entry| {
            if (std.mem.eql(u8, entry.key, key)) return entry.value;
        }
        return null;
    }

    pub fn findIgnoreCaseKey(self: *const StringFloatMap, key: []const u8) ?[]const u8 {
        for (self.entries.items) |entry| {
            if (std.ascii.eqlIgnoreCase(entry.key, key)) return entry.key;
        }
        return null;
    }

    pub fn put(self: *StringFloatMap, gpa: std.mem.Allocator, key: []const u8, value: f32) !void {
        for (self.entries.items) |*entry| {
            if (std.mem.eql(u8, entry.key, key)) {
                entry.value = value;
                return;
            }
        }
        const duped = try gpa.dupe(u8, key);
        errdefer gpa.free(duped);
        try self.entries.append(gpa, .{ .key = duped, .value = value });
    }
};

pub const StringSet = struct {
    items_list: std.ArrayList([]u8) = .empty,

    pub fn deinit(self: *StringSet, gpa: std.mem.Allocator) void {
        self.clear(gpa);
        self.items_list.deinit(gpa);
    }

    pub fn clear(self: *StringSet, gpa: std.mem.Allocator) void {
        for (self.items_list.items) |item| {
            gpa.free(item);
        }
        self.items_list.clearRetainingCapacity();
    }

    pub fn add(self: *StringSet, gpa: std.mem.Allocator, key: []const u8) !void {
        for (self.items_list.items) |item| {
            if (std.mem.eql(u8, item, key)) return;
        }
        const duped = try gpa.dupe(u8, key);
        errdefer gpa.free(duped);
        try self.items_list.append(gpa, duped);
    }
};

pub const ExpressionManager = struct {
    values: StringFloatMap = .{},

    pub fn deinit(self: *ExpressionManager, gpa: std.mem.Allocator) void {
        self.values.deinit(gpa);
    }

    pub fn registerExpression(self: *ExpressionManager, gpa: std.mem.Allocator, name: []const u8) !void {
        if (self.values.get(name) == null) {
            try self.values.put(gpa, name, 0.0);
        }
    }

    pub fn getValue(self: *const ExpressionManager, name: []const u8) ?f32 {
        return self.values.get(name);
    }

    pub fn setValue(self: *ExpressionManager, gpa: std.mem.Allocator, name: []const u8, value: f32) !void {
        const clamped = core.avatar.clamp01(value);
        if (self.values.findIgnoreCaseKey(name)) |actual| {
            try self.values.put(gpa, actual, clamped);
            return;
        }
        try self.values.put(gpa, name, clamped);
    }

    pub fn findIgnoreCaseName(self: *const ExpressionManager, name: []const u8) ?[]const u8 {
        return self.values.findIgnoreCaseKey(name);
    }
};

const OwnedEmotionTarget = struct {
    name: []u8,
    value: f32,
};

const OwnedEmotionState = struct {
    name: []u8,
    expressions: []OwnedEmotionTarget,
    blend_duration: f32,

    fn deinit(self: *OwnedEmotionState, gpa: std.mem.Allocator) void {
        gpa.free(self.name);
        for (self.expressions) |expr| {
            gpa.free(expr.name);
        }
        gpa.free(self.expressions);
    }
};

pub fn lerp(start: f32, end: f32, t: f32) f32 {
    return start + (end - start) * t;
}

pub fn easeInOutCubic(t: f32) f32 {
    const x = core.avatar.clamp01(t);
    if (x < 0.5) return 4.0 * x * x * x;
    const u = -2.0 * x + 2.0;
    return 1.0 - (u * u * u) / 2.0;
}

pub fn isVisemeName(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, "aa") or
        std.ascii.eqlIgnoreCase(name, "ee") or
        std.ascii.eqlIgnoreCase(name, "ih") or
        std.ascii.eqlIgnoreCase(name, "oh") or
        std.ascii.eqlIgnoreCase(name, "ou");
}

pub fn emotionNameFromCore(emotion: core.avatar.Emotion) []const u8 {
    return switch (emotion) {
        .neutral => "neutral",
        .happy => "happy",
        .sad => "sad",
        .angry => "angry",
        .surprised, .curious => "surprised",
        .think => "think",
        .awkward, .question => "neutral",
    };
}

pub const VrmEmoteController = struct {
    emotion_states: std.ArrayList(OwnedEmotionState) = .empty,
    current_emotion: ?[]u8 = null,
    is_transitioning: bool = false,
    transition_progress: f32 = 0.0,
    is_viseme_transitioning: bool = false,
    viseme_transition_progress: f32 = 0.0,
    viseme_start_values: StringFloatMap = .{},
    viseme_blend_duration: f32 = 0.3,
    current_expression_values: StringFloatMap = .{},
    target_expression_values: StringFloatMap = .{},
    tracked_expression_names: StringSet = .{},
    was_skipping_visemes: bool = false,
    reset_remaining_sec: ?f32 = null,

    pub fn init(gpa: std.mem.Allocator) !VrmEmoteController {
        var self: VrmEmoteController = .{};
        errdefer self.deinit(gpa);

        try self.addEmotionState(gpa, "happy", .{
            .expressions = &.{
                .{ .name = "happy", .value = 0.7 },
                .{ .name = "aa", .value = 0.2 },
            },
            .blend_duration = 0.4,
        });
        try self.addEmotionState(gpa, "sad", .{
            .expressions = &.{
                .{ .name = "sad", .value = 0.7 },
                .{ .name = "oh", .value = 0.15 },
            },
            .blend_duration = 0.4,
        });
        try self.addEmotionState(gpa, "angry", .{
            .expressions = &.{
                .{ .name = "angry", .value = 0.7 },
                .{ .name = "ee", .value = 0.3 },
            },
            .blend_duration = 0.3,
        });
        try self.addEmotionState(gpa, "surprised", .{
            .expressions = &.{
                .{ .name = "surprised", .value = 0.8 },
                .{ .name = "oh", .value = 0.4 },
            },
            .blend_duration = 0.15,
        });
        try self.addEmotionState(gpa, "neutral", .{
            .expressions = &.{
                .{ .name = "neutral", .value = 1.0 },
            },
            .blend_duration = 0.6,
        });
        try self.addEmotionState(gpa, "think", .{
            .expressions = &.{
                .{ .name = "think", .value = 0.7 },
            },
            .blend_duration = 0.5,
        });
        try self.addEmotionState(gpa, "relaxed", .{
            .expressions = &.{
                .{ .name = "relaxed", .value = 0.7 },
            },
            .blend_duration = 0.4,
        });
        return self;
    }

    pub fn deinit(self: *VrmEmoteController, gpa: std.mem.Allocator) void {
        if (self.current_emotion) |ce| {
            gpa.free(ce);
            self.current_emotion = null;
        }
        for (self.emotion_states.items) |*state| {
            state.deinit(gpa);
        }
        self.emotion_states.deinit(gpa);
        self.viseme_start_values.deinit(gpa);
        self.current_expression_values.deinit(gpa);
        self.target_expression_values.deinit(gpa);
        self.tracked_expression_names.deinit(gpa);
    }

    pub fn addEmotionState(self: *VrmEmoteController, gpa: std.mem.Allocator, name: []const u8, spec: EmotionStateSpec) !void {
        self.removeEmotionState(gpa, name);
        const owned_name = try gpa.dupe(u8, name);
        errdefer gpa.free(owned_name);

        var owned_exprs = try gpa.alloc(OwnedEmotionTarget, spec.expressions.len);
        var built: usize = 0;
        errdefer {
            for (0..built) |k| gpa.free(owned_exprs[k].name);
            gpa.free(owned_exprs);
        }
        for (spec.expressions, 0..) |expr, i| {
            owned_exprs[i] = .{
                .name = try gpa.dupe(u8, expr.name),
                .value = expr.value,
            };
            built += 1;
        }
        const dur = if (std.math.isFinite(spec.blend_duration) and spec.blend_duration > 0.0) spec.blend_duration else 0.3;
        try self.emotion_states.append(gpa, .{
            .name = owned_name,
            .expressions = owned_exprs,
            .blend_duration = dur,
        });
    }

    pub fn removeEmotionState(self: *VrmEmoteController, gpa: std.mem.Allocator, name: []const u8) void {
        for (self.emotion_states.items, 0..) |*state, i| {
            if (std.mem.eql(u8, state.name, name)) {
                var removed = self.emotion_states.swapRemove(i);
                removed.deinit(gpa);
                return;
            }
        }
    }

    fn findEmotionState(self: *const VrmEmoteController, name: []const u8) ?*const OwnedEmotionState {
        for (self.emotion_states.items) |*state| {
            if (std.mem.eql(u8, state.name, name)) return state;
        }
        return null;
    }

    pub fn setEmotion(
        self: *VrmEmoteController,
        gpa: std.mem.Allocator,
        manager: *const ExpressionManager,
        emotion_name: []const u8,
        intensity: f32,
    ) !bool {
        const normalized_intensity = core.avatar.clamp01(intensity);
        if (normalized_intensity <= 0.0) return false;
        const emotion_state = self.findEmotionState(emotion_name) orelse return false;

        self.reset_remaining_sec = null;
        if (self.current_emotion) |prev| gpa.free(prev);
        self.current_emotion = try gpa.dupe(u8, emotion_name);
        self.is_transitioning = true;
        self.transition_progress = 0.0;
        self.is_viseme_transitioning = false;
        self.viseme_transition_progress = 0.0;
        self.viseme_start_values.clear(gpa);
        self.was_skipping_visemes = false;

        self.current_expression_values.clear(gpa);
        self.target_expression_values.clear(gpa);

        var names_to_capture: StringSet = .{};
        defer names_to_capture.deinit(gpa);

        for (self.emotion_states.items) |state| {
            for (state.expressions) |expr| {
                if (manager.findIgnoreCaseName(expr.name)) |actual| {
                    try names_to_capture.add(gpa, actual);
                }
            }
        }
        for (self.tracked_expression_names.items_list.items) |tracked| {
            try names_to_capture.add(gpa, tracked);
        }

        for (names_to_capture.items_list.items) |name| {
            const cur_val = manager.getValue(name) orelse 0.0;
            try self.current_expression_values.put(gpa, name, cur_val);
            try self.target_expression_values.put(gpa, name, 0.0);
        }

        self.tracked_expression_names.clear(gpa);
        for (names_to_capture.items_list.items) |name| {
            try self.tracked_expression_names.add(gpa, name);
        }

        for (emotion_state.expressions) |expr| {
            const actual_name = manager.findIgnoreCaseName(expr.name) orelse expr.name;
            try self.target_expression_values.put(gpa, actual_name, core.avatar.clamp01(expr.value * normalized_intensity));
            try self.tracked_expression_names.add(gpa, actual_name);
        }
        return true;
    }

    pub fn setEmotionWithResetAfter(
        self: *VrmEmoteController,
        gpa: std.mem.Allocator,
        manager: *const ExpressionManager,
        emotion_name: []const u8,
        duration_sec: f32,
        intensity: f32,
    ) !bool {
        if (core.avatar.clamp01(intensity) <= 0.0) return false;
        self.reset_remaining_sec = null;
        if (!(try self.setEmotion(gpa, manager, emotion_name, intensity))) return false;
        if (std.math.isFinite(duration_sec) and duration_sec > 0.0) {
            self.reset_remaining_sec = duration_sec;
        }
        return true;
    }

    fn hasNonzeroEyeAffectingTarget(values: *const StringFloatMap) bool {
        for (values.entries.items) |entry| {
            if (entry.value > 0.001 and !isVisemeName(entry.key)) return true;
        }
        return false;
    }

    pub fn isEmoteActive(self: *const VrmEmoteController) bool {
        if (self.current_emotion) |cur| {
            if (!std.mem.eql(u8, cur, "neutral") and hasNonzeroEyeAffectingTarget(&self.target_expression_values)) {
                return true;
            }
        }
        if (self.is_transitioning or self.is_viseme_transitioning) {
            return hasNonzeroEyeAffectingTarget(&self.current_expression_values);
        }
        return false;
    }

    pub fn update(
        self: *VrmEmoteController,
        gpa: std.mem.Allocator,
        manager: *ExpressionManager,
        delta_time: f32,
        skip_visemes: bool,
    ) !void {
        const dt = if (std.math.isFinite(delta_time) and delta_time > 0.0) delta_time else 0.0;

        if (self.reset_remaining_sec) |rem| {
            const next_rem = rem - dt;
            if (next_rem <= 0.0) {
                self.reset_remaining_sec = null;
                _ = try self.setEmotion(gpa, manager, "neutral", 1.0);
            } else {
                self.reset_remaining_sec = next_rem;
            }
        }

        const cur_name = self.current_emotion orelse return;

        if (skip_visemes) {
            self.was_skipping_visemes = true;
            self.is_viseme_transitioning = false;
            self.viseme_start_values.clear(gpa);
        } else if (self.was_skipping_visemes) {
            self.was_skipping_visemes = false;
            self.viseme_start_values.clear(gpa);
            for (self.target_expression_values.entries.items) |entry| {
                if (!isVisemeName(entry.key)) continue;
                const cur_val = manager.getValue(entry.key) orelse 0.0;
                if (@abs(entry.value - cur_val) > 0.001) {
                    try self.viseme_start_values.put(gpa, entry.key, cur_val);
                }
            }
            if (self.viseme_start_values.count() > 0) {
                self.is_viseme_transitioning = true;
                self.viseme_transition_progress = 0.0;
                const state = self.findEmotionState(cur_name);
                self.viseme_blend_duration = if (state) |s| s.blend_duration else 0.3;
            }
        }

        if (self.is_viseme_transitioning) {
            self.viseme_transition_progress += dt / @max(self.viseme_blend_duration, 0.001);
            const is_viseme_settling = self.viseme_transition_progress >= 1.0;
            if (is_viseme_settling) {
                self.viseme_transition_progress = 1.0;
                self.is_viseme_transitioning = false;
            }

            for (self.viseme_start_values.entries.items) |entry| {
                const target_val = self.target_expression_values.get(entry.key) orelse 0.0;
                const val = if (is_viseme_settling)
                    target_val
                else
                    lerp(entry.value, target_val, easeInOutCubic(self.viseme_transition_progress));
                try manager.setValue(gpa, entry.key, val);
                try self.current_expression_values.put(gpa, entry.key, val);
            }

            if (is_viseme_settling and !self.is_transitioning and std.mem.eql(u8, cur_name, "neutral")) {
                self.releaseOwnership(gpa);
                return;
            }
        }

        if (self.is_transitioning) {
            const state = self.findEmotionState(cur_name);
            const blend_dur = if (state) |s| s.blend_duration else 0.3;

            self.transition_progress += dt / @max(blend_dur, 0.001);
            const is_settling = self.transition_progress >= 1.0;
            if (is_settling) {
                self.transition_progress = 1.0;
                self.is_transitioning = false;
            }

            for (self.target_expression_values.entries.items) |entry| {
                if (skip_visemes and isVisemeName(entry.key)) continue;
                if (self.is_viseme_transitioning and isVisemeName(entry.key)) continue;
                const start_val = self.current_expression_values.get(entry.key) orelse 0.0;
                const val = if (is_settling)
                    entry.value
                else
                    lerp(start_val, entry.value, easeInOutCubic(self.transition_progress));
                try manager.setValue(gpa, entry.key, val);
            }

            if (is_settling and !self.is_viseme_transitioning and std.mem.eql(u8, cur_name, "neutral")) {
                self.releaseOwnership(gpa);
            }
        } else if (self.current_emotion != null) {
            for (self.target_expression_values.entries.items) |entry| {
                if (skip_visemes and isVisemeName(entry.key)) continue;
                if (self.is_viseme_transitioning and isVisemeName(entry.key)) continue;
                try manager.setValue(gpa, entry.key, entry.value);
            }
        }
    }

    fn releaseOwnership(self: *VrmEmoteController, gpa: std.mem.Allocator) void {
        if (self.current_emotion) |ce| {
            gpa.free(ce);
            self.current_emotion = null;
        }
        self.current_expression_values.clear(gpa);
        self.target_expression_values.clear(gpa);
        self.viseme_start_values.clear(gpa);
        self.tracked_expression_names.clear(gpa);
    }
};

test "easeInOutCubic is monotonic bounded and symmetric" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const a = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 1000))) / 1000.0;
            const b = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, @intFromFloat(a * 1000.0), 1000))) / 1000.0;
            const ea = easeInOutCubic(a);
            const eb = easeInOutCubic(b);
            try std.testing.expect(ea >= 0.0 and ea <= 1.0);
            try std.testing.expect(eb >= 0.0 and eb <= 1.0);
            try std.testing.expect(ea <= eb + 1e-6);
            try std.testing.expectApproxEqAbs(@as(f32, 0.0), easeInOutCubic(0.0), 1e-6);
            try std.testing.expectApproxEqAbs(@as(f32, 1.0), easeInOutCubic(1.0), 1e-6);
            try std.testing.expectApproxEqAbs(@as(f32, 1.0), easeInOutCubic(a) + easeInOutCubic(1.0 - a), 1e-5);
        }
    }.property, .{});
}

test "tracked expression cleanup drives removed custom emotion morphs back to zero" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var mgr: ExpressionManager = .{};
            defer mgr.deinit(gpa);
            try mgr.registerExpression(gpa, "custom_wink");
            try mgr.registerExpression(gpa, "neutral");
            try mgr.registerExpression(gpa, "happy");
            try mgr.registerExpression(gpa, "aa");

            var ctrl = try VrmEmoteController.init(gpa);
            defer ctrl.deinit(gpa);

            const w = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 200, 1000))) / 1000.0;
            try ctrl.addEmotionState(gpa, "custom", .{
                .expressions = &.{.{ .name = "custom_wink", .value = w }},
                .blend_duration = 0.2,
            });
            _ = try ctrl.setEmotion(gpa, &mgr, "custom", 1.0);
            try ctrl.update(gpa, &mgr, 0.25, false);
            try std.testing.expectApproxEqAbs(w, mgr.getValue("custom_wink").?, 1e-5);

            ctrl.removeEmotionState(gpa, "custom");
            _ = try ctrl.setEmotion(gpa, &mgr, "neutral", 1.0);
            try ctrl.update(gpa, &mgr, 0.7, false);

            try std.testing.expectApproxEqAbs(@as(f32, 0.0), mgr.getValue("custom_wink").?, 1e-5);
            try std.testing.expect(ctrl.current_emotion == null);
            try std.testing.expect(!ctrl.isEmoteActive());
        }
    }.property, .{ .trials = 64 });
}

test "viseme arbitration skips mouth morphs during speech and blends smoothly after release" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var mgr: ExpressionManager = .{};
            defer mgr.deinit(gpa);
            try mgr.registerExpression(gpa, "happy");
            try mgr.registerExpression(gpa, "aa");
            try mgr.registerExpression(gpa, "neutral");

            var ctrl = try VrmEmoteController.init(gpa);
            defer ctrl.deinit(gpa);

            const speech_aa = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 400, 900))) / 1000.0;
            try mgr.setValue(gpa, "aa", speech_aa);

            _ = try ctrl.setEmotion(gpa, &mgr, "happy", 1.0);
            try ctrl.update(gpa, &mgr, 0.5, true);

            try std.testing.expectApproxEqAbs(@as(f32, 0.7), mgr.getValue("happy").?, 1e-5);
            try std.testing.expectApproxEqAbs(speech_aa, mgr.getValue("aa").?, 1e-5);

            try ctrl.update(gpa, &mgr, 0.2, false);
            try std.testing.expect(ctrl.is_viseme_transitioning);
            const mid_aa = mgr.getValue("aa").?;
            const lo = @min(speech_aa, @as(f32, 0.2)) - 1e-4;
            const hi = @max(speech_aa, @as(f32, 0.2)) + 1e-4;
            try std.testing.expect(mid_aa >= lo and mid_aa <= hi);

            try ctrl.update(gpa, &mgr, 0.3, false);
            try std.testing.expectApproxEqAbs(@as(f32, 0.2), mgr.getValue("aa").?, 1e-5);
        }
    }.property, .{ .trials = 64 });
}
