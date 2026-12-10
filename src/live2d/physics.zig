const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const cubism_dyn = @import("cubism_dyn.zig");

pub const air_resistance: f32 = 5.0;
pub const maximum_weight: f32 = 100.0;
pub const movement_threshold: f32 = 0.001;
pub const default_fps: f32 = 60.0;
pub const max_accum_s: f32 = 0.5;
pub const max_substeps: usize = 8;

pub const Vec2 = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,

    pub fn add(self: Vec2, other: Vec2) Vec2 {
        return .{ .x = self.x + other.x, .y = self.y + other.y };
    }

    pub fn sub(self: Vec2, other: Vec2) Vec2 {
        return .{ .x = self.x - other.x, .y = self.y - other.y };
    }

    pub fn mul(self: Vec2, scalar: f32) Vec2 {
        return .{ .x = self.x * scalar, .y = self.y * scalar };
    }

    pub fn length(self: Vec2) f32 {
        return @sqrt(self.x * self.x + self.y * self.y);
    }

    pub fn normalize(self: Vec2, fallback: Vec2) Vec2 {
        const len = self.length();
        if (!std.math.isFinite(len) or len <= 1e-6) return fallback;
        return .{ .x = self.x / len, .y = self.y / len };
    }
};

pub const PhysicsAxis = enum {
    x,
    y,
    angle,

    pub fn fromString(raw: []const u8) PhysicsAxis {
        if (std.ascii.eqlIgnoreCase(raw, "Y")) return .y;
        if (std.ascii.eqlIgnoreCase(raw, "Angle")) return .angle;
        return .x;
    }
};

pub const Normalization = struct {
    minimum: f32 = -10.0,
    default: f32 = 0.0,
    maximum: f32 = 10.0,
};

pub const PhysicsInput = struct {
    param_id: []u8,
    param_index: ?usize = null,
    resolved: bool = false,
    weight: f32 = 0.0,
    axis: PhysicsAxis = .x,
    reflect: bool = false,

    pub fn deinit(self: *PhysicsInput, gpa: std.mem.Allocator) void {
        gpa.free(self.param_id);
    }
};

pub const PhysicsOutput = struct {
    param_id: []u8,
    param_index: ?usize = null,
    resolved: bool = false,
    vertex_index: usize = 1,
    scale: f32 = 1.0,
    weight: f32 = 100.0,
    axis: PhysicsAxis = .angle,
    reflect: bool = false,
    prev_value: f32 = 0.0,
    curr_value: f32 = 0.0,

    pub fn deinit(self: *PhysicsOutput, gpa: std.mem.Allocator) void {
        gpa.free(self.param_id);
    }
};

pub const PhysicsParticle = struct {
    initial_position: Vec2 = .{},
    position: Vec2 = .{},
    last_position: Vec2 = .{},
    last_gravity: Vec2 = .{ .x = 0.0, .y = 1.0 },
    velocity: Vec2 = .{},
    force: Vec2 = .{},
    mobility: f32 = 1.0,
    delay: f32 = 1.0,
    acceleration: f32 = 1.0,
    radius: f32 = 0.0,
};

pub const PhysicsSubRig = struct {
    norm_pos: Normalization = .{},
    norm_angle: Normalization = .{},
    inputs: []PhysicsInput,
    outputs: []PhysicsOutput,
    particles: []PhysicsParticle,

    pub fn deinit(self: *PhysicsSubRig, gpa: std.mem.Allocator) void {
        for (self.inputs) |*inp| inp.deinit(gpa);
        gpa.free(self.inputs);
        for (self.outputs) |*out| out.deinit(gpa);
        gpa.free(self.outputs);
        gpa.free(self.particles);
    }
};

