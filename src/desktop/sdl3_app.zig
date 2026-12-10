const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const gui = @import("../gui/mod.zig");
const live2d = @import("../live2d/mod.zig");
const abi = @import("sdl3_abi.zig");
const frame_pacer = @import("frame_pacer.zig");
const controls_island = @import("controls_island.zig");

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

pub const BubbleOverlay = struct {
    text: []const u8 = "",
    visible: bool = false,
    opacity: f32 = 0.92,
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
    open_settings: bool = false,
    enable_gpu_probe: bool = true,
    auto_size_window: bool = true,
    sdl_path: ?[]const u8 = null,
    window_title: [:0]const u8 = "Puppet",
    settings_title: [:0]const u8 = "Puppet Settings",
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
    island_drag_rect: gui.barebone.Rect = .{ .x = 0.0, .y = 0.0, .w = 0.0, .h = 0.0 },
    island_main_rect: gui.barebone.Rect = .{ .x = 0.0, .y = 0.0, .w = 0.0, .h = 0.0 },
    island_drawer_rect: ?gui.barebone.Rect = null,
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

    pub fn classifyHitTest(self: *const HitTestState, x: i32, y: i32) abi.SDL_HitTestResult {
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        if (!std.math.isFinite(fx) or !std.math.isFinite(fy)) return .normal;
        if (self.island_drag_rect.w > 0.0 and self.island_drag_rect.h > 0.0 and self.island_drag_rect.contains(fx, fy)) {
            return .draggable;
        }
        if ((self.island_main_rect.w > 0.0 and self.island_main_rect.h > 0.0 and self.island_main_rect.contains(fx, fy)) or
            (self.island_drawer_rect != null and self.island_drawer_rect.?.w > 0.0 and self.island_drawer_rect.?.h > 0.0 and self.island_drawer_rect.?.contains(fx, fy)))
        {
            return .normal;
        }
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
    verts.clearRetainingCapacity();
    indices.clearRetainingCapacity();

    const tf = computeLive2dStageTransform(canvas, render_w, render_h, model_cfg);
    const cw = if (std.math.isFinite(canvas.width) and canvas.width > 0.0) canvas.width else 1.0;
    const ch = if (std.math.isFinite(canvas.height) and canvas.height > 0.0) canvas.height else 1.4;
    const ox = if (std.math.isFinite(canvas.origin_x)) canvas.origin_x else cw * 0.5;
    const oy = if (std.math.isFinite(canvas.origin_y)) canvas.origin_y else ch * 0.5;
    const origin_shift_x = ox - cw * 0.5;
    const origin_shift_y = oy - ch * 0.5;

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
        try verts.append(gpa, .{
            .position = .{ .x = sx, .y = sy },
            .color = color,
            .tex_coord = .{ .x = tu, .y = tv },
        });
        if (bounds_pts) |bp| {
            try bp.append(gpa, .{ sx, sy });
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
            try indices.append(gpa, @intCast(idx0));
            try indices.append(gpa, @intCast(idx1));
            try indices.append(gpa, @intCast(idx2));
        }
    }
}

pub fn renderDrawCmds(
    lib: *const abi.Library,
    renderer: *abi.SDL_Renderer,
    cmds: []const gui.barebone.DrawCmd,
) void {
    for (cmds) |cmd| {
        switch (cmd) {
            .fill_rect => |r| {
                _ = lib.syms.SDL_SetRenderDrawColor(renderer, r.color.r, r.color.g, r.color.b, r.color.a);
                const rect: abi.SDL_FRect = .{ .x = r.rect.x, .y = r.rect.y, .w = r.rect.w, .h = r.rect.h };
                _ = lib.syms.SDL_RenderFillRect(renderer, &rect);
            },
            .stroke_rect => |r| {
                _ = lib.syms.SDL_SetRenderDrawColor(renderer, r.color.r, r.color.g, r.color.b, r.color.a);
                const rect: abi.SDL_FRect = .{ .x = r.rect.x, .y = r.rect.y, .w = r.rect.w, .h = r.rect.h };
                _ = lib.syms.SDL_RenderRect(renderer, &rect);
            },
            .text => |t| {
                renderBitmapText(lib, renderer, t.x, t.y, t.scale, t.color, t.text);
            },
        }
    }
}

pub fn renderBitmapText(
    lib: *const abi.Library,
    renderer: *abi.SDL_Renderer,
    x: f32,
    y: f32,
    scale: f32,
    color: gui.barebone.Color,
    text: []const u8,
) void {
    const sc = if (std.math.isFinite(scale) and scale > 0.0) scale else 1.0;
    _ = lib.syms.SDL_SetRenderDrawColor(renderer, color.r, color.g, color.b, color.a);
    var cursor_x = x;
    const adv = @as(f32, @floatFromInt(gui.font5x7.glyph_advance)) * sc;
    for (text) |ch| {
        const g = gui.font5x7.glyphFor(ch);
        var col: u32 = 0;
        while (col < gui.font5x7.glyph_width) : (col += 1) {
            const col_bits = g[col];
            var row: u32 = 0;
            while (row < gui.font5x7.glyph_height) : (row += 1) {
                const shift: u3 = @intCast(row);
                if (((col_bits >> shift) & 1) != 0) {
                    const px_rect: abi.SDL_FRect = .{
                        .x = cursor_x + @as(f32, @floatFromInt(col)) * sc,
                        .y = y + @as(f32, @floatFromInt(row)) * sc,
                        .w = sc,
                        .h = sc,
                    };
                    _ = lib.syms.SDL_RenderFillRect(renderer, &px_rect);
                }
            }
        }
        cursor_x += adv;
    }
}

