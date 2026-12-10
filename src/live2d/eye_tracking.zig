const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const saccade_interval_step_ms: f32 = 400.0;

const saccade_cdf = [_]struct { prob: f32, base_ms: f32 }{
    .{ .prob = 0.075, .base_ms = 800.0 },
    .{ .prob = 0.185, .base_ms = 1200.0 },
    .{ .prob = 0.310, .base_ms = 1600.0 },
    .{ .prob = 0.450, .base_ms = 2000.0 },
    .{ .prob = 0.575, .base_ms = 2400.0 },
    .{ .prob = 0.625, .base_ms = 2800.0 },
    .{ .prob = 0.665, .base_ms = 3200.0 },
    .{ .prob = 0.695, .base_ms = 3600.0 },
    .{ .prob = 0.715, .base_ms = 4000.0 },
    .{ .prob = 1.715, .base_ms = 4400.0 },
};

pub fn randomSaccadeIntervalMs(u_bucket: f32, u_jitter: f32) f32 {
    const r = core.avatar.clamp01(u_bucket);
    const j = core.avatar.clamp01(u_jitter);
    for (saccade_cdf) |entry| {
        if (r <= entry.prob) {
            return entry.base_ms + j * saccade_interval_step_ms;
        }
    }
    return saccade_cdf[saccade_cdf.len - 1].base_ms + j * saccade_interval_step_ms;
}

pub const FocusTargetMode = enum {
    center,
    follow,
    idle,
};

pub fn resolveFocusTargetMode(
    eye_tracking_enabled: bool,
    source_active: bool,
    idle_eye_focus_enabled: bool,
) FocusTargetMode {
    if (eye_tracking_enabled and source_active) return .follow;
    if (idle_eye_focus_enabled) return .idle;
    return .center;
}

pub const head_angle_degrees: f32 = 30.0;
pub const body_angle_degrees: f32 = 10.0;
pub const body_to_head_ratio: f32 = body_angle_degrees / head_angle_degrees;

pub const FocusBiasOptions = struct {
    head_gain: f32 = 0.55,
    body_gain: f32 = 0.15,
    fade_seconds: f32 = 0.4,
    follow_seconds: f32 = 0.12,
};

pub const FocusBiasState = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,
    weight: f32 = 0.0,
};

pub const GazePose = struct {
    head_x: f32 = 0.0,
    head_y: f32 = 0.0,
    head_z: f32 = 0.0,
    body_x: f32 = 0.0,
    eye_x: f32 = 0.0,
    eye_y: f32 = 0.0,
};

pub const FocusController = struct {
    pub const epsilon: f32 = 0.01;
    pub const max_speed: f32 = 40.0 / 7.5;
    pub const acceleration_time: f32 = 1.0 / (0.15 * 1000.0);

    target_x: f32 = 0.0,
    target_y: f32 = 0.0,
    x: f32 = 0.0,
    y: f32 = 0.0,
    vx: f32 = 0.0,
    vy: f32 = 0.0,

    pub fn focus(self: *FocusController, x_raw: f32, y_raw: f32, instant: bool) void {
        self.target_x = core.avatar.clampRange(x_raw, -1.0, 1.0);
        self.target_y = core.avatar.clampRange(y_raw, -1.0, 1.0);
        if (instant) {
            self.x = self.target_x;
            self.y = self.target_y;
        }
    }

    pub fn reset(self: *FocusController) void {
        self.* = .{};
    }

    pub fn update(self: *FocusController, dt_s: f32) void {
        const dt_ms = core.avatar.clampRange(dt_s, 0.0, 0.25) * 1000.0;
        if (dt_ms <= 0.0) return;

        const dx = self.target_x - self.x;
        const dy = self.target_y - self.y;
        if (@abs(dx) < epsilon and @abs(dy) < epsilon) return;

        const d = @sqrt(dx * dx + dy * dy);
        if (d < 1e-6) return;

        const max_step_speed = max_speed / (1000.0 / dt_ms);
        var ax = max_step_speed * (dx / d) - self.vx;
        var ay = max_step_speed * (dy / d) - self.vy;
        const a = @sqrt(ax * ax + ay * ay);
        const max_a = max_step_speed * acceleration_time * dt_ms;
        if (a > max_a and a > 1e-6) {
            ax *= max_a / a;
            ay *= max_a / a;
        }

        self.vx += ax;
        self.vy += ay;
        const v = @sqrt(self.vx * self.vx + self.vy * self.vy);
        const max_v = 0.5 * (@sqrt(max_a * max_a + 8.0 * max_a * d) - max_a);
        if (v > max_v and v > 1e-6) {
            self.vx *= max_v / v;
            self.vy *= max_v / v;
        }

        self.x = core.avatar.clampRange(self.x + self.vx, -1.0, 1.0);
        self.y = core.avatar.clampRange(self.y + self.vy, -1.0, 1.0);
    }
};

