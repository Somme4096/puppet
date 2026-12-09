const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const gltf = @import("gltf.zig");
const expression = @import("expression.zig");

pub const eye_saccade_int_step_ms: f32 = 400.0;
pub const default_camera_fov: f32 = 40.0;
pub const default_camera_distance: f32 = 1.0;
pub const default_camera_position: gltf.Vec3 = .{ 0.0, 0.0, -1.0 };

const saccade_cdf = [_]struct { cum_p: f32, base_ms: f32 }{
    .{ .cum_p = 0.075, .base_ms = 800.0 },
    .{ .cum_p = 0.185, .base_ms = 1200.0 },
    .{ .cum_p = 0.310, .base_ms = 1600.0 },
    .{ .cum_p = 0.450, .base_ms = 2000.0 },
    .{ .cum_p = 0.575, .base_ms = 2400.0 },
    .{ .cum_p = 0.625, .base_ms = 2800.0 },
    .{ .cum_p = 0.665, .base_ms = 3200.0 },
    .{ .cum_p = 0.695, .base_ms = 3600.0 },
    .{ .cum_p = 0.715, .base_ms = 4000.0 },
    .{ .cum_p = 1.715, .base_ms = 4400.0 },
};

pub fn randomSaccadeIntervalMs(u01_a: f32, u01_b: f32) f32 {
    const r = core.avatar.clamp01(u01_a);
    const jitter = core.avatar.clamp01(u01_b) * eye_saccade_int_step_ms;
    for (saccade_cdf) |entry| {
        if (r <= entry.cum_p) return entry.base_ms + jitter;
    }
    return 4400.0 + jitter;
}

pub fn randomSaccadeIntervalSec(u01_a: f32, u01_b: f32) f32 {
    return randomSaccadeIntervalMs(u01_a, u01_b) / 1000.0;
}

pub const BlinkController = struct {
    is_blinking: bool = false,
    blink_progress: f32 = 0.0,
    is_cycle_suppressed: bool = false,
    time_since_last_blink: f32 = 0.0,
    next_blink_time: f32 = 2.5,
    blink_duration: f32 = 0.2,
    min_blink_interval: f32 = 1.0,
    max_blink_interval: f32 = 6.0,
    rng: std.Random.DefaultPrng = std.Random.DefaultPrng.init(0x5EED_B11C),

    pub fn update(self: *BlinkController, dt_raw: f32, suppress: bool) f32 {
        const dt = if (std.math.isFinite(dt_raw) and dt_raw > 0.0) dt_raw else 0.0;
        self.time_since_last_blink += dt;

        if (!self.is_blinking and self.time_since_last_blink >= self.next_blink_time) {
            self.is_blinking = true;
            self.blink_progress = 0.0;
            self.is_cycle_suppressed = suppress;
        }

        if (self.is_blinking) {
            self.blink_progress += dt / @max(self.blink_duration, 0.01);
            if (suppress) self.is_cycle_suppressed = true;

            const blink_val = if (self.is_cycle_suppressed)
                0.0
            else
                @sin(std.math.pi * core.avatar.clamp01(self.blink_progress));

            if (self.blink_progress >= 1.0) {
                self.is_blinking = false;
                self.is_cycle_suppressed = false;
                self.time_since_last_blink = 0.0;
                const u = self.rng.random().float(f32);
                self.next_blink_time = self.min_blink_interval + u * (self.max_blink_interval - self.min_blink_interval);
                return 0.0;
            }
            return core.avatar.clamp01(blink_val);
        }

        if (suppress) return 0.0;
        return 0.0;
    }
};

