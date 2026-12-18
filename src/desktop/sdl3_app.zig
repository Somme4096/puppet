const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const live2d = @import("../live2d/mod.zig");
const abi = @import("sdl3_abi.zig");
const frame_pacer = @import("frame_pacer.zig");

pub const AvatarPointerEvent = struct {
    kind: enum { down, move, up, cancel },
    x: f32 = 0.0,
    y: f32 = 0.0,
    at_ms: f64 = 0.0,
};

pub const MeshSlice = struct {
    vertices: []const abi.SDL_Vertex = &.{},
    indices: []const c_int = &.{},
};

pub const GpuProbeInfo = struct {
    supported: bool = false,
    shader_formats: u32 = 0,
    driver_buf: [64]u8 = @splat(0),
    driver_len: usize = 0,

    pub fn driverName(self: *const GpuProbeInfo) []const u8 {
        const len = @min(self.driver_len, self.driver_buf.len);
        return self.driver_buf[0..len];
    }
};

pub const RunnerConfig = struct {
    enable_gpu_probe: bool = false,
    auto_size_window: bool = true,
    start_hidden: bool = false,
    sdl_path: ?[]const u8 = null,
    io: ?std.Io = null,
    environ_map: ?*const std.process.Environ.Map = null,
    window_title: [:0]const u8 = "Puppet",
};

pub const HitTestState = struct {
    width: f32 = 450.0,
    height: f32 = 600.0,
    click_through: bool = false,
    alpha_threshold: f32 = 0.15,
    bounds: frame_pacer.BoundingBox = .{},
    head_cx: f32 = 180.0,
    head_cy: f32 = 156.0,
    head_r: f32 = 54.0,
    body_cx: f32 = 180.0,
    body_cy: f32 = 310.0,
    body_rx: f32 = 66.0,
    body_ry: f32 = 110.0,
    custom_mesh_only: bool = false,
    borderless: bool = true,
    resize_border_px: f32 = 8.0,

    pub fn sampleAlpha(self: *const HitTestState, x: f32, y: f32) f32 {
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return 0.0;
        if (self.custom_mesh_only) {
            return if (self.bounds.contains(x, y)) 1.0 else 0.0;
        }
        const hr = @max(1.0, self.head_r);
        const hdx = (x - self.head_cx) / hr;
        const hdy = (y - self.head_cy) / hr;
        const head_d2 = hdx * hdx + hdy * hdy;

        const brx = @max(1.0, self.body_rx);
        const bry = @max(1.0, self.body_ry);
        const bdx = (x - self.body_cx) / brx;
        const bdy = (y - self.body_cy) / bry;
        const body_d2 = bdx * bdx + bdy * bdy;

        const min_d2 = @min(head_d2, body_d2);
        if (min_d2 <= 0.85) return 1.0;
        if (min_d2 <= 1.05) return core.avatar.clamp01((1.05 - min_d2) / 0.20);
        return 0.0;
    }

    pub fn shouldPassThroughAt(self: *const HitTestState, x: i32, y: i32) bool {
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        return frame_pacer.shouldPassThrough(.{
            .click_through = self.click_through,
            .alpha_threshold = self.alpha_threshold,
            .pixel_alpha = self.sampleAlpha(fx, fy),
            .bounds = self.bounds,
            .x = fx,
            .y = fy,
        });
    }

    pub fn headBounds(self: *const HitTestState) frame_pacer.BoundingBox {
        if (self.custom_mesh_only) {
            if (!self.bounds.valid) return .{};
            const bw = self.bounds.width();
            const bh = self.bounds.height();
            if (bw <= 0.0 or bh <= 0.0) return .{};
            const inset_x = bw * 0.15;
            return .{
                .min_x = self.bounds.min_x + inset_x,
                .min_y = self.bounds.min_y,
                .max_x = self.bounds.max_x - inset_x,
                .max_y = self.bounds.min_y + bh * 0.40,
                .valid = true,
            };
        }
        const hr = @max(1.0, self.head_r * 1.15);
        return .{
            .min_x = @max(0.0, self.head_cx - hr),
            .min_y = @max(0.0, self.head_cy - hr),
            .max_x = @min(self.width, self.head_cx + hr),
            .max_y = @min(self.height, self.head_cy + hr),
            .valid = true,
        };
    }

    pub fn isPointInHead(self: *const HitTestState, x: f32, y: f32) bool {
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return false;
        if (self.custom_mesh_only) {
            return self.headBounds().contains(x, y);
        }
        const hr = @max(1.0, self.head_r * 1.15);
        const dx = (x - self.head_cx) / hr;
        const dy = (y - self.head_cy) / hr;
        return dx * dx + dy * dy <= 1.0;
    }

    pub fn classifyHitTest(self: *const HitTestState, x: i32, y: i32) abi.SDL_HitTestResult {
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        if (!std.math.isFinite(fx) or !std.math.isFinite(fy)) return .normal;
        if (self.borderless and !self.click_through and self.custom_mesh_only) {
            const b = @max(@as(f32, 2.0), self.resize_border_px);
            const left = fx >= 0.0 and fx < b;
            const right = fx <= self.width and fx > self.width - b;
            const top = fy >= 0.0 and fy < b;
            const bottom = fy <= self.height and fy > self.height - b;
            if (top and left) return .resize_topleft;
            if (top and right) return .resize_topright;
            if (bottom and left) return .resize_bottomleft;
            if (bottom and right) return .resize_bottomright;
            if (top) return .resize_top;
            if (bottom) return .resize_bottom;
            if (left) return .resize_left;
            if (right) return .resize_right;
        }
        if (self.shouldPassThroughAt(x, y)) {
            return .normal;
        }
        if (self.custom_mesh_only) {
            return .normal;
        }
        if (fy <= self.head_cy + self.head_r * 0.45 or
            (fx >= self.body_cx - self.body_rx * 0.65 and fx <= self.body_cx + self.body_rx * 0.65))
        {
            return .draggable;
        }
        return .normal;
    }
};

pub fn hitTestCallback(
    win: ?*abi.SDL_Window,
    area: *const abi.SDL_Point,
    data: ?*anyopaque,
) callconv(.c) abi.SDL_HitTestResult {
    _ = win;
    const ptr = data orelse return .normal;
    const state: *const HitTestState = @ptrCast(@alignCast(ptr));
    return state.classifyHitTest(area.x, area.y);
}

pub fn probeGpu(lib: *const abi.Library) GpuProbeInfo {
    var info: GpuProbeInfo = .{};
    const desired = abi.SDL_GPU_SHADERFORMAT_SPIRV |
        abi.SDL_GPU_SHADERFORMAT_MSL |
        abi.SDL_GPU_SHADERFORMAT_DXIL;
    if (lib.gpu.SDL_GPUSupportsShaderFormats) |supports_fn| {
        info.supported = supports_fn(desired, null);
        if (info.supported) {
            info.shader_formats = desired;
        }
    }
    if (info.supported) {
        if (lib.gpu.SDL_CreateGPUDevice) |create_fn| {
            if (create_fn(desired, false, null)) |dev| {
                defer if (lib.gpu.SDL_DestroyGPUDevice) |destroy_fn| destroy_fn(dev);
                if (lib.gpu.SDL_GetGPUDeviceDriver) |drv_fn| {
                    if (drv_fn(dev)) |c_name| {
                        const name = std.mem.span(c_name);
                        const copy_len = @min(name.len, info.driver_buf.len);
                        @memcpy(info.driver_buf[0..copy_len], name[0..copy_len]);
                        info.driver_len = copy_len;
                    }
                }
            }
        }
    }
    return info;
}

pub fn buildAvatarWindowFlags(win_cfg: core.settings.WindowSettings) abi.SDL_WindowFlags {
    return buildAvatarWindowFlagsForDriver(win_cfg, false);
}

pub fn buildAvatarWindowFlagsForDriver(win_cfg: core.settings.WindowSettings, is_wayland: bool) abi.SDL_WindowFlags {
    var flags: abi.SDL_WindowFlags = abi.SDL_WINDOW_TRANSPARENT |
        abi.SDL_WINDOW_HIGH_PIXEL_DENSITY |
        abi.SDL_WINDOW_RESIZABLE;
    if (win_cfg.borderless) flags |= abi.SDL_WINDOW_BORDERLESS;
    if (win_cfg.always_on_top) flags |= abi.SDL_WINDOW_ALWAYS_ON_TOP;
    if (win_cfg.click_through and !is_wayland) flags |= abi.SDL_WINDOW_NOT_FOCUSABLE;
    return flags;
}

const EmotionPalette = struct {
    body: abi.SDL_FColor,
    accent: abi.SDL_FColor,
    skin: abi.SDL_FColor,
    eye: abi.SDL_FColor,
    mouth: abi.SDL_FColor,
};

fn paletteForEmotion(emotion: core.avatar.Emotion, opacity: f32) EmotionPalette {
    const a = core.avatar.clampRange(opacity, 0.1, 1.0);
    const accent: abi.SDL_FColor = switch (emotion) {
        .neutral => .{ .r = 0.38, .g = 0.62, .b = 0.88, .a = a },
        .happy => .{ .r = 0.96, .g = 0.74, .b = 0.28, .a = a },
        .sad => .{ .r = 0.34, .g = 0.50, .b = 0.80, .a = a },
        .angry => .{ .r = 0.88, .g = 0.32, .b = 0.34, .a = a },
        .surprised => .{ .r = 0.42, .g = 0.86, .b = 0.84, .a = a },
        .think => .{ .r = 0.64, .g = 0.52, .b = 0.88, .a = a },
        .awkward => .{ .r = 0.82, .g = 0.60, .b = 0.48, .a = a },
        .question => .{ .r = 0.52, .g = 0.78, .b = 0.94, .a = a },
        .curious => .{ .r = 0.50, .g = 0.84, .b = 0.58, .a = a },
    };
    return .{
        .body = .{ .r = 0.18, .g = 0.22, .b = 0.30, .a = a },
        .accent = accent,
        .skin = .{ .r = 0.96, .g = 0.86, .b = 0.80, .a = a },
        .eye = .{ .r = 0.14, .g = 0.16, .b = 0.24, .a = a },
        .mouth = .{ .r = 0.82, .g = 0.38, .b = 0.42, .a = a },
    };
}

