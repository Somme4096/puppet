const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const Mode = enum {
    active,
    idle,
    paused,
};

pub const Config = struct {
    active_fps: u16 = 60,
    idle_fps: u16 = 20,
    idle_timeout_ms: u32 = 3000,
    pause_when_occluded: bool = true,
    pause_on_fullscreen: bool = true,
    paused_wait_ms: u32 = 250,

    pub fn sanitized(self: Config) Config {
        const act = @max(@as(u16, 1), @min(@as(u16, 240), self.active_fps));
        const idl = @max(@as(u16, 1), @min(act, self.idle_fps));
        const wait_ms = @max(@as(u32, 16), @min(@as(u32, 2000), self.paused_wait_ms));
        return .{
            .active_fps = act,
            .idle_fps = idl,
            .idle_timeout_ms = @max(@as(u32, 50), self.idle_timeout_ms),
            .pause_when_occluded = self.pause_when_occluded,
            .pause_on_fullscreen = self.pause_on_fullscreen,
            .paused_wait_ms = wait_ms,
        };
    }

    pub fn fromSettings(perf: core.settings.PerformanceSettings) Config {
        const timeout_sec = core.avatar.clampRange(perf.idle_timeout_sec, 0.2, 60.0);
        const timeout_ms: u32 = @intFromFloat(@round(timeout_sec * 1000.0));
        return (Config{
            .active_fps = perf.active_fps,
            .idle_fps = perf.idle_fps,
            .idle_timeout_ms = timeout_ms,
            .pause_when_occluded = perf.pause_when_occluded,
            .pause_on_fullscreen = perf.pause_on_fullscreen,
        }).sanitized();
    }
};

pub const FramePacer = struct {
    config: Config = .{},
    last_activity_ms: u64 = 0,
    last_frame_ms: u64 = 0,
    has_rendered: bool = false,
    minimized: bool = false,
    occluded: bool = false,
    fullscreen_app_active: bool = false,
    external_active: bool = false,

    pub fn init(config: Config, now_ms: u64) FramePacer {
        return .{
            .config = config.sanitized(),
            .last_activity_ms = now_ms,
            .last_frame_ms = now_ms,
        };
    }

    pub fn updateConfig(self: *FramePacer, config: Config) void {
        self.config = config.sanitized();
    }

    pub fn markActivity(self: *FramePacer, now_ms: u64) void {
        if (now_ms >= self.last_activity_ms) {
            self.last_activity_ms = now_ms;
        }
    }

    pub fn setWindowState(
        self: *FramePacer,
        minimized: bool,
        occluded: bool,
        fullscreen_app_active: bool,
    ) void {
        self.minimized = minimized;
        self.occluded = occluded;
        self.fullscreen_app_active = fullscreen_app_active;
    }

    pub fn setExternalActive(self: *FramePacer, active: bool, now_ms: u64) void {
        self.external_active = active;
        if (active) {
            self.markActivity(now_ms);
        }
    }

    pub fn mode(self: *const FramePacer, now_ms: u64) Mode {
        if (self.minimized) return .paused;
        if (self.occluded and self.config.pause_when_occluded) return .paused;
        if (self.fullscreen_app_active and self.config.pause_on_fullscreen) return .paused;
        if (self.external_active) return .active;
        if (now_ms >= self.last_activity_ms and (now_ms - self.last_activity_ms) < self.config.idle_timeout_ms) {
            return .active;
        }
        return .idle;
    }

    pub fn targetFps(self: *const FramePacer, now_ms: u64) u16 {
        return switch (self.mode(now_ms)) {
            .paused => 0,
            .active => self.config.active_fps,
            .idle => self.config.idle_fps,
        };
    }

    pub fn frameIntervalMs(self: *const FramePacer, now_ms: u64) u32 {
        const fps = self.targetFps(now_ms);
        if (fps == 0) return 0;
        return @max(@as(u32, 1), @as(u32, 1000) / @as(u32, fps));
    }

    pub fn nextSleepMs(self: *const FramePacer, now_ms: u64) u32 {
        const m = self.mode(now_ms);
        if (m == .paused) return self.config.paused_wait_ms;
        if (!self.has_rendered) return 0;
        const interval = self.frameIntervalMs(now_ms);
        const elapsed = if (now_ms >= self.last_frame_ms) now_ms - self.last_frame_ms else 0;
        if (elapsed >= interval) return 0;
        return @intCast(interval - elapsed);
    }

    pub fn shouldRender(self: *const FramePacer, now_ms: u64) bool {
        if (self.mode(now_ms) == .paused) return false;
        return self.nextSleepMs(now_ms) == 0;
    }

    pub fn recordFrame(self: *FramePacer, now_ms: u64) void {
        self.last_frame_ms = now_ms;
        self.has_rendered = true;
    }
};