pub const IdleEyeSaccades = struct {
    next_saccade_after: f32 = -1.0,
    time_since_last_saccade: f32 = 0.0,
    fixation_target: gltf.Vec3 = .{ 0.0, 1.35, -1.0 },
    rng: std.Random.DefaultPrng = std.Random.DefaultPrng.init(0x5ACC_ADE5),

    fn refreshFixationTarget(self: *IdleEyeSaccades, look_at_target: gltf.Vec3) void {
        const rand = self.rng.random();
        const ox = (rand.float(f32) * 2.0 - 1.0) * 0.25;
        const oy = (rand.float(f32) * 2.0 - 1.0) * 0.25;
        self.fixation_target = .{
            look_at_target[0] + ox,
            look_at_target[1] + oy,
            look_at_target[2],
        };
    }

    pub fn update(self: *IdleEyeSaccades, look_at_target: gltf.Vec3, dt_raw: f32) gltf.Vec3 {
        const dt = if (std.math.isFinite(dt_raw) and dt_raw > 0.0) dt_raw else 0.0;
        if (self.time_since_last_saccade >= self.next_saccade_after) {
            self.refreshFixationTarget(look_at_target);
            self.time_since_last_saccade = 0.0;
            const rand = self.rng.random();
            self.next_saccade_after = randomSaccadeIntervalSec(rand.float(f32), rand.float(f32));
        }
        self.time_since_last_saccade += dt;
        return self.fixation_target;
    }

    pub fn instantUpdate(self: *IdleEyeSaccades, look_at_target: gltf.Vec3) gltf.Vec3 {
        self.fixation_target = look_at_target;
        return self.fixation_target;
    }
};

pub const BreathingSample = struct {
    breath: f32 = 0.5,
    chest_pitch_rad: f32 = 0.0,
    head_bob_y: f32 = 0.0,
};

pub const IdleBreathing = struct {
    phase: f32 = 0.0,

    pub fn update(self: *IdleBreathing, dt_raw: f32, activity: core.avatar.ActivityState) BreathingSample {
        const dt = if (std.math.isFinite(dt_raw) and dt_raw > 0.0) @min(dt_raw, 0.25) else 0.0;
        const freq_hz: f32 = switch (activity) {
            .idle => 0.26,
            .thinking, .working => 0.30,
            .talking => 0.38,
            .alert, .notice => 0.42,
        };
        self.phase = @mod(self.phase + dt * freq_hz * 2.0 * std.math.pi, 2.0 * std.math.pi);
        const s = @sin(self.phase);
        return .{
            .breath = core.avatar.clamp01(0.5 + 0.5 * s),
            .chest_pitch_rad = s * 0.025,
            .head_bob_y = s * 0.008,
        };
    }
};

pub const LookAtOutput = struct {
    yaw_deg: f32 = 0.0,
    pitch_deg: f32 = 0.0,
    eye_x: f32 = 0.0,
    eye_y: f32 = 0.0,
    look_up: f32 = 0.0,
    look_down: f32 = 0.0,
    look_left: f32 = 0.0,
    look_right: f32 = 0.0,
};

pub const LookAtController = struct {
    max_yaw_deg: f32 = 30.0,
    max_pitch_up_deg: f32 = 20.0,
    max_pitch_down_deg: f32 = 20.0,
    smooth_yaw_deg: f32 = 0.0,
    smooth_pitch_deg: f32 = 0.0,

    pub fn update(self: *LookAtController, eye_origin: gltf.Vec3, target_pos: gltf.Vec3, dt_raw: f32) LookAtOutput {
        const dt = if (std.math.isFinite(dt_raw) and dt_raw > 0.0) @min(dt_raw, 0.2) else 0.0;
        const delta = gltf.vec3Sub(target_pos, eye_origin);
        const dir = gltf.vec3Normalize(delta, .{ 0.0, 0.0, -1.0 });

        const raw_yaw_deg = std.math.atan2(dir[0], -dir[2]) * 180.0 / std.math.pi;
        const horiz = @sqrt(@max(1e-8, dir[0] * dir[0] + dir[2] * dir[2]));
        const raw_pitch_deg = std.math.atan2(dir[1], horiz) * 180.0 / std.math.pi;

        const yaw_limit = @max(1.0, self.max_yaw_deg);
        const up_limit = @max(1.0, self.max_pitch_up_deg);
        const down_limit = @max(1.0, self.max_pitch_down_deg);

        const clamped_yaw = core.avatar.clampRange(raw_yaw_deg, -yaw_limit, yaw_limit);
        const clamped_pitch = core.avatar.clampRange(raw_pitch_deg, -down_limit, up_limit);

        const alpha = if (dt > 0.0) 1.0 - @exp(-12.0 * dt) else 1.0;
        self.smooth_yaw_deg = expression.lerp(self.smooth_yaw_deg, clamped_yaw, alpha);
        self.smooth_pitch_deg = expression.lerp(self.smooth_pitch_deg, clamped_pitch, alpha);

        const eye_x = core.avatar.clampRange(self.smooth_yaw_deg / yaw_limit, -1.0, 1.0);
        const eye_y = if (self.smooth_pitch_deg >= 0.0)
            core.avatar.clampRange(self.smooth_pitch_deg / up_limit, 0.0, 1.0)
        else
            core.avatar.clampRange(self.smooth_pitch_deg / down_limit, -1.0, 0.0);

        return .{
            .yaw_deg = self.smooth_yaw_deg,
            .pitch_deg = self.smooth_pitch_deg,
            .eye_x = eye_x,
            .eye_y = eye_y,
            .look_up = @max(0.0, eye_y),
            .look_down = @max(0.0, -eye_y),
            .look_left = @max(0.0, -eye_x),
            .look_right = @max(0.0, eye_x),
        };
    }
};