pub const PhysicsRig = struct {
    gravity: Vec2 = .{ .x = 0.0, .y = -1.0 },
    wind: Vec2 = .{},
    fps: f32 = 0.0,
    remain_time: f32 = 0.0,
    subrigs: []PhysicsSubRig,
    param_cache: []f32 = &.{},
    param_input_cache: []f32 = &.{},
    caches_initialized: bool = false,

    pub fn deinit(self: *PhysicsRig, gpa: std.mem.Allocator) void {
        for (self.subrigs) |*sr| sr.deinit(gpa);
        gpa.free(self.subrigs);
        if (self.param_cache.len > 0) gpa.free(self.param_cache);
        if (self.param_input_cache.len > 0) gpa.free(self.param_input_cache);
    }

    pub fn invalidateBindings(self: *PhysicsRig) void {
        self.caches_initialized = false;
        for (self.subrigs) |*sr| {
            for (sr.inputs) |*inp| {
                inp.param_index = null;
                inp.resolved = false;
            }
            for (sr.outputs) |*out| {
                out.param_index = null;
                out.resolved = false;
            }
        }
    }

    pub fn initialize(self: *PhysicsRig) void {
        self.remain_time = 0.0;
        for (self.subrigs) |*sr| {
            if (sr.particles.len == 0) continue;
            sr.particles[0].initial_position = .{ .x = 0.0, .y = 0.0 };
            sr.particles[0].position = .{ .x = 0.0, .y = 0.0 };
            sr.particles[0].last_position = .{ .x = 0.0, .y = 0.0 };
            sr.particles[0].last_gravity = .{ .x = 0.0, .y = 1.0 };
            sr.particles[0].velocity = .{ .x = 0.0, .y = 0.0 };
            sr.particles[0].force = .{ .x = 0.0, .y = 0.0 };

            var i: usize = 1;
            while (i < sr.particles.len) : (i += 1) {
                const prev = sr.particles[i - 1].initial_position;
                const init_pos: Vec2 = .{ .x = prev.x, .y = prev.y + sr.particles[i].radius };
                sr.particles[i].initial_position = init_pos;
                sr.particles[i].position = init_pos;
                sr.particles[i].last_position = init_pos;
                sr.particles[i].last_gravity = .{ .x = 0.0, .y = 1.0 };
                sr.particles[i].velocity = .{ .x = 0.0, .y = 0.0 };
                sr.particles[i].force = .{ .x = 0.0, .y = 0.0 };
            }
            for (sr.outputs) |*out| {
                out.prev_value = 0.0;
                out.curr_value = 0.0;
            }
        }
    }

    fn ensureCaches(self: *PhysicsRig, gpa: std.mem.Allocator, values: []const f32) !void {
        if (self.param_cache.len != values.len) {
            if (self.param_cache.len > 0) gpa.free(self.param_cache);
            if (self.param_input_cache.len > 0) gpa.free(self.param_input_cache);
            self.param_cache = if (values.len > 0) try gpa.alloc(f32, values.len) else &.{};
            errdefer {
                if (self.param_cache.len > 0) gpa.free(self.param_cache);
                self.param_cache = &.{};
            }
            self.param_input_cache = if (values.len > 0) try gpa.alloc(f32, values.len) else &.{};
            self.caches_initialized = false;
        }
        if (!self.caches_initialized and values.len > 0) {
            @memcpy(self.param_cache, values);
            @memcpy(self.param_input_cache, values);
            self.caches_initialized = true;
        }
    }

    fn resolveIndices(self: *PhysicsRig, cm: *const cubism_dyn.CubismModel) void {
        for (self.subrigs) |*sr| {
            for (sr.inputs) |*inp| {
                if (!inp.resolved) {
                    inp.param_index = cm.findParameterIndex(inp.param_id);
                    inp.resolved = true;
                }
            }
            for (sr.outputs) |*out| {
                if (!out.resolved) {
                    out.param_index = cm.findParameterIndex(out.param_id);
                    out.resolved = true;
                }
            }
        }
    }

    pub fn stabilization(self: *PhysicsRig, gpa: std.mem.Allocator, cm: *cubism_dyn.CubismModel) !void {
        const param_values = cm.parameterValuesSlice();
        const param_mins = cm.parameterMinSlice();
        const param_maxs = cm.parameterMaxSlice();
        if (param_values.len == 0) return;

        try self.ensureCaches(gpa, param_values);
        self.resolveIndices(cm);
        @memcpy(self.param_cache, param_values);
        @memcpy(self.param_input_cache, param_values);

        for (self.subrigs) |*sr| {
            if (sr.particles.len == 0) continue;
            const acc = accumulateInputs(sr, self.param_cache, param_mins, param_maxs);
            const thresh = movement_threshold * @max(1.0, @abs(sr.norm_pos.maximum));
            updateParticlesForStabilization(sr.particles, acc.translation, acc.angle_deg, self.wind, thresh);

            for (sr.outputs) |*out| {
                const vi = out.vertex_index;
                if (vi < 1 or vi >= sr.particles.len) continue;
                const val = computeOutputValue(out.*, sr.particles, vi, self.gravity);
                out.curr_value = val;
                out.prev_value = val;
                if (out.param_index) |pidx| {
                    if (pidx < param_values.len) {
                        const updated = applyOutputToValue(
                            self.param_cache[pidx],
                            param_mins[pidx],
                            param_maxs[pidx],
                            val,
                            out.*,
                        );
                        param_values[pidx] = updated;
                        self.param_cache[pidx] = updated;
                    }
                }
            }
        }
    }

    pub fn evaluate(
        self: *PhysicsRig,
        gpa: std.mem.Allocator,
        cm: *cubism_dyn.CubismModel,
        delta_time_s: f32,
    ) !void {
        if (!std.math.isFinite(delta_time_s) or delta_time_s <= 0.0) return;
        const param_values = cm.parameterValuesSlice();
        const param_mins = cm.parameterMinSlice();
        const param_maxs = cm.parameterMaxSlice();
        if (param_values.len == 0) return;

        try self.ensureCaches(gpa, param_values);
        self.resolveIndices(cm);

        const clamped_dt = core.avatar.clampRange(delta_time_s, 0.0, 0.25);
        self.remain_time = @min(max_accum_s, self.remain_time + clamped_dt);
        const physics_dt = if (self.fps > 0.0) (1.0 / self.fps) else (1.0 / default_fps);

        var substeps: usize = 0;
        while (self.remain_time >= physics_dt and substeps < max_substeps) : (substeps += 1) {
            for (self.subrigs) |*sr| {
                for (sr.outputs) |*out| {
                    out.prev_value = out.curr_value;
                }
            }

            const input_weight = core.avatar.clamp01(physics_dt / @max(1e-6, self.remain_time));
            for (0..param_values.len) |j| {
                const blended = self.param_input_cache[j] * (1.0 - input_weight) + param_values[j] * input_weight;
                self.param_cache[j] = blended;
                self.param_input_cache[j] = blended;
            }

            for (self.subrigs) |*sr| {
                if (sr.particles.len == 0) continue;
                const acc = accumulateInputs(sr, self.param_cache, param_mins, param_maxs);
                const thresh = movement_threshold * @max(1.0, @abs(sr.norm_pos.maximum));
                updateParticles(sr.particles, acc.translation, acc.angle_deg, self.wind, thresh, physics_dt, air_resistance);

                for (sr.outputs) |*out| {
                    const vi = out.vertex_index;
                    if (vi < 1 or vi >= sr.particles.len) continue;
                    const out_val = computeOutputValue(out.*, sr.particles, vi, self.gravity);
                    out.curr_value = out_val;
                    if (out.param_index) |pidx| {
                        if (pidx < self.param_cache.len) {
                            self.param_cache[pidx] = applyOutputToValue(
                                self.param_cache[pidx],
                                param_mins[pidx],
                                param_maxs[pidx],
                                out_val,
                                out.*,
                            );
                        }
                    }
                }
            }

            self.remain_time -= physics_dt;
        }

        if (substeps == max_substeps and self.remain_time > physics_dt) {
            self.remain_time = @mod(self.remain_time, physics_dt);
        }

        const alpha = core.avatar.clamp01(self.remain_time / @max(1e-6, physics_dt));
        self.interpolateOutputs(param_values, param_mins, param_maxs, alpha);
    }

    pub fn interpolateOutputs(
        self: *const PhysicsRig,
        param_values: []f32,
        param_mins: []const f32,
        param_maxs: []const f32,
        alpha: f32,
    ) void {
        const w = core.avatar.clamp01(alpha);
        for (self.subrigs) |*sr| {
            for (sr.outputs) |out| {
                const pidx = out.param_index orelse continue;
                if (pidx >= param_values.len) continue;
                const interp = out.prev_value * (1.0 - w) + out.curr_value * w;
                param_values[pidx] = applyOutputToValue(
                    param_values[pidx],
                    param_mins[pidx],
                    param_maxs[pidx],
                    interp,
                    out,
                );
            }
        }
    }
};

