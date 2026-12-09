const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const font5x7 = @import("font5x7.zig");

pub const Tab = enum {
    model,
    motion,
    window,
    acp,
    perf,

    pub fn label(self: Tab) []const u8 {
        return switch (self) {
            .model => "Model",
            .motion => "Motion",
            .window => "Window",
            .acp => "ACP",
            .perf => "Perf",
        };
    }
};

pub const TextField = enum {
    none,
    model_path,
    cubism_lib_path,
    acp_command,
    acp_cwd,
};

pub const Action = enum {
    none,
    save,
    reset,
    close,
};

pub const Key = enum {
    none,
    backspace,
    delete,
    escape,
    enter,
    tab,
    left,
    right,
};

pub const SliderId = enum {
    none,
    model_scale,
    model_offset_x,
    model_offset_y,
    model_cam_dist,
    model_cam_fov,
    lipsync_gain,
    lipsync_cap,
    win_width,
    win_height,
    win_alpha,
    win_opacity,
    perf_active_fps,
    perf_idle_fps,
    perf_idle_timeout,
};

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,
};

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn contains(self: Rect, px: f32, py: f32) bool {
        if (!std.math.isFinite(px) or !std.math.isFinite(py)) return false;
        return px >= self.x and px <= self.x + self.w and py >= self.y and py <= self.y + self.h;
    }

    pub fn isValid(self: Rect) bool {
        return std.math.isFinite(self.x) and
            std.math.isFinite(self.y) and
            std.math.isFinite(self.w) and
            std.math.isFinite(self.h) and
            self.w >= 0.0 and
            self.h >= 0.0;
    }
};

pub const DrawCmd = union(enum) {
    fill_rect: struct {
        rect: Rect,
        color: Color,
    },
    stroke_rect: struct {
        rect: Rect,
        color: Color,
        thickness: f32 = 1.0,
    },
    text: struct {
        x: f32,
        y: f32,
        scale: f32 = 1.0,
        color: Color,
        text: []const u8,
    },
};

pub const InputEvent = union(enum) {
    mouse_move: struct {
        x: f32,
        y: f32,
    },
    mouse_down: struct {
        x: f32,
        y: f32,
        button: u8,
    },
    mouse_up: struct {
        x: f32,
        y: f32,
        button: u8,
    },
    key_down: Key,
    text_input: []const u8,
};

pub const FrameResult = struct {
    cmds: []const DrawCmd,
    action: Action,
    preview_emotion: ?core.avatar.Emotion,
    dirty: bool,
};

const palette = struct {
    const bg: Color = .{ .r = 24, .g = 26, .b = 32 };
    const panel: Color = .{ .r = 34, .g = 38, .b = 48 };
    const border: Color = .{ .r = 68, .g = 76, .b = 94 };
    const accent: Color = .{ .r = 86, .g = 156, .b = 214 };
    const accent_hot: Color = .{ .r = 114, .g = 180, .b = 236 };
    const widget: Color = .{ .r = 46, .g = 52, .b = 66 };
    const widget_hot: Color = .{ .r = 58, .g = 66, .b = 84 };
    const focus_border: Color = .{ .r = 110, .g = 200, .b = 245 };
    const text: Color = .{ .r = 232, .g = 236, .b = 244 };
    const text_dim: Color = .{ .r = 164, .g = 172, .b = 190 };
    const good: Color = .{ .r = 76, .g = 166, .b = 114 };
    const warn: Color = .{ .r = 196, .g = 136, .b = 64 };
    const danger: Color = .{ .r = 176, .g = 76, .b = 76 };
};