pub fn smoothingFactor(dt: f32, tau_seconds: f32) f32 {
    if (tau_seconds <= 0.0) return 1.0;
    const safe_dt = core.avatar.clampRange(dt, 0.0, 1.0);
    return 1.0 - @exp(-safe_dt / tau_seconds);
}

pub fn applyFocusBias(pose: GazePose, bias: FocusBiasState, options: FocusBiasOptions) GazePose {
    const w = core.avatar.clamp01(bias.weight);
    if (w == 0.0) return pose;

    const head_x = core.avatar.clampRange(pose.head_x + bias.x * options.head_gain * w, -1.0, 1.0);
    const head_y = core.avatar.clampRange(pose.head_y + bias.y * options.head_gain * w, -1.0, 1.0);
    const body_x = core.avatar.clampRange(pose.body_x + bias.x * options.body_gain * w, -1.0, 1.0);
    const gaze_x = core.avatar.clampRange(bias.x - head_x - body_x * body_to_head_ratio, -1.0, 1.0);
    const gaze_y = core.avatar.clampRange(bias.y - head_y, -1.0, 1.0);

    return .{
        .head_x = head_x,
        .head_y = head_y,
        .body_x = body_x,
        .eye_x = pose.eye_x + (gaze_x - pose.eye_x) * w,
        .eye_y = pose.eye_y + (gaze_y - pose.eye_y) * w,
    };
}

pub const FocusBiasController = struct {
    options: FocusBiasOptions = .{},
    current: FocusBiasState = .{},

    pub fn step(self: *FocusBiasController, target: ?core.avatar.GazeTarget, dt: f32) FocusBiasState {
        const has_target = if (target) |t| t.active else false;
        const faded = self.current.weight == 0.0;
        const fade = smoothingFactor(dt, self.options.fade_seconds);
        const goal_weight: f32 = if (has_target) 1.0 else 0.0;
        self.current.weight += (goal_weight - self.current.weight) * fade;
        if (self.current.weight < 0.001) {
            self.current.weight = 0.0;
        }

        if (target) |t| {
            if (t.active) {
                const clamped = t.clamped();
                const follow = if (faded) 1.0 else smoothingFactor(dt, self.options.follow_seconds);
                self.current.x += (clamped.x - self.current.x) * follow;
                self.current.y += (clamped.y - self.current.y) * follow;
            }
        }
        return self.current;
    }

    pub fn apply(self: *const FocusBiasController, pose: GazePose) GazePose {
        return applyFocusBias(pose, self.current, self.options);
    }

    pub fn reset(self: *FocusBiasController) void {
        self.current = .{};
    }
};

pub fn focusTargetFromModelPoint(px: f32, py: f32, width: f32, height: f32) core.avatar.GazeTarget {
    if (!std.math.isFinite(width) or !std.math.isFinite(height) or width <= 0.0 or height <= 0.0) {
        return .{ .x = 0.0, .y = 0.0, .active = true };
    }
    const sx = if (std.math.isFinite(px)) px else width * 0.5;
    const sy = if (std.math.isFinite(py)) py else height * 0.5;
    const x = sx / width * 2.0 - 1.0;
    const y = 1.0 - sy / height * 2.0;
    const len = @sqrt(x * x + y * y);
    if (len <= 1.0) {
        return .{ .x = x, .y = y, .active = true };
    }
    return .{ .x = x / len, .y = y / len, .active = true };
}

