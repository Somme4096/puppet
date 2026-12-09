const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const all_emotions = [_]core.avatar.Emotion{
    .neutral,
    .happy,
    .sad,
    .angry,
    .surprised,
    .think,
    .awkward,
    .question,
    .curious,
};

pub const BlendMode = enum {
    overwrite,
    add,
    multiply,

    pub fn fromString(raw: []const u8) BlendMode {
        if (std.ascii.eqlIgnoreCase(raw, "Add")) return .add;
        if (std.ascii.eqlIgnoreCase(raw, "Multiply")) return .multiply;
        return .overwrite;
    }
};

pub const ExpressionParameterDef = struct {
    parameter_id: []const u8,
    value: f32,
    blend: BlendMode = .overwrite,
};

pub const ExpressionDef = struct {
    name: []const u8,
    file_name: []const u8 = "",
    parameters: []const ExpressionParameterDef,
};

pub const EmotionPoseOverrides = struct {
    eye_smile_l: f32 = 0.0,
    eye_smile_r: f32 = 0.0,
    eye_open_scale: f32 = 1.0,
    brow_y: f32 = 0.0,
    brow_angle: f32 = 0.0,
    brow_form: f32 = 0.0,
    mouth_form: f32 = 0.0,
    cheek: f32 = 0.0,
    head_tilt_z_deg: f32 = 0.0,
    head_pitch_y_deg: f32 = 0.0,

    pub fn lerp(from: EmotionPoseOverrides, to: EmotionPoseOverrides, t_raw: f32) EmotionPoseOverrides {
        const t = core.avatar.clamp01(t_raw);
        return .{
            .eye_smile_l = mix(from.eye_smile_l, to.eye_smile_l, t),
            .eye_smile_r = mix(from.eye_smile_r, to.eye_smile_r, t),
            .eye_open_scale = mix(from.eye_open_scale, to.eye_open_scale, t),
            .brow_y = mix(from.brow_y, to.brow_y, t),
            .brow_angle = mix(from.brow_angle, to.brow_angle, t),
            .brow_form = mix(from.brow_form, to.brow_form, t),
            .mouth_form = mix(from.mouth_form, to.mouth_form, t),
            .cheek = mix(from.cheek, to.cheek, t),
            .head_tilt_z_deg = mix(from.head_tilt_z_deg, to.head_tilt_z_deg, t),
            .head_pitch_y_deg = mix(from.head_pitch_y_deg, to.head_pitch_y_deg, t),
        };
    }

    pub fn isFinite(self: EmotionPoseOverrides) bool {
        const vals = [_]f32{
            self.eye_smile_l,
            self.eye_smile_r,
            self.eye_open_scale,
            self.brow_y,
            self.brow_angle,
            self.brow_form,
            self.mouth_form,
            self.cheek,
            self.head_tilt_z_deg,
            self.head_pitch_y_deg,
        };
        for (vals) |v| {
            if (!std.math.isFinite(v)) return false;
        }
        return true;
    }
};

pub fn emotionMotionName(emotion: core.avatar.Emotion) []const u8 {
    return emotion.toLive2dMotionName();
}

pub fn emotionVrmExpressionName(emotion: core.avatar.Emotion) ?[]const u8 {
    return emotion.toVrmExpressionName();
}

pub fn emotionParameters(emotion: core.avatar.Emotion) EmotionPoseOverrides {
    return switch (emotion) {
        .neutral => .{},
        .happy => .{
            .eye_smile_l = 0.85,
            .eye_smile_r = 0.85,
            .eye_open_scale = 1.0,
            .brow_y = 0.25,
            .brow_angle = 0.1,
            .mouth_form = 0.85,
            .cheek = 0.35,
            .head_tilt_z_deg = 3.0,
        },
        .sad => .{
            .eye_open_scale = 0.72,
            .brow_y = -0.45,
            .brow_angle = -0.45,
            .brow_form = -0.25,
            .mouth_form = -0.65,
            .head_pitch_y_deg = -6.0,
        },
        .angry => .{
            .eye_open_scale = 0.85,
            .brow_y = -0.55,
            .brow_angle = -0.85,
            .brow_form = -0.5,
            .mouth_form = -0.75,
            .head_pitch_y_deg = -3.0,
        },
        .surprised => .{
            .eye_open_scale = 1.0,
            .brow_y = 0.85,
            .brow_angle = 0.2,
            .mouth_form = -0.1,
            .head_pitch_y_deg = 4.0,
        },
        .think => .{
            .eye_open_scale = 0.85,
            .brow_y = 0.15,
            .brow_angle = 0.25,
            .mouth_form = -0.15,
            .head_tilt_z_deg = 6.0,
            .head_pitch_y_deg = 3.0,
        },
        .awkward => .{
            .eye_smile_l = 0.35,
            .eye_smile_r = 0.35,
            .eye_open_scale = 0.78,
            .brow_y = -0.15,
            .brow_angle = 0.35,
            .mouth_form = -0.25,
            .cheek = 0.55,
            .head_tilt_z_deg = -5.0,
        },
        .question => .{
            .eye_open_scale = 1.0,
            .brow_y = 0.45,
            .brow_angle = 0.35,
            .mouth_form = 0.0,
            .head_tilt_z_deg = 8.0,
            .head_pitch_y_deg = 2.0,
        },
        .curious => .{
            .eye_open_scale = 1.0,
            .brow_y = 0.5,
            .brow_angle = 0.2,
            .mouth_form = 0.25,
            .head_tilt_z_deg = 5.0,
            .head_pitch_y_deg = 3.0,
        },
    };
}

