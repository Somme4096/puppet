const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const SpringPose = struct {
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

    pub fn isFinite(self: SpringPose) bool {
        const vals = [_]f32{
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
        };
        for (vals) |v| {
            if (!std.math.isFinite(v)) return false;
        }
        return true;
    }
};

pub const SpringDynamics = struct {
    follow: f32 = 0.5,
    inertia: f32 = 0.0,
};

pub const SpringOutput = struct {
    active: bool = false,
    pose: SpringPose = .{},
};

pub const MotionSpringController = struct {
    pub const settled_pos_threshold: f32 = 0.001;
    pub const settled_vel_threshold: f32 = 0.001;
    pub const max_frame_seconds: f32 = 0.05;
    pub const max_step_seconds: f32 = 1.0 / 120.0;

    pose: SpringPose = .{},
    velocity: SpringPose = .{},

    pub fn step(
        self: *MotionSpringController,
        target_pose: SpringPose,
        control_active: bool,
        dynamics: SpringDynamics,
        dt: f32,
    ) SpringOutput {
        const target = if (control_active) target_pose else SpringPose{};
        const follow = core.avatar.clamp01(dynamics.follow);
        const inertia = core.avatar.clamp01(dynamics.inertia);

        const stiffness = 30.0 + follow * 190.0;
        const mass = 0.75 + inertia * 2.25;
        const damping_ratio = 1.0 - inertia * 0.75;
        const damping = 2.0 * damping_ratio * @sqrt(stiffness * mass);

        const bounded_dt = core.avatar.clampRange(dt, 0.0, max_frame_seconds);
        const step_count: usize = @max(@as(usize, 1), @as(usize, @intFromFloat(@ceil(bounded_dt / max_step_seconds))));
        const step_dt = bounded_dt / @as(f32, @floatFromInt(step_count));

        for (0..step_count) |_| {
            stepField(&self.pose.eye_x, &self.velocity.eye_x, target.eye_x, step_dt, stiffness, damping, mass);
            stepField(&self.pose.eye_y, &self.velocity.eye_y, target.eye_y, step_dt, stiffness, damping, mass);
            stepField(&self.pose.eye_squint, &self.velocity.eye_squint, target.eye_squint, step_dt, stiffness, damping, mass);
            stepField(&self.pose.head_x, &self.velocity.head_x, target.head_x, step_dt, stiffness, damping, mass);
            stepField(&self.pose.head_y, &self.velocity.head_y, target.head_y, step_dt, stiffness, damping, mass);
            stepField(&self.pose.head_z, &self.velocity.head_z, target.head_z, step_dt, stiffness, damping, mass);
            stepField(&self.pose.body_x, &self.velocity.body_x, target.body_x, step_dt, stiffness, damping, mass);
            stepField(&self.pose.body_y, &self.velocity.body_y, target.body_y, step_dt, stiffness, damping, mass);
            stepField(&self.pose.body_z, &self.velocity.body_z, target.body_z, step_dt, stiffness, damping, mass);
            stepField(&self.pose.mouth_form, &self.velocity.mouth_form, target.mouth_form, step_dt, stiffness, damping, mass);
            stepField(&self.pose.mouth_open, &self.velocity.mouth_open, target.mouth_open, step_dt, stiffness, damping, mass);
        }

        const settled = isSettled(self.pose, self.velocity, target);
        if (settled) {
            self.pose = target;
            self.velocity = .{};
        }

        return .{
            .active = control_active or !settled,
            .pose = self.pose,
        };
    }

    pub fn reset(self: *MotionSpringController) void {
        self.pose = .{};
        self.velocity = .{};
    }

    fn stepField(
        pos: *f32,
        vel: *f32,
        target_raw: f32,
        dt: f32,
        stiffness: f32,
        damping: f32,
        mass: f32,
    ) void {
        const target = if (std.math.isFinite(target_raw)) target_raw else 0.0;
        const accel = (stiffness * (target - pos.*) - damping * vel.*) / mass;
        vel.* += accel * dt;
        pos.* += vel.* * dt;
    }

    fn isSettled(pose: SpringPose, vel: SpringPose, target: SpringPose) bool {
        return fieldSettled(pose.eye_x, vel.eye_x, target.eye_x) and
            fieldSettled(pose.eye_y, vel.eye_y, target.eye_y) and
            fieldSettled(pose.eye_squint, vel.eye_squint, target.eye_squint) and
            fieldSettled(pose.head_x, vel.head_x, target.head_x) and
            fieldSettled(pose.head_y, vel.head_y, target.head_y) and
            fieldSettled(pose.head_z, vel.head_z, target.head_z) and
            fieldSettled(pose.body_x, vel.body_x, target.body_x) and
            fieldSettled(pose.body_y, vel.body_y, target.body_y) and
            fieldSettled(pose.body_z, vel.body_z, target.body_z) and
            fieldSettled(pose.mouth_form, vel.mouth_form, target.mouth_form) and
            fieldSettled(pose.mouth_open, vel.mouth_open, target.mouth_open);
    }

    fn fieldSettled(pos: f32, vel: f32, target: f32) bool {
        return @abs(target - pos) < settled_pos_threshold and @abs(vel) < settled_vel_threshold;
    }
};