pub const IdleEyeFocus = struct {
    prng: std.Random.DefaultPrng,
    elapsed_s: f32 = 0.0,
    next_saccade_at_s: f32 = 0.0,
    target_x: f32 = 0.0,
    target_y: f32 = 0.0,
    eye_x: f32 = 0.0,
    eye_y: f32 = 0.0,
    head_target_x: f32 = 0.0,
    head_target_y: f32 = 0.0,

    pub fn init(seed: u64) IdleEyeFocus {
        return .{
            .prng = std.Random.DefaultPrng.init(seed),
        };
    }

    pub fn step(self: *IdleEyeFocus, dt: f32, enabled: bool) void {
        const safe_dt = core.avatar.clampRange(dt, 0.0, 0.25);
        if (!enabled) {
            const center_lerp = smoothingFactor(safe_dt, 0.15);
            self.eye_x += (0.0 - self.eye_x) * center_lerp;
            self.eye_y += (0.0 - self.eye_y) * center_lerp;
            self.head_target_x = 0.0;
            self.head_target_y = 0.0;
            return;
        }

        self.elapsed_s += safe_dt;
        if (self.elapsed_s >= self.next_saccade_at_s) {
            const r = self.prng.random();
            self.target_x = -1.0 + r.float(f32) * 2.0;
            self.target_y = -1.0 + r.float(f32) * 1.7;
            self.head_target_x = self.target_x * 0.5;
            self.head_target_y = self.target_y * 0.5;
            const interval_ms = randomSaccadeIntervalMs(r.float(f32), r.float(f32));
            self.next_saccade_at_s = self.elapsed_s + interval_ms / 1000.0;
        }

        const lerp_alpha = 1.0 - @exp(-20.0 * safe_dt);
        self.eye_x = core.avatar.clampRange(self.eye_x + (self.target_x - self.eye_x) * lerp_alpha, -1.0, 1.0);
        self.eye_y = core.avatar.clampRange(self.eye_y + (self.target_y - self.eye_y) * lerp_alpha, -1.0, 1.0);
    }
};

pub const BlinkPhase = enum {
    idle,
    closing,
    opening,
};

pub const BlinkOutput = struct {
    left: f32 = 1.0,
    right: f32 = 1.0,
};

pub const AutoBlinkController = struct {
    pub const close_duration_s: f32 = 0.075;
    pub const min_open_duration_s: f32 = 0.150;
    pub const max_open_duration_s: f32 = 0.300;
    pub const min_delay_s: f32 = 3.0;
    pub const max_delay_s: f32 = 8.0;
    pub const blink_threshold: f32 = 0.15;

    prng: std.Random.DefaultPrng,
    phase: BlinkPhase = .idle,
    progress: f32 = 0.0,
    start_left: f32 = 1.0,
    start_right: f32 = 1.0,
    delay_s: f32 = 3.5,
    open_duration_s: f32 = 0.25,

    pub fn init(seed: u64) AutoBlinkController {
        var ctrl: AutoBlinkController = .{
            .prng = std.Random.DefaultPrng.init(seed),
        };
        ctrl.reset();
        return ctrl;
    }

    pub fn reset(self: *AutoBlinkController) void {
        self.phase = .idle;
        self.progress = 0.0;
        const u = self.prng.random().float(f32);
        self.delay_s = min_delay_s + u * (max_delay_s - min_delay_s);
    }

    pub fn triggerNow(self: *AutoBlinkController, base_left: f32, base_right: f32) void {
        self.phase = .closing;
        self.progress = 0.0;
        self.start_left = core.avatar.clamp01(base_left);
        self.start_right = core.avatar.clamp01(base_right);
    }

    pub fn step(self: *AutoBlinkController, dt: f32, enabled: bool, base_left_raw: f32, base_right_raw: f32) BlinkOutput {
        const base_left = core.avatar.clamp01(base_left_raw);
        const base_right = core.avatar.clamp01(base_right_raw);
        const safe_dt = core.avatar.clampRange(dt, 0.0, 0.25);

        if (!enabled) {
            self.reset();
            return .{ .left = base_left, .right = base_right };
        }

        if (self.phase == .idle) {
            if (base_left <= blink_threshold and base_right <= blink_threshold) {
                self.reset();
                return .{ .left = base_left, .right = base_right };
            }
            self.delay_s = @max(0.0, self.delay_s - safe_dt);
            if (self.delay_s == 0.0) {
                self.triggerNow(base_left, base_right);
            }
            return .{ .left = base_left, .right = base_right };
        }

        if (self.phase == .closing) {
            self.progress = @min(1.0, self.progress + safe_dt / close_duration_s);
            const eased = easeOutQuad(self.progress);
            const out_l = core.avatar.clamp01(self.start_left * (1.0 - eased));
            const out_r = core.avatar.clamp01(self.start_right * (1.0 - eased));
            if (self.progress >= 1.0) {
                self.phase = .opening;
                self.progress = 0.0;
                const u = self.prng.random().float(f32);
                self.open_duration_s = min_open_duration_s + u * (max_open_duration_s - min_open_duration_s);
            }
            return .{ .left = out_l, .right = out_r };
        }

        self.progress = @min(1.0, self.progress + safe_dt / @max(0.001, self.open_duration_s));
        const eased = easeInQuad(self.progress);
        const out_l = core.avatar.clamp01(self.start_left * eased);
        const out_r = core.avatar.clamp01(self.start_right * eased);
        if (self.progress >= 1.0) {
            self.reset();
        }
        return .{ .left = out_l, .right = out_r };
    }
};