pub const EmotionBlender = struct {
    current: EmotionPoseOverrides = .{},
    target_emotion: core.avatar.Emotion = .neutral,
    fade_seconds: f32 = 0.25,

    pub fn setEmotion(self: *EmotionBlender, emotion: core.avatar.Emotion) void {
        self.target_emotion = emotion;
    }

    pub fn step(self: *EmotionBlender, emotion: core.avatar.Emotion, dt: f32) EmotionPoseOverrides {
        self.target_emotion = emotion;
        const target = emotionParameters(emotion);
        const safe_dt = core.avatar.clampRange(dt, 0.0, 0.25);
        const alpha = if (self.fade_seconds <= 0.0)
            1.0
        else
            1.0 - @exp(-safe_dt / self.fade_seconds);
        self.current = EmotionPoseOverrides.lerp(self.current, target, alpha);
        return self.current;
    }

    pub fn reset(self: *EmotionBlender) void {
        self.target_emotion = .neutral;
        self.current = .{};
    }
};

pub const ParameterState = struct {
    parameter_id: []const u8,
    blend: BlendMode,
    active_blend: BlendMode,
    current_value: f32,
    default_value: f32,
    model_default: f32,
    preview_active: bool = false,
    preview_value: f32 = 0.0,
    preview_blend: BlendMode = .overwrite,
    active_last_frame: bool = false,
};

pub const ParameterAccess = struct {
    ctx: *anyopaque,
    get_default_fn: *const fn (ctx: *anyopaque, id: []const u8) f32,
    get_value_fn: *const fn (ctx: *anyopaque, id: []const u8) f32,
    set_value_fn: *const fn (ctx: *anyopaque, id: []const u8, value: f32) void,

    pub fn getDefault(self: ParameterAccess, id: []const u8) f32 {
        return self.get_default_fn(self.ctx, id);
    }

    pub fn getValue(self: ParameterAccess, id: []const u8) f32 {
        return self.get_value_fn(self.ctx, id);
    }

    pub fn setValue(self: ParameterAccess, id: []const u8, value: f32) void {
        self.set_value_fn(self.ctx, id, value);
    }
};

const RegisteredExpression = struct {
    name: []u8,
    file_name: []u8,
    parameters: []ExpressionParameterDef,
    enabled: bool = true,
};

