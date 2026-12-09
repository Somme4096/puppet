const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const font5x7 = @import("font5x7.zig");
pub const barebone = @import("barebone.zig");

test "gui draw commands remain strictly within panel bounds with finite coordinates" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var gui: barebone.GuiState = .init(gpa);
            defer gui.deinit();

            const pw: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 320, 960));
            const ph: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 380, 960));
            gui.setPanelSize(pw, ph);
            gui.active_tab = smith.value(barebone.Tab);

            var settings: core.settings.AppSettings = .default();
            settings.model.kind = smith.value(core.avatar.AvatarModelType);
            settings.motion.magic_profile = smith.value(core.settings.MagicProfile);
            settings.acp.mode = smith.value(core.settings.AcpMode);
            settings.acp.protocol = smith.value(core.settings.AcpProtocolPreference);
            settings.model.setModelPath("assets/models/avatar.model3.json");
            settings.acp.setCommand("opencode acp");

            const mx: f32 = @floatFromInt(smith.valueRangeAtMost(i16, -40, 1000));
            const my: f32 = @floatFromInt(smith.valueRangeAtMost(i16, -40, 1000));
            gui.handleEvent(&settings, .{ .mouse_move = .{ .x = mx, .y = my } });

            const res = try gui.frame(&settings);
            try std.testing.expect(res.cmds.len > 0);
            for (res.cmds) |cmd| {
                switch (cmd) {
                    .fill_rect => |r| {
                        try std.testing.expect(r.rect.isValid());
                        try std.testing.expect(r.rect.x >= 0.0 and r.rect.y >= 0.0);
                        try std.testing.expect(r.rect.x + r.rect.w <= pw + 0.001);
                        try std.testing.expect(r.rect.y + r.rect.h <= ph + 0.001);
                    },
                    .stroke_rect => |r| {
                        try std.testing.expect(r.rect.isValid());
                        try std.testing.expect(std.math.isFinite(r.thickness) and r.thickness > 0.0);
                        try std.testing.expect(r.rect.x >= 0.0 and r.rect.y >= 0.0);
                        try std.testing.expect(r.rect.x + r.rect.w <= pw + 0.001);
                        try std.testing.expect(r.rect.y + r.rect.h <= ph + 0.001);
                    },
                    .text => |t| {
                        try std.testing.expect(std.math.isFinite(t.x) and std.math.isFinite(t.y));
                        try std.testing.expect(std.math.isFinite(t.scale) and t.scale > 0.0);
                        try std.testing.expect(t.x >= 0.0 and t.y >= 0.0);
                        const tw = font5x7.measureTextWidth(t.text, t.scale);
                        const th = font5x7.measureTextHeight(t.scale);
                        try std.testing.expect(t.x + tw <= pw + 0.01);
                        try std.testing.expect(t.y + th <= ph + 0.01);
                    },
                }
            }
        }
    }.property, .{});
}

test "gui sliders clamp dragged values and toggles flip state" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var gui: barebone.GuiState = .init(gpa);
            defer gui.deinit();

            var settings: core.settings.AppSettings = .default();
            gui.setPanelSize(480.0, 560.0);

            const inner_x: f32 = 18.0;
            const inner_w: f32 = 444.0;
            const track_w = @max(60.0, inner_w * 0.44);
            const track_x = inner_x + inner_w - 46.0 - 6.0 - track_w;
            const scale_y: f32 = 128.0 + 8.0;

            gui.handleEvent(&settings, .{ .mouse_down = .{ .x = track_x + track_w * 0.5, .y = scale_y, .button = 1 } });
            const drag_x: f32 = @floatFromInt(smith.valueRangeAtMost(i16, -500, 1200));
            gui.handleEvent(&settings, .{ .mouse_move = .{ .x = drag_x, .y = scale_y } });
            gui.handleEvent(&settings, .{ .mouse_up = .{ .x = drag_x, .y = scale_y, .button = 1 } });

            try std.testing.expect(settings.model.scale >= 0.25 and settings.model.scale <= 4.0);
            try std.testing.expect(gui.dirty);

            const motion_tab = gui.tabButtonRect(.motion);
            gui.handleEvent(&settings, .{ .mouse_down = .{ .x = motion_tab.x + 4.0, .y = motion_tab.y + 4.0, .button = 1 } });
            gui.handleEvent(&settings, .{ .mouse_up = .{ .x = motion_tab.x + 4.0, .y = motion_tab.y + 4.0, .button = 1 } });
            try std.testing.expectEqual(barebone.Tab.motion, gui.active_tab);

            const before_blink = settings.motion.auto_blink;
            gui.handleEvent(&settings, .{ .mouse_down = .{ .x = inner_x + 12.0, .y = 58.0, .button = 1 } });
            gui.handleEvent(&settings, .{ .mouse_up = .{ .x = inner_x + 12.0, .y = 58.0, .button = 1 } });
            try std.testing.expectEqual(!before_blink, settings.motion.auto_blink);
        }
    }.property, .{});
}

