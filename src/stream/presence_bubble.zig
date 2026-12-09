const std = @import("std");
const prop = @import("prop");

pub const dot_phases: u8 = 8;
pub const dot_cycle_ms: u64 = 1100;
pub const stage_margin: f32 = 6.0;
pub const switch_hysteresis: f32 = 6.0;
pub const side_baseline_ratio: f32 = 0.25;
pub const head_clearance: f32 = 4.0;
pub const decision_settle_ms: f32 = 180.0;
pub const snippet_capacity: usize = 256;

pub const PresenceBubbleState = struct {
    thinking: bool = false,
    unread_count: u32 = 0,
    snippet_buf: [snippet_capacity]u8 = @splat(0),
    snippet_len: usize = 0,
    snippet_age_ms: u64 = 0,
    dwell_ms: u64 = 3500,
    fade_ms: u64 = 500,

    pub fn setSnippet(self: *PresenceBubbleState, text: []const u8) void {
        const len = @min(text.len, self.snippet_buf.len);
        @memcpy(self.snippet_buf[0..len], text[0..len]);
        self.snippet_len = len;
        self.snippet_age_ms = 0;
    }

    pub fn clearSnippet(self: *PresenceBubbleState) void {
        self.snippet_len = 0;
        self.snippet_age_ms = 0;
    }

    pub fn snippetSlice(self: *const PresenceBubbleState) []const u8 {
        const len = @min(self.snippet_len, self.snippet_buf.len);
        return self.snippet_buf[0..len];
    }

    pub fn advanceClock(self: *PresenceBubbleState, delta_ms: u64) void {
        if (self.snippet_len == 0) return;
        self.snippet_age_ms +|= delta_ms;
        if (self.snippet_age_ms >= self.dwell_ms +| self.fade_ms) {
            self.clearSnippet();
        }
    }

    pub fn opacity(self: *const PresenceBubbleState) f32 {
        if (self.thinking or self.unread_count > 0) return 1.0;
        if (self.snippet_len == 0) return 0.0;
        if (self.snippet_age_ms <= self.dwell_ms) return 1.0;
        const fade_elapsed = self.snippet_age_ms - self.dwell_ms;
        if (self.fade_ms == 0 or fade_elapsed >= self.fade_ms) return 0.0;
        const frac = @as(f32, @floatFromInt(fade_elapsed)) / @as(f32, @floatFromInt(self.fade_ms));
        return @max(0.0, 1.0 - frac);
    }
};

pub const PresenceBubbleContent = union(enum) {
    thinking: struct {
        phase: u8,
        animated: bool,
    },
    text: struct {
        slice: []const u8,
        opacity: f32,
    },
    unread: u32,
};

pub fn resolvePresenceBubbleContent(
    state: *const PresenceBubbleState,
    elapsed_ms: u64,
    animated: bool,
) ?PresenceBubbleContent {
    if (state.thinking) {
        if (!animated) {
            return .{ .thinking = .{ .phase = 0, .animated = false } };
        }
        const phase_u64 = ((elapsed_ms % dot_cycle_ms) * dot_phases) / dot_cycle_ms;
        return .{ .thinking = .{ .phase = @intCast(phase_u64), .animated = true } };
    }

    if (state.snippet_len > 0) {
        const alpha = state.opacity();
        if (alpha > 0.0) {
            return .{ .text = .{ .slice = state.snippetSlice(), .opacity = alpha } };
        }
    }

    if (state.unread_count > 0) {
        return .{ .unread = state.unread_count };
    }

    return null;
}

pub fn formatUnreadBadge(count: u32, buf: []u8) []const u8 {
    if (count > 99) {
        return std.fmt.bufPrint(buf, "99+", .{}) catch buf[0..0];
    }
    return std.fmt.bufPrint(buf, "{d}", .{count}) catch buf[0..0];
}

pub const PresenceFrameClock = struct {
    last_ms: ?u64 = null,

    pub fn since(self: *PresenceFrameClock, now_ms: u64) u64 {
        const elapsed = if (self.last_ms) |prev| now_ms -| prev else 0;
        self.last_ms = now_ms;
        return elapsed;
    }

    pub fn reset(self: *PresenceFrameClock) void {
        self.last_ms = null;
    }
};

pub const PlacementPoint = struct {
    x: f32,
    y: f32,
};