pub const VrmLipSyncBridge = struct {
    is_active: bool = false,
    owns_visemes: bool = false,

    pub fn clearVisemes(gpa: std.mem.Allocator, manager: *expression.ExpressionManager) !void {
        const names = [_][]const u8{ "aa", "ee", "ih", "oh", "ou" };
        for (names) |name| {
            try manager.setValue(gpa, name, 0.0);
        }
    }

    pub fn update(
        self: *VrmLipSyncBridge,
        gpa: std.mem.Allocator,
        manager: *expression.ExpressionManager,
        vowels: core.avatar.VowelWeights,
        speech_active: bool,
    ) !void {
        if (!speech_active) {
            self.is_active = false;
            if (self.owns_visemes) {
                self.owns_visemes = false;
                try clearVisemes(gpa, manager);
            }
            return;
        }

        self.owns_visemes = true;
        const c = vowels.clamped();
        const pairs = .{
            .{ "aa", c.a },
            .{ "ee", c.e },
            .{ "ih", c.i },
            .{ "oh", c.o },
            .{ "ou", c.u },
        };
        var any_active = false;
        inline for (pairs) |pair| {
            if (pair[1] > 0.01) any_active = true;
            try manager.setValue(gpa, pair[0], pair[1]);
        }
        self.is_active = any_active;
    }
};

pub const ViewControlKey = enum {
    x,
    y,
    z,
    camera_distance,
    camera_fov,
};

pub const ViewControlState = struct {
    model_offset: gltf.Vec3 = .{ 0.0, 0.0, 0.0 },
    camera_distance: f32 = default_camera_distance,
    camera_fov: f32 = default_camera_fov,
    view_controls_enabled: bool = false,
    mode: ViewControlKey = .camera_distance,

    pub fn set(self: *ViewControlState, key: ViewControlKey, maybe_val: ?f32) void {
        switch (key) {
            .x => self.model_offset[0] = if (maybe_val) |v| core.avatar.clampRange(v, -10.0, 10.0) else 0.0,
            .y => self.model_offset[1] = if (maybe_val) |v| core.avatar.clampRange(v, -10.0, 10.0) else 0.0,
            .z => self.model_offset[2] = if (maybe_val) |v| core.avatar.clampRange(v, -10.0, 10.0) else 0.0,
            .camera_distance => self.camera_distance = if (maybe_val) |v| core.avatar.clampRange(v, 0.0, 10.0) else default_camera_distance,
            .camera_fov => self.camera_fov = if (maybe_val) |v| core.avatar.clampRange(v, 10.0, 120.0) else default_camera_fov,
        }
    }
};

pub const Ray = struct {
    origin: gltf.Vec3,
    dir: gltf.Vec3,
};

pub const ProjectedPoint = struct {
    x: f32,
    y: f32,
    ndc_z: f32,
    visible: bool,
};