pub const DesktopApp = struct {
    gpa: std.mem.Allocator,
    lib: abi.Library,
    settings: core.settings.AppSettings,
    pacer: frame_pacer.FramePacer,
    gui_state: gui.barebone.GuiState,
    hit_state: HitTestState = .{},
    gpu_probe: GpuProbeInfo = .{},
    avatar_window: *abi.SDL_Window,
    avatar_renderer: *abi.SDL_Renderer,
    avatar_window_id: abi.SDL_WindowID,
    settings_window: ?*abi.SDL_Window = null,
    settings_renderer: ?*abi.SDL_Renderer = null,
    settings_window_id: abi.SDL_WindowID = 0,
    running: bool = true,
    save_requested: bool = false,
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
    cursor_inside_window: bool = false,
    has_cursor_sample: bool = false,
    last_cursor_x: f32 = 0.0,
    last_cursor_y: f32 = 0.0,
    last_cursor_move_ms: u64 = 0,
    last_stage_transform: ?Live2dStageTransform = null,
    last_canvas_info: live2d.cubism_dyn.CanvasInfo = .{},
    last_applied_win_w: u32 = 0,
    last_applied_win_h: u32 = 0,
    cursor_gaze: core.avatar.GazeTarget = .{},
    controls: controls_island.ControlsIslandState = .{},
    pointer_events: std.ArrayList(AvatarPointerEvent) = .empty,
    avatar_pointer_down: bool = false,
    settings_changed: bool = false,
    last_step_ms: u64 = 0,
    config: RunnerConfig,

    pub fn init(
        gpa: std.mem.Allocator,
        initial_settings: core.settings.AppSettings,
        config: RunnerConfig,
    ) !*DesktopApp {
        var settings = initial_settings;
        settings.sanitize();

        var lib = try abi.Library.openWithPath(config.sdl_path);
        errdefer lib.close();

        if (!lib.syms.SDL_Init(abi.SDL_INIT_VIDEO | abi.SDL_INIT_EVENTS)) {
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

        const win_flags = buildAvatarWindowFlagsForDriver(settings.window, is_wayland);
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
            .gui_state = gui.barebone.GuiState.init(gpa),
            .avatar_window = win,
            .avatar_renderer = renderer,
            .avatar_window_id = lib.syms.SDL_GetWindowID(win),
            .blend_mask_normal = if (mask_normal != abi.SDL_BLENDMODE_INVALID) mask_normal else abi.SDL_BLENDMODE_NONE,
            .blend_mask_inverted = if (mask_inverted != abi.SDL_BLENDMODE_INVALID) mask_inverted else abi.SDL_BLENDMODE_NONE,
            .blend_mul_premultiplied = if (mul_premul != abi.SDL_BLENDMODE_INVALID) mul_premul else abi.SDL_BLENDMODE_MUL,
            .is_wayland = is_wayland,
            .last_applied_win_w = settings.window.width,
            .last_applied_win_h = settings.window.height,
            .last_step_ms = now_ms,
            .config = config,
        };
        app.syncHitStateIsland();

        _ = app.lib.syms.SDL_SetWindowHitTest(win, hitTestCallback, &app.hit_state);
        if (config.enable_gpu_probe) {
            app.gpu_probe = probeGpu(&app.lib);
        }
        if (config.open_settings) {
            app.openSettingsWindow() catch {};
        }
        return app;
    }

    pub fn deinit(self: *DesktopApp) void {
        self.closeSettingsWindow();
        self.destroyOffscreenTargets();
        self.clearLive2dTextures();
        self.live2d_textures.deinit(self.gpa);
        self.pointer_events.deinit(self.gpa);
        self.verts.deinit(self.gpa);
        self.indices.deinit(self.gpa);
        self.bounds_pts.deinit(self.gpa);
        self.gui_state.deinit();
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

    fn ensureOffscreenTargets(self: *DesktopApp, w: c_int, h: c_int) bool {
        if (w <= 0 or h <= 0) return false;
        if (self.mask_target != null and self.layer_target != null and self.target_w == w and self.target_h == h) {
            return true;
        }
        self.destroyOffscreenTargets();

        const mask = self.lib.syms.SDL_CreateTexture(
            self.avatar_renderer,
            abi.SDL_PIXELFORMAT_RGBA32,
            .target,
            w,
            h,
        ) orelse return false;
        const layer = self.lib.syms.SDL_CreateTexture(
            self.avatar_renderer,
            abi.SDL_PIXELFORMAT_RGBA32,
            .target,
            w,
            h,
        ) orelse {
            self.lib.syms.SDL_DestroyTexture(mask);
            return false;
        };

        _ = self.lib.syms.SDL_SetTextureScaleMode(mask, .linear);
        _ = self.lib.syms.SDL_SetTextureScaleMode(layer, .linear);
        self.mask_target = mask;
        self.layer_target = layer;
        self.target_w = w;
        self.target_h = h;
        return true;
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

    pub fn openSettingsWindow(self: *DesktopApp) !void {
        if (self.settings_window != null) {
            _ = self.lib.syms.SDL_ShowWindow(self.settings_window.?);
            _ = self.lib.syms.SDL_RaiseWindow(self.settings_window.?);
            return;
        }
        const sw = self.lib.syms.SDL_CreateWindow(
            self.config.settings_title,
            480,
            560,
            abi.SDL_WINDOW_RESIZABLE | abi.SDL_WINDOW_HIGH_PIXEL_DENSITY,
        ) orelse return error.SdlCreateWindowFailed;
        errdefer self.lib.syms.SDL_DestroyWindow(sw);

        const sr = self.lib.syms.SDL_CreateRenderer(sw, null) orelse return error.SdlCreateRendererFailed;
        _ = self.lib.syms.SDL_SetRenderDrawBlendMode(sr, abi.SDL_BLENDMODE_BLEND);
        _ = self.lib.syms.SDL_StartTextInput(sw);

        self.settings_window = sw;
        self.settings_renderer = sr;
        self.settings_window_id = self.lib.syms.SDL_GetWindowID(sw);
        self.gui_state.setPanelSize(480.0, 560.0);
    }

    pub fn closeSettingsWindow(self: *DesktopApp) void {
        if (self.settings_window) |sw| {
            _ = self.lib.syms.SDL_StopTextInput(sw);
            if (self.settings_renderer) |sr| {
                self.lib.syms.SDL_DestroyRenderer(sr);
            }
            self.lib.syms.SDL_DestroyWindow(sw);
        }
        self.settings_window = null;
        self.settings_renderer = null;
        self.settings_window_id = 0;
    }

    pub fn toggleSettingsWindow(self: *DesktopApp) void {
        if (self.settings_window != null) {
            self.closeSettingsWindow();
        } else {
            self.openSettingsWindow() catch {};
        }
    }

    pub fn step(
        self: *DesktopApp,
        pose: core.avatar.AvatarPoseOutput,
        emotion: core.avatar.Emotion,
        live2d_scene: ?live2d.RenderScene,
        mesh: ?MeshSlice,
        bubble: BubbleOverlay,
    ) !bool {
        const start_ms = self.lib.syms.SDL_GetTicks();
        const sleep_ms = self.pacer.nextSleepMs(start_ms);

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

        const now_ms = self.lib.syms.SDL_GetTicks();
        const dt_ms = now_ms -| self.last_step_ms;
        self.last_step_ms = now_ms;
        const dt_s = core.avatar.clampRange(@as(f32, @floatFromInt(dt_ms)) / 1000.0, 0.0, 0.25);

        self.updateCursorGaze(now_ms);
        const cursor_over_avatar = self.cursor_inside_window and
            self.hit_state.bounds.contains(self.last_cursor_x, self.last_cursor_y);
        const prev_vis = self.controls.visibility;
        const prev_op = self.controls.avatar_opacity;
        const prev_exp = self.controls.expanded;
        self.controls.update(dt_s, now_ms, self.cursor_inside_window, cursor_over_avatar);
        if (@abs(self.controls.visibility - prev_vis) > 0.002 or
            @abs(self.controls.avatar_opacity - prev_op) > 0.002 or
            self.controls.expanded != prev_exp)
        {
            self.pacer.markActivity(now_ms);
        }
        self.syncHitStateIsland();

        if (self.pacer.shouldRender(now_ms)) {
            const active_emotion = self.preview_emotion orelse emotion;
            try self.renderAvatarFrame(pose, active_emotion, live2d_scene, mesh, bubble);
            try self.renderSettingsFrame();
            self.pacer.recordFrame(now_ms);
        } else if (self.settings_window != null) {
            try self.renderSettingsFrame();
        }
        return self.running;
    }

    fn syncHitStateIsland(self: *DesktopApp) void {
        const w: f32 = @floatFromInt(@max(@as(u32, 160), self.settings.window.width));
        const h: f32 = @floatFromInt(@max(@as(u32, 160), self.settings.window.height));
        self.controls.setWindowSize(w, h);
        self.hit_state.width = w;
        self.hit_state.height = h;
        self.hit_state.borderless = self.settings.window.borderless;
        self.hit_state.island_main_rect = self.controls.mainPillRect();
        self.hit_state.island_drawer_rect = self.controls.drawerRect();
        self.hit_state.island_drag_rect = self.controls.buttonRect(.drag) orelse .{ .x = 0.0, .y = 0.0, .w = 0.0, .h = 0.0 };
    }

    fn executeControlsAction(self: *DesktopApp, action: controls_island.Action) void {
        switch (action) {
            .none => {},
            .toggle_settings => self.toggleSettingsWindow(),
            .toggle_pin => {
                self.settings.window.always_on_top = !self.settings.window.always_on_top;
                self.applySettingsSync();
                self.settings_changed = true;
            },
            .toggle_fade_on_hover => {
                self.controls.fade_on_hover = !self.controls.fade_on_hover;
            },
            .reset_view => {
                self.settings.model.scale = 1.0;
                self.settings.model.offset_x = 0.0;
                self.settings.model.offset_y = 0.0;
                self.settings_changed = true;
            },
            .toggle_borderless => {
                self.settings.window.borderless = !self.settings.window.borderless;
                self.applySettingsSync();
                self.settings_changed = true;
            },
            .close_app => {
                self.running = false;
            },
        }
    }

    fn updateCursorGaze(self: *DesktopApp, now_ms: u64) void {
        if (!self.is_wayland) {
            var gx: f32 = 0.0;
            var gy: f32 = 0.0;
            _ = self.lib.syms.SDL_GetGlobalMouseState(&gx, &gy);
            var wx: c_int = 0;
            var wy: c_int = 0;
            if (self.lib.syms.SDL_GetWindowPosition(self.avatar_window, &wx, &wy)) {
                const rel_x = gx - @as(f32, @floatFromInt(wx));
                const rel_y = gy - @as(f32, @floatFromInt(wy));
                if (!self.has_cursor_sample or @abs(rel_x - self.last_cursor_x) > 0.5 or @abs(rel_y - self.last_cursor_y) > 0.5) {
                    self.last_cursor_x = rel_x;
                    self.last_cursor_y = rel_y;
                    self.has_cursor_sample = true;
                    self.last_cursor_move_ms = now_ms;
                    self.pacer.markActivity(now_ms);
                }
            }
        } else if (self.cursor_inside_window) {
            var mx: f32 = 0.0;
            var my: f32 = 0.0;
            _ = self.lib.syms.SDL_GetMouseState(&mx, &my);
            if (!self.has_cursor_sample or @abs(mx - self.last_cursor_x) > 0.5 or @abs(my - self.last_cursor_y) > 0.5) {
                self.last_cursor_x = mx;
                self.last_cursor_y = my;
                self.has_cursor_sample = true;
                self.last_cursor_move_ms = now_ms;
                self.pacer.markActivity(now_ms);
            }
        }

        const active = resolveCursorGazeState(
            self.is_wayland,
            self.cursor_inside_window,
            self.has_cursor_sample,
            now_ms,
            self.last_cursor_move_ms,
            1000,
        );
        if (!active) {
            self.cursor_gaze = .{ .active = false };
            return;
        }
        const w: f32 = @floatFromInt(@max(@as(u32, 1), self.settings.window.width));
        const h: f32 = @floatFromInt(@max(@as(u32, 1), self.settings.window.height));
        self.cursor_gaze = computeCursorGazeFromStage(
            self.last_cursor_x,
            self.last_cursor_y,
            w,
            h,
            self.last_stage_transform,
            self.last_canvas_info,
        );
    }

    fn handleSdlEvent(self: *DesktopApp, ev: *const abi.SDL_Event) void {
        const now_ms = self.lib.syms.SDL_GetTicks();
        switch (ev.type) {
            abi.SDL_EVENT_QUIT => {
                self.running = false;
            },
            abi.SDL_EVENT_WINDOW_CLOSE_REQUESTED => {
                if (self.settings_window != null and ev.window.windowID == self.settings_window_id) {
                    self.closeSettingsWindow();
                } else {
                    self.running = false;
                }
            },
            abi.SDL_EVENT_WINDOW_MINIMIZED => {
                if (ev.window.windowID == self.avatar_window_id) {
                    self.pacer.setWindowState(true, self.pacer.occluded, self.pacer.fullscreen_app_active);
                }
            },
            abi.SDL_EVENT_WINDOW_RESTORED, abi.SDL_EVENT_WINDOW_SHOWN, abi.SDL_EVENT_WINDOW_EXPOSED => {
                if (ev.window.windowID == self.avatar_window_id) {
                    self.pacer.setWindowState(false, false, self.pacer.fullscreen_app_active);
                }
                self.pacer.markActivity(now_ms);
            },
            abi.SDL_EVENT_WINDOW_OCCLUDED => {
                if (ev.window.windowID == self.avatar_window_id) {
                    self.pacer.setWindowState(self.pacer.minimized, true, self.pacer.fullscreen_app_active);
                }
            },
            abi.SDL_EVENT_WINDOW_MOUSE_ENTER => {
                if (ev.window.windowID == self.avatar_window_id) {
                    self.cursor_inside_window = true;
                    var mx: f32 = 0.0;
                    var my: f32 = 0.0;
                    _ = self.lib.syms.SDL_GetMouseState(&mx, &my);
                    self.last_cursor_x = mx;
                    self.last_cursor_y = my;
                    self.has_cursor_sample = true;
                    self.last_cursor_move_ms = now_ms;
                    self.pacer.markActivity(now_ms);
                }
            },
            abi.SDL_EVENT_WINDOW_MOUSE_LEAVE => {
                if (ev.window.windowID == self.avatar_window_id) {
                    self.cursor_inside_window = false;
                    self.cursor_gaze = .{ .active = false };
                    self.avatar_pointer_down = false;
                    self.controls.onMouseLeave(now_ms);
                    self.pointer_events.append(self.gpa, .{ .kind = .cancel }) catch {};
                    self.syncHitStateIsland();
                }
            },
            abi.SDL_EVENT_WINDOW_RESIZED, abi.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED => {
                if (self.settings_window != null and ev.window.windowID == self.settings_window_id) {
                    if (ev.type == abi.SDL_EVENT_WINDOW_RESIZED) {
                        self.gui_state.setPanelSize(@floatFromInt(ev.window.data1), @floatFromInt(ev.window.data2));
                    }
                } else if (ev.window.windowID == self.avatar_window_id) {
                    var ww: c_int = 0;
                    var wh: c_int = 0;
                    if (self.lib.syms.SDL_GetWindowSize(self.avatar_window, &ww, &wh) and ww > 0 and wh > 0) {
                        self.settings.window.width = @max(@as(u32, 160), @as(u32, @intCast(ww)));
                        self.settings.window.height = @max(@as(u32, 160), @as(u32, @intCast(wh)));
                        self.last_applied_win_w = self.settings.window.width;
                        self.last_applied_win_h = self.settings.window.height;
                        self.settings_changed = true;
                        self.syncHitStateIsland();
                    }
                }
                self.pacer.markActivity(now_ms);
            },
            abi.SDL_EVENT_KEY_DOWN => {
                self.pacer.markActivity(now_ms);
                if (self.settings_window != null and ev.key.windowID == self.settings_window_id) {
                    const mapped = mapSdlKey(ev.key.key);
                    if (mapped != .none) {
                        self.gui_state.handleEvent(&self.settings, .{ .key_down = mapped });
                    } else if (ev.key.key == abi.SDLK_S and self.gui_state.focused_field == .none) {
                        self.closeSettingsWindow();
                    } else if (ev.key.key == abi.SDLK_ESCAPE and self.gui_state.focused_field == .none) {
                        self.closeSettingsWindow();
                    }
                } else {
                    if (ev.key.key == abi.SDLK_S) {
                        self.toggleSettingsWindow();
                    } else if (ev.key.key == abi.SDLK_ESCAPE) {
                        self.running = false;
                    }
                }
            },
            abi.SDL_EVENT_TEXT_INPUT => {
                self.pacer.markActivity(now_ms);
                if (self.settings_window != null and ev.text.windowID == self.settings_window_id) {
                    if (ev.text.text) |c_str| {
                        self.gui_state.handleEvent(&self.settings, .{ .text_input = std.mem.span(c_str) });
                    }
                }
            },
            abi.SDL_EVENT_MOUSE_MOTION => {
                self.pacer.markActivity(now_ms);
                if (self.settings_window != null and ev.motion.windowID == self.settings_window_id) {
                    self.gui_state.handleEvent(&self.settings, .{
                        .mouse_move = .{ .x = ev.motion.x, .y = ev.motion.y },
                    });
                } else if (ev.motion.windowID == self.avatar_window_id) {
                    self.cursor_inside_window = true;
                    self.last_cursor_x = ev.motion.x;
                    self.last_cursor_y = ev.motion.y;
                    self.has_cursor_sample = true;
                    self.last_cursor_move_ms = now_ms;
                    self.controls.onMouseMove(ev.motion.x, ev.motion.y, now_ms);
                    if (self.avatar_pointer_down and
                        !self.controls.isPointInIsland(ev.motion.x, ev.motion.y) and
                        self.controls.pressed == null)
                    {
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
                if (self.settings_window != null and ev.button.windowID == self.settings_window_id) {
                    self.gui_state.handleEvent(&self.settings, .{
                        .mouse_down = .{ .x = ev.button.x, .y = ev.button.y, .button = ev.button.button },
                    });
                } else if (ev.button.windowID == self.avatar_window_id) {
                    self.cursor_inside_window = true;
                    self.last_cursor_x = ev.button.x;
                    self.last_cursor_y = ev.button.y;
                    self.has_cursor_sample = true;
                    self.last_cursor_move_ms = now_ms;
                    const consumed = self.controls.onMouseDown(ev.button.x, ev.button.y, ev.button.button, now_ms);
                    self.syncHitStateIsland();
                    if (!consumed and ev.button.button == abi.SDL_BUTTON_LEFT) {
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
                if (self.settings_window != null and ev.button.windowID == self.settings_window_id) {
                    self.gui_state.handleEvent(&self.settings, .{
                        .mouse_up = .{ .x = ev.button.x, .y = ev.button.y, .button = ev.button.button },
                    });
                } else if (ev.button.windowID == self.avatar_window_id) {
                    self.cursor_inside_window = true;
                    self.last_cursor_x = ev.button.x;
                    self.last_cursor_y = ev.button.y;
                    self.has_cursor_sample = true;
                    self.last_cursor_move_ms = now_ms;
                    const was_pressed_island = self.controls.pressed != null;
                    const inside_island = self.controls.isPointInIsland(ev.button.x, ev.button.y);
                    const action = self.controls.onMouseUp(ev.button.x, ev.button.y, ev.button.button, now_ms);
                    self.executeControlsAction(action);
                    self.syncHitStateIsland();
                    if (ev.button.button == abi.SDL_BUTTON_LEFT) {
                        self.avatar_pointer_down = false;
                        if (!was_pressed_island and !inside_island and action == .none) {
                            self.pointer_events.append(self.gpa, .{
                                .kind = .up,
                                .x = ev.button.x,
                                .y = ev.button.y,
                                .at_ms = @floatFromInt(now_ms),
                            }) catch {};
                        } else {
                            self.pointer_events.append(self.gpa, .{ .kind = .cancel }) catch {};
                        }
                    }
                }
            },
            abi.SDL_EVENT_MOUSE_WHEEL => {
                if (ev.wheel.windowID == self.avatar_window_id) {
                    self.pacer.markActivity(now_ms);
                    const wy = if (ev.wheel.direction == 1) -ev.wheel.y else ev.wheel.y;
                    const factor = 1.0 + core.avatar.clampRange(wy, -5.0, 5.0) * 0.1;
                    self.settings.model.scale = core.avatar.clampRange(self.settings.model.scale * factor, 0.25, 4.0);
                    self.settings_changed = true;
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
        bubble: BubbleOverlay,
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
            self.syncHitStateIsland();
        }

        if (self.settings.window.show_bubble and bubble.visible and bubble.text.len > 0) {
            self.renderPresenceBubble(bubble);
        }
        if (self.controls.visibility > 0.02) {
            self.renderControlsIsland();
        }
        _ = self.lib.syms.SDL_RenderPresent(self.avatar_renderer);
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
        self.last_stage_transform = computeLive2dStageTransform(scene.canvas, render_w, render_h, self.settings.model);
        self.last_canvas_info = scene.canvas;

        const has_targets = self.ensureOffscreenTargets(out_w_i, out_h_i);
        self.bounds_pts.clearRetainingCapacity();

        for (scene.drawables) |drawable| {
            if (drawable.texture_index >= self.live2d_textures.items.len) continue;
            const tex = self.live2d_textures.items[drawable.texture_index] orelse continue;

            const dst_blend: abi.SDL_BlendMode = switch (drawable.blend_mode) {
                .normal => abi.SDL_BLENDMODE_BLEND_PREMULTIPLIED,
                .additive => abi.SDL_BLENDMODE_ADD_PREMULTIPLIED,
                .multiplicative => self.blend_mul_premultiplied,
            };

            if (drawable.masks.len > 0 and has_targets and self.mask_target != null and self.layer_target != null) {
                const mask_target = self.mask_target.?;
                const layer_target = self.layer_target.?;

                _ = self.lib.syms.SDL_SetRenderTarget(self.avatar_renderer, mask_target);
                _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 0, 0, 0, 0);
                _ = self.lib.syms.SDL_RenderClear(self.avatar_renderer);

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
                    try projectLive2dDrawable(
                        self.gpa,
                        mask_d,
                        scene.canvas,
                        render_w,
                        render_h,
                        self.settings.model,
                        1.0,
                        &self.verts,
                        &self.indices,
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

                _ = self.lib.syms.SDL_SetRenderTarget(self.avatar_renderer, layer_target);
                _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 0, 0, 0, 0);
                _ = self.lib.syms.SDL_RenderClear(self.avatar_renderer);
                _ = self.lib.syms.SDL_SetTextureBlendMode(tex, abi.SDL_BLENDMODE_BLEND_PREMULTIPLIED);
                try projectLive2dDrawable(
                    self.gpa,
                    drawable,
                    scene.canvas,
                    render_w,
                    render_h,
                    self.settings.model,
                    self.controls.avatar_opacity,
                    &self.verts,
                    &self.indices,
                    &self.bounds_pts,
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
                _ = self.lib.syms.SDL_RenderTexture(self.avatar_renderer, mask_target, null, null);

                _ = self.lib.syms.SDL_SetRenderTarget(self.avatar_renderer, null);
                _ = self.lib.syms.SDL_SetTextureBlendMode(layer_target, dst_blend);
                _ = self.lib.syms.SDL_RenderTexture(self.avatar_renderer, layer_target, null, null);
            } else {
                _ = self.lib.syms.SDL_SetTextureBlendMode(tex, dst_blend);
                try projectLive2dDrawable(
                    self.gpa,
                    drawable,
                    scene.canvas,
                    render_w,
                    render_h,
                    self.settings.model,
                    self.controls.avatar_opacity,
                    &self.verts,
                    &self.indices,
                    &self.bounds_pts,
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
        for (self.bounds_pts.items) |*pt| {
            pt[0] *= scale_to_win_x;
            pt[1] *= scale_to_win_y;
        }
        self.hit_state = .{
            .width = win_w,
            .height = win_h,
            .click_through = if (self.is_wayland) false else self.settings.window.click_through,
            .alpha_threshold = self.settings.window.alpha_threshold,
            .bounds = frame_pacer.computeTightBounds(self.bounds_pts.items, 4.0, win_w, win_h),
            .custom_mesh_only = true,
            .borderless = self.settings.window.borderless,
        };
        self.syncHitStateIsland();
    }

    fn renderOutputScale(self: *DesktopApp) struct { rw: f32, rh: f32, sx: f32, sy: f32 } {
        const win_w: f32 = @floatFromInt(@max(@as(u32, 160), self.settings.window.width));
        const win_h: f32 = @floatFromInt(@max(@as(u32, 160), self.settings.window.height));
        var out_w_i: c_int = @intCast(self.settings.window.width);
        var out_h_i: c_int = @intCast(self.settings.window.height);
        if (!self.lib.syms.SDL_GetRenderOutputSize(self.avatar_renderer, &out_w_i, &out_h_i) or out_w_i <= 0 or out_h_i <= 0) {
            out_w_i = @intCast(@max(@as(u32, 160), self.settings.window.width));
            out_h_i = @intCast(@max(@as(u32, 160), self.settings.window.height));
        }
        const rw: f32 = @floatFromInt(out_w_i);
        const rh: f32 = @floatFromInt(out_h_i);
        return .{
            .rw = rw,
            .rh = rh,
            .sx = rw / win_w,
            .sy = rh / win_h,
        };
    }

    fn renderPresenceBubble(self: *DesktopApp, bubble: BubbleOverlay) void {
        const sc = self.renderOutputScale();
        const win_w: f32 = @floatFromInt(self.settings.window.width);
        const max_w = @max(80.0, win_w - 20.0);
        const text_w = gui.font5x7.measureTextWidth(bubble.text, 1.0);
        const box_w = @min(max_w, text_w + 16.0);
        const box_h: f32 = 22.0;
        const box_x = @max(10.0, (win_w - box_w) * 0.5);
        const box_y: f32 = 10.0;
        const alpha_u8: u8 = @intFromFloat(@round(core.avatar.clamp01(bubble.opacity) * 220.0));
        const text_alpha: u8 = @intFromFloat(@round(core.avatar.clamp01(bubble.opacity) * 255.0));

        _ = self.lib.syms.SDL_SetRenderDrawBlendMode(self.avatar_renderer, abi.SDL_BLENDMODE_BLEND);
        const bg: abi.SDL_FRect = .{
            .x = box_x * sc.sx,
            .y = box_y * sc.sy,
            .w = box_w * sc.sx,
            .h = box_h * sc.sy,
        };
        _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 24, 28, 36, alpha_u8);
        _ = self.lib.syms.SDL_RenderFillRect(self.avatar_renderer, &bg);
        _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 110, 180, 236, alpha_u8);
        _ = self.lib.syms.SDL_RenderRect(self.avatar_renderer, &bg);
        renderBitmapText(
            &self.lib,
            self.avatar_renderer,
            (box_x + 8.0) * sc.sx,
            (box_y + 7.0) * sc.sy,
            @min(sc.sx, sc.sy),
            .{ .r = 240, .g = 244, .b = 250, .a = text_alpha },
            bubble.text,
        );
    }

    fn renderControlsIsland(self: *DesktopApp) void {
        const alpha_f = core.avatar.clamp01(self.controls.visibility);
        if (alpha_f <= 0.02) return;

        const sc = self.renderOutputScale();
        _ = self.lib.syms.SDL_SetRenderDrawBlendMode(self.avatar_renderer, abi.SDL_BLENDMODE_BLEND);

        const bg_a: u8 = @intFromFloat(@round(alpha_f * 208.0));
        const border_a: u8 = @intFromFloat(@round(alpha_f * 190.0));
        const main_r = scaleFRect(self.controls.mainPillRect(), sc.sx, sc.sy);
        drawIslandPanel(&self.lib, self.avatar_renderer, main_r, bg_a, border_a);

        if (self.controls.drawerRect()) |dr_log| {
            const dr = scaleFRect(dr_log, sc.sx, sc.sy);
            drawIslandPanel(&self.lib, self.avatar_renderer, dr, bg_a, border_a);
        }

        const all_btns = [_]controls_island.ButtonId{
            .expand,
            .drag,
            .settings,
            .pin,
            .fade_on_hover,
            .reset_view,
            .borderless,
            .close,
        };
        for (all_btns) |id| {
            const br_log = self.controls.buttonRect(id) orelse continue;
            const br = scaleFRect(br_log, sc.sx, sc.sy);
            const hovered = self.controls.hovered != null and self.controls.hovered.? == id;
            const pressed = self.controls.pressed != null and self.controls.pressed.? == id;
            const is_active = switch (id) {
                .expand => self.controls.expanded,
                .pin => self.settings.window.always_on_top,
                .fade_on_hover => self.controls.fade_on_hover,
                .borderless => !self.settings.window.borderless,
                else => false,
            };

            const btn_col: gui.barebone.Color = if (id == .close and (hovered or pressed))
                .{ .r = 184, .g = 58, .b = 64, .a = @intFromFloat(@round(alpha_f * 230.0)) }
            else if (pressed)
                .{ .r = 86, .g = 156, .b = 214, .a = @intFromFloat(@round(alpha_f * 225.0)) }
            else if (hovered)
                .{ .r = 64, .g = 78, .b = 100, .a = @intFromFloat(@round(alpha_f * 220.0)) }
            else if (is_active)
                .{ .r = 54, .g = 102, .b = 146, .a = @intFromFloat(@round(alpha_f * 205.0)) }
            else
                .{ .r = 38, .g = 44, .b = 56, .a = @intFromFloat(@round(alpha_f * 190.0)) };

            _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, btn_col.r, btn_col.g, btn_col.b, btn_col.a);
            _ = self.lib.syms.SDL_RenderFillRect(self.avatar_renderer, &br);

            if (hovered or is_active) {
                const rim_a: u8 = @intFromFloat(@round(alpha_f * 215.0));
                _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 114, 180, 236, rim_a);
                _ = self.lib.syms.SDL_RenderRect(self.avatar_renderer, &br);
            }

            const fg: gui.barebone.Color = .{
                .r = if (is_active and !hovered) 170 else 236,
                .g = if (is_active and !hovered) 220 else 240,
                .b = 248,
                .a = @intFromFloat(@round(alpha_f * 255.0)),
            };
            drawControlButtonIcon(
                &self.lib,
                self.avatar_renderer,
                id,
                br,
                fg,
                self.controls.expanded,
                is_active,
            );
        }

        if (self.controls.hovered) |hid| {
            const tip = controls_island.ControlsIslandState.tooltipFor(
                hid,
                self.controls.expanded,
                self.settings.window.always_on_top,
                self.controls.fade_on_hover,
                self.settings.window.borderless,
            );
            const anchor_log = if (hid == .expand or hid == .drag)
                self.controls.mainPillRect()
            else
                (self.controls.drawerRect() orelse self.controls.mainPillRect());
            const tip_text_w = gui.font5x7.measureTextWidth(tip, 1.0);
            const tip_w = tip_text_w + 12.0;
            const tip_h: f32 = 18.0;
            const win_w: f32 = @floatFromInt(@max(@as(u32, 160), self.settings.window.width));
            const raw_x = anchor_log.x + (anchor_log.w - tip_w) * 0.5;
            const tip_x = @max(@as(f32, 8.0), @min(win_w - tip_w - 8.0, raw_x));
            const tip_y = @max(@as(f32, 8.0), anchor_log.y - tip_h - 6.0);
            const tip_r: abi.SDL_FRect = .{
                .x = tip_x * sc.sx,
                .y = tip_y * sc.sy,
                .w = tip_w * sc.sx,
                .h = tip_h * sc.sy,
            };
            drawIslandPanel(&self.lib, self.avatar_renderer, tip_r, bg_a, border_a);
            renderBitmapText(
                &self.lib,
                self.avatar_renderer,
                (tip_x + 6.0) * sc.sx,
                (tip_y + 5.5) * sc.sy,
                @min(sc.sx, sc.sy),
                .{ .r = 240, .g = 244, .b = 250, .a = @intFromFloat(@round(alpha_f * 255.0)) },
                tip,
            );
        }
    }

    fn renderSettingsFrame(self: *DesktopApp) !void {
        const sr = self.settings_renderer orelse return;
        const res = try self.gui_state.frame(&self.settings);
        self.applySettingsSync();
        if (res.preview_emotion) |emo| {
            self.preview_emotion = emo;
        }
        if (res.action == .save) {
            self.save_requested = true;
        }
        if (res.action == .close) {
            self.closeSettingsWindow();
            return;
        }
        _ = self.lib.syms.SDL_SetRenderDrawColor(sr, 24, 26, 32, 255);
        _ = self.lib.syms.SDL_RenderClear(sr);
        renderDrawCmds(&self.lib, sr, res.cmds);
        _ = self.lib.syms.SDL_RenderPresent(sr);
    }

    fn applySettingsSync(self: *DesktopApp) void {
        self.settings.sanitize();
        self.pacer.updateConfig(frame_pacer.Config.fromSettings(self.settings.performance));
        _ = self.lib.syms.SDL_SetWindowAlwaysOnTop(self.avatar_window, self.settings.window.always_on_top);
        _ = self.lib.syms.SDL_SetWindowBordered(self.avatar_window, !self.settings.window.borderless);
        _ = self.lib.syms.SDL_SetWindowOpacity(self.avatar_window, self.settings.window.opacity);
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
    }
};

fn scaleFRect(r: gui.barebone.Rect, sx: f32, sy: f32) abi.SDL_FRect {
    return .{
        .x = r.x * sx,
        .y = r.y * sy,
        .w = r.w * sx,
        .h = r.h * sy,
    };
}

fn drawIslandPanel(
    lib: *const abi.Library,
    renderer: *abi.SDL_Renderer,
    rect: abi.SDL_FRect,
    bg_a: u8,
    border_a: u8,
) void {
    _ = lib.syms.SDL_SetRenderDrawColor(renderer, 22, 26, 34, bg_a);
    _ = lib.syms.SDL_RenderFillRect(renderer, &rect);
    _ = lib.syms.SDL_SetRenderDrawColor(renderer, 92, 108, 134, border_a);
    _ = lib.syms.SDL_RenderRect(renderer, &rect);
}

fn drawThickLine(
    lib: *const abi.Library,
    renderer: *abi.SDL_Renderer,
    x1: f32,
    y1: f32,
    x2: f32,
    y2: f32,
) void {
    _ = lib.syms.SDL_RenderLine(renderer, x1, y1, x2, y2);
    _ = lib.syms.SDL_RenderLine(renderer, x1 + 1.0, y1, x2 + 1.0, y2);
    _ = lib.syms.SDL_RenderLine(renderer, x1, y1 + 1.0, x2, y2 + 1.0);
}

fn drawControlButtonIcon(
    lib: *const abi.Library,
    renderer: *abi.SDL_Renderer,
    id: controls_island.ButtonId,
    rect: abi.SDL_FRect,
    color: gui.barebone.Color,
    expanded: bool,
    is_active: bool,
) void {
    _ = lib.syms.SDL_SetRenderDrawColor(renderer, color.r, color.g, color.b, color.a);
    const cx = rect.x + rect.w * 0.5;
    const cy = rect.y + rect.h * 0.5;
    const r = @max(@as(f32, 4.0), @min(rect.w, rect.h) * 0.28);

    switch (id) {
        .expand => {
            const dir: f32 = if (expanded) 1.0 else -1.0;
            drawThickLine(lib, renderer, cx - dir * r * 0.4, cy - r * 0.75, cx + dir * r * 0.5, cy);
            drawThickLine(lib, renderer, cx + dir * r * 0.5, cy, cx - dir * r * 0.4, cy + r * 0.75);
        },
        .drag => {
            drawThickLine(lib, renderer, cx - r, cy, cx + r, cy);
            drawThickLine(lib, renderer, cx, cy - r, cx, cy + r);
            _ = lib.syms.SDL_RenderLine(renderer, cx - r, cy, cx - r * 0.55, cy - r * 0.35);
            _ = lib.syms.SDL_RenderLine(renderer, cx - r, cy, cx - r * 0.55, cy + r * 0.35);
            _ = lib.syms.SDL_RenderLine(renderer, cx + r, cy, cx + r * 0.55, cy - r * 0.35);
            _ = lib.syms.SDL_RenderLine(renderer, cx + r, cy, cx + r * 0.55, cy + r * 0.35);
            _ = lib.syms.SDL_RenderLine(renderer, cx, cy - r, cx - r * 0.35, cy - r * 0.55);
            _ = lib.syms.SDL_RenderLine(renderer, cx, cy - r, cx + r * 0.35, cy - r * 0.55);
            _ = lib.syms.SDL_RenderLine(renderer, cx, cy + r, cx - r * 0.35, cy + r * 0.55);
            _ = lib.syms.SDL_RenderLine(renderer, cx, cy + r, cx + r * 0.35, cy + r * 0.55);
        },
        .settings => {
            const outer: abi.SDL_FRect = .{ .x = cx - r * 0.72, .y = cy - r * 0.72, .w = r * 1.44, .h = r * 1.44 };
            const inner: abi.SDL_FRect = .{ .x = cx - r * 0.30, .y = cy - r * 0.30, .w = r * 0.60, .h = r * 0.60 };
            _ = lib.syms.SDL_RenderRect(renderer, &outer);
            _ = lib.syms.SDL_RenderRect(renderer, &inner);
            drawThickLine(lib, renderer, cx, cy - r * 1.05, cx, cy - r * 0.65);
            drawThickLine(lib, renderer, cx, cy + r * 0.65, cx, cy + r * 1.05);
            drawThickLine(lib, renderer, cx - r * 1.05, cy, cx - r * 0.65, cy);
            drawThickLine(lib, renderer, cx + r * 0.65, cy, cx + r * 1.05, cy);
        },
        .pin => {
            const head: abi.SDL_FRect = .{ .x = cx - r * 0.55, .y = cy - r * 0.85, .w = r * 1.10, .h = r * 0.45 };
            const stem: abi.SDL_FRect = .{ .x = cx - r * 0.35, .y = cy - r * 0.40, .w = r * 0.70, .h = r * 0.45 };
            if (is_active) {
                _ = lib.syms.SDL_RenderFillRect(renderer, &head);
                _ = lib.syms.SDL_RenderFillRect(renderer, &stem);
            } else {
                _ = lib.syms.SDL_RenderRect(renderer, &head);
                _ = lib.syms.SDL_RenderRect(renderer, &stem);
            }
            drawThickLine(lib, renderer, cx - r * 0.65, cy + r * 0.05, cx + r * 0.65, cy + r * 0.05);
            drawThickLine(lib, renderer, cx, cy + r * 0.05, cx, cy + r * 0.95);
        },
        .fade_on_hover => {
            drawThickLine(lib, renderer, cx - r, cy, cx, cy - r * 0.65);
            drawThickLine(lib, renderer, cx, cy - r * 0.65, cx + r, cy);
            drawThickLine(lib, renderer, cx + r, cy, cx, cy + r * 0.65);
            drawThickLine(lib, renderer, cx, cy + r * 0.65, cx - r, cy);
            const pupil: abi.SDL_FRect = .{ .x = cx - r * 0.28, .y = cy - r * 0.28, .w = r * 0.56, .h = r * 0.56 };
            if (is_active) {
                _ = lib.syms.SDL_RenderFillRect(renderer, &pupil);
            } else {
                _ = lib.syms.SDL_RenderRect(renderer, &pupil);
            }
        },
        .reset_view => {
            const box: abi.SDL_FRect = .{ .x = cx - r * 0.75, .y = cy - r * 0.75, .w = r * 1.50, .h = r * 1.50 };
            const dot: abi.SDL_FRect = .{ .x = cx - r * 0.22, .y = cy - r * 0.22, .w = r * 0.44, .h = r * 0.44 };
            _ = lib.syms.SDL_RenderRect(renderer, &box);
            _ = lib.syms.SDL_RenderFillRect(renderer, &dot);
            _ = lib.syms.SDL_RenderLine(renderer, cx, cy - r * 1.05, cx, cy - r * 0.45);
            _ = lib.syms.SDL_RenderLine(renderer, cx, cy + r * 0.45, cx, cy + r * 1.05);
            _ = lib.syms.SDL_RenderLine(renderer, cx - r * 1.05, cy, cx - r * 0.45, cy);
            _ = lib.syms.SDL_RenderLine(renderer, cx + r * 0.45, cy, cx + r * 1.05, cy);
        },
        .borderless => {
            const win_r: abi.SDL_FRect = .{ .x = cx - r * 0.85, .y = cy - r * 0.72, .w = r * 1.70, .h = r * 1.44 };
            const bar_r: abi.SDL_FRect = .{ .x = cx - r * 0.85, .y = cy - r * 0.72, .w = r * 1.70, .h = r * 0.42 };
            _ = lib.syms.SDL_RenderRect(renderer, &win_r);
            _ = lib.syms.SDL_RenderFillRect(renderer, &bar_r);
        },
        .close => {
            drawThickLine(lib, renderer, cx - r * 0.75, cy - r * 0.75, cx + r * 0.75, cy + r * 0.75);
            drawThickLine(lib, renderer, cx - r * 0.75, cy + r * 0.75, cx + r * 0.75, cy - r * 0.75);
        },
    }
}

fn mapSdlKey(key: abi.SDL_Keycode) gui.barebone.Key {
    return switch (key) {
        abi.SDLK_BACKSPACE => .backspace,
        abi.SDLK_DELETE => .delete,
        abi.SDLK_ESCAPE => .escape,
        abi.SDLK_RETURN => .enter,
        abi.SDLK_TAB => .tab,
        abi.SDLK_LEFT => .left,
        abi.SDLK_RIGHT => .right,
        else => .none,
    };
}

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

test "HitTestState prioritizes Controls Island drag, interactive buttons, frameless resize edges, and tap passthrough" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var state: controls_island.ControlsIslandState = .{};
            const ww: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 400, 1200));
            const wh: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 500, 1200));
            state.setWindowSize(ww, wh);
            state.expanded = true;

            const drag_r = state.buttonRect(.drag).?;
            const expand_r = state.buttonRect(.expand).?;
            const settings_r = state.buttonRect(.settings).?;

            const hit: HitTestState = .{
                .width = ww,
                .height = wh,
                .click_through = false,
                .borderless = true,
                .bounds = .{ .min_x = 60.0, .min_y = 60.0, .max_x = ww - 60.0, .max_y = wh - 60.0, .valid = true },
                .custom_mesh_only = true,
                .island_main_rect = state.mainPillRect(),
                .island_drawer_rect = state.drawerRect(),
                .island_drag_rect = drag_r,
            };

            try std.testing.expectEqual(
                abi.SDL_HitTestResult.draggable,
                hit.classifyHitTest(@intFromFloat(drag_r.x + drag_r.w * 0.5), @intFromFloat(drag_r.y + drag_r.h * 0.5)),
            );
            try std.testing.expectEqual(
                abi.SDL_HitTestResult.normal,
                hit.classifyHitTest(@intFromFloat(expand_r.x + expand_r.w * 0.5), @intFromFloat(expand_r.y + expand_r.h * 0.5)),
            );
            try std.testing.expectEqual(
                abi.SDL_HitTestResult.normal,
                hit.classifyHitTest(@intFromFloat(settings_r.x + settings_r.w * 0.5), @intFromFloat(settings_r.y + settings_r.h * 0.5)),
            );
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_topleft, hit.classifyHitTest(2, 2));
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_left, hit.classifyHitTest(2, @intFromFloat(wh * 0.5)));
            try std.testing.expectEqual(abi.SDL_HitTestResult.resize_bottom, hit.classifyHitTest(@intFromFloat(ww * 0.5), @intFromFloat(wh - 2.0)));
            try std.testing.expectEqual(abi.SDL_HitTestResult.normal, hit.classifyHitTest(@intFromFloat(ww * 0.5), @intFromFloat(wh * 0.5)));
        }
    }.property, .{});
}