pub fn buildFallbackPuppetGeometry(
    gpa: std.mem.Allocator,
    pose: core.avatar.AvatarPoseOutput,
    emotion: core.avatar.Emotion,
    win_cfg: core.settings.WindowSettings,
    model_cfg: core.settings.ModelSettings,
    verts: *std.ArrayList(abi.SDL_Vertex),
    indices: *std.ArrayList(c_int),
    bounds_pts: *std.ArrayList([2]f32),
) !HitTestState {
    verts.clearRetainingCapacity();
    indices.clearRetainingCapacity();
    bounds_pts.clearRetainingCapacity();

    const w: f32 = @floatFromInt(@max(@as(u32, 160), win_cfg.width));
    const h: f32 = @floatFromInt(@max(@as(u32, 160), win_cfg.height));
    const scale = core.avatar.clampRange(model_cfg.scale, 0.25, 4.0);
    const base = @min(w, h) * 0.42 * scale;
    const cx = w * 0.5 + core.avatar.clampRange(model_cfg.offset_x, -2.0, 2.0) * w * 0.25;
    const cy = h * 0.54 + core.avatar.clampRange(model_cfg.offset_y, -2.0, 2.0) * h * 0.25;

    const head_dx = core.avatar.clampRange(pose.head_x, -30.0, 30.0) * 0.6;
    const head_dy = core.avatar.clampRange(pose.head_y, -30.0, 30.0) * 0.4;
    const body_dx = core.avatar.clampRange(pose.body_x, -30.0, 30.0) * 0.5;
    const breath_lift = core.avatar.clampRange(pose.breath, -1.0, 1.0) * base * 0.03;

    const pal = paletteForEmotion(emotion, win_cfg.opacity);

    const body_cx = cx + body_dx;
    const body_cy = cy + base * 0.52 - breath_lift;
    const body_rx = base * 0.44;
    const body_ry = base * 0.68;

    try appendOval(gpa, verts, indices, bounds_pts, body_cx, body_cy, body_rx, body_ry, 18, pal.body);
    try appendOval(gpa, verts, indices, bounds_pts, body_cx, body_cy - body_ry * 0.35, body_rx * 0.65, body_ry * 0.22, 12, pal.accent);

    const head_cx = cx + head_dx;
    const head_cy = cy - base * 0.42 + head_dy - breath_lift * 0.6;
    const head_r = base * 0.42;

    try appendOval(gpa, verts, indices, bounds_pts, head_cx, head_cy - head_r * 0.08, head_r * 1.12, head_r * 1.08, 22, pal.accent);
    try appendOval(gpa, verts, indices, bounds_pts, head_cx, head_cy, head_r, head_r * 0.96, 22, pal.skin);

    const eye_off_x = head_r * 0.38;
    const eye_off_y = -head_r * 0.05;
    const gaze_x = core.avatar.clampRange(pose.eye_x, -1.0, 1.0) * head_r * 0.12;
    const gaze_y = core.avatar.clampRange(pose.eye_y, -1.0, 1.0) * head_r * 0.09;
    const blink_l = @max(0.12, core.avatar.clamp01(pose.eye_blink_l));
    const blink_r = @max(0.12, core.avatar.clamp01(pose.eye_blink_r));

    const eye_rx = head_r * 0.16;
    const eye_ry_base = head_r * 0.18;
    try appendOval(
        gpa,
        verts,
        indices,
        bounds_pts,
        head_cx - eye_off_x + gaze_x,
        head_cy + eye_off_y + gaze_y,
        eye_rx,
        eye_ry_base * blink_l,
        12,
        pal.eye,
    );
    try appendOval(
        gpa,
        verts,
        indices,
        bounds_pts,
        head_cx + eye_off_x + gaze_x,
        head_cy + eye_off_y + gaze_y,
        eye_rx,
        eye_ry_base * blink_r,
        12,
        pal.eye,
    );

    const vowels = pose.vowels.clamped();
    const mouth_open = @max(core.avatar.clamp01(pose.mouth_open), vowels.maxWeight());
    const mouth_rx = head_r * (0.14 + 0.14 * @max(vowels.e, vowels.i) - 0.05 * vowels.u);
    const mouth_ry = head_r * (0.04 + 0.18 * mouth_open + 0.06 * vowels.o);
    try appendOval(
        gpa,
        verts,
        indices,
        bounds_pts,
        head_cx,
        head_cy + head_r * 0.42,
        @max(2.0, mouth_rx),
        @max(1.5, mouth_ry),
        12,
        pal.mouth,
    );

    const tight = frame_pacer.computeTightBounds(bounds_pts.items, 6.0, w, h);
    return .{
        .width = w,
        .height = h,
        .click_through = win_cfg.click_through,
        .alpha_threshold = win_cfg.alpha_threshold,
        .bounds = tight,
        .head_cx = head_cx,
        .head_cy = head_cy,
        .head_r = head_r * 1.12,
        .body_cx = body_cx,
        .body_cy = body_cy,
        .body_rx = body_rx,
        .body_ry = body_ry,
        .custom_mesh_only = false,
    };
}

fn appendOval(
    gpa: std.mem.Allocator,
    verts: *std.ArrayList(abi.SDL_Vertex),
    indices: *std.ArrayList(c_int),
    bounds_pts: *std.ArrayList([2]f32),
    cx: f32,
    cy: f32,
    rx: f32,
    ry: f32,
    segments: usize,
    color: abi.SDL_FColor,
) !void {
    const segs = @max(@as(usize, 6), segments);
    const center_idx: c_int = @intCast(verts.items.len);
    try verts.append(gpa, .{
        .position = .{ .x = cx, .y = cy },
        .color = color,
        .tex_coord = .{ .x = 0.5, .y = 0.5 },
    });
    try bounds_pts.append(gpa, .{ cx, cy });

    const two_pi: f32 = std.math.pi * 2.0;
    for (0..segs) |i| {
        const angle = (@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segs))) * two_pi;
        const px = cx + @cos(angle) * rx;
        const py = cy + @sin(angle) * ry;
        try verts.append(gpa, .{
            .position = .{ .x = px, .y = py },
            .color = color,
            .tex_coord = .{ .x = 0.5, .y = 0.5 },
        });
        try bounds_pts.append(gpa, .{ px, py });
    }

    for (0..segs) |i| {
        const next_i = (i + 1) % segs;
        try indices.append(gpa, center_idx);
        try indices.append(gpa, center_idx + 1 + @as(c_int, @intCast(i)));
        try indices.append(gpa, center_idx + 1 + @as(c_int, @intCast(next_i)));
    }
}

pub const Live2dStageTransform = struct {
    scale_px_per_unit: f32,
    anchor_x: f32,
    anchor_y: f32,
    model_px_width: f32,
    model_px_height: f32,
    fit_scale: f32,
    user_scale: f32,
    render_w: f32,
    render_h: f32,
};

pub fn computeLive2dStageTransform(
    canvas: live2d.cubism_dyn.CanvasInfo,
    render_w: f32,
    render_h: f32,
    model_cfg: core.settings.ModelSettings,
) Live2dStageTransform {
    const safe_rw = if (std.math.isFinite(render_w) and render_w > 1.0) render_w else 450.0;
    const safe_rh = if (std.math.isFinite(render_h) and render_h > 1.0) render_h else 600.0;
    const ppu = if (std.math.isFinite(canvas.pixels_per_unit) and canvas.pixels_per_unit > 0.0) canvas.pixels_per_unit else 1.0;
    const cw = if (std.math.isFinite(canvas.width) and canvas.width > 0.0) canvas.width else 1.0;
    const ch = if (std.math.isFinite(canvas.height) and canvas.height > 0.0) canvas.height else 1.4;
    const model_px_w = @max(1.0, cw * ppu);
    const model_px_h = @max(1.0, ch * ppu);
    const fit = live2d.spring.fitModel(safe_rw, safe_rh, model_px_w, model_px_h, 1.0);
    const user_scale = core.avatar.clampRange(model_cfg.scale, 0.01, 4.0);
    return .{
        .scale_px_per_unit = fit.scale * ppu * user_scale,
        .anchor_x = fit.x + core.avatar.clampRange(model_cfg.offset_x, -2.0, 2.0) * safe_rw * 0.5,
        .anchor_y = fit.y - core.avatar.clampRange(model_cfg.offset_y, -2.0, 2.0) * safe_rh * 0.5,
        .model_px_width = model_px_w,
        .model_px_height = model_px_h,
        .fit_scale = fit.scale,
        .user_scale = user_scale,
        .render_w = safe_rw,
        .render_h = safe_rh,
    };
}

pub fn computeDisplayScaledWindowSize(
    usable: abi.SDL_Rect,
    requested_w: u32,
    requested_h: u32,
    auto_size: bool,
) struct { w: u32, h: u32 } {
    const req_w = @max(@as(u32, 160), @min(@as(u32, 3840), requested_w));
    const req_h = @max(@as(u32, 160), @min(@as(u32, 2160), requested_h));
    if (usable.w <= 0 or usable.h <= 0) {
        return .{ .w = req_w, .h = req_h };
    }
    const max_w: u32 = @intCast(usable.w);
    const max_h: u32 = @intCast(usable.h);
    if (auto_size) {
        const uh_f: f32 = @floatFromInt(usable.h);
        const raw_h: u32 = @intFromFloat(@round(uh_f * 0.55));
        const h = @min(max_h, @max(@as(u32, 450), raw_h));
        const raw_w: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(h)) * 0.75));
        const w = @min(max_w, @max(@as(u32, 340), raw_w));
        return .{ .w = w, .h = h };
    }
    return .{
        .w = @min(max_w, req_w),
        .h = @min(max_h, req_h),
    };
}

pub fn preferredVideoDriverHint(
    os_tag: std.Target.Os.Tag,
    explicit_driver: ?[]const u8,
    display_env: ?[]const u8,
) ?[:0]const u8 {
    if (os_tag != .linux) return null;
    if (explicit_driver) |drv| {
        if (std.mem.trim(u8, drv, " \t\r\n").len > 0) return null;
    }
    if (display_env) |disp| {
        if (std.mem.trim(u8, disp, " \t\r\n").len > 0) return "x11,wayland";
    }
    return null;
}

fn getenvSlice(name: [:0]const u8) ?[]const u8 {
    if (comptime builtin.link_libc) {
        if (std.c.getenv(name.ptr)) |raw| {
            return std.mem.span(raw);
        }
    }
    return null;
}

pub fn isPointInsideWindow(x: f32, y: f32, win_w: f32, win_h: f32) bool {
    if (!std.math.isFinite(x) or !std.math.isFinite(y)) return false;
    if (!std.math.isFinite(win_w) or !std.math.isFinite(win_h) or win_w <= 0.0 or win_h <= 0.0) return false;
    return x >= 0.0 and y >= 0.0 and x < win_w and y < win_h;
}

pub fn resolveCursorGazeState(
    is_wayland: bool,
    cursor_inside_window: bool,
    has_sample: bool,
    now_ms: u64,
    last_move_ms: u64,
    timeout_ms: u64,
) bool {
    if (!has_sample) return false;
    if (is_wayland and !cursor_inside_window) return false;
    return (now_ms -| last_move_ms) <= timeout_ms;
}

pub const CursorTracker = struct {
    is_wayland: bool = false,
    inside_window: bool = false,
    has_sample: bool = false,
    has_global_sample: bool = false,
    last_global_x: f32 = 0.0,
    last_global_y: f32 = 0.0,
    last_x: f32 = 0.0,
    last_y: f32 = 0.0,
    last_move_ms: u64 = 0,

    pub fn seedGlobal(self: *CursorTracker, gx: f32, gy: f32) void {
        if (!std.math.isFinite(gx) or !std.math.isFinite(gy)) return;
        self.last_global_x = gx;
        self.last_global_y = gy;
        self.has_global_sample = true;
    }

    pub fn onWindowEnter(self: *CursorTracker, local_x: f32, local_y: f32, now_ms: u64) void {
        if (!std.math.isFinite(local_x) or !std.math.isFinite(local_y)) return;
        self.inside_window = true;
        self.last_x = local_x;
        self.last_y = local_y;
        self.has_sample = true;
        self.last_move_ms = now_ms;
    }

    pub fn onLocalPointer(self: *CursorTracker, local_x: f32, local_y: f32, win_w: f32, win_h: f32, now_ms: u64) void {
        if (!std.math.isFinite(local_x) or !std.math.isFinite(local_y)) return;
        self.inside_window = if (self.is_wayland) true else isPointInsideWindow(local_x, local_y, win_w, win_h);
        self.last_x = local_x;
        self.last_y = local_y;
        self.has_sample = true;
        self.last_move_ms = now_ms;
    }

    pub fn onWindowLeave(self: *CursorTracker) void {
        self.inside_window = false;
    }

    pub fn poll(
        self: *CursorTracker,
        local_pos: ?[2]f32,
        global_pos: ?[2]f32,
        window_pos: ?[2]i32,
        now_ms: u64,
    ) bool {
        var moved = false;
        if (self.inside_window) {
            if (local_pos) |lp| {
                if (std.math.isFinite(lp[0]) and std.math.isFinite(lp[1])) {
                    if (!self.has_sample or @abs(lp[0] - self.last_x) > 0.5 or @abs(lp[1] - self.last_y) > 0.5) {
                        self.last_x = lp[0];
                        self.last_y = lp[1];
                        self.has_sample = true;
                        self.last_move_ms = now_ms;
                        moved = true;
                    }
                }
            }
        }
        if (!self.is_wayland) {
            if (global_pos) |gp| {
                if (std.math.isFinite(gp[0]) and std.math.isFinite(gp[1])) {
                    if (!self.has_global_sample) {
                        self.last_global_x = gp[0];
                        self.last_global_y = gp[1];
                        self.has_global_sample = true;
                    } else if (@abs(gp[0] - self.last_global_x) > 0.5 or @abs(gp[1] - self.last_global_y) > 0.5) {
                        self.last_global_x = gp[0];
                        self.last_global_y = gp[1];
                        if (!self.inside_window) {
                            if (window_pos) |wp| {
                                self.last_x = gp[0] - @as(f32, @floatFromInt(wp[0]));
                                self.last_y = gp[1] - @as(f32, @floatFromInt(wp[1]));
                                self.has_sample = true;
                                self.last_move_ms = now_ms;
                                moved = true;
                            }
                        } else {
                            self.has_sample = true;
                            self.last_move_ms = now_ms;
                            moved = true;
                        }
                    }
                }
            }
        }
        return moved;
    }

    pub fn resolveHoverPoint(
        self: *const CursorTracker,
        global_pos: ?[2]f32,
        window_pos: ?[2]i32,
        win_w: f32,
        win_h: f32,
        allow_global_passthrough: bool,
    ) ?[2]f32 {
        if (self.inside_window and self.has_sample and isPointInsideWindow(self.last_x, self.last_y, win_w, win_h)) {
            return .{ self.last_x, self.last_y };
        }
        if (allow_global_passthrough and !self.is_wayland) {
            if (global_pos) |gp| {
                if (window_pos) |wp| {
                    const lx = gp[0] - @as(f32, @floatFromInt(wp[0]));
                    const ly = gp[1] - @as(f32, @floatFromInt(wp[1]));
                    if (isPointInsideWindow(lx, ly, win_w, win_h)) {
                        return .{ lx, ly };
                    }
                }
            }
        }
        return null;
    }

    pub fn resolveGaze(
        self: *const CursorTracker,
        now_ms: u64,
        timeout_ms: u64,
        win_w: f32,
        win_h: f32,
        tf_opt: ?Live2dStageTransform,
        canvas: live2d.cubism_dyn.CanvasInfo,
    ) core.avatar.GazeTarget {
        const active = resolveCursorGazeState(
            self.is_wayland,
            self.inside_window,
            self.has_sample,
            now_ms,
            self.last_move_ms,
            timeout_ms,
        );
        if (!active) {
            return .{ .active = false };
        }
        return computeCursorGazeFromStage(
            self.last_x,
            self.last_y,
            win_w,
            win_h,
            tf_opt,
            canvas,
        );
    }
};