pub const BeatSyncStyle = enum {
    punchy_v,
    balanced_v,
    swing_lr,
    sway_sine,
};

pub const BeatPattern = enum {
    v,
    swing,
    sway,
};

pub const BeatStyleConfig = struct {
    top_yaw: f32,
    top_roll: f32,
    bottom_dip: f32,
    swing_lift: f32,
    pattern: BeatPattern,
};

pub fn styleConfig(style: BeatSyncStyle) BeatStyleConfig {
    return switch (style) {
        .punchy_v => .{ .top_yaw = 10.0, .top_roll = 8.0, .bottom_dip = 4.0, .swing_lift = 0.0, .pattern = .v },
        .balanced_v => .{ .top_yaw = 6.0, .top_roll = 0.0, .bottom_dip = 6.0, .swing_lift = 0.0, .pattern = .v },
        .swing_lr => .{ .top_yaw = 8.0, .top_roll = 0.0, .bottom_dip = 6.0, .swing_lift = 8.0, .pattern = .swing },
        .sway_sine => .{ .top_yaw = 10.0, .top_roll = 0.0, .bottom_dip = 0.0, .swing_lift = 10.0, .pattern = .sway },
    };
}

pub const BeatAngles = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,
    z: f32 = 0.0,
};

const BeatSegment = struct {
    start_ms: f64 = 0.0,
    duration_ms: f64 = 1.0,
    from_y: f32 = 0.0,
    from_z: f32 = 0.0,
    to_y: f32 = 0.0,
    to_z: f32 = 0.0,
};