const all_tabs = [_]Tab{ .model, .motion, .window, .acp, .perf };
const all_emotions = [_]core.avatar.Emotion{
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

pub const GuiState = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    cmds: std.ArrayList(DrawCmd) = .empty,
    active_tab: Tab = .model,
    focused_field: TextField = .none,
    active_slider: SliderId = .none,
    mouse_x: f32 = -1.0,
    mouse_y: f32 = -1.0,
    mouse_down: bool = false,
    just_pressed: bool = false,
    pending_action: Action = .none,
    preview_emotion: ?core.avatar.Emotion = null,
    selected_emotion: core.avatar.Emotion = .neutral,
    dirty: bool = false,
    panel_width: f32 = 480.0,
    panel_height: f32 = 560.0,

    pub fn init(gpa: std.mem.Allocator) GuiState {
        return .{
            .gpa = gpa,
            .arena = std.heap.ArenaAllocator.init(gpa),
        };
    }

    pub fn deinit(self: *GuiState) void {
        self.cmds.deinit(self.gpa);
        self.arena.deinit();
    }

    pub fn setPanelSize(self: *GuiState, width: f32, height: f32) void {
        self.panel_width = clampPanelDim(width, 320.0);
        self.panel_height = clampPanelDim(height, 380.0);
    }

    pub fn handleEvent(self: *GuiState, settings: *core.settings.AppSettings, event: InputEvent) void {
        switch (event) {
            .mouse_move => |ev| {
                self.mouse_x = if (std.math.isFinite(ev.x)) ev.x else -1.0;
                self.mouse_y = if (std.math.isFinite(ev.y)) ev.y else -1.0;
                if (self.mouse_down and self.active_slider != .none) {
                    self.runLayout(settings, false) catch {};
                }
            },
            .mouse_down => |ev| {
                self.mouse_x = if (std.math.isFinite(ev.x)) ev.x else -1.0;
                self.mouse_y = if (std.math.isFinite(ev.y)) ev.y else -1.0;
                if (ev.button == 1) {
                    self.mouse_down = true;
                    self.just_pressed = true;
                    self.active_slider = .none;
                    self.runLayout(settings, false) catch {};
                    self.just_pressed = false;
                }
            },
            .mouse_up => |ev| {
                self.mouse_x = if (std.math.isFinite(ev.x)) ev.x else -1.0;
                self.mouse_y = if (std.math.isFinite(ev.y)) ev.y else -1.0;
                if (ev.button == 1) {
                    self.mouse_down = false;
                    self.active_slider = .none;
                }
            },
            .key_down => |key| self.handleKey(settings, key),
            .text_input => |txt| self.handleTextInput(settings, txt),
        }
    }

    pub fn frame(self: *GuiState, settings: *core.settings.AppSettings) !FrameResult {
        try self.runLayout(settings, true);
        const action = self.pending_action;
        const emo = self.preview_emotion;
        self.pending_action = .none;
        self.preview_emotion = null;
        if (action == .save) {
            self.dirty = false;
        }
        return .{
            .cmds = self.cmds.items,
            .action = action,
            .preview_emotion = emo,
            .dirty = self.dirty,
        };
    }

    pub fn tabButtonRect(self: *const GuiState, tab: Tab) Rect {
        const w = clampPanelDim(self.panel_width, 320.0);
        const pad: f32 = 10.0;
        const gap: f32 = 4.0;
        const count: f32 = @floatFromInt(all_tabs.len);
        const tab_w = @max(10.0, (w - 2.0 * pad - (count - 1.0) * gap) / count);
        const idx: f32 = @floatFromInt(@backingInt(tab));
        return .{
            .x = pad + idx * (tab_w + gap),
            .y = pad,
            .w = tab_w,
            .h = 24.0,
        };
    }

    pub fn actionButtonRect(self: *const GuiState, action: Action) Rect {
        const w = clampPanelDim(self.panel_width, 320.0);
        const h = clampPanelDim(self.panel_height, 380.0);
        const pad: f32 = 10.0;
        const gap: f32 = 6.0;
        const btn_w = @max(10.0, (w - 2.0 * pad - 2.0 * gap) / 3.0);
        const idx: f32 = switch (action) {
            .save, .none => 0.0,
            .reset => 1.0,
            .close => 2.0,
        };
        return .{
            .x = pad + idx * (btn_w + gap),
            .y = h - pad - 24.0,
            .w = btn_w,
            .h = 24.0,
        };
    }

    pub fn emotionButtonRect(self: *const GuiState, emotion: core.avatar.Emotion) Rect {
        const w = clampPanelDim(self.panel_width, 320.0);
        const h = clampPanelDim(self.panel_height, 380.0);
        const pad: f32 = 10.0;
        const gap: f32 = 4.0;
        const cols: usize = 5;
        const idx: usize = @backingInt(emotion);
        const row: f32 = @floatFromInt(idx / cols);
        const col: f32 = @floatFromInt(idx % cols);
        const col_f: f32 = @floatFromInt(cols);
        const btn_w = @max(10.0, (w - 2.0 * pad - (col_f - 1.0) * gap) / col_f);
        const base_y = h - pad - 24.0 - 8.0 - 44.0;
        return .{
            .x = pad + col * (btn_w + gap),
            .y = base_y + row * 22.0,
            .w = btn_w,
            .h = 18.0,
        };
    }

    fn handleKey(self: *GuiState, settings: *core.settings.AppSettings, key: Key) void {
        switch (key) {
            .escape => self.focused_field = .none,
            .enter => self.focused_field = .none,
            .tab => {
                if (self.focused_field == .none) {
                    const next_idx = (@backingInt(self.active_tab) + 1) % all_tabs.len;
                    self.active_tab = all_tabs[next_idx];
                } else {
                    self.focused_field = .none;
                }
            },
            .backspace => self.popFieldChar(settings),
            .delete => self.clearFocusedField(settings),
            .none, .left, .right => {},
        }
    }

    fn handleTextInput(self: *GuiState, settings: *core.settings.AppSettings, txt: []const u8) void {
        if (self.focused_field == .none or txt.len == 0) return;
        for (txt) |ch| {
            if (ch < 0x20 or ch > 0x7E) continue;
            self.appendFieldChar(settings, ch);
        }
    }

    fn popFieldChar(self: *GuiState, settings: *core.settings.AppSettings) void {
        switch (self.focused_field) {
            .none => {},
            .model_path => {
                const cur = settings.model.modelPath();
                if (cur.len > 0) {
                    settings.model.model_path_len = cur.len - 1;
                    self.dirty = true;
                }
            },
            .cubism_lib_path => {
                const cur = settings.model.cubismLibPath();
                if (cur.len > 0) {
                    settings.model.cubism_lib_len = cur.len - 1;
                    self.dirty = true;
                }
            },
            .acp_command => {
                const cur = settings.acp.command();
                if (cur.len > 0) {
                    settings.acp.command_len = cur.len - 1;
                    self.dirty = true;
                }
            },
            .acp_cwd => {
                const cur = settings.acp.cwd();
                if (cur.len > 0) {
                    settings.acp.cwd_len = cur.len - 1;
                    self.dirty = true;
                }
            },
        }
    }

    fn clearFocusedField(self: *GuiState, settings: *core.settings.AppSettings) void {
        switch (self.focused_field) {
            .none => {},
            .model_path => {
                settings.model.setModelPath("");
                self.dirty = true;
            },
            .cubism_lib_path => {
                settings.model.setCubismLibPath("");
                self.dirty = true;
            },
            .acp_command => {
                settings.acp.setCommand("");
                self.dirty = true;
            },
            .acp_cwd => {
                settings.acp.setCwd("");
                self.dirty = true;
            },
        }
    }

    fn appendFieldChar(self: *GuiState, settings: *core.settings.AppSettings, ch: u8) void {
        switch (self.focused_field) {
            .none => {},
            .model_path => {
                const len = @min(settings.model.model_path_len, core.settings.path_capacity);
                if (len < core.settings.path_capacity) {
                    settings.model.model_path_buf[len] = ch;
                    settings.model.model_path_len = len + 1;
                    self.dirty = true;
                }
            },
            .cubism_lib_path => {
                const len = @min(settings.model.cubism_lib_len, core.settings.path_capacity);
                if (len < core.settings.path_capacity) {
                    settings.model.cubism_lib_buf[len] = ch;
                    settings.model.cubism_lib_len = len + 1;
                    self.dirty = true;
                }
            },
            .acp_command => {
                const len = @min(settings.acp.command_len, core.settings.path_capacity);
                if (len < core.settings.path_capacity) {
                    settings.acp.command_buf[len] = ch;
                    settings.acp.command_len = len + 1;
                    self.dirty = true;
                }
            },
            .acp_cwd => {
                const len = @min(settings.acp.cwd_len, core.settings.path_capacity);
                if (len < core.settings.path_capacity) {
                    settings.acp.cwd_buf[len] = ch;
                    settings.acp.cwd_len = len + 1;
                    self.dirty = true;
                }
            },
        }
    }

    fn runLayout(self: *GuiState, settings: *core.settings.AppSettings, emit: bool) !void {
        if (emit) {
            self.cmds.clearRetainingCapacity();
            _ = self.arena.reset(.retain_capacity);
        }

        const w = clampPanelDim(self.panel_width, 320.0);
        const h = clampPanelDim(self.panel_height, 380.0);
        const pad: f32 = 10.0;
        const content_top: f32 = 42.0;
        const emo_top = h - pad - 24.0 - 8.0 - 44.0;
        const content_bottom = @max(content_top, emo_top - 16.0);

        if (emit) {
            try self.emitFillRect(.{ .x = 0.0, .y = 0.0, .w = w, .h = h }, palette.bg);
            try self.emitFillRect(
                .{ .x = pad, .y = content_top, .w = w - 2.0 * pad, .h = content_bottom - content_top },
                palette.panel,
            );
            try self.emitStrokeRect(
                .{ .x = pad, .y = content_top, .w = w - 2.0 * pad, .h = content_bottom - content_top },
                palette.border,
            );
        }

        for (all_tabs) |tab| {
            const rect = self.tabButtonRect(tab);
            const active = self.active_tab == tab;
            const hot = rect.contains(self.mouse_x, self.mouse_y);
            if (self.just_pressed and hot) {
                self.active_tab = tab;
                self.focused_field = .none;
            }
            if (emit) {
                const bg_col = if (active) palette.accent else if (hot) palette.widget_hot else palette.widget;
                try self.emitFillRect(rect, bg_col);
                try self.emitStrokeRect(rect, if (active) palette.accent_hot else palette.border);
                try self.emitTextCentered(rect, tab.label(), 1.0, palette.text);
            }
        }

        const inner_x = pad + 8.0;
        const inner_w = @max(40.0, w - 2.0 * pad - 16.0);
        var y = content_top + 8.0;

        switch (self.active_tab) {
            .model => {
                if (try self.cycleWidget(emit, inner_x, &y, inner_w, content_bottom, "Kind", @tagName(settings.model.kind))) {
                    settings.model.kind = if (settings.model.kind == .live2d) .vrm else .live2d;
                    self.dirty = true;
                }
                try self.textInputWidget(emit, inner_x, &y, inner_w, content_bottom, "Model Path", .model_path, settings.model.modelPath());
                try self.textInputWidget(emit, inner_x, &y, inner_w, content_bottom, "Cubism Core", .cubism_lib_path, settings.model.cubismLibPath());
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .model_scale, "Scale", &settings.model.scale, 0.25, 4.0);
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .model_offset_x, "Offset X", &settings.model.offset_x, -2.0, 2.0);
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .model_offset_y, "Offset Y", &settings.model.offset_y, -2.0, 2.0);
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .model_cam_dist, "Cam Dist", &settings.model.camera_distance, 0.5, 10.0);
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .model_cam_fov, "Cam FOV", &settings.model.camera_fov_deg, 15.0, 90.0);
            },
            .motion => {
                try self.togglePairWidget(
                    emit,
                    inner_x,
                    &y,
                    inner_w,
                    content_bottom,
                    "Auto Blink",
                    &settings.motion.auto_blink,
                    "Eye Saccades",
                    &settings.motion.eye_saccades,
                );
                try self.togglePairWidget(
                    emit,
                    inner_x,
                    &y,
                    inner_w,
                    content_bottom,
                    "Cursor Track",
                    &settings.motion.cursor_tracking,
                    "Idle Breath",
                    &settings.motion.idle_breathing,
                );
                try self.togglePairWidget(
                    emit,
                    inner_x,
                    &y,
                    inner_w,
                    content_bottom,
                    "MAGIC Motion",
                    &settings.motion.magic_enabled,
                    "Lip-Sync",
                    &settings.motion.lipsync_enabled,
                );
                try self.toggleWidget(emit, inner_x, &y, inner_w, content_bottom, "Beat Sync", &settings.motion.beat_sync_enabled);
                if (try self.cycleWidget(emit, inner_x, &y, inner_w, content_bottom, "MAGIC Profile", @tagName(settings.motion.magic_profile))) {
                    settings.motion.magic_profile = if (settings.motion.magic_profile == .idle_calm) .speaking_excited else .idle_calm;
                    self.dirty = true;
                }
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .lipsync_gain, "Lip Gain", &settings.motion.lipsync_gain, 0.1, 3.0);
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .lipsync_cap, "Lip Cap", &settings.motion.lipsync_cap, 0.1, 1.0);
            },
            .window => {
                try self.sliderU32Widget(emit, inner_x, &y, inner_w, content_bottom, .win_width, "Width", &settings.window.width, 160, 3840);
                try self.sliderU32Widget(emit, inner_x, &y, inner_w, content_bottom, .win_height, "Height", &settings.window.height, 160, 2160);
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .win_alpha, "Alpha Cut", &settings.window.alpha_threshold, 0.0, 0.95);
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .win_opacity, "Opacity", &settings.window.opacity, 0.1, 1.0);
                try self.togglePairWidget(
                    emit,
                    inner_x,
                    &y,
                    inner_w,
                    content_bottom,
                    "Always On Top",
                    &settings.window.always_on_top,
                    "Click Through",
                    &settings.window.click_through,
                );
                try self.togglePairWidget(
                    emit,
                    inner_x,
                    &y,
                    inner_w,
                    content_bottom,
                    "Borderless",
                    &settings.window.borderless,
                    "Show Bubble",
                    &settings.window.show_bubble,
                );
            },
            .acp => {
                if (try self.cycleWidget(emit, inner_x, &y, inner_w, content_bottom, "Mode", @tagName(settings.acp.mode))) {
                    settings.acp.mode = if (settings.acp.mode == .client) .observer_proxy else .client;
                    self.dirty = true;
                }
                if (try self.cycleWidget(emit, inner_x, &y, inner_w, content_bottom, "Protocol", @tagName(settings.acp.protocol))) {
                    settings.acp.protocol = switch (settings.acp.protocol) {
                        .auto => .v1,
                        .v1 => .v2,
                        .v2 => .auto,
                    };
                    self.dirty = true;
                }
                try self.textInputWidget(emit, inner_x, &y, inner_w, content_bottom, "ACP Command", .acp_command, settings.acp.command());
                try self.textInputWidget(emit, inner_x, &y, inner_w, content_bottom, "ACP CWD", .acp_cwd, settings.acp.cwd());
                try self.toggleWidget(emit, inner_x, &y, inner_w, content_bottom, "Auto Approve RO", &settings.acp.auto_approve_readonly);
            },
            .perf => {
                try self.sliderU16Widget(emit, inner_x, &y, inner_w, content_bottom, .perf_active_fps, "Active FPS", &settings.performance.active_fps, 15, 240);
                try self.sliderU16Widget(emit, inner_x, &y, inner_w, content_bottom, .perf_idle_fps, "Idle FPS", &settings.performance.idle_fps, 1, 240);
                try self.sliderFloatWidget(emit, inner_x, &y, inner_w, content_bottom, .perf_idle_timeout, "Idle Sec", &settings.performance.idle_timeout_sec, 0.2, 60.0);
                try self.toggleWidget(emit, inner_x, &y, inner_w, content_bottom, "Pause Occluded", &settings.performance.pause_when_occluded);
                try self.toggleWidget(emit, inner_x, &y, inner_w, content_bottom, "Pause Fullscreen", &settings.performance.pause_on_fullscreen);
            },
        }

        if (emit) {
            try self.emitTextFit(pad, emo_top - 12.0, w - 2.0 * pad, 1.0, palette.text_dim, "Emotion Preview");
        }

        for (all_emotions) |emotion| {
            const rect = self.emotionButtonRect(emotion);
            const selected = self.selected_emotion == emotion;
            const hot = rect.contains(self.mouse_x, self.mouse_y);
            if (self.just_pressed and hot) {
                self.selected_emotion = emotion;
                self.preview_emotion = emotion;
                self.focused_field = .none;
            }
            if (emit) {
                const bg_col = if (selected) palette.accent else if (hot) palette.widget_hot else palette.widget;
                try self.emitFillRect(rect, bg_col);
                try self.emitStrokeRect(rect, if (selected) palette.accent_hot else palette.border);
                try self.emitTextCentered(rect, emotion.toName(), 1.0, palette.text);
            }
        }

        const actions = [_]struct { kind: Action, text: []const u8, color: Color }{
            .{ .kind = .save, .text = "Save", .color = palette.good },
            .{ .kind = .reset, .text = "Reset", .color = palette.warn },
            .{ .kind = .close, .text = "Close", .color = palette.danger },
        };
        for (actions) |item| {
            const rect = self.actionButtonRect(item.kind);
            const hot = rect.contains(self.mouse_x, self.mouse_y);
            if (self.just_pressed and hot) {
                self.pending_action = item.kind;
                self.focused_field = .none;
                if (item.kind == .reset) {
                    settings.* = .default();
                    self.dirty = true;
                }
            }
            if (emit) {
                const bg_col = if (hot) palette.accent_hot else item.color;
                try self.emitFillRect(rect, bg_col);
                try self.emitStrokeRect(rect, palette.border);
                try self.emitTextCentered(rect, item.text, 1.0, palette.text);
            }
        }

        settings.sanitize();
    }

    fn toggleWidget(
        self: *GuiState,
        emit: bool,
        x: f32,
        y: *f32,
        w: f32,
        max_y: f32,
        label_text: []const u8,
        value: *bool,
    ) !void {
        const row_h: f32 = 22.0;
        if (y.* + row_h > max_y) return;
        const rect: Rect = .{ .x = x, .y = y.*, .w = w, .h = row_h };
        y.* += row_h + 4.0;
        try self.drawToggleBox(emit, rect, label_text, value);
    }

    fn togglePairWidget(
        self: *GuiState,
        emit: bool,
        x: f32,
        y: *f32,
        w: f32,
        max_y: f32,
        left_label: []const u8,
        left_value: *bool,
        right_label: []const u8,
        right_value: *bool,
    ) !void {
        const row_h: f32 = 22.0;
        if (y.* + row_h > max_y) return;
        const gap: f32 = 6.0;
        const col_w = @max(10.0, (w - gap) * 0.5);
        const left_rect: Rect = .{ .x = x, .y = y.*, .w = col_w, .h = row_h };
        const right_rect: Rect = .{ .x = x + col_w + gap, .y = y.*, .w = col_w, .h = row_h };
        y.* += row_h + 4.0;
        try self.drawToggleBox(emit, left_rect, left_label, left_value);
        try self.drawToggleBox(emit, right_rect, right_label, right_value);
    }

    fn drawToggleBox(
        self: *GuiState,
        emit: bool,
        rect: Rect,
        label_text: []const u8,
        value: *bool,
    ) !void {
        const hot = rect.contains(self.mouse_x, self.mouse_y);
        if (self.just_pressed and hot) {
            value.* = !value.*;
            self.dirty = true;
            self.focused_field = .none;
        }
        if (emit) {
            try self.emitFillRect(rect, if (hot) palette.widget_hot else palette.widget);
            try self.emitStrokeRect(rect, palette.border);
            const box: Rect = .{ .x = rect.x + 4.0, .y = rect.y + 4.0, .w = 14.0, .h = 14.0 };
            try self.emitFillRect(box, if (value.*) palette.accent else palette.bg);
            try self.emitStrokeRect(box, palette.border);
            if (value.*) {
                try self.emitFillRect(.{ .x = box.x + 3.0, .y = box.y + 3.0, .w = 8.0, .h = 8.0 }, palette.text);
            }
            const text_x = box.x + box.w + 6.0;
            const avail_w = @max(0.0, rect.x + rect.w - text_x - 4.0);
            try self.emitTextFit(text_x, rect.y + 7.0, avail_w, 1.0, palette.text, label_text);
        }
    }

    fn cycleWidget(
        self: *GuiState,
        emit: bool,
        x: f32,
        y: *f32,
        w: f32,
        max_y: f32,
        label_text: []const u8,
        value_text: []const u8,
    ) !bool {
        const row_h: f32 = 22.0;
        if (y.* + row_h > max_y) return false;
        const rect: Rect = .{ .x = x, .y = y.*, .w = w, .h = row_h };
        y.* += row_h + 4.0;
        const btn_w = @min(@max(80.0, w * 0.48), w - 60.0);
        const btn_rect: Rect = .{ .x = rect.x + rect.w - btn_w, .y = rect.y, .w = btn_w, .h = rect.h };
        const hot = btn_rect.contains(self.mouse_x, self.mouse_y);
        const clicked = self.just_pressed and hot;
        if (clicked) {
            self.focused_field = .none;
        }
        if (emit) {
            const label_w = @max(0.0, btn_rect.x - rect.x - 6.0);
            try self.emitTextFit(rect.x, rect.y + 7.0, label_w, 1.0, palette.text_dim, label_text);
            try self.emitFillRect(btn_rect, if (hot) palette.widget_hot else palette.widget);
            try self.emitStrokeRect(btn_rect, palette.border);
            try self.emitTextCentered(btn_rect, value_text, 1.0, palette.text);
        }
        return clicked;
    }

    fn textInputWidget(
        self: *GuiState,
        emit: bool,
        x: f32,
        y: *f32,
        w: f32,
        max_y: f32,
        label_text: []const u8,
        field: TextField,
        value_text: []const u8,
    ) !void {
        const row_h: f32 = 22.0;
        if (y.* + row_h > max_y) return;
        const rect: Rect = .{ .x = x, .y = y.*, .w = w, .h = row_h };
        y.* += row_h + 4.0;
        const box_w = @min(@max(110.0, w * 0.62), w - 68.0);
        const box_rect: Rect = .{ .x = rect.x + rect.w - box_w, .y = rect.y, .w = box_w, .h = rect.h };
        const hot = box_rect.contains(self.mouse_x, self.mouse_y);
        if (self.just_pressed and hot) {
            self.focused_field = field;
        }
        if (emit) {
            const focused = self.focused_field == field;
            const label_w = @max(0.0, box_rect.x - rect.x - 6.0);
            try self.emitTextFit(rect.x, rect.y + 7.0, label_w, 1.0, palette.text_dim, label_text);
            try self.emitFillRect(box_rect, palette.bg);
            try self.emitStrokeRect(box_rect, if (focused) palette.focus_border else palette.border);
            const display = if (value_text.len > 0) value_text else "<empty>";
            const col = if (value_text.len > 0) palette.text else palette.text_dim;
            try self.emitTextFit(box_rect.x + 5.0, box_rect.y + 7.0, @max(0.0, box_rect.w - 10.0), 1.0, col, display);
        }
    }

    fn sliderFloatWidget(
        self: *GuiState,
        emit: bool,
        x: f32,
        y: *f32,
        w: f32,
        max_y: f32,
        slider_id: SliderId,
        label_text: []const u8,
        value: *f32,
        min_val: f32,
        max_val: f32,
    ) !void {
        const row_h: f32 = 22.0;
        if (y.* + row_h > max_y) return;
        const rect: Rect = .{ .x = x, .y = y.*, .w = w, .h = row_h };
        y.* += row_h + 4.0;

        const track_w = @max(60.0, w * 0.44);
        const readout_w: f32 = 46.0;
        const track_x = rect.x + rect.w - readout_w - 6.0 - track_w;
        const track: Rect = .{ .x = track_x, .y = rect.y + 4.0, .w = track_w, .h = 14.0 };

        if (self.just_pressed and track.contains(self.mouse_x, self.mouse_y)) {
            self.active_slider = slider_id;
            self.focused_field = .none;
        }
        if (self.mouse_down and self.active_slider == slider_id) {
            const t = core.avatar.clamp01((self.mouse_x - track.x) / track.w);
            value.* = min_val + t * (max_val - min_val);
            self.dirty = true;
        }
        value.* = core.avatar.clampRange(value.*, min_val, max_val);

        if (emit) {
            const label_w = @max(0.0, track.x - rect.x - 6.0);
            try self.emitTextFit(rect.x, rect.y + 7.0, label_w, 1.0, palette.text_dim, label_text);
            const norm = if (max_val > min_val) core.avatar.clamp01((value.* - min_val) / (max_val - min_val)) else 0.0;
            try self.emitSliderTrack(track, norm, self.active_slider == slider_id);
            const val_str = try std.fmt.allocPrint(self.arena.allocator(), "{d:.2}", .{value.*});
            try self.emitTextFit(track.x + track.w + 6.0, rect.y + 7.0, readout_w, 1.0, palette.text, val_str);
        }
    }

    fn sliderU16Widget(
        self: *GuiState,
        emit: bool,
        x: f32,
        y: *f32,
        w: f32,
        max_y: f32,
        slider_id: SliderId,
        label_text: []const u8,
        value: *u16,
        min_val: u16,
        max_val: u16,
    ) !void {
        var fval: f32 = @floatFromInt(value.*);
        const fmin: f32 = @floatFromInt(min_val);
        const fmax: f32 = @floatFromInt(max_val);
        const row_h: f32 = 22.0;
        if (y.* + row_h > max_y) return;
        const rect: Rect = .{ .x = x, .y = y.*, .w = w, .h = row_h };
        y.* += row_h + 4.0;

        const track_w = @max(60.0, w * 0.44);
        const readout_w: f32 = 46.0;
        const track_x = rect.x + rect.w - readout_w - 6.0 - track_w;
        const track: Rect = .{ .x = track_x, .y = rect.y + 4.0, .w = track_w, .h = 14.0 };

        if (self.just_pressed and track.contains(self.mouse_x, self.mouse_y)) {
            self.active_slider = slider_id;
            self.focused_field = .none;
        }
        if (self.mouse_down and self.active_slider == slider_id) {
            const t = core.avatar.clamp01((self.mouse_x - track.x) / track.w);
            fval = fmin + t * (fmax - fmin);
            const rounded: u16 = @intFromFloat(@round(core.avatar.clampRange(fval, fmin, fmax)));
            value.* = @max(min_val, @min(max_val, rounded));
            self.dirty = true;
        }
        value.* = @max(min_val, @min(max_val, value.*));

        if (emit) {
            const label_w = @max(0.0, track.x - rect.x - 6.0);
            try self.emitTextFit(rect.x, rect.y + 7.0, label_w, 1.0, palette.text_dim, label_text);
            const cur_f: f32 = @floatFromInt(value.*);
            const norm = if (fmax > fmin) core.avatar.clamp01((cur_f - fmin) / (fmax - fmin)) else 0.0;
            try self.emitSliderTrack(track, norm, self.active_slider == slider_id);
            const val_str = try std.fmt.allocPrint(self.arena.allocator(), "{d}", .{value.*});
            try self.emitTextFit(track.x + track.w + 6.0, rect.y + 7.0, readout_w, 1.0, palette.text, val_str);
        }
    }

    fn sliderU32Widget(
        self: *GuiState,
        emit: bool,
        x: f32,
        y: *f32,
        w: f32,
        max_y: f32,
        slider_id: SliderId,
        label_text: []const u8,
        value: *u32,
        min_val: u32,
        max_val: u32,
    ) !void {
        var fval: f32 = @floatFromInt(value.*);
        const fmin: f32 = @floatFromInt(min_val);
        const fmax: f32 = @floatFromInt(max_val);
        const row_h: f32 = 22.0;
        if (y.* + row_h > max_y) return;
        const rect: Rect = .{ .x = x, .y = y.*, .w = w, .h = row_h };
        y.* += row_h + 4.0;

        const track_w = @max(60.0, w * 0.44);
        const readout_w: f32 = 46.0;
        const track_x = rect.x + rect.w - readout_w - 6.0 - track_w;
        const track: Rect = .{ .x = track_x, .y = rect.y + 4.0, .w = track_w, .h = 14.0 };

        if (self.just_pressed and track.contains(self.mouse_x, self.mouse_y)) {
            self.active_slider = slider_id;
            self.focused_field = .none;
        }
        if (self.mouse_down and self.active_slider == slider_id) {
            const t = core.avatar.clamp01((self.mouse_x - track.x) / track.w);
            fval = fmin + t * (fmax - fmin);
            const rounded: u32 = @intFromFloat(@round(core.avatar.clampRange(fval, fmin, fmax)));
            value.* = @max(min_val, @min(max_val, rounded));
            self.dirty = true;
        }
        value.* = @max(min_val, @min(max_val, value.*));

        if (emit) {
            const label_w = @max(0.0, track.x - rect.x - 6.0);
            try self.emitTextFit(rect.x, rect.y + 7.0, label_w, 1.0, palette.text_dim, label_text);
            const cur_f: f32 = @floatFromInt(value.*);
            const norm = if (fmax > fmin) core.avatar.clamp01((cur_f - fmin) / (fmax - fmin)) else 0.0;
            try self.emitSliderTrack(track, norm, self.active_slider == slider_id);
            const val_str = try std.fmt.allocPrint(self.arena.allocator(), "{d}", .{value.*});
            try self.emitTextFit(track.x + track.w + 6.0, rect.y + 7.0, readout_w, 1.0, palette.text, val_str);
        }
    }

    fn emitSliderTrack(self: *GuiState, track: Rect, norm: f32, active: bool) !void {
        try self.emitFillRect(track, palette.bg);
        const fill_w = @max(0.0, track.w * core.avatar.clamp01(norm));
        if (fill_w > 0.0) {
            try self.emitFillRect(.{ .x = track.x, .y = track.y, .w = fill_w, .h = track.h }, palette.accent);
        }
        try self.emitStrokeRect(track, if (active) palette.accent_hot else palette.border);
        const knob_w: f32 = 6.0;
        const knob_x = core.avatar.clampRange(track.x + fill_w - knob_w * 0.5, track.x, track.x + @max(0.0, track.w - knob_w));
        try self.emitFillRect(.{ .x = knob_x, .y = track.y, .w = @min(knob_w, track.w), .h = track.h }, palette.text);
    }

    fn clampRectToPanel(self: *const GuiState, raw: Rect) Rect {
        const pw = clampPanelDim(self.panel_width, 320.0);
        const ph = clampPanelDim(self.panel_height, 380.0);
        const x0 = core.avatar.clampRange(raw.x, 0.0, pw);
        const y0 = core.avatar.clampRange(raw.y, 0.0, ph);
        const x1 = core.avatar.clampRange(raw.x + @max(0.0, raw.w), x0, pw);
        const y1 = core.avatar.clampRange(raw.y + @max(0.0, raw.h), y0, ph);
        return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }

    fn emitFillRect(self: *GuiState, raw: Rect, color: Color) !void {
        const rect = self.clampRectToPanel(raw);
        if (!rect.isValid()) return;
        try self.cmds.append(self.gpa, .{ .fill_rect = .{ .rect = rect, .color = color } });
    }

    fn emitStrokeRect(self: *GuiState, raw: Rect, color: Color) !void {
        const rect = self.clampRectToPanel(raw);
        if (!rect.isValid()) return;
        try self.cmds.append(self.gpa, .{ .stroke_rect = .{ .rect = rect, .color = color, .thickness = 1.0 } });
    }

    fn emitTextCentered(self: *GuiState, rect: Rect, raw_text: []const u8, scale: f32, color: Color) !void {
        const avail_w = @max(0.0, rect.w - 6.0);
        const fit = fitTextSlice(raw_text, avail_w, scale);
        if (fit.len == 0) return;
        const tw = font5x7.measureTextWidth(fit, scale);
        const th = font5x7.measureTextHeight(scale);
        const tx = rect.x + @max(0.0, (rect.w - tw) * 0.5);
        const ty = rect.y + @max(0.0, (rect.h - th) * 0.5);
        try self.emitTextFit(tx, ty, avail_w, scale, color, fit);
    }

    fn emitTextFit(self: *GuiState, x: f32, y: f32, max_w: f32, scale: f32, color: Color, raw_text: []const u8) !void {
        const pw = clampPanelDim(self.panel_width, 320.0);
        const ph = clampPanelDim(self.panel_height, 380.0);
        const sc = if (std.math.isFinite(scale) and scale > 0.0) scale else 1.0;
        const th = font5x7.measureTextHeight(sc);
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or x < 0.0 or y < 0.0 or y + th > ph) return;
        const bounded_w = @min(@max(0.0, max_w), @max(0.0, pw - x));
        const fit = fitTextSlice(raw_text, bounded_w, sc);
        if (fit.len == 0) return;
        const duped = try self.arena.allocator().dupe(u8, fit);
        try self.cmds.append(self.gpa, .{ .text = .{
            .x = x,
            .y = y,
            .scale = sc,
            .color = color,
            .text = duped,
        } });
    }
};