pub fn computeCursorGazeFromStage(
    cursor_x: f32,
    cursor_y: f32,
    win_w: f32,
    win_h: f32,
    tf_opt: ?Live2dStageTransform,
    canvas: live2d.cubism_dyn.CanvasInfo,
) core.avatar.GazeTarget {
    if (!std.math.isFinite(cursor_x) or !std.math.isFinite(cursor_y)) {
        return .{};
    }
    const safe_ww = @max(1.0, if (std.math.isFinite(win_w)) win_w else 450.0);
    const safe_wh = @max(1.0, if (std.math.isFinite(win_h)) win_h else 600.0);
    const tf = tf_opt orelse {
        return live2d.eye_tracking.focusTargetFromModelPoint(cursor_x, cursor_y, safe_ww, safe_wh);
    };

    const rx = cursor_x * (tf.render_w / safe_ww);
    const ry = cursor_y * (tf.render_h / safe_wh);
    const ch = if (std.math.isFinite(canvas.height) and canvas.height > 0.0) canvas.height else 1.4;
    const eye_x = tf.anchor_x;
    const eye_y = tf.anchor_y - (ch * 0.25) * tf.scale_px_per_unit;
    const span_x = @max(1.0, tf.render_w * 0.45);
    const span_y = @max(1.0, tf.render_h * 0.45);

    var tx = (rx - eye_x) / span_x;
    var ty = -(ry - eye_y) / span_y;
    const len = @sqrt(tx * tx + ty * ty);
    if (len > 1.0) {
        tx /= len;
        ty /= len;
    }
    return .{
        .x = core.avatar.clampRange(tx, -1.0, 1.0),
        .y = core.avatar.clampRange(ty, -1.0, 1.0),
        .active = true,
    };
}

pub const ScreenBox = struct {
    x: c_int,
    y: c_int,
    w: c_int,
    h: c_int,
};

const BoundsAccum = struct {
    min_x: f32 = std.math.inf(f32),
    min_y: f32 = std.math.inf(f32),
    max_x: f32 = -std.math.inf(f32),
    max_y: f32 = -std.math.inf(f32),
    valid: bool = false,

    fn include(self: *BoundsAccum, x: f32, y: f32) void {
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return;
        self.min_x = @min(self.min_x, x);
        self.min_y = @min(self.min_y, y);
        self.max_x = @max(self.max_x, x);
        self.max_y = @max(self.max_y, y);
        self.valid = true;
    }

    fn toBoundingBox(self: BoundsAccum, scale_x: f32, scale_y: f32, pad: f32, win_w: f32, win_h: f32) frame_pacer.BoundingBox {
        if (!self.valid or win_w <= 0.0 or win_h <= 0.0) return .{};
        const min_x = core.avatar.clampRange(self.min_x * scale_x - pad, 0.0, win_w);
        const min_y = core.avatar.clampRange(self.min_y * scale_y - pad, 0.0, win_h);
        const max_x = core.avatar.clampRange(self.max_x * scale_x + pad, min_x, win_w);
        const max_y = core.avatar.clampRange(self.max_y * scale_y + pad, min_y, win_h);
        return .{
            .min_x = min_x,
            .min_y = min_y,
            .max_x = max_x,
            .max_y = max_y,
            .valid = true,
        };
    }
};

fn canvasOriginShift(canvas: live2d.cubism_dyn.CanvasInfo) struct { x: f32, y: f32 } {
    const cw = if (std.math.isFinite(canvas.width) and canvas.width > 0.0) canvas.width else 1.0;
    const ch = if (std.math.isFinite(canvas.height) and canvas.height > 0.0) canvas.height else 1.4;
    const ox = if (std.math.isFinite(canvas.origin_x)) canvas.origin_x else cw * 0.5;
    const oy = if (std.math.isFinite(canvas.origin_y)) canvas.origin_y else ch * 0.5;
    return .{ .x = ox - cw * 0.5, .y = oy - ch * 0.5 };
}