pub const BeatSyncController = struct {
    pub const release_delay_ms: f64 = 1800.0;
    pub const default_interval_ms: f64 = 600.0;
    pub const beat_stiffness: f32 = 120.0;
    pub const beat_damping: f32 = 16.0;

    style: BeatSyncStyle = .punchy_v,
    auto_style_shift: bool = false,
    primed: bool = false,
    pattern_started: bool = false,
    top_side_right: bool = false,
    last_beat_ms: ?f64 = null,
    last_interval_ms: ?f64 = null,
    avg_interval_ms: ?f64 = null,

    target_x: f32 = 0.0,
    target_y: f32 = 0.0,
    target_z: f32 = 0.0,
    current_x: f32 = 0.0,
    current_y: f32 = 0.0,
    current_z: f32 = 0.0,
    velocity_x: f32 = 0.0,
    velocity_y: f32 = 0.0,
    velocity_z: f32 = 0.0,

    segments: [4]BeatSegment = @splat(.{}),
    segment_count: usize = 0,

    pub fn updateTargets(self: *BeatSyncController, now_ms: f64, base: BeatAngles) void {
        var cur_y = self.target_y;
        var cur_z = self.target_z;

        if (!self.primed and self.segment_count == 0) {
            cur_y = base.y;
            cur_z = base.z;
        }

        while (self.segment_count > 0) {
            const seg = self.segments[0];
            if (now_ms < seg.start_ms) {
                cur_y = seg.from_y;
                cur_z = seg.from_z;
                break;
            }
            const dur = @max(seg.duration_ms, 1.0);
            const progress: f32 = @floatCast(@min(1.0, (now_ms - seg.start_ms) / dur));
            const eased = 1.0 - (1.0 - progress) * (1.0 - progress) * (1.0 - progress);
            cur_y = seg.from_y + (seg.to_y - seg.from_y) * eased;
            cur_z = seg.from_z + (seg.to_z - seg.from_z) * eased;
            if (progress >= 1.0) {
                self.shiftSegment();
                continue;
            }
            break;
        }

        const time_since_beat = if (self.primed and self.last_beat_ms != null)
            now_ms - self.last_beat_ms.?
        else
            release_delay_ms + 1.0;

        if (self.primed and self.segment_count == 0 and time_since_beat > release_delay_ms) {
            self.primed = false;
            self.pattern_started = false;
            self.top_side_right = false;
            self.segment_count = 0;
            self.last_beat_ms = null;
            cur_y = base.y;
            cur_z = base.z;
            self.velocity_y *= 0.5;
            self.velocity_z *= 0.5;
        }

        self.target_x = base.x;
        self.target_y = cur_y;
        self.target_z = cur_z;
    }

    pub fn scheduleBeat(self: *BeatSyncController, now_ms: f64, base: BeatAngles) void {
        self.updateTargets(now_ms, base);

        if (!self.primed) {
            self.primed = true;
            self.last_beat_ms = now_ms;
            return;
        }

        const raw_interval = if (self.last_beat_ms) |prev| now_ms - prev else default_interval_ms;
        const interval = @min(@as(f64, 2000.0), @max(@as(f64, 220.0), raw_interval));
        self.last_beat_ms = now_ms;
        self.last_interval_ms = interval;
        self.avg_interval_ms = if (self.avg_interval_ms) |avg|
            avg * 0.7 + interval * 0.3
        else
            interval;

        if (self.auto_style_shift) {
            const bpm = 60000.0 / self.avg_interval_ms.?;
            self.style = if (bpm < 120.0)
                .swing_lr
            else if (bpm < 180.0)
                .balanced_v
            else
                .punchy_v;
        }

        const half_dur = @max(@as(f64, 80.0), interval / 2.0);
        const start_y = self.target_y;
        const start_z = self.target_z;
        self.segment_count = 0;

        const cfg = styleConfig(self.style);
        const next_right = !self.top_side_right;

        switch (cfg.pattern) {
            .v => {
                if (!self.pattern_started) {
                    const top = topPose(cfg, false, base);
                    self.pushSegment(.{
                        .start_ms = now_ms,
                        .duration_ms = half_dur,
                        .from_y = start_y,
                        .from_z = start_z,
                        .to_y = top.y,
                        .to_z = top.z,
                    });
                    self.pattern_started = true;
                    self.top_side_right = false;
                    return;
                }
                const bottom_y = base.y;
                const bottom_z = base.z - cfg.bottom_dip;
                const next_top = topPose(cfg, next_right, base);
                self.pushSegment(.{
                    .start_ms = now_ms,
                    .duration_ms = half_dur,
                    .from_y = start_y,
                    .from_z = start_z,
                    .to_y = bottom_y,
                    .to_z = bottom_z,
                });
                self.pushSegment(.{
                    .start_ms = now_ms + half_dur,
                    .duration_ms = half_dur,
                    .from_y = bottom_y,
                    .from_z = bottom_z,
                    .to_y = next_top.y,
                    .to_z = next_top.z,
                });
                self.top_side_right = next_right;
            },
            .swing => {
                const side_pose = topPose(cfg, self.top_side_right, base);
                const opp_pose = topPose(cfg, next_right, base);
                const side_dur = @max(@as(f64, 60.0), interval * 0.35);
                const cross_dur = @max(@as(f64, 60.0), interval - side_dur);
                self.pushSegment(.{
                    .start_ms = now_ms,
                    .duration_ms = side_dur,
                    .from_y = start_y,
                    .from_z = start_z,
                    .to_y = side_pose.y,
                    .to_z = side_pose.z,
                });
                self.pushSegment(.{
                    .start_ms = now_ms + side_dur,
                    .duration_ms = cross_dur,
                    .from_y = side_pose.y,
                    .from_z = side_pose.z,
                    .to_y = opp_pose.y,
                    .to_z = opp_pose.z,
                });
                self.pattern_started = true;
                self.top_side_right = next_right;
            },
            .sway => {
                const side_pose = topPose(cfg, self.top_side_right, base);
                const opp_pose = topPose(cfg, next_right, base);
                if (!self.pattern_started) {
                    self.pushSegment(.{
                        .start_ms = now_ms,
                        .duration_ms = half_dur,
                        .from_y = start_y,
                        .from_z = start_z,
                        .to_y = side_pose.y,
                        .to_z = side_pose.z,
                    });
                    self.pattern_started = true;
                    return;
                }
                const apex_y: f32 = 0.0;
                const apex_z: f32 = base.z + cfg.swing_lift;
                const leg1 = @max(@as(f64, 60.0), interval * 0.5);
                const leg2 = @max(@as(f64, 60.0), interval - leg1);
                self.pushSegment(.{
                    .start_ms = now_ms,
                    .duration_ms = leg1,
                    .from_y = start_y,
                    .from_z = start_z,
                    .to_y = apex_y,
                    .to_z = apex_z,
                });
                self.pushSegment(.{
                    .start_ms = now_ms + leg1,
                    .duration_ms = leg2,
                    .from_y = apex_y,
                    .from_z = apex_z,
                    .to_y = opp_pose.y,
                    .to_z = opp_pose.z,
                });
                self.pattern_started = true;
                self.top_side_right = next_right;
            },
        }
    }

    pub fn step(self: *BeatSyncController, now_ms: f64, dt: f32, base: BeatAngles) BeatAngles {
        self.updateTargets(now_ms, base);
        self.current_x = stepBeatAxis(self.current_x, self.target_x, &self.velocity_x, dt);
        self.current_y = stepBeatAxis(self.current_y, self.target_y, &self.velocity_y, dt);
        self.current_z = stepBeatAxis(self.current_z, self.target_z, &self.velocity_z, dt);
        return .{
            .x = self.current_x,
            .y = self.current_y,
            .z = self.current_z,
        };
    }

    pub fn targetOffsets(self: *const BeatSyncController, base: BeatAngles) struct { y: f32, z: f32 } {
        return .{
            .y = self.target_y - base.y,
            .z = self.target_z - base.z,
        };
    }

    fn topPose(cfg: BeatStyleConfig, is_right: bool, base: BeatAngles) struct { y: f32, z: f32 } {
        const dir: f32 = if (is_right) 1.0 else -1.0;
        const z_off = if (cfg.pattern == .swing or cfg.pattern == .sway) cfg.swing_lift else cfg.top_roll;
        const z = base.z + if (cfg.pattern == .swing or cfg.pattern == .sway) z_off else dir * z_off;
        return .{
            .y = base.y + dir * cfg.top_yaw,
            .z = z,
        };
    }

    fn pushSegment(self: *BeatSyncController, seg: BeatSegment) void {
        if (self.segment_count < self.segments.len) {
            self.segments[self.segment_count] = seg;
            self.segment_count += 1;
        }
    }

    fn shiftSegment(self: *BeatSyncController) void {
        if (self.segment_count == 0) return;
        for (0..self.segment_count - 1) |i| {
            self.segments[i] = self.segments[i + 1];
        }
        self.segment_count -= 1;
    }

    fn stepBeatAxis(pos: f32, target: f32, vel: *f32, dt: f32) f32 {
        const frame_s = core.avatar.clampRange(dt, 0.0, 0.05);
        const max_step: f32 = 1.0 / 120.0;
        const steps: usize = @max(@as(usize, 1), @as(usize, @intFromFloat(@ceil(frame_s / max_step))));
        const step_s = frame_s / @as(f32, @floatFromInt(steps));

        var next = pos;
        for (0..steps) |_| {
            const accel = beat_stiffness * (target - next) - beat_damping * vel.*;
            vel.* += accel * step_s;
            next += vel.* * step_s;
        }
        if (@abs(target - next) < 0.01 and @abs(vel.*) < 0.01) {
            vel.* = 0.0;
            return target;
        }
        return next;
    }
};

