const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const click_through = @import("click_through.zig");
pub const frame_pacer = @import("frame_pacer.zig");
pub const sdl3_abi = @import("sdl3_abi.zig");
pub const sdl3_app = @import("sdl3_app.zig");

comptime {
    _ = click_through;
}

test "desktop tight viewport and pass-through hit testing uphold invariants" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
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

            const hit_state: sdl3_app.HitTestState = .{
                .width = 450.0,
                .height = 600.0,
                .click_through = win_cfg.click_through,
                .borderless = win_cfg.borderless,
                .bounds = .{ .min_x = 60.0, .min_y = 60.0, .max_x = 390.0, .max_y = 540.0, .valid = true },
            };
            const edge_pt: sdl3_abi.SDL_Point = .{ .x = 2, .y = 2 };
            const edge_res = sdl3_app.hitTestCallback(null, &edge_pt, @ptrCast(@constCast(&hit_state)));
            if (win_cfg.borderless and !win_cfg.click_through) {
                try std.testing.expectEqual(sdl3_abi.SDL_HitTestResult.resize_topleft, edge_res);
            } else {
                try std.testing.expectEqual(sdl3_abi.SDL_HitTestResult.normal, edge_res);
            }

            const center_pt: sdl3_abi.SDL_Point = .{ .x = 225, .y = 300 };
            try std.testing.expectEqual(
                sdl3_abi.SDL_HitTestResult.normal,
                sdl3_app.hitTestCallback(null, &center_pt, @ptrCast(@constCast(&hit_state))),
            );
            try std.testing.expectEqual(win_cfg.click_through, hit_state.shouldPassThroughAt(225, 300));
            try std.testing.expect(hit_state.shouldPassThroughAt(-100, -100));

            const far_pt: sdl3_abi.SDL_Point = .{ .x = -100, .y = -100 };
            try std.testing.expectEqual(
                sdl3_abi.SDL_HitTestResult.normal,
                sdl3_app.hitTestCallback(null, &far_pt, @ptrCast(@constCast(&hit_state))),
            );
        }
    }.property, .{});
}