pub fn computeDrawableScreenBox(
    drawable: live2d.DrawableMesh,
    tf: Live2dStageTransform,
    canvas: live2d.cubism_dyn.CanvasInfo,
    out_w: c_int,
    out_h: c_int,
) ?ScreenBox {
    if (out_w <= 0 or out_h <= 0) return null;
    const vert_count = @min(drawable.positions.len, drawable.uvs.len);
    if (vert_count == 0 or drawable.indices.len < 3) return null;

    const shift = canvasOriginShift(canvas);
    var min_x: f32 = std.math.inf(f32);
    var min_y: f32 = std.math.inf(f32);
    var max_x: f32 = -std.math.inf(f32);
    var max_y: f32 = -std.math.inf(f32);
    var any = false;

    for (0..vert_count) |i| {
        const p = drawable.positions[i];
        const px = if (std.math.isFinite(p.x)) p.x else 0.0;
        const py = if (std.math.isFinite(p.y)) p.y else 0.0;
        const sx = tf.anchor_x + (px + shift.x) * tf.scale_px_per_unit;
        const sy = tf.anchor_y - (py - shift.y) * tf.scale_px_per_unit;
        if (!std.math.isFinite(sx) or !std.math.isFinite(sy)) continue;
        min_x = @min(min_x, sx);
        min_y = @min(min_y, sy);
        max_x = @max(max_x, sx);
        max_y = @max(max_y, sy);
        any = true;
    }
    if (!any) return null;

    const out_wf: f32 = @floatFromInt(out_w);
    const out_hf: f32 = @floatFromInt(out_h);
    const x0_f = core.avatar.clampRange(@floor(min_x) - 2.0, 0.0, out_wf);
    const y0_f = core.avatar.clampRange(@floor(min_y) - 2.0, 0.0, out_hf);
    const x1_f = core.avatar.clampRange(@ceil(max_x) + 2.0, 0.0, out_wf);
    const y1_f = core.avatar.clampRange(@ceil(max_y) + 2.0, 0.0, out_hf);
    const x0: c_int = @intFromFloat(x0_f);
    const y0: c_int = @intFromFloat(y0_f);
    const x1: c_int = @intFromFloat(x1_f);
    const y1: c_int = @intFromFloat(y1_f);
    if (x1 <= x0 or y1 <= y0) return null;
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

pub fn computeMaskedTargetSize(req_w: c_int, req_h: c_int, out_w: c_int, out_h: c_int) struct { w: c_int, h: c_int } {
    if (req_w <= 0 or req_h <= 0 or out_w <= 0 or out_h <= 0) {
        return .{ .w = 0, .h = 0 };
    }
    const pad_w = @min(out_w, req_w + 64);
    const pad_h = @min(out_h, req_h + 64);
    const aligned_w = @min(out_w, ((pad_w + 63) & ~@as(c_int, 63)));
    const aligned_h = @min(out_h, ((pad_h + 63) & ~@as(c_int, 63)));
    return .{
        .w = @max(req_w, aligned_w),
        .h = @max(req_h, aligned_h),
    };
}

fn projectLive2dDrawableWithTransform(
    gpa: std.mem.Allocator,
    drawable: live2d.DrawableMesh,
    tf: Live2dStageTransform,
    origin_shift_x: f32,
    origin_shift_y: f32,
    opacity_scale: f32,
    offset_x: f32,
    offset_y: f32,
    verts: *std.ArrayList(abi.SDL_Vertex),
    indices: *std.ArrayList(c_int),
    bounds_pts: ?*std.ArrayList([2]f32),
    bounds_accum: ?*BoundsAccum,
) !void {
    verts.clearRetainingCapacity();
    indices.clearRetainingCapacity();

    const vert_count = @min(drawable.positions.len, drawable.uvs.len);
    if (vert_count == 0 or drawable.indices.len < 3) return;

    const op = core.avatar.clamp01(drawable.opacity) * core.avatar.clamp01(opacity_scale);
    const mr = core.avatar.clampRange(drawable.multiply_color[0], 0.0, 1.0);
    const mg = core.avatar.clampRange(drawable.multiply_color[1], 0.0, 1.0);
    const mb = core.avatar.clampRange(drawable.multiply_color[2], 0.0, 1.0);
    const color: abi.SDL_FColor = .{
        .r = mr * op,
        .g = mg * op,
        .b = mb * op,
        .a = op,
    };

    try verts.ensureTotalCapacity(gpa, vert_count);
    for (0..vert_count) |i| {
        const p = drawable.positions[i];
        const uv = drawable.uvs[i];
        const px = if (std.math.isFinite(p.x)) p.x else 0.0;
        const py = if (std.math.isFinite(p.y)) p.y else 0.0;
        const tu = if (std.math.isFinite(uv.x)) uv.x else 0.0;
        const tv = if (std.math.isFinite(uv.y)) 1.0 - uv.y else 1.0;

        const sx = tf.anchor_x + (px + origin_shift_x) * tf.scale_px_per_unit;
        const sy = tf.anchor_y - (py - origin_shift_y) * tf.scale_px_per_unit;
        verts.appendAssumeCapacity(.{
            .position = .{ .x = sx + offset_x, .y = sy + offset_y },
            .color = color,
            .tex_coord = .{ .x = tu, .y = tv },
        });
        if (bounds_pts) |bp| {
            try bp.append(gpa, .{ sx, sy });
        }
        if (bounds_accum) |acc| {
            acc.include(sx, sy);
        }
    }

    const tri_len = (drawable.indices.len / 3) * 3;
    try indices.ensureTotalCapacity(gpa, tri_len);
    var ti: usize = 0;
    while (ti + 2 < tri_len) : (ti += 3) {
        const idx0 = drawable.indices[ti];
        const idx1 = drawable.indices[ti + 1];
        const idx2 = drawable.indices[ti + 2];
        if (idx0 < vert_count and idx1 < vert_count and idx2 < vert_count) {
            indices.appendAssumeCapacity(@intCast(idx0));
            indices.appendAssumeCapacity(@intCast(idx1));
            indices.appendAssumeCapacity(@intCast(idx2));
        }
    }
}

pub fn projectLive2dDrawable(
    gpa: std.mem.Allocator,
    drawable: live2d.DrawableMesh,
    canvas: live2d.cubism_dyn.CanvasInfo,
    render_w: f32,
    render_h: f32,
    model_cfg: core.settings.ModelSettings,
    opacity_scale: f32,
    verts: *std.ArrayList(abi.SDL_Vertex),
    indices: *std.ArrayList(c_int),
    bounds_pts: ?*std.ArrayList([2]f32),
) !void {
    const tf = computeLive2dStageTransform(canvas, render_w, render_h, model_cfg);
    const shift = canvasOriginShift(canvas);
    try projectLive2dDrawableWithTransform(
        gpa,
        drawable,
        tf,
        shift.x,
        shift.y,
        opacity_scale,
        0.0,
        0.0,
        verts,
        indices,
        bounds_pts,
        null,
    );
}

pub const DesktopApp = struct {
    gpa: std.mem.Allocator,
    lib: abi.Library,
    settings: core.settings.AppSettings,
    pacer: frame_pacer.FramePacer,
    hit_state: HitTestState = .{},
    gpu_probe: GpuProbeInfo = .{},
    avatar_window: *abi.SDL_Window,
    avatar_renderer: *abi.SDL_Renderer,
    avatar_window_id: abi.SDL_WindowID,
    running: bool = true,
    preview_emotion: ?core.avatar.Emotion = null,
    verts: std.ArrayList(abi.SDL_Vertex) = .empty,
    indices: std.ArrayList(c_int) = .empty,
    bounds_pts: std.ArrayList([2]f32) = .empty,
    live2d_textures: std.ArrayList(?*abi.SDL_Texture) = .empty,
    uploaded_texture_generation: u64 = 0,
    mask_target: ?*abi.SDL_Texture = null,
    layer_target: ?*abi.SDL_Texture = null,
    target_w: c_int = 0,
    target_h: c_int = 0,
    blend_mask_normal: abi.SDL_BlendMode = abi.SDL_BLENDMODE_NONE,
    blend_mask_inverted: abi.SDL_BlendMode = abi.SDL_BLENDMODE_NONE,
    blend_mul_premultiplied: abi.SDL_BlendMode = abi.SDL_BLENDMODE_MUL,
    is_wayland: bool = false,
    cursor_tracker: CursorTracker = .{},
    last_stage_transform: ?Live2dStageTransform = null,
    last_canvas_info: live2d.cubism_dyn.CanvasInfo = .{},
    last_applied_win_w: u32 = 0,
    last_applied_win_h: u32 = 0,
    last_applied_pos_x: i32 = 0,
    last_applied_pos_y: i32 = 0,
    last_applied_click_through: bool = false,
    cursor_gaze: core.avatar.GazeTarget = .{},
    hovering_head: bool = false,
    pointer_events: std.ArrayList(AvatarPointerEvent) = .empty,
    avatar_pointer_down: bool = false,
    settings_changed: bool = false,
    force_render: bool = true,
    last_step_ms: u64 = 0,
    config: RunnerConfig,

    pub fn init(
        gpa: std.mem.Allocator,
        initial_settings: core.settings.AppSettings,
        config: RunnerConfig,
    ) !*DesktopApp {
        var settings = initial_settings;
        settings.sanitize();

        var lib = try abi.Library.openOptions(.{
            .custom_path = config.sdl_path,
            .gpa = gpa,
            .io = config.io,
            .environ_map = config.environ_map,
        });
        errdefer lib.close();

        const existing_hint: ?[]const u8 = if (lib.syms.SDL_GetHint(abi.SDL_HINT_VIDEO_DRIVER)) |h|
            std.mem.span(h)
        else
            getenvSlice(abi.SDL_HINT_VIDEO_DRIVER);
        const applied_driver_hint = if (preferredVideoDriverHint(builtin.os.tag, existing_hint, getenvSlice("DISPLAY"))) |hint|
            lib.syms.SDL_SetHint(abi.SDL_HINT_VIDEO_DRIVER, hint)
        else
            false;

        var sdl_inited = lib.syms.SDL_Init(abi.SDL_INIT_VIDEO | abi.SDL_INIT_EVENTS);
        if (!sdl_inited and applied_driver_hint) {
            _ = lib.syms.SDL_ResetHint(abi.SDL_HINT_VIDEO_DRIVER);
            sdl_inited = lib.syms.SDL_Init(abi.SDL_INIT_VIDEO | abi.SDL_INIT_EVENTS);
        }
        if (!sdl_inited) {
            return error.SdlInitFailed;
        }
        errdefer lib.syms.SDL_Quit();

        const driver_name = if (lib.syms.SDL_GetCurrentVideoDriver()) |drv| std.mem.span(drv) else "";
        const is_wayland = std.ascii.eqlIgnoreCase(driver_name, "wayland");

        var usable: abi.SDL_Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        const primary_display = lib.syms.SDL_GetPrimaryDisplay();
        if (primary_display != 0) {
            _ = lib.syms.SDL_GetDisplayUsableBounds(primary_display, &usable);
        }
        const sized = computeDisplayScaledWindowSize(
            usable,
            settings.window.width,
            settings.window.height,
            config.auto_size_window,
        );
        settings.window.width = sized.w;
        settings.window.height = sized.h;

        var win_flags = buildAvatarWindowFlagsForDriver(settings.window, is_wayland);
        if (config.start_hidden) win_flags |= abi.SDL_WINDOW_HIDDEN;
        const win = lib.syms.SDL_CreateWindow(
            config.window_title,
            @intCast(settings.window.width),
            @intCast(settings.window.height),
            win_flags,
        ) orelse return error.SdlCreateWindowFailed;
        errdefer lib.syms.SDL_DestroyWindow(win);

        _ = lib.syms.SDL_SetWindowPosition(win, settings.window.pos_x, settings.window.pos_y);
        _ = lib.syms.SDL_SetWindowOpacity(win, settings.window.opacity);

        const renderer = lib.syms.SDL_CreateRenderer(win, null) orelse return error.SdlCreateRendererFailed;
        errdefer lib.syms.SDL_DestroyRenderer(renderer);
        _ = lib.syms.SDL_SetRenderDrawBlendMode(renderer, abi.SDL_BLENDMODE_BLEND);

        const mask_normal = lib.syms.SDL_ComposeCustomBlendMode(
            .zero,
            .src_alpha,
            .add,
            .zero,
            .src_alpha,
            .add,
        );
        const mask_inverted = lib.syms.SDL_ComposeCustomBlendMode(
            .zero,
            .one_minus_src_alpha,
            .add,
            .zero,
            .one_minus_src_alpha,
            .add,
        );
        const mul_premul = lib.syms.SDL_ComposeCustomBlendMode(
            .dst_color,
            .one_minus_src_alpha,
            .add,
            .zero,
            .one,
            .add,
        );

        const app = try gpa.create(DesktopApp);
        errdefer gpa.destroy(app);

        const now_ms = lib.syms.SDL_GetTicks();
        app.* = .{
            .gpa = gpa,
            .lib = lib,
            .settings = settings,
            .pacer = frame_pacer.FramePacer.init(
                frame_pacer.Config.fromSettings(settings.performance),
                now_ms,
            ),
            .avatar_window = win,
            .avatar_renderer = renderer,
            .avatar_window_id = lib.syms.SDL_GetWindowID(win),
            .blend_mask_normal = if (mask_normal != abi.SDL_BLENDMODE_INVALID) mask_normal else abi.SDL_BLENDMODE_NONE,
            .blend_mask_inverted = if (mask_inverted != abi.SDL_BLENDMODE_INVALID) mask_inverted else abi.SDL_BLENDMODE_NONE,
            .blend_mul_premultiplied = if (mul_premul != abi.SDL_BLENDMODE_INVALID) mul_premul else abi.SDL_BLENDMODE_MUL,
            .is_wayland = is_wayland,
            .cursor_tracker = .{ .is_wayland = is_wayland },
            .last_applied_win_w = settings.window.width,
            .last_applied_win_h = settings.window.height,
            .last_applied_pos_x = settings.window.pos_x,
            .last_applied_pos_y = settings.window.pos_y,
            .last_step_ms = now_ms,
            .config = config,
        };

        if (!is_wayland) {
            var init_gx: f32 = 0.0;
            var init_gy: f32 = 0.0;
            _ = app.lib.syms.SDL_GetGlobalMouseState(&init_gx, &init_gy);
            app.cursor_tracker.seedGlobal(init_gx, init_gy);
        }
        _ = app.lib.syms.SDL_SetWindowHitTest(win, hitTestCallback, &app.hit_state);
        if (settings.window.click_through) {
            app.applyClickThroughShape(true);
        }
        if (config.enable_gpu_probe) {
            app.gpu_probe = probeGpu(&app.lib);
        }
        return app;
    }

    fn applyClickThroughShape(self: *DesktopApp, click_through: bool) void {
        if (click_through) {
            if (self.lib.syms.SDL_CreateSurface(1, 1, abi.SDL_PIXELFORMAT_RGBA32)) |surf| {
                defer self.lib.syms.SDL_DestroySurface(surf);
                _ = self.lib.syms.SDL_ClearSurface(surf, 0.0, 0.0, 0.0, 0.0);
                _ = self.lib.syms.SDL_SetWindowShape(self.avatar_window, surf);
            }
        } else {
            _ = self.lib.syms.SDL_SetWindowShape(self.avatar_window, null);
        }
        self.last_applied_click_through = click_through;
    }

    pub fn deinit(self: *DesktopApp) void {
        self.destroyOffscreenTargets();
        self.clearLive2dTextures();
        self.live2d_textures.deinit(self.gpa);
        self.pointer_events.deinit(self.gpa);
        self.verts.deinit(self.gpa);
        self.indices.deinit(self.gpa);
        self.bounds_pts.deinit(self.gpa);
        self.lib.syms.SDL_DestroyRenderer(self.avatar_renderer);
        self.lib.syms.SDL_DestroyWindow(self.avatar_window);
        self.lib.syms.SDL_Quit();
        self.lib.close();
        self.gpa.destroy(self);
    }

    fn clearLive2dTextures(self: *DesktopApp) void {
        for (self.live2d_textures.items) |tex_opt| {
            if (tex_opt) |tex| {
                self.lib.syms.SDL_DestroyTexture(tex);
            }
        }
        self.live2d_textures.clearRetainingCapacity();
        self.uploaded_texture_generation = 0;
    }

    fn destroyOffscreenTargets(self: *DesktopApp) void {
        if (self.mask_target) |t| {
            self.lib.syms.SDL_DestroyTexture(t);
            self.mask_target = null;
        }
        if (self.layer_target) |t| {
            self.lib.syms.SDL_DestroyTexture(t);
            self.layer_target = null;
        }
        self.target_w = 0;
        self.target_h = 0;
    }

    fn ensureOffscreenTargets(self: *DesktopApp, req_w: c_int, req_h: c_int, out_w: c_int, out_h: c_int) bool {
        if (req_w <= 0 or req_h <= 0 or out_w <= 0 or out_h <= 0) {
            self.destroyOffscreenTargets();
            return false;
        }
        const need_w = @min(req_w, out_w);
        const need_h = @min(req_h, out_h);
        if (self.mask_target != null and self.layer_target != null and
            self.target_w >= need_w and self.target_h >= need_h and
            self.target_w <= out_w and self.target_h <= out_h and
            self.target_w <= @max(need_w * 2, @as(c_int, 256)) and
            self.target_h <= @max(need_h * 2, @as(c_int, 256)))
        {
            return true;
        }
        const sz = computeMaskedTargetSize(need_w, need_h, out_w, out_h);
        if (sz.w <= 0 or sz.h <= 0) {
            self.destroyOffscreenTargets();
            return false;
        }
        self.destroyOffscreenTargets();

        const mask = self.lib.syms.SDL_CreateTexture(
            self.avatar_renderer,
            abi.SDL_PIXELFORMAT_RGBA32,
            .target,
            sz.w,
            sz.h,
        ) orelse return false;
        const layer = self.lib.syms.SDL_CreateTexture(
            self.avatar_renderer,
            abi.SDL_PIXELFORMAT_RGBA32,
            .target,
            sz.w,
            sz.h,
        ) orelse {
            self.lib.syms.SDL_DestroyTexture(mask);
            return false;
        };

        _ = self.lib.syms.SDL_SetTextureScaleMode(mask, .nearest);
        _ = self.lib.syms.SDL_SetTextureScaleMode(layer, .nearest);
        self.mask_target = mask;
        self.layer_target = layer;
        self.target_w = sz.w;
        self.target_h = sz.h;
        return true;
    }

    pub fn hasUploadedTextures(self: *const DesktopApp, generation: u64) bool {
        return generation != 0 and
            self.uploaded_texture_generation == generation and
            self.live2d_textures.items.len > 0;
    }

    pub fn uploadLive2dTexturesAndRelease(self: *DesktopApp, avatar: *live2d.Live2dAvatar) !void {
        if (avatar.textures.items.len == 0) return;
        if (self.uploaded_texture_generation == avatar.texture_generation and
            self.live2d_textures.items.len == avatar.textures.items.len)
        {
            return;
        }
        self.clearLive2dTextures();
        for (avatar.textures.items) |*img| {
            if (img.width == 0 or img.height == 0 or img.pixels.len < @as(usize, img.width) * @as(usize, img.height) * 4) {
                try self.live2d_textures.append(self.gpa, null);
                continue;
            }
            const tex = self.lib.syms.SDL_CreateTexture(
                self.avatar_renderer,
                abi.SDL_PIXELFORMAT_RGBA32,
                .static,
                @intCast(img.width),
                @intCast(img.height),
            );
            if (tex) |t| {
                _ = self.lib.syms.SDL_SetTextureScaleMode(t, .linear);
                _ = self.lib.syms.SDL_SetTextureBlendMode(t, abi.SDL_BLENDMODE_BLEND_PREMULTIPLIED);
                _ = self.lib.syms.SDL_UpdateTexture(t, null, img.pixels.ptr, @intCast(img.width * 4));
            }
            avatar.gpa.free(img.pixels);
            img.pixels = &.{};
            try self.live2d_textures.append(self.gpa, tex);
        }
        self.uploaded_texture_generation = avatar.texture_generation;
        live2d.backend.trimProcessHeap();
    }

    fn ensureLive2dTextures(self: *DesktopApp, scene: live2d.RenderScene) !void {
        if (self.uploaded_texture_generation == scene.texture_generation and
            self.live2d_textures.items.len == scene.textures.len)
        {
            return;
        }
        self.clearLive2dTextures();
        for (scene.textures) |img| {
            if (img.width == 0 or img.height == 0 or img.pixels.len < @as(usize, img.width) * @as(usize, img.height) * 4) {
                try self.live2d_textures.append(self.gpa, null);
                continue;
            }
            const tex = self.lib.syms.SDL_CreateTexture(
                self.avatar_renderer,
                abi.SDL_PIXELFORMAT_RGBA32,
                .static,
                @intCast(img.width),
                @intCast(img.height),
            );
            if (tex) |t| {
                _ = self.lib.syms.SDL_SetTextureScaleMode(t, .linear);
                _ = self.lib.syms.SDL_SetTextureBlendMode(t, abi.SDL_BLENDMODE_BLEND_PREMULTIPLIED);
                _ = self.lib.syms.SDL_UpdateTexture(t, null, img.pixels.ptr, @intCast(img.width * 4));
            }
            try self.live2d_textures.append(self.gpa, tex);
        }
        self.uploaded_texture_generation = scene.texture_generation;
    }

    pub fn requestImmediateRender(self: *DesktopApp) void {
        self.force_render = true;
    }

    pub fn step(
        self: *DesktopApp,
        pose: core.avatar.AvatarPoseOutput,
        emotion: core.avatar.Emotion,
        live2d_scene: ?live2d.RenderScene,
        mesh: ?MeshSlice,
    ) !bool {
        const start_ms = self.lib.syms.SDL_GetTicks();
        const sleep_ms = if (self.force_render) 0 else self.pacer.nextSleepMs(start_ms);

        var ev: abi.SDL_Event = undefined;
        if (sleep_ms > 0) {
            if (self.lib.syms.SDL_WaitEventTimeout(&ev, @intCast(@min(sleep_ms, 500)))) {
                self.handleSdlEvent(&ev);
            }
        }
        while (self.lib.syms.SDL_PollEvent(&ev)) {
            self.handleSdlEvent(&ev);
        }

        if (!self.running) return false;

        const live_flags = self.lib.syms.SDL_GetWindowFlags(self.avatar_window);
        self.pacer.setWindowState(
            (live_flags & abi.SDL_WINDOW_MINIMIZED) != 0,
            (live_flags & abi.SDL_WINDOW_OCCLUDED) != 0,
            self.pacer.fullscreen_app_active,
        );

        const now_ms = self.lib.syms.SDL_GetTicks();
        self.last_step_ms = now_ms;

        self.updateCursorGaze(now_ms);

        if (self.force_render or self.pacer.shouldRender(now_ms)) {
            self.force_render = false;
            const active_emotion = self.preview_emotion orelse emotion;
            try self.renderAvatarFrame(pose, active_emotion, live2d_scene, mesh);
            self.pacer.recordFrame(now_ms);
        }
        return self.running;
    }

    fn updateCursorGaze(self: *DesktopApp, now_ms: u64) void {
        var local_pos: ?[2]f32 = null;
        if (self.cursor_tracker.inside_window) {
            var mx: f32 = 0.0;
            var my: f32 = 0.0;
            _ = self.lib.syms.SDL_GetMouseState(&mx, &my);
            local_pos = .{ mx, my };
        }

        var global_pos: ?[2]f32 = null;
        var window_pos: ?[2]i32 = null;
        if (!self.is_wayland) {
            var gx: f32 = 0.0;
            var gy: f32 = 0.0;
            _ = self.lib.syms.SDL_GetGlobalMouseState(&gx, &gy);
            global_pos = .{ gx, gy };
            var wx: c_int = 0;
            var wy: c_int = 0;
            if (self.lib.syms.SDL_GetWindowPosition(self.avatar_window, &wx, &wy)) {
                window_pos = .{ @intCast(wx), @intCast(wy) };
            }
        }

        if (self.cursor_tracker.poll(local_pos, global_pos, window_pos, now_ms)) {
            self.pacer.markActivity(now_ms);
        }

        const w: f32 = @floatFromInt(@max(@as(u32, 1), self.settings.window.width));
        const h: f32 = @floatFromInt(@max(@as(u32, 1), self.settings.window.height));
        self.cursor_gaze = self.cursor_tracker.resolveGaze(
            now_ms,
            1000,
            w,
            h,
            self.last_stage_transform,
            self.last_canvas_info,
        );

        const prev_hovering = self.hovering_head;
        const allow_global = self.settings.window.click_through and !self.pacer.minimized and !self.pacer.occluded;
        const hover_pt = self.cursor_tracker.resolveHoverPoint(global_pos, window_pos, w, h, allow_global);
        self.hovering_head = if (hover_pt) |pt| self.hit_state.isPointInHead(pt[0], pt[1]) else false;
        if (self.hovering_head != prev_hovering) {
            self.pacer.markActivity(now_ms);
        }
    }

    fn handleSdlEvent(self: *DesktopApp, ev: *const abi.SDL_Event) void {
        const now_ms = self.lib.syms.SDL_GetTicks();
        const win_w: f32 = @floatFromInt(@max(@as(u32, 1), self.settings.window.width));
        const win_h: f32 = @floatFromInt(@max(@as(u32, 1), self.settings.window.height));
        switch (ev.type) {
            abi.SDL_EVENT_QUIT => {
                self.running = false;
            },
            abi.SDL_EVENT_WINDOW_CLOSE_REQUESTED => {
                self.running = false;
            },
            abi.SDL_EVENT_WINDOW_MINIMIZED => {
                if (ev.window.windowID == self.avatar_window_id) {
                    self.pacer.setWindowState(true, self.pacer.occluded, self.pacer.fullscreen_app_active);
                }
            },
            abi.SDL_EVENT_WINDOW_RESTORED, abi.SDL_EVENT_WINDOW_SHOWN, abi.SDL_EVENT_WINDOW_EXPOSED => {
                if (ev.window.windowID == self.avatar_window_id) {
                    self.pacer.setWindowState(false, false, self.pacer.fullscreen_app_active);
                    self.force_render = true;
                }
                self.pacer.markActivity(now_ms);
            },
            abi.SDL_EVENT_WINDOW_OCCLUDED => {
                if (ev.window.windowID == self.avatar_window_id) {
                    self.pacer.setWindowState(self.pacer.minimized, true, self.pacer.fullscreen_app_active);
                }
            },
            abi.SDL_EVENT_WINDOW_FOCUS_LOST => {
                if (ev.window.windowID == self.avatar_window_id and self.avatar_pointer_down) {
                    self.avatar_pointer_down = false;
                    self.pointer_events.append(self.gpa, .{ .kind = .cancel }) catch {};
                }
            },
            abi.SDL_EVENT_WINDOW_MOUSE_ENTER => {
                if (ev.window.windowID == self.avatar_window_id) {
                    var mx: f32 = 0.0;
                    var my: f32 = 0.0;
                    _ = self.lib.syms.SDL_GetMouseState(&mx, &my);
                    self.cursor_tracker.onWindowEnter(mx, my, now_ms);
                    self.pacer.markActivity(now_ms);
                }
            },
            abi.SDL_EVENT_WINDOW_MOUSE_LEAVE => {
                if (ev.window.windowID == self.avatar_window_id) {
                    self.cursor_tracker.onWindowLeave();
                    if (self.is_wayland or !self.settings.window.click_through) {
                        self.hovering_head = false;
                    }
                    if (self.is_wayland) {
                        self.cursor_gaze = .{ .active = false };
                    }
                    if (self.avatar_pointer_down) {
                        const captured = (self.lib.syms.SDL_GetWindowFlags(self.avatar_window) & abi.SDL_WINDOW_MOUSE_CAPTURE) != 0;
                        if (!captured) {
                            self.avatar_pointer_down = false;
                            self.pointer_events.append(self.gpa, .{ .kind = .cancel }) catch {};
                        }
                    }
                }
            },
            abi.SDL_EVENT_WINDOW_MOVED => {
                if (ev.window.windowID == self.avatar_window_id and !self.is_wayland) {
                    self.settings.window.pos_x = ev.window.data1;
                    self.settings.window.pos_y = ev.window.data2;
                    self.last_applied_pos_x = ev.window.data1;
                    self.last_applied_pos_y = ev.window.data2;
                }
                self.pacer.markActivity(now_ms);
            },
            abi.SDL_EVENT_WINDOW_RESIZED, abi.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED => {
                if (ev.window.windowID == self.avatar_window_id) {
                    var ww: c_int = 0;
                    var wh: c_int = 0;
                    if (self.lib.syms.SDL_GetWindowSize(self.avatar_window, &ww, &wh) and ww > 0 and wh > 0) {
                        self.settings.window.width = @max(@as(u32, 160), @as(u32, @intCast(ww)));
                        self.settings.window.height = @max(@as(u32, 160), @as(u32, @intCast(wh)));
                        self.last_applied_win_w = self.settings.window.width;
                        self.last_applied_win_h = self.settings.window.height;
                        self.hit_state.width = @floatFromInt(self.settings.window.width);
                        self.hit_state.height = @floatFromInt(self.settings.window.height);
                        self.force_render = true;
                    }
                }
                self.pacer.markActivity(now_ms);
            },
            abi.SDL_EVENT_MOUSE_MOTION => {
                self.pacer.markActivity(now_ms);
                if (ev.motion.windowID == self.avatar_window_id) {
                    self.cursor_tracker.onLocalPointer(ev.motion.x, ev.motion.y, win_w, win_h, now_ms);
                    if (self.avatar_pointer_down) {
                        self.pointer_events.append(self.gpa, .{
                            .kind = .move,
                            .x = ev.motion.x,
                            .y = ev.motion.y,
                            .at_ms = @floatFromInt(now_ms),
                        }) catch {};
                    }
                }
            },
            abi.SDL_EVENT_MOUSE_BUTTON_DOWN => {
                self.pacer.markActivity(now_ms);
                if (ev.button.windowID == self.avatar_window_id) {
                    self.cursor_tracker.onLocalPointer(ev.button.x, ev.button.y, win_w, win_h, now_ms);
                    if (ev.button.button == abi.SDL_BUTTON_LEFT) {
                        self.avatar_pointer_down = true;
                        self.pointer_events.append(self.gpa, .{
                            .kind = .down,
                            .x = ev.button.x,
                            .y = ev.button.y,
                            .at_ms = @floatFromInt(now_ms),
                        }) catch {};
                    }
                }
            },
            abi.SDL_EVENT_MOUSE_BUTTON_UP => {
                self.pacer.markActivity(now_ms);
                if (ev.button.windowID == self.avatar_window_id) {
                    self.cursor_tracker.onLocalPointer(ev.button.x, ev.button.y, win_w, win_h, now_ms);
                    if (ev.button.button == abi.SDL_BUTTON_LEFT) {
                        self.avatar_pointer_down = false;
                        self.pointer_events.append(self.gpa, .{
                            .kind = .up,
                            .x = ev.button.x,
                            .y = ev.button.y,
                            .at_ms = @floatFromInt(now_ms),
                        }) catch {};
                    }
                }
            },
            else => {},
        }
    }

    fn renderAvatarFrame(
        self: *DesktopApp,
        pose: core.avatar.AvatarPoseOutput,
        emotion: core.avatar.Emotion,
        live2d_scene: ?live2d.RenderScene,
        mesh: ?MeshSlice,
    ) !void {
        _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 0, 0, 0, 0);
        _ = self.lib.syms.SDL_RenderClear(self.avatar_renderer);

        var rendered_live2d = false;
        if (live2d_scene) |scene| {
            if (scene.using_cubism_core and scene.drawables.len > 0 and scene.textures.len > 0) {
                try self.renderLive2dScene(scene);
                rendered_live2d = true;
            }
        }

        if (!rendered_live2d) {
            if (mesh) |m| {
                if (m.vertices.len > 0) {
                    self.bounds_pts.clearRetainingCapacity();
                    for (m.vertices) |v| {
                        try self.bounds_pts.append(self.gpa, .{ v.position.x, v.position.y });
                    }
                    const w: f32 = @floatFromInt(self.settings.window.width);
                    const h: f32 = @floatFromInt(self.settings.window.height);
                    self.hit_state = .{
                        .width = w,
                        .height = h,
                        .click_through = self.settings.window.click_through,
                        .alpha_threshold = self.settings.window.alpha_threshold,
                        .bounds = frame_pacer.computeTightBounds(self.bounds_pts.items, 4.0, w, h),
                        .custom_mesh_only = true,
                        .borderless = self.settings.window.borderless,
                    };
                    const idx_ptr: ?[*]const c_int = if (m.indices.len > 0) m.indices.ptr else null;
                    _ = self.lib.syms.SDL_RenderGeometry(
                        self.avatar_renderer,
                        null,
                        m.vertices.ptr,
                        @intCast(m.vertices.len),
                        idx_ptr,
                        @intCast(m.indices.len),
                    );
                }
            } else {
                self.hit_state = try buildFallbackPuppetGeometry(
                    self.gpa,
                    pose,
                    emotion,
                    self.settings.window,
                    self.settings.model,
                    &self.verts,
                    &self.indices,
                    &self.bounds_pts,
                );
                self.hit_state.borderless = self.settings.window.borderless;
                if (self.verts.items.len > 0) {
                    _ = self.lib.syms.SDL_RenderGeometry(
                        self.avatar_renderer,
                        null,
                        self.verts.items.ptr,
                        @intCast(self.verts.items.len),
                        self.indices.items.ptr,
                        @intCast(self.indices.items.len),
                    );
                }
            }
        }

        _ = self.lib.syms.SDL_RenderPresent(self.avatar_renderer);
    }

    fn clearTargetRegion(self: *DesktopApp, target: *abi.SDL_Texture, clip_rect: *const abi.SDL_Rect, clear_frect: *const abi.SDL_FRect) void {
        _ = self.lib.syms.SDL_SetRenderTarget(self.avatar_renderer, target);
        _ = self.lib.syms.SDL_SetRenderClipRect(self.avatar_renderer, clip_rect);
        _ = self.lib.syms.SDL_SetRenderDrawBlendMode(self.avatar_renderer, abi.SDL_BLENDMODE_NONE);
        _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 0, 0, 0, 0);
        _ = self.lib.syms.SDL_RenderFillRect(self.avatar_renderer, clear_frect);
        _ = self.lib.syms.SDL_SetRenderDrawBlendMode(self.avatar_renderer, abi.SDL_BLENDMODE_BLEND);
    }

    fn renderLive2dScene(self: *DesktopApp, scene: live2d.RenderScene) !void {
        try self.ensureLive2dTextures(scene);

        var out_w_i: c_int = @intCast(self.settings.window.width);
        var out_h_i: c_int = @intCast(self.settings.window.height);
        if (!self.lib.syms.SDL_GetRenderOutputSize(self.avatar_renderer, &out_w_i, &out_h_i) or out_w_i <= 0 or out_h_i <= 0) {
            out_w_i = @intCast(@max(@as(u32, 160), self.settings.window.width));
            out_h_i = @intCast(@max(@as(u32, 160), self.settings.window.height));
        }
        const render_w: f32 = @floatFromInt(out_w_i);
        const render_h: f32 = @floatFromInt(out_h_i);
        const win_w: f32 = @floatFromInt(@max(@as(u32, 160), self.settings.window.width));
        const win_h: f32 = @floatFromInt(@max(@as(u32, 160), self.settings.window.height));
        const tf = computeLive2dStageTransform(scene.canvas, render_w, render_h, self.settings.model);
        const shift = canvasOriginShift(scene.canvas);
        self.last_stage_transform = tf;
        self.last_canvas_info = scene.canvas;

        var max_mask_w: c_int = 0;
        var max_mask_h: c_int = 0;
        for (scene.drawables) |drawable| {
            if (drawable.masks.len == 0) continue;
            if (drawable.texture_index >= self.live2d_textures.items.len) continue;
            if (self.live2d_textures.items[drawable.texture_index] == null) continue;
            if (computeDrawableScreenBox(drawable, tf, scene.canvas, out_w_i, out_h_i)) |box| {
                max_mask_w = @max(max_mask_w, box.w);
                max_mask_h = @max(max_mask_h, box.h);
            }
        }

        const has_targets = self.ensureOffscreenTargets(max_mask_w, max_mask_h, out_w_i, out_h_i);
        var model_bounds: BoundsAccum = .{};

        for (scene.drawables) |drawable| {
            if (drawable.texture_index >= self.live2d_textures.items.len) continue;
            const tex = self.live2d_textures.items[drawable.texture_index] orelse continue;

            const dst_blend: abi.SDL_BlendMode = switch (drawable.blend_mode) {
                .normal => abi.SDL_BLENDMODE_BLEND_PREMULTIPLIED,
                .additive => abi.SDL_BLENDMODE_ADD_PREMULTIPLIED,
                .multiplicative => self.blend_mul_premultiplied,
            };

            if (drawable.masks.len > 0 and has_targets and self.mask_target != null and self.layer_target != null) {
                const box = computeDrawableScreenBox(drawable, tf, scene.canvas, out_w_i, out_h_i) orelse continue;
                const mask_target = self.mask_target.?;
                const layer_target = self.layer_target.?;
                const clip_rect: abi.SDL_Rect = .{ .x = 0, .y = 0, .w = box.w, .h = box.h };
                const sub_frect: abi.SDL_FRect = .{
                    .x = 0.0,
                    .y = 0.0,
                    .w = @floatFromInt(box.w),
                    .h = @floatFromInt(box.h),
                };
                const dst_frect: abi.SDL_FRect = .{
                    .x = @floatFromInt(box.x),
                    .y = @floatFromInt(box.y),
                    .w = sub_frect.w,
                    .h = sub_frect.h,
                };
                const off_x: f32 = -@as(f32, @floatFromInt(box.x));
                const off_y: f32 = -@as(f32, @floatFromInt(box.y));

                self.clearTargetRegion(mask_target, &clip_rect, &sub_frect);

                for (drawable.masks) |mask_raw| {
                    if (mask_raw < 0) continue;
                    const mask_idx: usize = @intCast(mask_raw);
                    if (mask_idx >= scene.all_drawables.len) continue;
                    var mask_d = scene.all_drawables[mask_idx];
                    if (mask_d.texture_index >= self.live2d_textures.items.len) continue;
                    const mtex = self.live2d_textures.items[mask_d.texture_index] orelse continue;
                    mask_d.opacity = 1.0;
                    mask_d.multiply_color = .{ 1.0, 1.0, 1.0, 1.0 };
                    _ = self.lib.syms.SDL_SetTextureBlendMode(mtex, abi.SDL_BLENDMODE_BLEND_PREMULTIPLIED);
                    try projectLive2dDrawableWithTransform(
                        self.gpa,
                        mask_d,
                        tf,
                        shift.x,
                        shift.y,
                        1.0,
                        off_x,
                        off_y,
                        &self.verts,
                        &self.indices,
                        null,
                        null,
                    );
                    if (self.verts.items.len > 0 and self.indices.items.len >= 3) {
                        _ = self.lib.syms.SDL_RenderGeometry(
                            self.avatar_renderer,
                            mtex,
                            self.verts.items.ptr,
                            @intCast(self.verts.items.len),
                            self.indices.items.ptr,
                            @intCast(self.indices.items.len),
                        );
                    }
                }

                self.clearTargetRegion(layer_target, &clip_rect, &sub_frect);
                _ = self.lib.syms.SDL_SetTextureBlendMode(tex, abi.SDL_BLENDMODE_BLEND_PREMULTIPLIED);
                try projectLive2dDrawableWithTransform(
                    self.gpa,
                    drawable,
                    tf,
                    shift.x,
                    shift.y,
                    1.0,
                    off_x,
                    off_y,
                    &self.verts,
                    &self.indices,
                    null,
                    &model_bounds,
                );
                if (self.verts.items.len > 0 and self.indices.items.len >= 3) {
                    _ = self.lib.syms.SDL_RenderGeometry(
                        self.avatar_renderer,
                        tex,
                        self.verts.items.ptr,
                        @intCast(self.verts.items.len),
                        self.indices.items.ptr,
                        @intCast(self.indices.items.len),
                    );
                }

                const mask_blend = if (drawable.is_inverted_mask) self.blend_mask_inverted else self.blend_mask_normal;
                _ = self.lib.syms.SDL_SetTextureBlendMode(mask_target, mask_blend);
                _ = self.lib.syms.SDL_RenderTexture(self.avatar_renderer, mask_target, &sub_frect, &sub_frect);
                _ = self.lib.syms.SDL_SetRenderClipRect(self.avatar_renderer, null);

                _ = self.lib.syms.SDL_SetRenderTarget(self.avatar_renderer, null);
                _ = self.lib.syms.SDL_SetTextureBlendMode(layer_target, dst_blend);
                _ = self.lib.syms.SDL_RenderTexture(self.avatar_renderer, layer_target, &sub_frect, &dst_frect);
            } else {
                _ = self.lib.syms.SDL_SetTextureBlendMode(tex, dst_blend);
                try projectLive2dDrawableWithTransform(
                    self.gpa,
                    drawable,
                    tf,
                    shift.x,
                    shift.y,
                    1.0,
                    0.0,
                    0.0,
                    &self.verts,
                    &self.indices,
                    null,
                    &model_bounds,
                );
                if (self.verts.items.len > 0 and self.indices.items.len >= 3) {
                    _ = self.lib.syms.SDL_RenderGeometry(
                        self.avatar_renderer,
                        tex,
                        self.verts.items.ptr,
                        @intCast(self.verts.items.len),
                        self.indices.items.ptr,
                        @intCast(self.indices.items.len),
                    );
                }
            }
        }

        const scale_to_win_x = win_w / render_w;
        const scale_to_win_y = win_h / render_h;
        self.hit_state = .{
            .width = win_w,
            .height = win_h,
            .click_through = self.settings.window.click_through,
            .alpha_threshold = self.settings.window.alpha_threshold,
            .bounds = model_bounds.toBoundingBox(scale_to_win_x, scale_to_win_y, 4.0, win_w, win_h),
            .custom_mesh_only = true,
            .borderless = self.settings.window.borderless,
        };
    }

    pub fn applySettingsSync(self: *DesktopApp) void {
        self.settings.sanitize();
        self.pacer.updateConfig(frame_pacer.Config.fromSettings(self.settings.performance));
        _ = self.lib.syms.SDL_SetWindowAlwaysOnTop(self.avatar_window, self.settings.window.always_on_top);
        _ = self.lib.syms.SDL_SetWindowBordered(self.avatar_window, !self.settings.window.borderless);
        _ = self.lib.syms.SDL_SetWindowOpacity(self.avatar_window, self.settings.window.opacity);
        if (self.settings.window.click_through != self.last_applied_click_through) {
            self.applyClickThroughShape(self.settings.window.click_through);
        }
        if (self.settings.window.pos_x != self.last_applied_pos_x or
            self.settings.window.pos_y != self.last_applied_pos_y)
        {
            _ = self.lib.syms.SDL_SetWindowPosition(
                self.avatar_window,
                self.settings.window.pos_x,
                self.settings.window.pos_y,
            );
            self.last_applied_pos_x = self.settings.window.pos_x;
            self.last_applied_pos_y = self.settings.window.pos_y;
        }
        if (self.settings.window.width != self.last_applied_win_w or
            self.settings.window.height != self.last_applied_win_h)
        {
            _ = self.lib.syms.SDL_SetWindowSize(
                self.avatar_window,
                @intCast(self.settings.window.width),
                @intCast(self.settings.window.height),
            );
            self.last_applied_win_w = self.settings.window.width;
            self.last_applied_win_h = self.settings.window.height;
        }
        self.force_render = true;
    }
};