pub const FitModelResult = struct {
    scale: f32,
    x: f32,
    y: f32,
};

pub fn fitModel(
    canvas_width: f32,
    canvas_height: f32,
    model_width: f32,
    model_height: f32,
    offset_y_factor: f32,
) FitModelResult {
    const cw = if (std.math.isFinite(canvas_width) and canvas_width > 0.0) canvas_width else 1.0;
    const ch = if (std.math.isFinite(canvas_height) and canvas_height > 0.0) canvas_height else 1.0;
    const mw = if (std.math.isFinite(model_width) and model_width > 0.0) model_width else 0.0;
    const mh = if (std.math.isFinite(model_height) and model_height > 0.0) model_height else 0.0;

    var min_scale: f32 = 1e-6;
    if (mw > 0.0 and mh > 0.0) {
        const height_scale = (ch / mh) * 2.0;
        const width_scale = (cw / mw) * 2.0;
        min_scale = @min(height_scale, width_scale);
        if (!std.math.isFinite(min_scale) or min_scale <= 0.0) {
            min_scale = 1e-6;
        }
    }

    const oy = core.avatar.clampRange(offset_y_factor, 0.0, 2.0);
    return .{
        .scale = min_scale,
        .x = cw * 0.5,
        .y = ch * oy,
    };
}