pub const BoundingBox = struct {
    min_x: f32 = 0.0,
    min_y: f32 = 0.0,
    max_x: f32 = 0.0,
    max_y: f32 = 0.0,
    valid: bool = false,

    pub fn width(self: BoundingBox) f32 {
        if (!self.valid) return 0.0;
        return @max(0.0, self.max_x - self.min_x);
    }

    pub fn height(self: BoundingBox) f32 {
        if (!self.valid) return 0.0;
        return @max(0.0, self.max_y - self.min_y);
    }

    pub fn contains(self: BoundingBox, x: f32, y: f32) bool {
        if (!self.valid or !std.math.isFinite(x) or !std.math.isFinite(y)) return false;
        return x >= self.min_x and x <= self.max_x and y >= self.min_y and y <= self.max_y;
    }
};

pub const ViewportRect = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,
    w: f32 = 0.0,
    h: f32 = 0.0,
    valid: bool = false,
};

pub fn computeTightBounds(
    points: []const [2]f32,
    padding: f32,
    viewport_w: f32,
    viewport_h: f32,
) BoundingBox {
    if (points.len == 0 or !std.math.isFinite(viewport_w) or !std.math.isFinite(viewport_h)) {
        return .{};
    }
    if (viewport_w <= 0.0 or viewport_h <= 0.0) return .{};

    var min_x: f32 = std.math.inf(f32);
    var min_y: f32 = std.math.inf(f32);
    var max_x: f32 = -std.math.inf(f32);
    var max_y: f32 = -std.math.inf(f32);
    var any_finite = false;

    for (points) |pt| {
        if (!std.math.isFinite(pt[0]) or !std.math.isFinite(pt[1])) continue;
        any_finite = true;
        min_x = @min(min_x, pt[0]);
        min_y = @min(min_y, pt[1]);
        max_x = @max(max_x, pt[0]);
        max_y = @max(max_y, pt[1]);
    }
    if (!any_finite) return .{};

    const pad = if (std.math.isFinite(padding) and padding > 0.0) padding else 0.0;
    const c_min_x = core.avatar.clampRange(min_x - pad, 0.0, viewport_w);
    const c_min_y = core.avatar.clampRange(min_y - pad, 0.0, viewport_h);
    const c_max_x = core.avatar.clampRange(max_x + pad, c_min_x, viewport_w);
    const c_max_y = core.avatar.clampRange(max_y + pad, c_min_y, viewport_h);

    return .{
        .min_x = c_min_x,
        .min_y = c_min_y,
        .max_x = c_max_x,
        .max_y = c_max_y,
        .valid = true,
    };
}

pub fn computeTightViewport(
    points: []const [2]f32,
    padding: f32,
    viewport_w: f32,
    viewport_h: f32,
) ViewportRect {
    const b = computeTightBounds(points, padding, viewport_w, viewport_h);
    if (!b.valid) return .{};
    return .{
        .x = b.min_x,
        .y = b.min_y,
        .w = b.width(),
        .h = b.height(),
        .valid = true,
    };
}

pub const HitTestQuery = struct {
    click_through: bool = false,
    alpha_threshold: f32 = 0.15,
    pixel_alpha: ?f32 = null,
    bounds: ?BoundingBox = null,
    x: f32 = 0.0,
    y: f32 = 0.0,
};

pub fn shouldPassThrough(query: HitTestQuery) bool {
    if (query.click_through) return true;
    if (query.bounds) |b| {
        if (!b.contains(query.x, query.y)) return true;
    }
    if (query.pixel_alpha) |alpha| {
        const thresh = core.avatar.clamp01(query.alpha_threshold);
        const a = if (std.math.isFinite(alpha)) core.avatar.clampRange(alpha, 0.0, 1.0) else 0.0;
        if (a < thresh) return true;
    }
    return false;
}

test "frame pacer transitions active idle paused and bounds sleep times" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const act_fps = smith.valueRangeAtMost(u16, 15, 240);
            const idl_fps = smith.valueRangeAtMost(u16, 1, act_fps);
            const timeout_ms = smith.valueRangeAtMost(u32, 100, 10000);
            var pacer = FramePacer.init(.{
                .active_fps = act_fps,
                .idle_fps = idl_fps,
                .idle_timeout_ms = timeout_ms,
            }, 1000);

            try std.testing.expectEqual(Mode.active, pacer.mode(1000));
            try std.testing.expectEqual(act_fps, pacer.targetFps(1000));
            try std.testing.expect(pacer.shouldRender(1000));
            pacer.recordFrame(1000);

            const after_idle = 1000 + @as(u64, timeout_ms);
            try std.testing.expectEqual(Mode.idle, pacer.mode(after_idle));
            try std.testing.expectEqual(idl_fps, pacer.targetFps(after_idle));
            try std.testing.expect(pacer.nextSleepMs(after_idle) <= 1000);

            pacer.setWindowState(smith.value(bool), true, false);
            if (pacer.minimized or pacer.occluded) {
                try std.testing.expectEqual(Mode.paused, pacer.mode(after_idle));
                try std.testing.expectEqual(@as(u16, 0), pacer.targetFps(after_idle));
                try std.testing.expect(!pacer.shouldRender(after_idle));
            }
        }
    }.property, .{});
}