test "gui cycle selectors text editing emotions and save reset close actions work" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var gui: barebone.GuiState = .init(gpa);
            defer gui.deinit();

            var settings: core.settings.AppSettings = .default();
            gui.setPanelSize(480.0, 560.0);

            gui.handleEvent(&settings, .{ .mouse_down = .{ .x = 400.0, .y = 60.0, .button = 1 } });
            gui.handleEvent(&settings, .{ .mouse_up = .{ .x = 400.0, .y = 60.0, .button = 1 } });
            try std.testing.expectEqual(core.avatar.AvatarModelType.vrm, settings.model.kind);

            gui.handleEvent(&settings, .{ .mouse_down = .{ .x = 340.0, .y = 86.0, .button = 1 } });
            gui.handleEvent(&settings, .{ .mouse_up = .{ .x = 340.0, .y = 86.0, .button = 1 } });
            try std.testing.expectEqual(barebone.TextField.model_path, gui.focused_field);

            const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789/_-.";
            var buf: [24]u8 = undefined;
            const len = smith.valueRangeAtMost(u8, 1, 24);
            for (buf[0..len]) |*slot| {
                slot.* = alphabet[smith.valueRangeAtMost(u8, 0, @intCast(alphabet.len - 1))];
            }
            gui.handleEvent(&settings, .{ .text_input = buf[0..len] });
            try std.testing.expectEqualStrings(buf[0..len], settings.model.modelPath());

            gui.handleEvent(&settings, .{ .key_down = .backspace });
            try std.testing.expectEqualStrings(buf[0 .. len - 1], settings.model.modelPath());

            const emo = smith.value(core.avatar.Emotion);
            const emo_rect = gui.emotionButtonRect(emo);
            gui.handleEvent(&settings, .{ .mouse_down = .{ .x = emo_rect.x + 2.0, .y = emo_rect.y + 2.0, .button = 1 } });
            gui.handleEvent(&settings, .{ .mouse_up = .{ .x = emo_rect.x + 2.0, .y = emo_rect.y + 2.0, .button = 1 } });

            const save_rect = gui.actionButtonRect(.save);
            gui.handleEvent(&settings, .{ .mouse_down = .{ .x = save_rect.x + 4.0, .y = save_rect.y + 4.0, .button = 1 } });
            gui.handleEvent(&settings, .{ .mouse_up = .{ .x = save_rect.x + 4.0, .y = save_rect.y + 4.0, .button = 1 } });

            const save_res = try gui.frame(&settings);
            try std.testing.expectEqual(barebone.Action.save, save_res.action);
            try std.testing.expectEqual(@as(?core.avatar.Emotion, emo), save_res.preview_emotion);
            try std.testing.expect(!save_res.dirty);

            const reset_rect = gui.actionButtonRect(.reset);
            gui.handleEvent(&settings, .{ .mouse_down = .{ .x = reset_rect.x + 4.0, .y = reset_rect.y + 4.0, .button = 1 } });
            gui.handleEvent(&settings, .{ .mouse_up = .{ .x = reset_rect.x + 4.0, .y = reset_rect.y + 4.0, .button = 1 } });
            const reset_res = try gui.frame(&settings);
            try std.testing.expectEqual(barebone.Action.reset, reset_res.action);
            try std.testing.expectEqualStrings("", settings.model.modelPath());
            try std.testing.expectEqual(core.avatar.AvatarModelType.live2d, settings.model.kind);
        }
    }.property, .{});
}