pub fn easeOutQuad(t_raw: f32) f32 {
    const t = core.avatar.clamp01(t_raw);
    return 1.0 - (1.0 - t) * (1.0 - t);
}

pub fn easeInQuad(t_raw: f32) f32 {
    const t = core.avatar.clamp01(t_raw);
    return t * t;
}

pub const BreathController = struct {
    period_seconds: f32 = 3.2,
    phase_seconds: f32 = 0.0,
    current_value: f32 = 0.5,

    pub fn step(self: *BreathController, dt: f32, enabled: bool) f32 {
        if (!enabled) {
            self.current_value = 0.0;
            return 0.0;
        }
        const safe_dt = core.avatar.clampRange(dt, 0.0, 0.25);
        const period = @max(0.5, if (std.math.isFinite(self.period_seconds)) self.period_seconds else 3.2);
        self.phase_seconds = @mod(self.phase_seconds + safe_dt, period);
        const angle = 2.0 * std.math.pi * (self.phase_seconds / period);
        self.current_value = core.avatar.clamp01(0.5 + 0.5 * @sin(angle));
        return self.current_value;
    }
};

pub const CanvasPoint = struct {
    x: f32,
    y: f32,
};

pub const CanvasRect = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,

    pub fn contains(self: CanvasRect, px: f32, py: f32) bool {
        return px >= self.x and px <= self.x + self.width and py >= self.y and py <= self.y + self.height;
    }

    pub fn unionWith(self: CanvasRect, other: CanvasRect) CanvasRect {
        const left = @min(self.x, other.x);
        const top = @min(self.y, other.y);
        const right = @max(self.x + self.width, other.x + other.width);
        const bottom = @max(self.y + self.height, other.y + other.height);
        return .{
            .x = left,
            .y = top,
            .width = @max(0.0, right - left),
            .height = @max(0.0, bottom - top),
        };
    }
};

pub const Transform2D = struct {
    a: f32 = 1.0,
    b: f32 = 0.0,
    c: f32 = 0.0,
    d: f32 = 1.0,
    tx: f32 = 0.0,
    ty: f32 = 0.0,

    pub fn identity() Transform2D {
        return .{};
    }

    pub fn applyPoint(self: Transform2D, p: CanvasPoint) CanvasPoint {
        return .{
            .x = self.a * p.x + self.c * p.y + self.tx,
            .y = self.b * p.x + self.d * p.y + self.ty,
        };
    }
};

pub fn canvasPointToParent(
    point: CanvasPoint,
    internal_transform: Transform2D,
    model_transform: Transform2D,
) CanvasPoint {
    return model_transform.applyPoint(internal_transform.applyPoint(point));
}