test "fallback puppet geometry and hit test produce finite bounds and valid triangles" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var verts: std.ArrayList(abi.SDL_Vertex) = .empty;
            defer verts.deinit(gpa);
            var indices: std.ArrayList(c_int) = .empty;
            defer indices.deinit(gpa);
            var pts: std.ArrayList([2]f32) = .empty;
            defer pts.deinit(gpa);

            const pose: core.avatar.AvatarPoseOutput = .{
                .head_x = @floatFromInt(smith.valueRangeAtMost(i16, -30, 30)),
                .head_y = @floatFromInt(smith.valueRangeAtMost(i16, -30, 30)),
                .body_x = @floatFromInt(smith.valueRangeAtMost(i16, -20, 20)),
                .eye_blink_l = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0,
                .eye_blink_r = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0,
                .mouth_open = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0,
            };
            var win_cfg: core.settings.WindowSettings = .{};
            win_cfg.click_through = smith.value(bool);
            const emo = smith.value(core.avatar.Emotion);
            const hit = try buildFallbackPuppetGeometry(gpa, pose, emo, win_cfg, .{}, &verts, &indices, &pts);

            try std.testing.expect(verts.items.len > 0);
            try std.testing.expect(indices.items.len % 3 == 0);
            try std.testing.expect(hit.bounds.valid);
            if (win_cfg.click_through) {
                try std.testing.expectEqual(abi.SDL_HitTestResult.normal, hit.classifyHitTest(180, 156));
            }
        }
    }.property, .{});
}