fn degToRad(degrees: f32) f32 {
    return (degrees / 180.0) * std.math.pi;
}

pub fn radianToDirection(rad: f32) Vec2 {
    return .{ .x = @sin(rad), .y = @cos(rad) };
}

pub fn directionToRadian(from: Vec2, to: Vec2) f32 {
    const q1 = std.math.atan2(to.y, to.x);
    const q2 = std.math.atan2(from.y, from.x);
    var ret = q1 - q2;
    const two_pi: f32 = std.math.pi * 2.0;
    while (ret < -std.math.pi) ret += two_pi;
    while (ret > std.math.pi) ret -= two_pi;
    return if (std.math.isFinite(ret)) ret else 0.0;
}

pub fn normalizeParameterValue(
    raw_val: f32,
    param_min: f32,
    param_max: f32,
    norm: Normalization,
    is_inverted: bool,
) f32 {
    const min_val = @min(param_min, param_max);
    const max_val = @max(param_min, param_max);
    const clamped = if (std.math.isFinite(raw_val)) @max(min_val, @min(max_val, raw_val)) else min_val;

    const min_norm = @min(norm.minimum, norm.maximum);
    const max_norm = @max(norm.minimum, norm.maximum);
    const mid_norm = norm.default;
    const mid_val = min_val + (max_val - min_val) * 0.5;
    const delta = clamped - mid_val;

    var result: f32 = mid_norm;
    if (delta > 0.0) {
        const p_len = max_val - mid_val;
        if (p_len != 0.0) {
            result = delta * ((max_norm - mid_norm) / p_len) + mid_norm;
        }
    } else if (delta < 0.0) {
        const p_len = min_val - mid_val;
        if (p_len != 0.0) {
            result = delta * ((min_norm - mid_norm) / p_len) + mid_norm;
        }
    }

    return if (is_inverted) result else -result;
}