pub fn canvasRectToParent(
    rect: CanvasRect,
    internal_transform: Transform2D,
    model_transform: Transform2D,
) CanvasRect {
    const tl = canvasPointToParent(.{ .x = rect.x, .y = rect.y }, internal_transform, model_transform);
    const br = canvasPointToParent(.{ .x = rect.x + rect.width, .y = rect.y + rect.height }, internal_transform, model_transform);
    const x = @min(tl.x, br.x);
    const y = @min(tl.y, br.y);
    return .{
        .x = x,
        .y = y,
        .width = @abs(br.x - tl.x),
        .height = @abs(br.y - tl.y),
    };
}

pub fn boundsTravelled(before: CanvasRect, after: CanvasRect) f32 {
    const dx = after.x - before.x;
    const dy = after.y - before.y;
    const dw = after.width - before.width;
    const dh = after.height - before.height;
    return @sqrt(dx * dx + dy * dy) + @sqrt(dw * dw + dh * dh);
}

pub fn selectHeadDrawablesByDisplacement(
    rest_bounds: []const CanvasRect,
    turned_bounds: []const CanvasRect,
    out_mask: []bool,
) usize {
    const n = @min(rest_bounds.len, @min(turned_bounds.len, out_mask.len));
    if (n == 0) return 0;

    var max_dist: f32 = 0.0;
    for (0..n) |i| {
        const d = boundsTravelled(rest_bounds[i], turned_bounds[i]);
        if (d > max_dist) max_dist = d;
    }
    if (max_dist <= 0.0) {
        @memset(out_mask[0..n], false);
        return 0;
    }

    const threshold = max_dist * 0.2;
    var count: usize = 0;
    for (0..n) |i| {
        const d = boundsTravelled(rest_bounds[i], turned_bounds[i]);
        const selected = d >= threshold;
        out_mask[i] = selected;
        if (selected) count += 1;
    }
    return count;
}

pub const EyeTrackingStepOutput = struct {
    pose: GazePose = .{},
    blink: BlinkOutput = .{},
    breath: f32 = 0.0,
    mode: FocusTargetMode = .center,
};

pub const EyeTrackingController = struct {
    idle_focus: IdleEyeFocus,
    focus_controller: FocusController = .{},
    focus_bias: FocusBiasController = .{},
    auto_blink: AutoBlinkController,
    breath: BreathController = .{},

    pub fn init(seed: u64) EyeTrackingController {
        return .{
            .idle_focus = IdleEyeFocus.init(seed ^ 0x9e3779b97f4a7c15),
            .auto_blink = AutoBlinkController.init(seed ^ 0xbf58476d1ce4e5b9),
        };
    }

    pub fn step(
        self: *EyeTrackingController,
        dt: f32,
        gaze_target: core.avatar.GazeTarget,
        cursor_tracking_enabled: bool,
        eye_saccades_enabled: bool,
        auto_blink_enabled: bool,
        idle_breathing_enabled: bool,
        base_left_eye: f32,
        base_right_eye: f32,
    ) EyeTrackingStepOutput {
        const mode = resolveFocusTargetMode(cursor_tracking_enabled, gaze_target.active, eye_saccades_enabled);
        self.idle_focus.step(dt, mode == .idle);

        switch (mode) {
            .follow => {
                const clamped = gaze_target.clamped();
                self.focus_controller.focus(clamped.x, clamped.y, false);
            },
            .idle => {
                self.focus_controller.focus(self.idle_focus.head_target_x, self.idle_focus.head_target_y, false);
            },
            .center => {
                self.focus_controller.focus(0.0, 0.0, false);
            },
        }
        self.focus_controller.update(dt);

        const fx = self.focus_controller.x;
        const fy = self.focus_controller.y;
        const out_pose: GazePose = .{
            .head_x = fx,
            .head_y = fy,
            .head_z = core.avatar.clampRange(-fx * fy, -1.0, 1.0),
            .body_x = fx,
            .eye_x = if (mode == .idle) self.idle_focus.eye_x else fx,
            .eye_y = if (mode == .idle) self.idle_focus.eye_y else fy,
        };
        const blink = self.auto_blink.step(dt, auto_blink_enabled, base_left_eye, base_right_eye);
        const breath = self.breath.step(dt, idle_breathing_enabled);

        return .{
            .pose = out_pose,
            .blink = blink,
            .breath = breath,
            .mode = mode,
        };
    }
};