test "projectLive2dDrawable flips Y and UVs and produces premultiplied finite vertex data" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const y_top = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, 10, 80))) / 100.0;
            const y_bot = -y_top;
            const op = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 10, 100))) / 100.0;
            const v_uv = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;

            const positions = [_]live2d.backend.Vec2{
                .{ .x = -0.1, .y = y_top },
                .{ .x = 0.1, .y = y_top },
                .{ .x = 0.0, .y = y_bot },
            };
            const uvs = [_]live2d.backend.Vec2{
                .{ .x = 0.25, .y = v_uv },
                .{ .x = 0.75, .y = v_uv },
                .{ .x = 0.50, .y = 0.0 },
            };
            const tri_idx = [_]u16{ 0, 1, 2 };
            const mesh: live2d.DrawableMesh = .{
                .drawable_index = 0,
                .texture_index = 0,
                .render_order = 1,
                .opacity = op,
                .multiply_color = .{ 0.8, 0.9, 1.0, 1.0 },
                .positions = &positions,
                .uvs = &uvs,
                .indices = &tri_idx,
            };

            var verts: std.ArrayList(abi.SDL_Vertex) = .empty;
            defer verts.deinit(gpa);
            var indices: std.ArrayList(c_int) = .empty;
            defer indices.deinit(gpa);
            var pts: std.ArrayList([2]f32) = .empty;
            defer pts.deinit(gpa);

            try projectLive2dDrawable(
                gpa,
                mesh,
                .{ .width = 1.0, .height = 1.4, .pixels_per_unit = 1000.0 },
                360.0,
                480.0,
                .{},
                0.9,
                &verts,
                &indices,
                &pts,
            );

            try std.testing.expectEqual(@as(usize, 3), verts.items.len);
            try std.testing.expectEqual(@as(usize, 3), indices.items.len);
            try std.testing.expectEqual(@as(usize, 3), pts.items.len);
            try std.testing.expect(verts.items[0].position.y < verts.items[2].position.y);
            try std.testing.expectApproxEqAbs(1.0 - v_uv, verts.items[0].tex_coord.y, 1e-5);
            try std.testing.expect(verts.items[0].color.r <= verts.items[0].color.a + 1e-5);
            try std.testing.expect(verts.items[0].color.g <= verts.items[0].color.a + 1e-5);
            try std.testing.expect(verts.items[0].color.b <= verts.items[0].color.a + 1e-5);
        }
    }.property, .{});
}