fn accumulateInputs(
    sr: *const PhysicsSubRig,
    param_values: []const f32,
    param_mins: []const f32,
    param_maxs: []const f32,
) struct { translation: Vec2, angle_deg: f32 } {
    var trans: Vec2 = .{};
    var angle_deg: f32 = 0.0;

    for (sr.inputs) |inp| {
        const pidx = inp.param_index orelse continue;
        if (pidx >= param_values.len) continue;
        const w = inp.weight / maximum_weight;
        const val = param_values[pidx];
        const pmin = param_mins[pidx];
        const pmax = param_maxs[pidx];

        switch (inp.axis) {
            .x => {
                trans.x += normalizeParameterValue(val, pmin, pmax, sr.norm_pos, inp.reflect) * w;
            },
            .y => {
                trans.y += normalizeParameterValue(val, pmin, pmax, sr.norm_pos, inp.reflect) * w;
            },
            .angle => {
                angle_deg += normalizeParameterValue(val, pmin, pmax, sr.norm_angle, inp.reflect) * w;
            },
        }
    }

    const rad = degToRad(-angle_deg);
    const c = @cos(rad);
    const s = @sin(rad);
    const old_x = trans.x;
    trans.x = old_x * c - trans.y * s;
    trans.y = old_x * s + trans.y * c;
    return .{ .translation = trans, .angle_deg = angle_deg };
}