pub const ExpressionRegistry = struct {
    definitions: std.ArrayList(RegisteredExpression) = .empty,
    parameters: std.ArrayList(ParameterState) = .empty,
    active_name: ?[]const u8 = null,
    blend_weight: f32 = 1.0,

    pub fn deinit(self: *ExpressionRegistry, gpa: std.mem.Allocator) void {
        self.clear(gpa);
        self.definitions.deinit(gpa);
        self.parameters.deinit(gpa);
    }

    pub fn clear(self: *ExpressionRegistry, gpa: std.mem.Allocator) void {
        for (self.definitions.items) |def| {
            freeExpressionDef(gpa, def);
        }
        self.definitions.clearRetainingCapacity();
        self.parameters.clearRetainingCapacity();
        self.active_name = null;
        self.blend_weight = 1.0;
    }

    pub fn register(
        self: *ExpressionRegistry,
        gpa: std.mem.Allocator,
        def: ExpressionDef,
        default_lookup: ?ParameterAccess,
    ) !void {
        const owned_name = try gpa.dupe(u8, def.name);
        errdefer gpa.free(owned_name);

        const owned_file = try gpa.dupe(u8, def.file_name);
        errdefer gpa.free(owned_file);

        const owned_params = try gpa.alloc(ExpressionParameterDef, def.parameters.len);
        var built: usize = 0;
        errdefer {
            for (owned_params[0..built]) |p| gpa.free(p.parameter_id);
            gpa.free(owned_params);
        }
        for (def.parameters, 0..) |p, idx| {
            owned_params[idx] = .{
                .parameter_id = try gpa.dupe(u8, p.parameter_id),
                .value = if (std.math.isFinite(p.value)) p.value else 0.0,
                .blend = p.blend,
            };
            built += 1;
        }

        const entry: RegisteredExpression = .{
            .name = owned_name,
            .file_name = owned_file,
            .parameters = owned_params,
            .enabled = true,
        };

        var replaced = false;
        for (self.definitions.items) |*existing| {
            if (std.mem.eql(u8, existing.name, owned_name)) {
                freeExpressionDef(gpa, existing.*);
                existing.* = entry;
                replaced = true;
                break;
            }
        }
        if (!replaced) {
            self.definitions.append(gpa, entry) catch |err| {
                freeExpressionDef(gpa, entry);
                return err;
            };
        }

        try self.rebuildParameters(gpa, default_lookup);
    }

    pub fn activate(self: *ExpressionRegistry, name: []const u8) bool {
        return self.activateWeighted(name, 1.0);
    }

    pub fn activateWeighted(self: *ExpressionRegistry, name: []const u8, weight: f32) bool {
        const def = self.findDefinition(name) orelse return false;
        if (!def.enabled) return false;
        self.active_name = def.name;
        self.blend_weight = core.avatar.clamp01(weight);
        for (def.parameters) |dp| {
            if (self.findParamMut(dp.parameter_id)) |param| {
                param.active_blend = dp.blend;
                param.current_value = dp.value;
            }
        }
        return true;
    }

    pub fn reset(self: *ExpressionRegistry) void {
        self.active_name = null;
        for (self.parameters.items) |*p| {
            p.active_blend = p.blend;
            p.current_value = p.default_value;
        }
    }

    pub fn clearPreview(self: *ExpressionRegistry) void {
        for (self.parameters.items) |*p| {
            p.preview_active = false;
        }
    }

    pub fn setPreviewExpression(self: *ExpressionRegistry, name: ?[]const u8) bool {
        self.clearPreview();
        const target = name orelse return true;
        const def = self.findDefinition(target) orelse return false;
        for (def.parameters) |dp| {
            if (self.findParamMut(dp.parameter_id)) |param| {
                param.preview_active = true;
                param.preview_value = dp.value;
                param.preview_blend = dp.blend;
            }
        }
        return true;
    }

    pub fn apply(self: *ExpressionRegistry, access: ParameterAccess) void {
        const weight = core.avatar.clamp01(self.blend_weight);
        for (self.parameters.items) |*p| {
            const is_default = !p.preview_active and p.current_value == p.default_value;
            if (is_default) {
                if (p.active_last_frame) {
                    access.setValue(p.parameter_id, p.model_default);
                    p.active_last_frame = false;
                }
                continue;
            }

            const raw_val = if (p.preview_active) p.preview_value else p.current_value;
            const blend = if (p.preview_active) p.preview_blend else p.active_blend;
            const w = if (p.preview_active) @as(f32, 1.0) else weight;
            const out_val = switch (blend) {
                .add => p.model_default + raw_val * w,
                .multiply => access.getValue(p.parameter_id) * mix(1.0, raw_val, w),
                .overwrite => mix(p.model_default, raw_val, w),
            };
            access.setValue(p.parameter_id, out_val);
            p.active_last_frame = true;
        }
    }

    pub fn count(self: *const ExpressionRegistry) usize {
        return self.definitions.items.len;
    }

    fn findDefinition(self: *const ExpressionRegistry, name: []const u8) ?*const RegisteredExpression {
        for (self.definitions.items) |*def| {
            if (std.ascii.eqlIgnoreCase(def.name, name)) return def;
        }
        return null;
    }

    fn findParamMut(self: *ExpressionRegistry, id: []const u8) ?*ParameterState {
        for (self.parameters.items) |*p| {
            if (std.mem.eql(u8, p.parameter_id, id)) return p;
        }
        return null;
    }

    fn rebuildParameters(
        self: *ExpressionRegistry,
        gpa: std.mem.Allocator,
        default_lookup: ?ParameterAccess,
    ) !void {
        var next: std.ArrayList(ParameterState) = .empty;
        errdefer next.deinit(gpa);

        for (self.definitions.items) |def| {
            for (def.parameters) |dp| {
                var exists = false;
                for (next.items) |item| {
                    if (std.mem.eql(u8, item.parameter_id, dp.parameter_id)) {
                        exists = true;
                        break;
                    }
                }
                if (exists) continue;

                const prev = self.findParamMut(dp.parameter_id);
                const model_default = if (prev) |p|
                    p.model_default
                else if (default_lookup) |lookup|
                    lookup.getDefault(dp.parameter_id)
                else
                    0.0;
                const default_val: f32 = switch (dp.blend) {
                    .add => 0.0,
                    .multiply => 1.0,
                    .overwrite => model_default,
                };
                const cur_val = if (prev != null and prev.?.blend == dp.blend)
                    prev.?.current_value
                else
                    default_val;

                try next.append(gpa, .{
                    .parameter_id = dp.parameter_id,
                    .blend = dp.blend,
                    .active_blend = if (prev) |p| p.active_blend else dp.blend,
                    .current_value = cur_val,
                    .default_value = default_val,
                    .model_default = model_default,
                    .active_last_frame = if (prev) |p| p.active_last_frame else false,
                });
            }
        }

        self.parameters.deinit(gpa);
        self.parameters = next;
    }
};