test "computeLive2dStageTransform and computeDisplayScaledWindowSize match AIRI scaling across displays" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const viewports = [_][2]f32{
                .{ 450.0, 600.0 },
                .{ 713.0, 950.0 },
                .{ 3840.0, 1260.0 },
                .{ 1920.0, 1080.0 },
            };
            const vp = viewports[smith.valueRangeAtMost(u8, 0, viewports.len - 1)];
            const canvas: live2d.cubism_dyn.CanvasInfo = .{
                .width = 1.0,
                .height = 4175.0 / 2976.0,
                .origin_x = 0.5,
                .origin_y = 2087.5 / 2976.0,
                .pixels_per_unit = 2976.0,
            };
            const tf = computeLive2dStageTransform(canvas, vp[0], vp[1], .{});
            const exp_fit_scale = @min(vp[0] / tf.model_px_width, vp[1] / tf.model_px_height) * 2.0;
            try std.testing.expectApproxEqAbs(exp_fit_scale * 2976.0, tf.scale_px_per_unit, 1e-2);
            try std.testing.expectApproxEqAbs(vp[0] * 0.5, tf.anchor_x, 1e-2);
            try std.testing.expectApproxEqAbs(vp[1], tf.anchor_y, 1e-2);

            const displays = [_][2]c_int{
                .{ 1280, 720 },
                .{ 1920, 1080 },
                .{ 3072, 1728 },
                .{ 3840, 1260 },
                .{ 3840, 2160 },
            };
            for (displays) |disp| {
                const sz = computeDisplayScaledWindowSize(.{ .x = 0, .y = 0, .w = disp[0], .h = disp[1] }, 450, 600, true);
                try std.testing.expect(sz.w >= 340 and sz.w <= @as(u32, @intCast(disp[0])));
                try std.testing.expect(sz.h >= 450 and sz.h <= @as(u32, @intCast(disp[1])));
                const clamped = computeDisplayScaledWindowSize(.{ .x = 0, .y = 0, .w = disp[0], .h = disp[1] }, 4000, 3000, false);
                try std.testing.expect(clamped.w <= @as(u32, @intCast(disp[0])));
                try std.testing.expect(clamped.h <= @as(u32, @intCast(disp[1])));
            }
        }
    }.property, .{});
}

test "resolveCursorGazeState and computeCursorGazeFromStage handle Wayland boundaries and eye origin" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const wayland_outside = resolveCursorGazeState(true, false, true, 2000, 1950, 1000);
            try std.testing.expect(!wayland_outside);
            const wayland_inside = resolveCursorGazeState(true, true, true, 2000, 1500, 1000);
            try std.testing.expect(wayland_inside);
            const expired = resolveCursorGazeState(smith.value(bool), true, true, 2501, 1500, 1000);
            try std.testing.expect(!expired);

            const canvas: live2d.cubism_dyn.CanvasInfo = .{
                .width = 1.0,
                .height = 1.4,
                .origin_x = 0.5,
                .origin_y = 0.7,
                .pixels_per_unit = 1000.0,
            };
            const tf = computeLive2dStageTransform(canvas, 900.0, 1200.0, .{});
            const center_gaze = computeCursorGazeFromStage(450.0, 300.0, 900.0, 1200.0, tf, canvas);
            try std.testing.expect(center_gaze.active);
            try std.testing.expectApproxEqAbs(@as(f32, 0.0), center_gaze.x, 1e-4);
            try std.testing.expect(center_gaze.y > 0.4);

            const cx = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 2000)));
            const cy = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 2000)));
            const any_gaze = computeCursorGazeFromStage(cx, cy, 900.0, 1200.0, tf, canvas);
            try std.testing.expect(any_gaze.x * any_gaze.x + any_gaze.y * any_gaze.y <= 1.001);
        }
    }.property, .{});
}

test "HitTestState classifies frameless resize edges and interior normal regions" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const ww: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 400, 1200));
            const wh: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 500, 1200));

            const hit: HitTestState = .{
                .width = ww,
                .height = wh,
                .click_through = false,
                .borderless = true,
                .bounds = .{ .min_x = 60.0, .min_y = 60.0, .max_x = ww - 60.0, .max_y = wh - 60.0, .valid = true },
                .custom_mesh_only = true,
            };

            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_topleft, hit.classifyHitTest(2, 2));
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_topright, hit.classifyHitTest(@intFromFloat(ww - 2.0), 2));
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_bottomleft, hit.classifyHitTest(2, @intFromFloat(wh - 2.0)));
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_bottomright, hit.classifyHitTest(@intFromFloat(ww - 2.0), @intFromFloat(wh - 2.0)));
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_left, hit.classifyHitTest(2, @intFromFloat(wh * 0.5)));
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_right, hit.classifyHitTest(@intFromFloat(ww - 2.0), @intFromFloat(wh * 0.5)));
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_top, hit.classifyHitTest(@intFromFloat(ww * 0.5), 2));
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_bottom, hit.classifyHitTest(@intFromFloat(ww * 0.5), @intFromFloat(wh - 2.0)));
            try std.testing.expectEqual(abi.SDL_HitTestResult.normal, hit.classifyHitTest(@intFromFloat(ww * 0.5), @intFromFloat(wh * 0.5)));
        }
    }.property, .{});
}

