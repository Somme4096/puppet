const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const frame_pacer = @import("frame_pacer.zig");
pub const sdl3_abi = @import("sdl3_abi.zig");
pub const controls_island = @import("controls_island.zig");
pub const sdl3_app = @import("sdl3_app.zig");

test "desktop tight viewport and pass-through hit testing uphold invariants" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            comptime {
                std.testing.refAllDecls(controls_island);
            }
            var pts: [6][2]f32 = undefined;
            for (&pts) |*p| {
                p[0] = @floatFromInt(smith.valueRangeAtMost(i16, -80, 440));
                p[1] = @floatFromInt(smith.valueRangeAtMost(i16, -80, 560));
            }
            const vp = frame_pacer.computeTightViewport(&pts, 8.0, 360.0, 480.0);
            try std.testing.expect(vp.valid);
            try std.testing.expect(vp.x >= 0.0 and vp.y >= 0.0);
            try std.testing.expect(vp.w >= 0.0 and vp.h >= 0.0);
            try std.testing.expect(vp.x + vp.w <= 360.0 + 0.001);
            try std.testing.expect(vp.y + vp.h <= 480.0 + 0.001);

            const bounds = frame_pacer.computeTightBounds(&pts, 8.0, 360.0, 480.0);
            const alpha = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;
            const thresh = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 1, 95))) / 100.0;
            const pass_forced = frame_pacer.shouldPassThrough(.{
                .click_through = true,
                .alpha_threshold = thresh,
                .pixel_alpha = alpha,
                .bounds = bounds,
                .x = vp.x,
                .y = vp.y,
            });
            try std.testing.expect(pass_forced);

            const pass_outside = frame_pacer.shouldPassThrough(.{
                .click_through = false,
                .alpha_threshold = thresh,
                .pixel_alpha = 1.0,
                .bounds = bounds,
                .x = -20.0,
                .y = -20.0,
            });
            try std.testing.expect(pass_outside);
        }
    }.property, .{});
}

test "desktop sdl3 window flags and hit test callback handle transparent borderless windows" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var win_cfg: core.settings.WindowSettings = .{};
            win_cfg.borderless = smith.value(bool);
            win_cfg.always_on_top = smith.value(bool);
            win_cfg.click_through = smith.value(bool);

            const flags = sdl3_app.buildAvatarWindowFlags(win_cfg);
            try std.testing.expect((flags & sdl3_abi.SDL_WINDOW_TRANSPARENT) != 0);
            try std.testing.expectEqual(win_cfg.borderless, (flags & sdl3_abi.SDL_WINDOW_BORDERLESS) != 0);
            try std.testing.expectEqual(win_cfg.always_on_top, (flags & sdl3_abi.SDL_WINDOW_ALWAYS_ON_TOP) != 0);

            const gpa = std.testing.allocator;
            var verts: std.ArrayList(sdl3_abi.SDL_Vertex) = .empty;
            defer verts.deinit(gpa);
            var indices: std.ArrayList(c_int) = .empty;
            defer indices.deinit(gpa);
            var pts: std.ArrayList([2]f32) = .empty;
            defer pts.deinit(gpa);

            const hit_state = try sdl3_app.buildFallbackPuppetGeometry(
                gpa,
                .{},
                smith.value(core.avatar.Emotion),
                win_cfg,
                .{},
                &verts,
                &indices,
                &pts,
            );
            const pt: sdl3_abi.SDL_Point = .{
                .x = @intFromFloat(@round(hit_state.head_cx)),
                .y = @intFromFloat(@round(hit_state.head_cy)),
            };
            const res = sdl3_app.hitTestCallback(null, &pt, @ptrCast(@constCast(&hit_state)));
            if (win_cfg.click_through) {
                try std.testing.expectEqual(sdl3_abi.SDL_HitTestResult.normal, res);
            } else {
                try std.testing.expectEqual(sdl3_abi.SDL_HitTestResult.draggable, res);
            }

            const far_pt: sdl3_abi.SDL_Point = .{ .x = -100, .y = -100 };
            try std.testing.expectEqual(
                sdl3_abi.SDL_HitTestResult.normal,
                sdl3_app.hitTestCallback(null, &far_pt, @ptrCast(@constCast(&hit_state))),
            );
        }
    }.property, .{});
}