pub const CameraController = struct {
    target: gltf.Vec3 = .{ 0.0, 1.2, 0.0 },
    distance: f32 = default_camera_distance,
    fov_deg: f32 = default_camera_fov,
    yaw: f32 = std.math.pi,
    pitch: f32 = 0.0,
    near: f32 = 0.05,
    far: f32 = 50.0,
    aspect: f32 = 0.75,

    pub fn eyePosition(self: *const CameraController) gltf.Vec3 {
        const d = @max(0.05, self.distance);
        const cp = @cos(self.pitch);
        const sp = @sin(self.pitch);
        const sy = @sin(self.yaw);
        const cy = @cos(self.yaw);
        return .{
            self.target[0] + d * cp * sy,
            self.target[1] + d * sp,
            self.target[2] + d * cp * cy,
        };
    }

    pub fn orbit(self: *CameraController, delta_yaw: f32, delta_pitch: f32) void {
        if (std.math.isFinite(delta_yaw)) self.yaw += delta_yaw;
        if (std.math.isFinite(delta_pitch)) {
            self.pitch = core.avatar.clampRange(self.pitch + delta_pitch, -1.4, 1.4);
        }
    }

    pub fn frameModel(self: *CameraController, bounds_min: gltf.Vec3, bounds_max: gltf.Vec3) void {
        const size = gltf.vec3Sub(bounds_max, bounds_min);
        var center = gltf.vec3Scale(gltf.vec3Add(bounds_min, bounds_max), 0.5);
        center[1] += size[1] / 5.0;
        const fov_clamped = core.avatar.clampRange(self.fov_deg, 10.0, 120.0);
        const half_rad = (fov_clamped * 0.5) * std.math.pi / 180.0;
        const tan_half = @max(1e-4, @tan(half_rad));
        const dist = if (size[1] > 1e-4) (size[1] / 3.0) / tan_half else default_camera_distance;
        self.target = center;
        self.distance = core.avatar.clampRange(dist, 0.25, 10.0);
        self.yaw = std.math.pi;
        self.pitch = 0.0;
    }

    pub fn basis(self: *const CameraController) struct { eye: gltf.Vec3, right: gltf.Vec3, up: gltf.Vec3, forward: gltf.Vec3 } {
        const eye = self.eyePosition();
        const forward = gltf.vec3Normalize(gltf.vec3Sub(self.target, eye), .{ 0.0, 0.0, 1.0 });
        var right = gltf.vec3Cross(forward, .{ 0.0, 1.0, 0.0 });
        if (gltf.vec3LenSq(right) < 1e-6) right = .{ 1.0, 0.0, 0.0 };
        right = gltf.vec3Normalize(right, .{ 1.0, 0.0, 0.0 });
        const up = gltf.vec3Normalize(gltf.vec3Cross(right, forward), .{ 0.0, 1.0, 0.0 });
        return .{ .eye = eye, .right = right, .up = up, .forward = forward };
    }

    pub fn viewMatrix(self: *const CameraController) gltf.Mat4 {
        const b = self.basis();
        return .{
            b.right[0],                    b.up[0],                    -b.forward[0],                  0.0,
            b.right[1],                    b.up[1],                    -b.forward[1],                  0.0,
            b.right[2],                    b.up[2],                    -b.forward[2],                  0.0,
            -gltf.vec3Dot(b.right, b.eye), -gltf.vec3Dot(b.up, b.eye), gltf.vec3Dot(b.forward, b.eye), 1.0,
        };
    }

    pub fn projectionMatrix(self: *const CameraController) gltf.Mat4 {
        const fov_clamped = core.avatar.clampRange(self.fov_deg, 10.0, 120.0);
        const asp = @max(0.1, if (std.math.isFinite(self.aspect)) self.aspect else 1.0);
        const n = @max(0.001, self.near);
        const f = @max(n + 0.1, self.far);
        const tan_half = @tan((fov_clamped * 0.5) * std.math.pi / 180.0);
        const fy = 1.0 / @max(1e-5, tan_half);
        const fx = fy / asp;
        const nf = 1.0 / (n - f);
        return .{
            fx,  0.0, 0.0,              0.0,
            0.0, fy,  0.0,              0.0,
            0.0, 0.0, (f + n) * nf,     -1.0,
            0.0, 0.0, 2.0 * f * n * nf, 0.0,
        };
    }

    pub fn projectPoint(self: *const CameraController, world_pos: gltf.Vec3, viewport_w: f32, viewport_h: f32) ProjectedPoint {
        const vp = gltf.mat4Mul(self.projectionMatrix(), self.viewMatrix());
        const x = vp[0] * world_pos[0] + vp[4] * world_pos[1] + vp[8] * world_pos[2] + vp[12];
        const y = vp[1] * world_pos[0] + vp[5] * world_pos[1] + vp[9] * world_pos[2] + vp[13];
        const z = vp[2] * world_pos[0] + vp[6] * world_pos[1] + vp[10] * world_pos[2] + vp[14];
        const w = vp[3] * world_pos[0] + vp[7] * world_pos[1] + vp[11] * world_pos[2] + vp[15];
        if (!std.math.isFinite(w) or w <= 1e-5) {
            return .{ .x = 0.0, .y = 0.0, .ndc_z = 2.0, .visible = false };
        }
        const inv_w = 1.0 / w;
        const ndc_x = x * inv_w;
        const ndc_y = y * inv_w;
        const ndc_z = z * inv_w;
        return .{
            .x = (ndc_x * 0.5 + 0.5) * viewport_w,
            .y = (0.5 - ndc_y * 0.5) * viewport_h,
            .ndc_z = ndc_z,
            .visible = ndc_z >= -1.0 and ndc_z <= 1.0,
        };
    }

    pub fn unprojectRay(self: *const CameraController, screen_x: f32, screen_y: f32, viewport_w: f32, viewport_h: f32) Ray {
        const w = @max(1.0, viewport_w);
        const h = @max(1.0, viewport_h);
        const ndc_x = (screen_x / w) * 2.0 - 1.0;
        const ndc_y = -((screen_y / h) * 2.0 - 1.0);
        const fov_clamped = core.avatar.clampRange(self.fov_deg, 10.0, 120.0);
        const asp = @max(0.1, if (std.math.isFinite(self.aspect)) self.aspect else 1.0);
        const tan_half = @tan((fov_clamped * 0.5) * std.math.pi / 180.0);
        const b = self.basis();
        const dir_raw = gltf.vec3Add(
            gltf.vec3Add(gltf.vec3Scale(b.right, ndc_x * asp * tan_half), gltf.vec3Scale(b.up, ndc_y * tan_half)),
            b.forward,
        );
        return .{
            .origin = b.eye,
            .dir = gltf.vec3Normalize(dir_raw, b.forward),
        };
    }
};

