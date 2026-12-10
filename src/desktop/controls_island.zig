const std = @import("std");
const prop = @import("prop");
const gui = @import("../gui/mod.zig");

pub const Rect = gui.barebone.Rect;

pub const ButtonId = enum {
    expand,
    drag,
    settings,
    pin,
    fade_on_hover,
    reset_view,
    borderless,
    close,
};

pub const Action = enum {
    none,
    toggle_settings,
    toggle_pin,
    toggle_fade_on_hover,
    reset_view,
    toggle_borderless,
    close_app,
};

pub const ControlsIslandState = struct {
    pub const btn_size: f32 = 32.0;
    pub const gap: f32 = 6.0;
    pub const pad: f32 = 6.0;
    pub const margin: f32 = 12.0;
    pub const drawer_gap: f32 = 8.0;
    pub const auto_collapse_ms: u64 = 1500;

    expanded: bool = false,
    hovered: ?ButtonId = null,
    pressed: ?ButtonId = null,
    fade_on_hover: bool = false,
    cursor_over_island: bool = false,
    visibility: f32 = 0.0,
    avatar_opacity: f32 = 1.0,
    outside_since_ms: ?u64 = null,
    win_w: f32 = 450.0,
    win_h: f32 = 600.0,

    pub fn setWindowSize(self: *ControlsIslandState, w: f32, h: f32) void {
        self.win_w = if (std.math.isFinite(w) and w > 64.0) w else 450.0;
        self.win_h = if (std.math.isFinite(h) and h > 64.0) h else 600.0;
    }

    pub fn mainPillRect(self: *const ControlsIslandState) Rect {
        const w = btn_size + pad * 2.0;
        const h = btn_size * 2.0 + gap + pad * 2.0;
        return .{
            .x = @max(@as(f32, 4.0), self.win_w - margin - w),
            .y = @max(@as(f32, 4.0), self.win_h - margin - h),
            .w = w,
            .h = h,
        };
    }

    pub fn drawerRect(self: *const ControlsIslandState) ?Rect {
        if (!self.expanded) return null;
        const main_r = self.mainPillRect();
        const w = btn_size * 3.0 + gap * 2.0 + pad * 2.0;
        const h = btn_size * 2.0 + gap + pad * 2.0;
        return .{
            .x = @max(@as(f32, 4.0), main_r.x - drawer_gap - w),
            .y = main_r.y,
            .w = w,
            .h = h,
        };
    }

    pub fn buttonRect(self: *const ControlsIslandState, id: ButtonId) ?Rect {
        switch (id) {
            .expand => {
                const mr = self.mainPillRect();
                return .{ .x = mr.x + pad, .y = mr.y + pad, .w = btn_size, .h = btn_size };
            },
            .drag => {
                const mr = self.mainPillRect();
                return .{ .x = mr.x + pad, .y = mr.y + pad + btn_size + gap, .w = btn_size, .h = btn_size };
            },
            .settings, .pin, .fade_on_hover, .reset_view, .borderless, .close => {
                const dr = self.drawerRect() orelse return null;
                const pos: struct { col: f32, row: f32 } = switch (id) {
                    .settings => .{ .col = 0.0, .row = 0.0 },
                    .pin => .{ .col = 1.0, .row = 0.0 },
                    .fade_on_hover => .{ .col = 2.0, .row = 0.0 },
                    .reset_view => .{ .col = 0.0, .row = 1.0 },
                    .borderless => .{ .col = 1.0, .row = 1.0 },
                    .close => .{ .col = 2.0, .row = 1.0 },
                    .expand, .drag => unreachable,
                };
                return .{
                    .x = dr.x + pad + pos.col * (btn_size + gap),
                    .y = dr.y + pad + pos.row * (btn_size + gap),
                    .w = btn_size,
                    .h = btn_size,
                };
            },
        }
    }

    pub fn hitTestButton(self: *const ControlsIslandState, x: f32, y: f32) ?ButtonId {
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return null;
        const order = [_]ButtonId{
            .expand,
            .drag,
            .settings,
            .pin,
            .fade_on_hover,
            .reset_view,
            .borderless,
            .close,
        };
        for (order) |id| {
            if (self.buttonRect(id)) |r| {
                if (r.contains(x, y)) return id;
            }
        }
        return null;
    }

    pub fn isPointInIsland(self: *const ControlsIslandState, x: f32, y: f32) bool {
        if (self.mainPillRect().contains(x, y)) return true;
        if (self.drawerRect()) |dr| {
            if (dr.contains(x, y)) return true;
        }
        return false;
    }

    pub fn isPointInDragHandle(self: *const ControlsIslandState, x: f32, y: f32) bool {
        if (self.buttonRect(.drag)) |dr| {
            return dr.contains(x, y);
        }
        return false;
    }

    pub fn tooltipFor(
        id: ButtonId,
        expanded: bool,
        pinned: bool,
        fade_on_hover: bool,
        borderless: bool,
    ) []const u8 {
        return switch (id) {
            .expand => if (expanded) "Collapse" else "Controls",
            .drag => "Drag Window",
            .settings => "Settings",
            .pin => if (pinned) "Unpin" else "Pin Top",
            .fade_on_hover => if (fade_on_hover) "Fade On" else "Fade Hover",
            .reset_view => "Reset View",
            .borderless => if (borderless) "Show Frame" else "Frameless",
            .close => "Close",
        };
    }

    pub fn onMouseLeave(self: *ControlsIslandState, now_ms: u64) void {
        self.hovered = null;
        self.pressed = null;
        self.cursor_over_island = false;
        if (self.expanded and self.outside_since_ms == null) {
            self.outside_since_ms = now_ms;
        }
    }

    pub fn onMouseMove(self: *ControlsIslandState, x: f32, y: f32, now_ms: u64) void {
        self.hovered = self.hitTestButton(x, y);
        self.cursor_over_island = self.isPointInIsland(x, y);
        if (self.cursor_over_island) {
            self.outside_since_ms = null;
        } else if (self.expanded and self.outside_since_ms == null) {
            self.outside_since_ms = now_ms;
        }
    }

    pub fn onMouseDown(self: *ControlsIslandState, x: f32, y: f32, button: u8, now_ms: u64) bool {
        self.onMouseMove(x, y, now_ms);
        if (!self.isPointInIsland(x, y)) return false;
        if (button == 1) {
            self.pressed = self.hitTestButton(x, y);
        }
        return true;
    }

    pub fn onMouseUp(self: *ControlsIslandState, x: f32, y: f32, button: u8, now_ms: u64) Action {
        self.onMouseMove(x, y, now_ms);
        if (button != 1) return .none;
        const was_pressed = self.pressed;
        self.pressed = null;
        const hit = self.hitTestButton(x, y) orelse return .none;
        if (was_pressed == null or was_pressed.? != hit) return .none;

        return switch (hit) {
            .expand => blk: {
                self.expanded = !self.expanded;
                self.outside_since_ms = null;
                break :blk .none;
            },
            .drag => .none,
            .settings => .toggle_settings,
            .pin => .toggle_pin,
            .fade_on_hover => .toggle_fade_on_hover,
            .reset_view => .reset_view,
            .borderless => .toggle_borderless,
            .close => .close_app,
        };
    }

    pub fn update(
        self: *ControlsIslandState,
        dt_s: f32,
        now_ms: u64,
        cursor_inside_window: bool,
        cursor_over_avatar: bool,
    ) void {
        const dt = if (std.math.isFinite(dt_s) and dt_s > 0.0) @min(dt_s, 0.25) else 0.016;
        if (self.expanded) {
            if (!cursor_inside_window or !self.cursor_over_island) {
                if (self.outside_since_ms == null) {
                    self.outside_since_ms = now_ms;
                }
            } else {
                self.outside_since_ms = null;
            }
            if (self.pressed == null) {
                if (self.outside_since_ms) |since| {
                    if ((now_ms -| since) >= auto_collapse_ms) {
                        self.expanded = false;
                        self.outside_since_ms = null;
                        if (self.hovered) |h| {
                            if (h != .expand and h != .drag) {
                                self.hovered = null;
                            }
                        }
                    }
                }
            }
        } else {
            self.outside_since_ms = null;
        }

        const vis_target: f32 = if (cursor_inside_window or self.expanded or self.pressed != null) 1.0 else 0.0;
        const vis_rate = @min(@as(f32, 1.0), dt * 10.0);
        self.visibility += (vis_target - self.visibility) * vis_rate;

        const should_fade = self.fade_on_hover and
            cursor_inside_window and
            cursor_over_avatar and
            !self.cursor_over_island and
            !self.expanded;
        const op_target: f32 = if (should_fade) 0.25 else 1.0;
        const op_rate = @min(@as(f32, 1.0), dt * 8.0);
        self.avatar_opacity += (op_target - self.avatar_opacity) * op_rate;
    }
};