fn freeExpressionDef(gpa: std.mem.Allocator, def: RegisteredExpression) void {
    gpa.free(def.name);
    gpa.free(def.file_name);
    for (def.parameters) |p| {
        gpa.free(p.parameter_id);
    }
    gpa.free(def.parameters);
}

fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

test "all emotions map to valid motion names and finite bounded parameter overrides" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const emotion = smith.value(core.avatar.Emotion);
            try std.testing.expect(emotionMotionName(emotion).len > 0);
            const overrides = emotionParameters(emotion);
            try std.testing.expect(overrides.isFinite());
            try std.testing.expect(overrides.eye_open_scale >= 0.0 and overrides.eye_open_scale <= 1.0);
            try std.testing.expect(overrides.eye_smile_l >= 0.0 and overrides.eye_smile_l <= 1.0);
            try std.testing.expect(overrides.mouth_form >= -1.0 and overrides.mouth_form <= 1.0);

            var blender: EmotionBlender = .{};
            const steps = smith.valueRangeAtMost(u8, 1, 32);
            const dt = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 1, 100))) / 1000.0;
            var out: EmotionPoseOverrides = .{};
            for (0..steps) |_| {
                out = blender.step(emotion, dt);
                try std.testing.expect(out.isFinite());
            }
        }
    }.property, .{});
}

test "expression registry blends Add, Multiply, and Overwrite and restores defaults on reset" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var reg: ExpressionRegistry = .{};
            defer reg.deinit(gpa);

            const MockStore = struct {
                val_add: f32 = 0.25,
                val_mul: f32 = 0.8,
                val_ovr: f32 = 0.1,

                fn getDefault(ctx: *anyopaque, id: []const u8) f32 {
                    _ = ctx;
                    if (std.mem.eql(u8, id, "ParamAdd")) return 0.25;
                    if (std.mem.eql(u8, id, "ParamMul")) return 0.8;
                    return 0.1;
                }

                fn getValue(ctx: *anyopaque, id: []const u8) f32 {
                    const self: *@This() = @ptrCast(@alignCast(ctx));
                    if (std.mem.eql(u8, id, "ParamAdd")) return self.val_add;
                    if (std.mem.eql(u8, id, "ParamMul")) return self.val_mul;
                    return self.val_ovr;
                }

                fn setValue(ctx: *anyopaque, id: []const u8, value: f32) void {
                    const self: *@This() = @ptrCast(@alignCast(ctx));
                    if (std.mem.eql(u8, id, "ParamAdd")) self.val_add = value;
                    if (std.mem.eql(u8, id, "ParamMul")) self.val_mul = value;
                    if (std.mem.eql(u8, id, "ParamOvr")) self.val_ovr = value;
                }
            };

            var store: MockStore = .{};
            const access: ParameterAccess = .{
                .ctx = &store,
                .get_default_fn = MockStore.getDefault,
                .get_value_fn = MockStore.getValue,
                .set_value_fn = MockStore.setValue,
            };

            const params = [_]ExpressionParameterDef{
                .{ .parameter_id = "ParamAdd", .value = 0.5, .blend = .add },
                .{ .parameter_id = "ParamMul", .value = 0.5, .blend = .multiply },
                .{ .parameter_id = "ParamOvr", .value = 0.9, .blend = .overwrite },
            };
            try reg.register(gpa, .{ .name = "Happy", .file_name = "Happy.exp3.json", .parameters = &params }, access);

            const weight = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;
            try std.testing.expect(reg.activateWeighted("happy", weight));
            reg.apply(access);

            try std.testing.expectApproxEqAbs(0.25 + 0.5 * weight, store.val_add, 1e-4);
            try std.testing.expectApproxEqAbs(0.8 * (1.0 + (0.5 - 1.0) * weight), store.val_mul, 1e-4);
            try std.testing.expectApproxEqAbs(0.1 + (0.9 - 0.1) * weight, store.val_ovr, 1e-4);

            reg.reset();
            reg.apply(access);
            try std.testing.expectApproxEqAbs(@as(f32, 0.25), store.val_add, 1e-4);
            try std.testing.expectApproxEqAbs(@as(f32, 0.8), store.val_mul, 1e-4);
            try std.testing.expectApproxEqAbs(@as(f32, 0.1), store.val_ovr, 1e-4);
        }
    }.property, .{});
}