pub const PresenceBubbleFollower = struct {
    const max_step_ms: f32 = 1000.0 / 120.0;
    const max_catch_up_ms: f32 = 100.0;
    const stiffness: f32 = 170.0;
    const damping: f32 = 20.0;

    x: f32 = 0.0,
    y: f32 = 0.0,
    velocity_x: f32 = 0.0,
    velocity_y: f32 = 0.0,
    settled: bool = false,

    pub fn reset(self: *PresenceBubbleFollower, x: f32, y: f32) void {
        self.x = x;
        self.y = y;
        self.velocity_x = 0.0;
        self.velocity_y = 0.0;
        self.settled = true;
    }

    pub fn release(self: *PresenceBubbleFollower) void {
        self.settled = false;
    }

    pub fn update(self: *PresenceBubbleFollower, target_x: f32, target_y: f32, delta_ms: f32) PlacementPoint {
        if (!self.settled) {
            self.reset(target_x, target_y);
            return .{ .x = self.x, .y = self.y };
        }

        var remaining_ms = @min(@max(delta_ms, 0.0), max_catch_up_ms);
        while (remaining_ms > 0.0) {
            const step_ms = @min(remaining_ms, max_step_ms);
            const step = step_ms / 1000.0;

            self.velocity_x += ((target_x - self.x) * stiffness - self.velocity_x * damping) * step;
            self.velocity_y += ((target_y - self.y) * stiffness - self.velocity_y * damping) * step;
            self.x += self.velocity_x * step;
            self.y += self.velocity_y * step;

            remaining_ms -= step_ms;
        }
        return .{ .x = self.x, .y = self.y };
    }
};

pub fn smoothTowards(current: f32, target: f32, delta_ms: f32, time_constant_ms: f32) f32 {
    if (time_constant_ms <= 0.0 or delta_ms <= 0.0) return target;
    return current + (target - current) * (1.0 - @exp(-delta_ms / time_constant_ms));
}

pub const PlacementMode = enum {
    above,
    left,
    right,
};

pub const PlacementInput = struct {
    stage_width: f32,
    stage_height: f32,
    head_x: f32,
    head_y: f32,
    head_width: f32,
    head_height: f32,
    bubble_width: f32,
    bubble_height: f32,
    gap: f32 = head_clearance,
};

pub const PlacementResult = struct {
    x: f32,
    y: f32,
    mode: PlacementMode,
};

pub fn choosePresenceBubbleMode(input: PlacementInput, current: ?PlacementMode) PlacementMode {
    const head_left = input.head_x;
    const head_right = input.head_x + input.head_width;

    const room_above = (input.head_y - input.gap) - stage_margin;
    const room_right = input.stage_width - stage_margin - (head_right + input.gap);
    const room_left = (head_left - input.gap) - stage_margin;

    if (room_above >= input.bubble_height + switch_hysteresis) return .above;

    if (current) |cur| {
        const room = switch (cur) {
            .above => room_above,
            .right => room_right,
            .left => room_left,
        };
        const need = if (cur == .above) input.bubble_height else input.bubble_width;
        if (room >= need - switch_hysteresis) return cur;
    }

    return if (room_right >= room_left) .right else .left;
}

pub fn resolvePresenceBubblePlacement(input: PlacementInput, mode: PlacementMode) PlacementResult {
    const head_left = input.head_x;
    const head_right = input.head_x + input.head_width;
    const head_centre = input.head_x + input.head_width * 0.5;

    const box_left: f32 = switch (mode) {
        .above => head_centre - input.bubble_width * 0.5,
        .right => head_right + input.gap,
        .left => head_left - input.gap - input.bubble_width,
    };
    const box_top: f32 = switch (mode) {
        .above => input.head_y - input.gap - input.bubble_height,
        .right, .left => input.head_y + input.head_height * side_baseline_ratio - input.bubble_height,
    };

    const max_left = @max(stage_margin, input.stage_width - stage_margin - input.bubble_width);
    const max_top = @max(stage_margin, input.stage_height - stage_margin - input.bubble_height);

    const clamped_x = @min(@max(box_left, stage_margin), max_left);
    const clamped_y = @min(@max(box_top, stage_margin), max_top);

    return .{
        .x = clamped_x,
        .y = clamped_y,
        .mode = mode,
    };
}

pub const HeadBox = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,
};

pub const BubbleFrame = struct {
    x: f32,
    y: f32,
    mode: PlacementMode,
    content: PresenceBubbleContent,
};