pub const TrackingMode = enum {
    camera,
    mouse,
    none,
};

pub const ScreenBounds = struct {
    left: f32 = 0.0,
    top: f32 = 0.0,
    width: f32 = 360.0,
    height: f32 = 480.0,
};

pub fn computeEyeFocusTarget(
    mode: TrackingMode,
    camera: *const CameraController,
    default_look_at: gltf.Vec3,
    bounds: ScreenBounds,
    pointer_xy: ?gltf.Vec2,
) gltf.Vec3 {
    switch (mode) {
        .camera => return camera.eyePosition(),
        .none => return default_look_at,
        .mouse => {
            const p = pointer_xy orelse return default_look_at;
            const ray = camera.unprojectRay(p[0] - bounds.left, p[1] - bounds.top, bounds.width, bounds.height);
            return gltf.vec3Add(ray.origin, gltf.vec3Scale(ray.dir, 8.0 * @max(0.05, camera.near)));
        },
    }
}

pub const HitSphere = struct {
    center: gltf.Vec3,
    radius: f32,
    zone: core.avatar.TouchHitZone,
};

pub fn isClickLikePointerGesture(start: gltf.Vec2, end: gltf.Vec2, max_distance: f32) bool {
    const dx = end[0] - start[0];
    const dy = end[1] - start[1];
    return dx * dx + dy * dy <= max_distance * max_distance;
}

pub fn raySphereIntersect(ray: Ray, center: gltf.Vec3, radius: f32) ?f32 {
    if (radius <= 0.0) return null;
    const oc = gltf.vec3Sub(ray.origin, center);
    const a = gltf.vec3Dot(ray.dir, ray.dir);
    if (a <= 1e-8) return null;
    const half_b = gltf.vec3Dot(oc, ray.dir);
    const c = gltf.vec3Dot(oc, oc) - radius * radius;
    const disc = half_b * half_b - a * c;
    if (disc < 0.0) return null;
    const sq = @sqrt(disc);
    const t0 = (-half_b - sq) / a;
    if (t0 >= 0.0) return t0;
    const t1 = (-half_b + sq) / a;
    if (t1 >= 0.0) return t1;
    return null;
}