fn clampPanelDim(val: f32, min_val: f32) f32 {
    if (!std.math.isFinite(val)) return min_val;
    return @max(min_val, @min(4096.0, val));
}

fn fitTextSlice(raw_text: []const u8, max_w: f32, scale: f32) []const u8 {
    if (raw_text.len == 0 or !std.math.isFinite(max_w) or !std.math.isFinite(scale) or scale <= 0.0) return "";
    const unit = @as(f32, @floatFromInt(font5x7.glyph_width)) * scale;
    if (max_w < unit) return "";
    const adv = @as(f32, @floatFromInt(font5x7.glyph_advance)) * scale;
    const max_chars_f = @floor((max_w + scale) / adv);
    if (!std.math.isFinite(max_chars_f) or max_chars_f < 1.0) return "";
    const max_chars: usize = @intFromFloat(max_chars_f);
    const n = @min(raw_text.len, max_chars);
    return raw_text[0..n];
}

test "gui tab switching and action buttons respond cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var gui: GuiState = .init(gpa);
            defer gui.deinit();

            var settings: core.settings.AppSettings = .default();
            const target_tab = smith.value(Tab);
            const tab_rect = gui.tabButtonRect(target_tab);
            gui.handleEvent(&settings, .{ .mouse_down = .{
                .x = tab_rect.x + tab_rect.w * 0.5,
                .y = tab_rect.y + tab_rect.h * 0.5,
                .button = 1,
            } });
            gui.handleEvent(&settings, .{ .mouse_up = .{
                .x = tab_rect.x + tab_rect.w * 0.5,
                .y = tab_rect.y + tab_rect.h * 0.5,
                .button = 1,
            } });
            try std.testing.expectEqual(target_tab, gui.active_tab);

            const res = try gui.frame(&settings);
            try std.testing.expect(res.cmds.len > 0);
        }
    }.property, .{});
}