pub const PresenceBubbleAdvancer = struct {
    follower: PresenceBubbleFollower = .{},
    placement_mode: ?PlacementMode = null,
    decision_head: ?HeadBox = null,
    elapsed_ms: u64 = 0,

    pub fn release(self: *PresenceBubbleAdvancer) void {
        self.follower.release();
        self.decision_head = null;
        self.placement_mode = null;
    }

    pub fn advance(
        self: *PresenceBubbleAdvancer,
        state: *PresenceBubbleState,
        delta_ms: u64,
        animated: bool,
        stage_width: f32,
        stage_height: f32,
        bubble_width: f32,
        bubble_height: f32,
        head_opt: ?HeadBox,
    ) ?BubbleFrame {
        self.elapsed_ms +|= delta_ms;
        state.advanceClock(delta_ms);

        const content = resolvePresenceBubbleContent(state, self.elapsed_ms, animated) orelse {
            self.release();
            return null;
        };
        const head = head_opt orelse {
            self.release();
            return null;
        };

        const delta_f = @as(f32, @floatFromInt(delta_ms));
        self.decision_head = if (self.decision_head) |prev| .{
            .x = smoothTowards(prev.x, head.x, delta_f, decision_settle_ms),
            .y = smoothTowards(prev.y, head.y, delta_f, decision_settle_ms),
            .width = smoothTowards(prev.width, head.width, delta_f, decision_settle_ms),
            .height = smoothTowards(prev.height, head.height, delta_f, decision_settle_ms),
        } else head;

        const d_head = self.decision_head.?;
        const mode = choosePresenceBubbleMode(.{
            .stage_width = stage_width,
            .stage_height = stage_height,
            .head_x = d_head.x,
            .head_y = d_head.y,
            .head_width = d_head.width,
            .head_height = d_head.height,
            .bubble_width = bubble_width,
            .bubble_height = bubble_height,
            .gap = head_clearance,
        }, self.placement_mode);
        self.placement_mode = mode;

        const placement = resolvePresenceBubblePlacement(.{
            .stage_width = stage_width,
            .stage_height = stage_height,
            .head_x = head.x,
            .head_y = head.y,
            .head_width = head.width,
            .head_height = head.height,
            .bubble_width = bubble_width,
            .bubble_height = bubble_height,
            .gap = head_clearance,
        }, mode);

        const settled = self.follower.update(placement.x, placement.y, delta_f);
        return .{
            .x = settled.x,
            .y = settled.y,
            .mode = mode,
            .content = content,
        };
    }
};

test "presence bubble placement clamps to stage edges across arbitrary inputs" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const stage_w: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 120, 1920));
            const stage_h: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 120, 1080));
            const bubble_w: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 32, 240));
            const bubble_h: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 20, 120));
            const head_x: f32 = @floatFromInt(smith.valueRangeAtMost(i16, -200, 2000));
            const head_y: f32 = @floatFromInt(smith.valueRangeAtMost(i16, -200, 1200));

            const input: PlacementInput = .{
                .stage_width = stage_w,
                .stage_height = stage_h,
                .head_x = head_x,
                .head_y = head_y,
                .head_width = 80.0,
                .head_height = 90.0,
                .bubble_width = bubble_w,
                .bubble_height = bubble_h,
            };
            const mode = choosePresenceBubbleMode(input, null);
            const res = resolvePresenceBubblePlacement(input, mode);
            try std.testing.expect(std.math.isFinite(res.x));
            try std.testing.expect(std.math.isFinite(res.y));
            try std.testing.expect(res.x >= stage_margin);
            try std.testing.expect(res.y >= stage_margin);
            if (stage_w >= bubble_w + stage_margin * 2.0) {
                try std.testing.expect(res.x + bubble_w <= stage_w - stage_margin + 0.01);
            }
            if (stage_h >= bubble_h + stage_margin * 2.0) {
                try std.testing.expect(res.y + bubble_h <= stage_h - stage_margin + 0.01);
            }
        }
    }.property, .{});
}

test "presence bubble dwell fade clock and thinking precedence operate cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var state: PresenceBubbleState = .{
                .dwell_ms = 100,
                .fade_ms = 50,
            };
            state.setSnippet("hello world");
            try std.testing.expect(resolvePresenceBubbleContent(&state, 0, true).? == .text);

            state.thinking = smith.value(bool);
            if (state.thinking) {
                const c = resolvePresenceBubbleContent(&state, 550, true).?;
                try std.testing.expect(c == .thinking);
                try std.testing.expect(c.thinking.phase < dot_phases);
            } else {
                state.advanceClock(125);
                const c = resolvePresenceBubbleContent(&state, 0, true).?;
                try std.testing.expect(c == .text);
                try std.testing.expect(c.text.opacity > 0.0 and c.text.opacity < 1.0);
                state.advanceClock(30);
                try std.testing.expect(resolvePresenceBubbleContent(&state, 0, true) == null);
            }

            var clock: PresenceFrameClock = .{};
            try std.testing.expectEqual(@as(u64, 0), clock.since(100));
            try std.testing.expectEqual(@as(u64, 16), clock.since(116));

            var badge_buf: [8]u8 = undefined;
            try std.testing.expectEqualStrings("99+", formatUnreadBadge(150, &badge_buf));
        }
    }.property, .{});
}