pub fn hitTestSpheres(ray: Ray, spheres: []const HitSphere) core.avatar.TouchHitZone {
    var best_t: f32 = std.math.inf(f32);
    var best_zone: core.avatar.TouchHitZone = .none;
    for (spheres) |sph| {
        if (raySphereIntersect(ray, sph.center, sph.radius)) |t| {
            if (t < best_t) {
                best_t = t;
                best_zone = sph.zone;
            }
        }
    }
    return best_zone;
}

pub fn isTransparentAtPoint(
    rgba_pixels: []const u8,
    width: usize,
    height: usize,
    center_x: i32,
    center_y: i32,
    radius: i32,
    threshold: u8,
) bool {
    if (width == 0 or height == 0 or rgba_pixels.len < width * height * 4) return true;
    const r = @max(@as(i32, 0), radius);
    const r_sq: i64 = @as(i64, r) * @as(i64, r);
    const x0 = @max(@as(i32, 0), center_x - r);
    const y0 = @max(@as(i32, 0), center_y - r);
    const x1 = @min(@as(i32, @intCast(width - 1)), center_x + r);
    const y1 = @min(@as(i32, @intCast(height - 1)), center_y + r);

    var y = y0;
    while (y <= y1) : (y += 1) {
        const dy: i64 = y - center_y;
        const dy_sq = dy * dy;
        var x = x0;
        while (x <= x1) : (x += 1) {
            const dx: i64 = x - center_x;
            if (dx * dx + dy_sq > r_sq) continue;
            const idx = (@as(usize, @intCast(y)) * width + @as(usize, @intCast(x))) * 4;
            if (rgba_pixels[idx + 3] >= threshold) return false;
        }
    }
    return true;
}

test "camera projection and unprojection roundtrip ray through target center" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var cam: CameraController = .{};
            cam.fov_deg = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 20, 90)));
            cam.distance = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 50, 500))) / 100.0;
            cam.aspect = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 50, 200))) / 100.0;
            cam.orbit(
                @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 200))) / 100.0,
                @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -100, 100))) / 100.0,
            );

            const proj = cam.projectPoint(cam.target, 800.0, 600.0);
            try std.testing.expect(proj.visible);
            try std.testing.expectApproxEqAbs(@as(f32, 400.0), proj.x, 1e-2);
            try std.testing.expectApproxEqAbs(@as(f32, 300.0), proj.y, 1e-2);

            const ray = cam.unprojectRay(400.0, 300.0, 800.0, 600.0);
            const expected_dir = gltf.vec3Normalize(gltf.vec3Sub(cam.target, cam.eyePosition()), .{ 0.0, 0.0, 1.0 });
            try std.testing.expectApproxEqAbs(expected_dir[0], ray.dir[0], 1e-4);
            try std.testing.expectApproxEqAbs(expected_dir[1], ray.dir[1], 1e-4);
            try std.testing.expectApproxEqAbs(expected_dir[2], ray.dir[2], 1e-4);

            const hit = hitTestSpheres(ray, &.{.{ .center = cam.target, .radius = 0.25, .zone = .head }});
            try std.testing.expectEqual(core.avatar.TouchHitZone.head, hit);
        }
    }.property, .{});
}

test "auto blink saccade intervals and look-at yaw pitch stay strictly bounded" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const u_a = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 1000))) / 1000.0;
            const u_b = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 1000))) / 1000.0;
            const interval = randomSaccadeIntervalMs(u_a, u_b);
            try std.testing.expect(interval >= 800.0 and interval <= 4800.0);

            var blink: BlinkController = .{};
            const suppress = smith.value(bool);
            for (0..30) |_| {
                const w = blink.update(0.1, suppress);
                try std.testing.expect(w >= 0.0 and w <= 1.0);
                if (suppress) try std.testing.expectEqual(@as(f32, 0.0), w);
            }

            var look: LookAtController = .{};
            const tx = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 500))) / 100.0;
            const ty = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 500))) / 100.0;
            const tz = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 500))) / 100.0;
            const out = look.update(.{ 0.0, 1.4, 0.0 }, .{ tx, ty, tz }, 0.05);
            try std.testing.expect(out.eye_x >= -1.0 and out.eye_x <= 1.0);
            try std.testing.expect(out.eye_y >= -1.0 and out.eye_y <= 1.0);
            try std.testing.expect(@abs(out.yaw_deg) <= look.max_yaw_deg + 1e-4);
        }
    }.property, .{});
}