pub const TouchGesture = enum {
    tap,
    pat,
};

pub const TouchEvent = struct {
    zone: core.avatar.TouchHitZone,
    gesture: TouchGesture,
    side: f32 = 0.0,
};

pub fn classifyTouchZone(
    hit_area_names: []const []const u8,
    inside_head: bool,
    inside_drawable: bool,
) core.avatar.TouchHitZone {
    for (hit_area_names) |name| {
        if (containsIgnoreCaseAscii(name, "face")) return .face;
        if (containsIgnoreCaseAscii(name, "head")) return .head;
    }
    if (hit_area_names.len > 0) return .body;
    if (!inside_drawable) return .none;
    return if (inside_head) .head else .body;
}

pub fn isPointInMesh(px: f32, py: f32, vertices_xy: []const f32, indices: []const u16) bool {
    var i: usize = 0;
    while (i + 2 < indices.len) : (i += 3) {
        const ia = @as(usize, indices[i]) * 2;
        const ib = @as(usize, indices[i + 1]) * 2;
        const ic = @as(usize, indices[i + 2]) * 2;
        if (ia + 1 >= vertices_xy.len or ib + 1 >= vertices_xy.len or ic + 1 >= vertices_xy.len) {
            continue;
        }
        const ax = vertices_xy[ia];
        const ay = vertices_xy[ia + 1];
        const bx = vertices_xy[ib];
        const by = vertices_xy[ib + 1];
        const cx = vertices_xy[ic];
        const cy = vertices_xy[ic + 1];

        if ((bx - ax) * (cy - ay) - (by - ay) * (cx - ax) == 0.0) continue;

        const ab = (bx - ax) * (py - ay) - (by - ay) * (px - ax);
        const bc = (cx - bx) * (py - by) - (cy - by) * (px - bx);
        const ca = (ax - cx) * (py - cy) - (ay - cy) * (px - cx);
        if ((ab >= 0.0 and bc >= 0.0 and ca >= 0.0) or (ab <= 0.0 and bc <= 0.0 and ca <= 0.0)) {
            return true;
        }
    }
    return false;
}

pub const TouchGestureOptions = struct {
    tap_max_travel: f32 = 8.0,
    tap_max_duration_ms: f64 = 450.0,
    pat_travel: f32 = 70.0,
    direction_segment: f32 = 8.0,
    turn_back_cosine: f32 = -0.5,
};