test "saccade intervals and asymmetric blink curves stay bounded and valid" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const rand_u1 = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 1000))) / 1000.0;
            const rand_u2 = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 1000))) / 1000.0;
            const interval_ms = randomSaccadeIntervalMs(rand_u1, rand_u2);
            try std.testing.expect(interval_ms >= 800.0 and interval_ms <= 4800.0);

            var blink = AutoBlinkController.init(smith.value(u64));
            blink.triggerNow(1.0, 1.0);
            try std.testing.expectEqual(BlinkPhase.closing, blink.phase);

            var saw_opening = false;
            for (0..40) |_| {
                const out = blink.step(0.016, true, 1.0, 1.0);
                try std.testing.expect(out.left >= 0.0 and out.left <= 1.0);
                try std.testing.expect(out.right >= 0.0 and out.right <= 1.0);
                if (blink.phase == .opening) saw_opening = true;
            }
            try std.testing.expect(saw_opening);
        }
    }.property, .{});
}

test "focus bias, head-anchor projection, and eye tracking controller preserve bounds and invert flipped rects" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const px = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 1200)));
            const py = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 1200)));
            const target = focusTargetFromModelPoint(px, py, 800.0, 600.0);
            try std.testing.expect(target.x >= -1.001 and target.x <= 1.001);
            try std.testing.expect(target.y >= -1.001 and target.y <= 1.001);

            var ctrl = EyeTrackingController.init(smith.value(u64));
            const active = smith.value(bool);
            const res = ctrl.step(0.016, .{ .x = target.x, .y = target.y, .active = active }, true, true, true, true, 1.0, 1.0);
            try std.testing.expect(res.pose.head_x >= -1.0 and res.pose.head_x <= 1.0);
            try std.testing.expect(res.pose.head_y >= -1.0 and res.pose.head_y <= 1.0);
            try std.testing.expect(res.pose.eye_x >= -1.0 and res.pose.eye_x <= 1.0);
            try std.testing.expect(res.pose.eye_y >= -1.0 and res.pose.eye_y <= 1.0);
            try std.testing.expect(res.breath >= 0.0 and res.breath <= 1.0);

            const rect: CanvasRect = .{ .x = 10.0, .y = 20.0, .width = 50.0, .height = 60.0 };
            const flipped: Transform2D = .{ .a = -2.0, .d = -1.5, .tx = 300.0, .ty = 400.0 };
            const mapped = canvasRectToParent(rect, Transform2D.identity(), flipped);
            try std.testing.expect(mapped.width >= 0.0 and mapped.height >= 0.0);
            try std.testing.expectApproxEqAbs(@as(f32, 100.0), mapped.width, 1e-3);
            try std.testing.expectApproxEqAbs(@as(f32, 90.0), mapped.height, 1e-3);
        }
    }.property, .{});
}

test "FocusController converges smoothly toward full-range gaze targets" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const tx: f32 = if (smith.value(bool)) 1.0 else -1.0;
            const ty = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -1000, 1000))) / 1000.0;
            var ctrl = EyeTrackingController.init(smith.value(u64));
            var last_res: EyeTrackingStepOutput = .{};
            for (0..45) |_| {
                last_res = ctrl.step(0.016, .{ .x = tx, .y = ty, .active = true }, true, true, true, true, 1.0, 1.0);
            }
            try std.testing.expectEqual(FocusTargetMode.follow, last_res.mode);
            try std.testing.expect(@abs(last_res.pose.eye_x - tx) < 0.05);
            try std.testing.expect(@abs(last_res.pose.eye_y - ty) < 0.05);
            try std.testing.expect(@abs(last_res.pose.head_x - tx) < 0.05);
            try std.testing.expect(last_res.pose.head_z >= -1.0 and last_res.pose.head_z <= 1.0);
        }
    }.property, .{});
}