fn rectsOverlap(a: Rect, b: Rect) bool {
    return a.x < b.x + b.w and a.x + a.w > b.x and a.y < b.y + b.h and a.y + a.h > b.y;
}

test "ControlsIslandState maintains non-overlapping buttons, actions, 1500ms collapse, and fade on hover" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var state: ControlsIslandState = .{};
            const ww = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 300, 1400)));
            const wh = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 300, 1200)));
            state.setWindowSize(ww, wh);

            const expand_r = state.buttonRect(.expand).?;
            try std.testing.expect(state.buttonRect(.settings) == null);

            const ex = expand_r.x + expand_r.w * 0.5;
            const ey = expand_r.y + expand_r.h * 0.5;
            try std.testing.expect(state.onMouseDown(ex, ey, 1, 100));
            try std.testing.expectEqual(Action.none, state.onMouseUp(ex, ey, 1, 120));
            try std.testing.expect(state.expanded);

            const all_btns = [_]ButtonId{
                .expand,
                .drag,
                .settings,
                .pin,
                .fade_on_hover,
                .reset_view,
                .borderless,
                .close,
            };
            for (all_btns, 0..) |b0, i| {
                const r0 = state.buttonRect(b0).?;
                const container = if (i < 2) state.mainPillRect() else state.drawerRect().?;
                try std.testing.expect(r0.x >= container.x and r0.x + r0.w <= container.x + container.w);
                try std.testing.expect(r0.y >= container.y and r0.y + r0.h <= container.y + container.h);
                for (all_btns[i + 1 ..]) |b1| {
                    const r1 = state.buttonRect(b1).?;
                    try std.testing.expect(!rectsOverlap(r0, r1));
                }
            }

            const drag_r = state.buttonRect(.drag).?;
            try std.testing.expect(state.isPointInDragHandle(drag_r.x + 4.0, drag_r.y + 4.0));
            try std.testing.expect(!state.isPointInDragHandle(ex, ey));

            const close_r = state.buttonRect(.close).?;
            try std.testing.expect(state.onMouseDown(close_r.x + 4.0, close_r.y + 4.0, 1, 200));
            try std.testing.expectEqual(Action.close_app, state.onMouseUp(close_r.x + 4.0, close_r.y + 4.0, 1, 220));

            state.onMouseMove(10.0, 10.0, 300);
            state.update(0.016, 1799, true, false);
            try std.testing.expect(state.expanded);
            state.update(0.016, 1800, true, false);
            try std.testing.expect(!state.expanded);

            state.fade_on_hover = true;
            for (0..40) |_| {
                state.update(0.05, 2000, true, true);
            }
            try std.testing.expect(state.avatar_opacity < 0.30);
        }
    }.property, .{});
}