pub const PointerSample = struct {
    x: f32,
    y: f32,
    at_ms: f64,
    zone: core.avatar.TouchHitZone,
    side: f32 = 0.0,
};

const TouchPressState = struct {
    start: PointerSample,
    last: PointerSample,
    travel: f32 = 0.0,
    pat_travel: f32 = 0.0,
    seg_start_x: f32,
    seg_start_y: f32,
    has_first_dir: bool = false,
    first_dir_x: f32 = 0.0,
    first_dir_y: f32 = 0.0,
    turned_back: bool = false,
    patted: bool = false,
};

pub const TouchGestureTracker = struct {
    options: TouchGestureOptions = .{},
    press: ?TouchPressState = null,

    pub fn down(self: *TouchGestureTracker, sample: PointerSample) void {
        if (sample.zone == .none) {
            self.press = null;
            return;
        }
        self.press = .{
            .start = sample,
            .last = sample,
            .seg_start_x = sample.x,
            .seg_start_y = sample.y,
        };
    }

    pub fn move(self: *TouchGestureTracker, sample: PointerSample) ?TouchEvent {
        const p = &(self.press orelse return null);
        const dx = sample.x - p.last.x;
        const dy = sample.y - p.last.y;
        const step_dist = @sqrt(dx * dx + dy * dy);
        p.travel += step_dist;
        p.last = sample;

        if (sample.zone != .head and sample.zone != .face) {
            p.seg_start_x = sample.x;
            p.seg_start_y = sample.y;
            return null;
        }

        p.pat_travel += step_dist;
        self.sampleDirection(p, sample);
        if (!p.turned_back or p.pat_travel < self.options.pat_travel) {
            return null;
        }

        p.pat_travel = 0.0;
        p.patted = true;
        return .{
            .zone = sample.zone,
            .gesture = .pat,
            .side = core.avatar.clampRange(sample.side, -1.0, 1.0),
        };
    }

    pub fn up(self: *TouchGestureTracker, sample: PointerSample) ?TouchEvent {
        const current = self.press orelse return null;
        self.press = null;
        if (current.patted or current.start.zone == .none) return null;

        const dx = sample.x - current.last.x;
        const dy = sample.y - current.last.y;
        const total_travel = current.travel + @sqrt(dx * dx + dy * dy);
        if (total_travel > self.options.tap_max_travel or (sample.at_ms - current.start.at_ms) > self.options.tap_max_duration_ms) {
            return null;
        }
        return .{
            .zone = current.start.zone,
            .gesture = .tap,
            .side = core.avatar.clampRange(current.start.side, -1.0, 1.0),
        };
    }

    pub fn cancel(self: *TouchGestureTracker) void {
        self.press = null;
    }

    fn sampleDirection(self: *const TouchGestureTracker, p: *TouchPressState, sample: PointerSample) void {
        const dx = sample.x - p.seg_start_x;
        const dy = sample.y - p.seg_start_y;
        const len = @sqrt(dx * dx + dy * dy);
        if (len < self.options.direction_segment) return;

        const dir_x = dx / len;
        const dir_y = dy / len;
        p.seg_start_x = sample.x;
        p.seg_start_y = sample.y;

        if (!p.has_first_dir) {
            p.has_first_dir = true;
            p.first_dir_x = dir_x;
            p.first_dir_y = dir_y;
            return;
        }

        const cosine = dir_x * p.first_dir_x + dir_y * p.first_dir_y;
        if (cosine <= self.options.turn_back_cosine) {
            p.turned_back = true;
        }
    }
};

pub const TouchReactionOffsets = struct {
    angle_x: f32 = 0.0,
    angle_y: f32 = 0.0,
    angle_z: f32 = 0.0,
    body_angle_x: f32 = 0.0,
    body_angle_y: f32 = 0.0,
    eye_squint: f32 = 0.0,
};