test "preferredVideoDriverHint and CursorTracker track outside window borders on GNOME XWayland without regressions" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            try std.testing.expectEqualStrings("x11,wayland", preferredVideoDriverHint(.linux, null, ":0").?);
            try std.testing.expectEqualStrings("x11,wayland", preferredVideoDriverHint(.linux, "  ", ":1").?);
            try std.testing.expect(preferredVideoDriverHint(.linux, "wayland", ":0") == null);
            try std.testing.expect(preferredVideoDriverHint(.linux, "x11", ":0") == null);
            try std.testing.expect(preferredVideoDriverHint(.linux, null, null) == null);
            try std.testing.expect(preferredVideoDriverHint(.linux, null, "") == null);
            try std.testing.expect(preferredVideoDriverHint(.macos, null, ":0") == null);
            try std.testing.expect(preferredVideoDriverHint(.windows, null, ":0") == null);

            const canvas: live2d.cubism_dyn.CanvasInfo = .{
                .width = 1.0,
                .height = 1.4,
                .origin_x = 0.5,
                .origin_y = 0.7,
                .pixels_per_unit = 1000.0,
            };
            const win_w: f32 = 450.0;
            const win_h: f32 = 600.0;
            const tf = computeLive2dStageTransform(canvas, win_w, win_h, .{});

            const wx: i32 = smith.valueRangeAtMost(i16, 0, 1200);
            const wy: i32 = smith.valueRangeAtMost(i16, 0, 900);

            var tracker: CursorTracker = .{ .is_wayland = false };
            tracker.seedGlobal(3072.0, 1728.0);
            try std.testing.expect(!tracker.poll(null, .{ 3072.0, 1728.0 }, .{ wx, wy }, 100));
            try std.testing.expect(!tracker.resolveGaze(100, 1000, win_w, win_h, tf, canvas).active);

            tracker.onWindowEnter(225.0, 200.0, 200);
            _ = tracker.poll(.{ 225.0, 200.0 }, .{ @as(f32, @floatFromInt(wx)) + 225.0, @as(f32, @floatFromInt(wy)) + 200.0 }, .{ wx, wy }, 200);
            try std.testing.expect(tracker.resolveGaze(200, 1000, win_w, win_h, tf, canvas).active);

            tracker.onWindowLeave();
            const exit_hold = tracker.resolveGaze(250, 1000, win_w, win_h, tf, canvas);
            try std.testing.expect(exit_hold.active);

            const out_dx: f32 = if (smith.value(bool))
                -@as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 20, 800)))
            else
                win_w + @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 20, 800)));
            const out_dy: f32 = @floatFromInt(smith.valueRangeAtMost(i16, -500, 1100));
            const out_gx = @as(f32, @floatFromInt(wx)) + out_dx;
            const out_gy = @as(f32, @floatFromInt(wy)) + out_dy;

            try std.testing.expect(tracker.poll(null, .{ out_gx, out_gy }, .{ wx, wy }, 400));
            const out_gaze = tracker.resolveGaze(400, 1000, win_w, win_h, tf, canvas);
            try std.testing.expect(out_gaze.active);
            if (out_dx < 0.0) {
                try std.testing.expect(out_gaze.x < 0.0);
            } else {
                try std.testing.expect(out_gaze.x > 0.0);
            }

            try std.testing.expect(!tracker.poll(null, .{ out_gx, out_gy }, .{ wx + 120, wy + 80 }, 1500));
            try std.testing.expect(!tracker.resolveGaze(1500, 1000, win_w, win_h, tf, canvas).active);

            var wl_tracker: CursorTracker = .{ .is_wayland = true };
            wl_tracker.onLocalPointer(100.0, 150.0, win_w, win_h, 500);
            try std.testing.expect(wl_tracker.resolveGaze(600, 1000, win_w, win_h, tf, canvas).active);
            wl_tracker.onWindowLeave();
            try std.testing.expect(!wl_tracker.resolveGaze(610, 1000, win_w, win_h, tf, canvas).active);
        }
    }.property, .{});
}

test "DesktopApp preserves cursor gaze across SDL_EVENT_WINDOW_MOUSE_LEAVE and syncs click-through shape" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const mx = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 10, 400)));
            const my = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 10, 550)));
            if (abi.Library.open()) |opened| {
                var lib = opened;
                defer lib.close();
                _ = lib.syms.SDL_SetHint(abi.SDL_HINT_VIDEO_DRIVER, "dummy");
                defer _ = lib.syms.SDL_ResetHint(abi.SDL_HINT_VIDEO_DRIVER);

                var cfg = core.settings.AppSettings.default();
                cfg.window.width = 450;
                cfg.window.height = 600;
                var app = try DesktopApp.init(std.testing.allocator, cfg, .{
                    .enable_gpu_probe = false,
                    .auto_size_window = false,
                });
                defer app.deinit();

                try std.testing.expect(!app.is_wayland);

                var motion_ev: abi.SDL_Event = std.mem.zeroes(abi.SDL_Event);
                motion_ev.motion = .{
                    .type = abi.SDL_EVENT_MOUSE_MOTION,
                    .reserved = 0,
                    .timestamp = 0,
                    .windowID = app.avatar_window_id,
                    .which = 0,
                    .state = 0,
                    .x = mx,
                    .y = my,
                    .xrel = 1.0,
                    .yrel = 1.0,
                };
                app.handleSdlEvent(&motion_ev);
                app.updateCursorGaze(app.lib.syms.SDL_GetTicks());
                try std.testing.expect(app.cursor_gaze.active);

                var leave_ev: abi.SDL_Event = std.mem.zeroes(abi.SDL_Event);
                leave_ev.window = .{
                    .type = abi.SDL_EVENT_WINDOW_MOUSE_LEAVE,
                    .reserved = 0,
                    .timestamp = 0,
                    .windowID = app.avatar_window_id,
                    .data1 = 0,
                    .data2 = 0,
                };
                app.handleSdlEvent(&leave_ev);
                try std.testing.expect(!app.cursor_tracker.inside_window);
                try std.testing.expect(app.cursor_gaze.active);
                try std.testing.expectEqual(@as(usize, 0), app.pointer_events.items.len);

                var down_ev: abi.SDL_Event = std.mem.zeroes(abi.SDL_Event);
                down_ev.button = .{
                    .type = abi.SDL_EVENT_MOUSE_BUTTON_DOWN,
                    .reserved = 0,
                    .timestamp = 0,
                    .windowID = app.avatar_window_id,
                    .which = 0,
                    .button = abi.SDL_BUTTON_LEFT,
                    .down = true,
                    .clicks = 1,
                    .padding = 0,
                    .x = mx,
                    .y = my,
                };
                app.handleSdlEvent(&down_ev);
                try std.testing.expect(app.avatar_pointer_down);
                app.handleSdlEvent(&leave_ev);
                try std.testing.expect(!app.avatar_pointer_down);
                try std.testing.expectEqual(@as(usize, 2), app.pointer_events.items.len);
                try std.testing.expectEqual(.cancel, app.pointer_events.items[1].kind);

                app.settings.window.click_through = true;
                app.applySettingsSync();
                try std.testing.expect(app.last_applied_click_through);
                app.settings.window.click_through = false;
                app.applySettingsSync();
                try std.testing.expect(!app.last_applied_click_through);

                _ = try app.step(.{}, .neutral, null, null);
            } else |err| switch (err) {
                error.MissingSymbol => return err,
                error.LibraryNotFound => {},
            }
        }
    }.property, .{ .trials = 4 });
}

test "tight offscreen mask box and target sizing stay clamped within output bounds" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const out_w: c_int = smith.valueRangeAtMost(c_int, 320, 2560);
            const out_h: c_int = smith.valueRangeAtMost(c_int, 320, 2160);
            const canvas: live2d.cubism_dyn.CanvasInfo = .{
                .width = 1.0,
                .height = 2.0,
                .origin_x = 0.5,
                .origin_y = 1.0,
                .pixels_per_unit = 3000.0,
            };
            const tf = computeLive2dStageTransform(canvas, @floatFromInt(out_w), @floatFromInt(out_h), .{});
            const cx = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -20, 20))) / 100.0;
            const cy = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, 10, 60))) / 100.0;
            const half_w = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 2, 15))) / 100.0;
            const half_h = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 2, 15))) / 100.0;

            const positions = [_]live2d.backend.Vec2{
                .{ .x = cx - half_w, .y = cy - half_h },
                .{ .x = cx + half_w, .y = cy - half_h },
                .{ .x = cx, .y = cy + half_h },
            };
            const uvs = [_]live2d.backend.Vec2{
                .{ .x = 0.0, .y = 0.0 },
                .{ .x = 1.0, .y = 0.0 },
                .{ .x = 0.5, .y = 1.0 },
            };
            const idx = [_]u16{ 0, 1, 2 };
            const mesh: live2d.DrawableMesh = .{
                .drawable_index = 0,
                .texture_index = 0,
                .render_order = 1,
                .opacity = 1.0,
                .positions = &positions,
                .uvs = &uvs,
                .indices = &idx,
            };

            const box = computeDrawableScreenBox(mesh, tf, canvas, out_w, out_h) orelse return;
            try std.testing.expect(box.x >= 0 and box.y >= 0);
            try std.testing.expect(box.w > 0 and box.h > 0);
            try std.testing.expect(box.x + box.w <= out_w);
            try std.testing.expect(box.y + box.h <= out_h);

            const target_sz = computeMaskedTargetSize(box.w, box.h, out_w, out_h);
            try std.testing.expect(target_sz.w >= box.w and target_sz.w <= out_w);
            try std.testing.expect(target_sz.h >= box.h and target_sz.h <= out_h);

            const zero_sz = computeMaskedTargetSize(0, 0, out_w, out_h);
            try std.testing.expectEqual(@as(c_int, 0), zero_sz.w);
            try std.testing.expectEqual(@as(c_int, 0), zero_sz.h);
        }
    }.property, .{});
}

test "HitTestState head region and CursorTracker resolveHoverPoint detect stationary head hover" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const win_w: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 400, 2048));
            const win_h: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 500, 2160));
            const bx0 = win_w * 0.15;
            const bx1 = win_w * 0.85;
            const by0 = win_h * 0.16;
            const by1 = win_h;

            const hit: HitTestState = .{
                .width = win_w,
                .height = win_h,
                .bounds = .{ .min_x = bx0, .min_y = by0, .max_x = bx1, .max_y = by1, .valid = true },
                .custom_mesh_only = true,
            };
            const head = hit.headBounds();
            try std.testing.expect(head.valid);
            const hcx = (head.min_x + head.max_x) * 0.5;
            const hcy = (head.min_y + head.max_y) * 0.5;
            try std.testing.expect(hit.isPointInHead(hcx, hcy));
            try std.testing.expect(!hit.isPointInHead(hcx, by0 + (by1 - by0) * 0.75));
            try std.testing.expect(!hit.isPointInHead(2.0, hcy));

            var tracker: CursorTracker = .{ .is_wayland = smith.value(bool) };
            tracker.onLocalPointer(hcx, hcy, win_w, win_h, 100);
            const pt_inside = tracker.resolveHoverPoint(null, null, win_w, win_h, false);
            try std.testing.expect(pt_inside != null);
            try std.testing.expect(hit.isPointInHead(pt_inside.?[0], pt_inside.?[1]));

            tracker.onWindowLeave();
            try std.testing.expect(tracker.resolveHoverPoint(.{ 100.0 + hcx, 50.0 + hcy }, .{ 100, 50 }, win_w, win_h, false) == null);

            if (!tracker.is_wayland) {
                const pt_pass = tracker.resolveHoverPoint(.{ 100.0 + hcx, 50.0 + hcy }, .{ 100, 50 }, win_w, win_h, true);
                try std.testing.expect(pt_pass != null);
                try std.testing.expect(hit.isPointInHead(pt_pass.?[0], pt_pass.?[1]));
            }
        }
    }.property, .{});
}