fn updateParticlesForStabilization(
    strand: []PhysicsParticle,
    total_translation: Vec2,
    total_angle_deg: f32,
    wind_dir: Vec2,
    threshold_value: f32,
) void {
    strand[0].position = total_translation;
    const current_gravity = radianToDirection(degToRad(total_angle_deg)).normalize(.{ .x = 0.0, .y = 1.0 });

    var i: usize = 1;
    while (i < strand.len) : (i += 1) {
        const f = current_gravity.mul(strand[i].acceleration).add(wind_dir).normalize(current_gravity);
        strand[i].last_position = strand[i].position;
        strand[i].velocity = .{};
        strand[i].position = strand[i - 1].position.add(f.mul(strand[i].radius));
        if (@abs(strand[i].position.x) < threshold_value) {
            strand[i].position.x = 0.0;
        }
        strand[i].force = .{};
        strand[i].last_gravity = current_gravity;
    }
}

fn updateParticles(
    strand: []PhysicsParticle,
    total_translation: Vec2,
    total_angle_deg: f32,
    wind_dir: Vec2,
    threshold_value: f32,
    delta_time_s: f32,
    air_resist: f32,
) void {
    strand[0].position = total_translation;
    const current_gravity = radianToDirection(degToRad(total_angle_deg)).normalize(.{ .x = 0.0, .y = 1.0 });

    var i: usize = 1;
    while (i < strand.len) : (i += 1) {
        strand[i].force = current_gravity.mul(strand[i].acceleration).add(wind_dir);
        strand[i].last_position = strand[i].position;

        const delay = strand[i].delay * delta_time_s * 30.0;
        var dir = strand[i].position.sub(strand[i - 1].position);
        const rad = directionToRadian(strand[i].last_gravity, current_gravity) / @max(1e-4, air_resist);
        const c = @cos(rad);
        const s = @sin(rad);
        const old_dx = dir.x;
        dir.x = c * old_dx - dir.y * s;
        dir.y = s * old_dx + dir.y * c;

        const pos_pred = strand[i - 1].position
            .add(dir)
            .add(strand[i].velocity.mul(delay))
            .add(strand[i].force.mul(delay * delay));
        const new_dir = pos_pred.sub(strand[i - 1].position).normalize(current_gravity);
        strand[i].position = strand[i - 1].position.add(new_dir.mul(strand[i].radius));

        if (@abs(strand[i].position.x) < threshold_value) {
            strand[i].position.x = 0.0;
        }
        if (delay > 1e-6) {
            strand[i].velocity = strand[i].position.sub(strand[i].last_position).mul(strand[i].mobility / delay);
        }
        strand[i].force = .{};
        strand[i].last_gravity = current_gravity;
    }
}

fn computeOutputValue(
    out: PhysicsOutput,
    particles: []const PhysicsParticle,
    vi: usize,
    gravity: Vec2,
) f32 {
    const trans = particles[vi].position.sub(particles[vi - 1].position);
    var val: f32 = switch (out.axis) {
        .x => trans.x,
        .y => trans.y,
        .angle => blk: {
            const parent_dir: Vec2 = if (vi >= 2)
                particles[vi - 1].position.sub(particles[vi - 2].position)
            else
                gravity.mul(-1.0);
            break :blk directionToRadian(parent_dir, trans);
        },
    };
    if (out.reflect) {
        val = -val;
    }
    return if (std.math.isFinite(val)) val else 0.0;
}