const TouchImpulse = struct {
    started_at_s: f64 = 0.0,
    attack_s: f32 = 0.05,
    decay_s: f32 = 0.35,
    peak: TouchReactionOffsets = .{},
};

pub const TouchReaction = struct {
    impulses: [8]TouchImpulse = @splat(.{}),
    count: usize = 0,

    pub fn trigger(self: *TouchReaction, event: TouchEvent, now_s: f64) void {
        if (event.zone == .none) return;
        const imp = buildImpulse(event, now_s);
        if (self.count < self.impulses.len) {
            self.impulses[self.count] = imp;
            self.count += 1;
            return;
        }
        for (0..self.impulses.len - 1) |i| {
            self.impulses[i] = self.impulses[i + 1];
        }
        self.impulses[self.impulses.len - 1] = imp;
    }

    pub fn sample(self: *TouchReaction, now_s: f64) TouchReactionOffsets {
        var write_idx: usize = 0;
        var sum: TouchReactionOffsets = .{};

        for (0..self.count) |i| {
            const imp = self.impulses[i];
            const elapsed = now_s - imp.started_at_s;
            if (elapsed >= @as(f64, imp.attack_s + imp.decay_s * 6.0)) continue;

            self.impulses[write_idx] = imp;
            write_idx += 1;

            const w = envelope(imp, now_s);
            sum.angle_x += imp.peak.angle_x * w;
            sum.angle_y += imp.peak.angle_y * w;
            sum.angle_z += imp.peak.angle_z * w;
            sum.body_angle_x += imp.peak.body_angle_x * w;
            sum.body_angle_y += imp.peak.body_angle_y * w;
            sum.eye_squint += imp.peak.eye_squint * w;
        }
        self.count = write_idx;

        return .{
            .angle_x = core.avatar.clampRange(sum.angle_x, -10.0, 10.0),
            .angle_y = core.avatar.clampRange(sum.angle_y, -10.0, 10.0),
            .angle_z = core.avatar.clampRange(sum.angle_z, -14.0, 14.0),
            .body_angle_x = core.avatar.clampRange(sum.body_angle_x, -6.0, 6.0),
            .body_angle_y = core.avatar.clampRange(sum.body_angle_y, -6.0, 6.0),
            .eye_squint = core.avatar.clampRange(sum.eye_squint, 0.0, 0.8),
        };
    }

    pub fn reset(self: *TouchReaction) void {
        self.count = 0;
    }

    fn buildImpulse(event: TouchEvent, started_at_s: f64) TouchImpulse {
        const side = core.avatar.clampRange(event.side, -1.0, 1.0);
        if ((event.zone == .head or event.zone == .face) and event.gesture == .pat) {
            return .{
                .started_at_s = started_at_s,
                .attack_s = 0.15,
                .decay_s = 0.7,
                .peak = .{ .angle_y = -5.0, .angle_z = side * 9.0, .eye_squint = 0.65 },
            };
        }
        if (event.zone == .head or event.zone == .face) {
            return .{
                .started_at_s = started_at_s,
                .attack_s = 0.05,
                .decay_s = 0.35,
                .peak = .{ .angle_x = -side * 4.0, .angle_y = -7.0, .angle_z = side * 6.0, .eye_squint = 0.45 },
            };
        }
        return .{
            .started_at_s = started_at_s,
            .attack_s = 0.05,
            .decay_s = 0.3,
            .peak = .{ .angle_y = 6.0, .body_angle_x = -side * 4.0, .body_angle_y = -3.0 },
        };
    }

    fn envelope(imp: TouchImpulse, now_s: f64) f32 {
        const elapsed: f32 = @floatCast(now_s - imp.started_at_s);
        if (elapsed < 0.0) return 0.0;
        if (elapsed < imp.attack_s) {
            return @sin(elapsed / imp.attack_s * std.math.pi * 0.5);
        }
        return @exp(-(elapsed - imp.attack_s) / imp.decay_s);
    }
};

