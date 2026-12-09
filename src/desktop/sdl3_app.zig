const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const gui = @import("../gui/mod.zig");
const abi = @import("sdl3_abi.zig");
const frame_pacer = @import("frame_pacer.zig");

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
    sdl_path: ?[]const u8 = null,
    window_title: [:0]const u8 = "Puppet",
    settings_title: [:0]const u8 = "Puppet Settings",
};

pub const HitTestState = struct {
    width: f32 = 360.0,
    height: f32 = 480.0,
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
        if (self.shouldPassThroughAt(x, y)) {
            return .normal;
        }
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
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
    var flags: abi.SDL_WindowFlags = abi.SDL_WINDOW_TRANSPARENT | abi.SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (win_cfg.borderless) flags |= abi.SDL_WINDOW_BORDERLESS;
    if (win_cfg.always_on_top) flags |= abi.SDL_WINDOW_ALWAYS_ON_TOP;
    if (win_cfg.click_through) flags |= abi.SDL_WINDOW_NOT_FOCUSABLE;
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

        const win_flags = buildAvatarWindowFlags(settings.window);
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
            .config = config,
        };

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
        if (self.pacer.shouldRender(now_ms)) {
            const active_emotion = self.preview_emotion orelse emotion;
            try self.renderAvatarFrame(pose, active_emotion, mesh, bubble);
            try self.renderSettingsFrame();
            self.pacer.recordFrame(now_ms);
        } else if (self.settings_window != null) {
            try self.renderSettingsFrame();
        }
        return self.running;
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
            abi.SDL_EVENT_WINDOW_RESIZED => {
                if (self.settings_window != null and ev.window.windowID == self.settings_window_id) {
                    self.gui_state.setPanelSize(@floatFromInt(ev.window.data1), @floatFromInt(ev.window.data2));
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
                }
            },
            abi.SDL_EVENT_MOUSE_BUTTON_DOWN => {
                self.pacer.markActivity(now_ms);
                if (self.settings_window != null and ev.button.windowID == self.settings_window_id) {
                    self.gui_state.handleEvent(&self.settings, .{
                        .mouse_down = .{ .x = ev.button.x, .y = ev.button.y, .button = ev.button.button },
                    });
                }
            },
            abi.SDL_EVENT_MOUSE_BUTTON_UP => {
                self.pacer.markActivity(now_ms);
                if (self.settings_window != null and ev.button.windowID == self.settings_window_id) {
                    self.gui_state.handleEvent(&self.settings, .{
                        .mouse_up = .{ .x = ev.button.x, .y = ev.button.y, .button = ev.button.button },
                    });
                }
            },
            else => {},
        }
    }

    fn renderAvatarFrame(
        self: *DesktopApp,
        pose: core.avatar.AvatarPoseOutput,
        emotion: core.avatar.Emotion,
        mesh: ?MeshSlice,
        bubble: BubbleOverlay,
    ) !void {
        _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 0, 0, 0, 0);
        _ = self.lib.syms.SDL_RenderClear(self.avatar_renderer);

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

        if (self.settings.window.show_bubble and bubble.visible and bubble.text.len > 0) {
            self.renderPresenceBubble(bubble);
        }
        _ = self.lib.syms.SDL_RenderPresent(self.avatar_renderer);
    }

    fn renderPresenceBubble(self: *DesktopApp, bubble: BubbleOverlay) void {
        const win_w: f32 = @floatFromInt(self.settings.window.width);
        const max_w = @max(80.0, win_w - 20.0);
        const text_w = gui.font5x7.measureTextWidth(bubble.text, 1.0);
        const box_w = @min(max_w, text_w + 16.0);
        const box_h: f32 = 22.0;
        const box_x = @max(10.0, (win_w - box_w) * 0.5);
        const box_y: f32 = 10.0;
        const alpha_u8: u8 = @intFromFloat(@round(core.avatar.clamp01(bubble.opacity) * 220.0));

        const bg: abi.SDL_FRect = .{ .x = box_x, .y = box_y, .w = box_w, .h = box_h };
        _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 24, 28, 36, alpha_u8);
        _ = self.lib.syms.SDL_RenderFillRect(self.avatar_renderer, &bg);
        _ = self.lib.syms.SDL_SetRenderDrawColor(self.avatar_renderer, 110, 180, 236, alpha_u8);
        _ = self.lib.syms.SDL_RenderRect(self.avatar_renderer, &bg);
        renderBitmapText(
            &self.lib,
            self.avatar_renderer,
            box_x + 8.0,
            box_y + 7.0,
            1.0,
            .{ .r = 240, .g = 244, .b = 250, .a = 255 },
            bubble.text,
        );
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
        _ = self.lib.syms.SDL_SetWindowSize(
            self.avatar_window,
            @intCast(self.settings.window.width),
            @intCast(self.settings.window.height),
        );
    }
};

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