fn applyOutputToValue(
    cur_val: f32,
    param_min: f32,
    param_max: f32,
    raw_out: f32,
    out: PhysicsOutput,
) f32 {
    const lo = @min(param_min, param_max);
    const hi = @max(param_min, param_max);
    var scaled = raw_out * out.scale;
    if (!std.math.isFinite(scaled)) scaled = 0.0;
    scaled = @max(lo, @min(hi, scaled));
    const w = core.avatar.clamp01(out.weight / maximum_weight);
    if (w >= 1.0) return scaled;
    return cur_val * (1.0 - w) + scaled * w;
}

const RawVec2 = struct {
    X: f32 = 0.0,
    Y: f32 = 0.0,
};

const RawEffectiveForces = struct {
    Gravity: RawVec2 = .{ .X = 0.0, .Y = -1.0 },
    Wind: RawVec2 = .{},
};

const RawMeta = struct {
    Fps: f32 = 0.0,
    EffectiveForces: RawEffectiveForces = .{},
};

const RawTargetRef = struct {
    Id: ?[]const u8 = null,
};

const RawInput = struct {
    Source: ?RawTargetRef = null,
    Weight: f32 = 0.0,
    Type: []const u8 = "X",
    Reflect: bool = false,
};

const RawOutput = struct {
    Destination: ?RawTargetRef = null,
    VertexIndex: usize = 1,
    Scale: f32 = 1.0,
    Weight: f32 = 100.0,
    Type: []const u8 = "Angle",
    Reflect: bool = false,
};

const RawVertex = struct {
    Position: RawVec2 = .{},
    Mobility: f32 = 1.0,
    Delay: f32 = 1.0,
    Acceleration: f32 = 1.0,
    Radius: f32 = 0.0,
};

const RawNormRange = struct {
    Minimum: f32 = -10.0,
    Default: f32 = 0.0,
    Maximum: f32 = 10.0,
};

const RawNormalization = struct {
    Position: RawNormRange = .{},
    Angle: RawNormRange = .{},
};

const RawPhysicsSetting = struct {
    Input: []const RawInput = &.{},
    Output: []const RawOutput = &.{},
    Vertices: []const RawVertex = &.{},
    Normalization: RawNormalization = .{},
};

const RawPhysics3 = struct {
    Meta: RawMeta = .{},
    PhysicsSettings: ?[]const RawPhysicsSetting = null,
};