pub fn findTouchMotionGroup(group_names: []const []const u8, zone: core.avatar.TouchHitZone) ?[]const u8 {
    if (zone == .none) return null;
    const head_wanted = [_][]const u8{ "taphead", "pathead", "flickhead" };
    const body_wanted = [_][]const u8{ "tapbody", "tap" };
    const wanted = if (zone == .head or zone == .face) &head_wanted else &body_wanted;

    for (wanted) |key| {
        for (group_names) |group| {
            if (eqlNormalizedAlpha(group, key)) return group;
        }
    }
    return null;
}

fn eqlNormalizedAlpha(raw: []const u8, target_lower: []const u8) bool {
    var ti: usize = 0;
    for (raw) |c| {
        if (!std.ascii.isAlphabetic(c)) continue;
        if (ti >= target_lower.len) return false;
        if (std.ascii.toLower(c) != target_lower[ti]) return false;
        ti += 1;
    }
    return ti == target_lower.len;
}

fn containsIgnoreCaseAscii(haystack: []const u8, needle_lower: []const u8) bool {
    if (needle_lower.len == 0) return true;
    if (haystack.len < needle_lower.len) return false;
    var i: usize = 0;
    while (i + needle_lower.len <= haystack.len) : (i += 1) {
        var matched = true;
        for (0..needle_lower.len) |j| {
            if (std.ascii.toLower(haystack[i + j]) != needle_lower[j]) {
                matched = false;
                break;
            }
        }
        if (matched) return true;
    }
    return false;
}

test "motion spring stays finite, settles cleanly, and beat sync sways within expected bounds" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var spring: MotionSpringController = .{};
            const target: SpringPose = .{
                .head_x = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -1000, 1000))) / 1000.0,
                .head_y = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -1000, 1000))) / 1000.0,
                .body_z = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -1000, 1000))) / 1000.0,
            };
            const dyn: SpringDynamics = .{
                .follow = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0,
                .inertia = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0,
            };

            var out: SpringOutput = .{};
            for (0..600) |_| {
                out = spring.step(target, true, dyn, 0.016);
                try std.testing.expect(out.pose.isFinite());
            }
            try std.testing.expectApproxEqAbs(target.head_x, out.pose.head_x, 0.05);

            var beat: BeatSyncController = .{ .style = smith.value(BeatSyncStyle) };
            beat.scheduleBeat(0.0, .{});
            beat.scheduleBeat(500.0, .{});
            const angles = beat.step(750.0, 0.016, .{});
            try std.testing.expect(std.math.isFinite(angles.y));
            try std.testing.expect(std.math.isFinite(angles.z));
        }
    }.property, .{});
}

test "fitModel, touch zone classification, mesh hit test, and touch reaction stay accurate" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const cw = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 100, 2000)));
            const ch = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 100, 2000)));
            const fit = fitModel(cw, ch, 1000.0, 1000.0, 1.0);
            try std.testing.expect(fit.scale > 0.0 and std.math.isFinite(fit.scale));
            try std.testing.expectApproxEqAbs(cw * 0.5, fit.x, 1e-4);

            const tri_verts = [_]f32{ 0.0, 0.0, 100.0, 0.0, 50.0, 100.0 };
            const tri_idx = [_]u16{ 0, 1, 2 };
            try std.testing.expect(isPointInMesh(50.0, 25.0, &tri_verts, &tri_idx));
            try std.testing.expect(!isPointInMesh(200.0, 200.0, &tri_verts, &tri_idx));

            const head_names = [_][]const u8{"HitAreaHead"};
            try std.testing.expectEqual(core.avatar.TouchHitZone.head, classifyTouchZone(&head_names, false, false));
            try std.testing.expectEqual(core.avatar.TouchHitZone.none, classifyTouchZone(&.{}, true, false));

            var reaction: TouchReaction = .{};
            reaction.trigger(.{ .zone = .head, .gesture = .pat, .side = 0.8 }, 1.0);
            const offsets = reaction.sample(1.2);
            try std.testing.expect(offsets.eye_squint >= 0.0 and offsets.eye_squint <= 0.8);
            try std.testing.expect(offsets.angle_z >= -14.0 and offsets.angle_z <= 14.0);
        }
    }.property, .{});
}