pub fn parsePhysics3(gpa: std.mem.Allocator, bytes: []const u8) !PhysicsRig {
    const parsed = try std.json.parseFromSlice(RawPhysics3, gpa, bytes, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();

    const raw_settings = parsed.value.PhysicsSettings orelse &[_]RawPhysicsSetting{};
    const subrigs = try gpa.alloc(PhysicsSubRig, raw_settings.len);
    var built: usize = 0;
    errdefer {
        for (subrigs[0..built]) |*sr| sr.deinit(gpa);
        gpa.free(subrigs);
    }

    for (raw_settings, 0..) |rs, si| {
        const inputs = try gpa.alloc(PhysicsInput, rs.Input.len);
        var built_in: usize = 0;
        errdefer {
            for (inputs[0..built_in]) |*inp| inp.deinit(gpa);
            gpa.free(inputs);
        }
        for (rs.Input, 0..) |ri, ii| {
            const id = if (ri.Source) |s| (s.Id orelse "") else "";
            inputs[ii] = .{
                .param_id = try gpa.dupe(u8, id),
                .weight = finiteOr(ri.Weight, 0.0),
                .axis = PhysicsAxis.fromString(ri.Type),
                .reflect = ri.Reflect,
            };
            built_in += 1;
        }

        const outputs = try gpa.alloc(PhysicsOutput, rs.Output.len);
        var built_out: usize = 0;
        errdefer {
            for (outputs[0..built_out]) |*out| out.deinit(gpa);
            gpa.free(outputs);
        }
        for (rs.Output, 0..) |ro, oi| {
            const id = if (ro.Destination) |d| (d.Id orelse "") else "";
            outputs[oi] = .{
                .param_id = try gpa.dupe(u8, id),
                .vertex_index = ro.VertexIndex,
                .scale = finiteOr(ro.Scale, 1.0),
                .weight = finiteOr(ro.Weight, 100.0),
                .axis = PhysicsAxis.fromString(ro.Type),
                .reflect = ro.Reflect,
            };
            built_out += 1;
        }

        const particles = try gpa.alloc(PhysicsParticle, rs.Vertices.len);
        errdefer gpa.free(particles);
        for (rs.Vertices, 0..) |rv, vi| {
            particles[vi] = .{
                .initial_position = .{ .x = finiteOr(rv.Position.X, 0.0), .y = finiteOr(rv.Position.Y, 0.0) },
                .mobility = finiteOr(rv.Mobility, 1.0),
                .delay = finiteOr(rv.Delay, 1.0),
                .acceleration = finiteOr(rv.Acceleration, 1.0),
                .radius = finiteOr(rv.Radius, 0.0),
            };
        }

        subrigs[si] = .{
            .norm_pos = .{
                .minimum = finiteOr(rs.Normalization.Position.Minimum, -10.0),
                .default = finiteOr(rs.Normalization.Position.Default, 0.0),
                .maximum = finiteOr(rs.Normalization.Position.Maximum, 10.0),
            },
            .norm_angle = .{
                .minimum = finiteOr(rs.Normalization.Angle.Minimum, -10.0),
                .default = finiteOr(rs.Normalization.Angle.Default, 0.0),
                .maximum = finiteOr(rs.Normalization.Angle.Maximum, 10.0),
            },
            .inputs = inputs,
            .outputs = outputs,
            .particles = particles,
        };
        built += 1;
    }

    var rig: PhysicsRig = .{
        .gravity = .{
            .x = finiteOr(parsed.value.Meta.EffectiveForces.Gravity.X, 0.0),
            .y = finiteOr(parsed.value.Meta.EffectiveForces.Gravity.Y, -1.0),
        },
        .wind = .{
            .x = finiteOr(parsed.value.Meta.EffectiveForces.Wind.X, 0.0),
            .y = finiteOr(parsed.value.Meta.EffectiveForces.Wind.Y, 0.0),
        },
        .fps = finiteOr(parsed.value.Meta.Fps, 0.0),
        .subrigs = subrigs,
    };
    rig.initialize();
    return rig;
}

fn finiteOr(val: f32, fallback: f32) f32 {
    return if (std.math.isFinite(val)) val else fallback;
}

test "PhysicsRig pendulum solver excites and decays cleanly and steps Hiyori physics3 when fetched" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const json_bytes =
                \\{"Version":3,"Meta":{"Fps":60,"EffectiveForces":{"Gravity":{"X":0,"Y":-1},"Wind":{"X":0,"Y":0}}},"PhysicsSettings":[{"Id":"Hair","Input":[{"Source":{"Target":"Parameter","Id":"ParamAngleX"},"Weight":100,"Type":"X","Reflect":false}],"Output":[{"Destination":{"Target":"Parameter","Id":"ParamHairFront"},"VertexIndex":1,"Scale":1.5,"Weight":100,"Type":"Angle","Reflect":false}],"Vertices":[{"Position":{"X":0,"Y":0},"Mobility":1,"Delay":1,"Acceleration":1,"Radius":0},{"Position":{"X":0,"Y":3},"Mobility":0.95,"Delay":0.9,"Acceleration":1.5,"Radius":3}],"Normalization":{"Position":{"Minimum":-10,"Default":0,"Maximum":10},"Angle":{"Minimum":-10,"Default":0,"Maximum":10}}}]}
            ;
            var rig = try parsePhysics3(gpa, json_bytes);
            defer rig.deinit(gpa);
            try std.testing.expectEqual(@as(usize, 1), rig.subrigs.len);

            var vals = [_]f32{ 0.0, 0.0 };
            const mins = [_]f32{ -30.0, -1.0 };
            const maxs = [_]f32{ 30.0, 1.0 };
            rig.subrigs[0].inputs[0].param_index = 0;
            rig.subrigs[0].inputs[0].resolved = true;
            rig.subrigs[0].outputs[0].param_index = 1;
            rig.subrigs[0].outputs[0].resolved = true;

            const tilt = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, 10, 30)));
            vals[0] = tilt;
            const acc = accumulateInputs(&rig.subrigs[0], &vals, &mins, &maxs);
            updateParticles(rig.subrigs[0].particles, acc.translation, acc.angle_deg, rig.wind, 0.01, 1.0 / 60.0, air_resistance);
            const excited = computeOutputValue(rig.subrigs[0].outputs[0], rig.subrigs[0].particles, 1, rig.gravity);
            try std.testing.expect(std.math.isFinite(excited));
            try std.testing.expect(@abs(excited) > 0.01);

            vals[0] = 0.0;
            for (0..180) |_| {
                const a0 = accumulateInputs(&rig.subrigs[0], &vals, &mins, &maxs);
                updateParticles(rig.subrigs[0].particles, a0.translation, a0.angle_deg, rig.wind, 0.01, 1.0 / 60.0, air_resistance);
            }
            const settled = computeOutputValue(rig.subrigs[0].outputs[0], rig.subrigs[0].particles, 1, rig.gravity);
            try std.testing.expect(std.math.isFinite(settled));
            try std.testing.expect(@abs(settled) < @abs(excited));

            const io = std.testing.io;
            const phys_path = "assets/live2d/Hiyori/Hiyori.physics3.json";
            const moc_path = "assets/live2d/Hiyori/Hiyori.moc3";
            std.Io.Dir.cwd().access(io, phys_path, .{}) catch return;
            std.Io.Dir.cwd().access(io, moc_path, .{}) catch return;

            var lib = cubism_dyn.Library.open(null, null) catch return;
            defer lib.close();

            const moc_bytes = try std.Io.Dir.cwd().readFileAlloc(io, moc_path, gpa, .limited(64 * 1024 * 1024));
            defer gpa.free(moc_bytes);
            var cm = try cubism_dyn.CubismModel.initFromMocBytes(gpa, &lib.api, moc_bytes);
            defer cm.deinit(gpa);

            const hiyori_phys = try std.Io.Dir.cwd().readFileAlloc(io, phys_path, gpa, .limited(4 * 1024 * 1024));
            defer gpa.free(hiyori_phys);
            var h_rig = try parsePhysics3(gpa, hiyori_phys);
            defer h_rig.deinit(gpa);
            try std.testing.expectEqual(@as(usize, 11), h_rig.subrigs.len);

            try h_rig.stabilization(gpa, &cm);
            cm.setParameterById("ParamAngleX", 25.0);
            for (0..12) |_| {
                try h_rig.evaluate(gpa, &cm, 1.0 / 60.0);
            }
            const hair_f = cm.getParameterById("ParamHairFront");
            const hair_b = cm.getParameterById("ParamHairBack");
            const side_r = cm.getParameterById("Param_Angle_Rotation_1_ArtMesh61");
            try std.testing.expect(std.math.isFinite(hair_f) and @abs(hair_f) > 0.01);
            try std.testing.expect(std.math.isFinite(hair_b) and @abs(hair_b) > 0.01);
            try std.testing.expect(std.math.isFinite(side_r) and @abs(side_r) > 0.01);
        }
    }.property, .{ .trials = 2 });
}
