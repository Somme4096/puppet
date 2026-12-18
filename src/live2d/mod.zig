const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const emotions = @import("emotions.zig");
pub const eye_tracking = @import("eye_tracking.zig");
pub const spring = @import("spring.zig");
pub const model_json = @import("model_json.zig");
pub const sdk_assets = @import("sdk_assets.zig");
pub const cubism_dyn = @import("cubism_dyn.zig");
pub const png = @import("png.zig");
pub const physics = @import("physics.zig");
pub const backend = @import("backend.zig");

pub const Live2dAvatar = backend.Live2dAvatar;
pub const DrawableMesh = backend.DrawableMesh;
pub const RenderScene = backend.RenderScene;
pub const AvatarStepResult = backend.AvatarStepResult;

test "live2d submodules integrate end-to-end across model json, emotions, eye tracking, spring, and backend" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            comptime {
                std.testing.refAllDecls(emotions);
                std.testing.refAllDecls(eye_tracking);
                std.testing.refAllDecls(spring);
                std.testing.refAllDecls(model_json);
                std.testing.refAllDecls(sdk_assets);
                std.testing.refAllDecls(cubism_dyn);
                std.testing.refAllDecls(png);
                std.testing.refAllDecls(physics);
                std.testing.refAllDecls(backend);
            }

            const gpa = std.testing.allocator;
            var avatar = Live2dAvatar.init(gpa, smith.value(u64));
            defer avatar.deinit();

            const model_bytes =
                \\{"Version":3,"FileReferences":{"Moc":"model.moc3","Textures":["tex.png"]},"HitAreas":[{"Id":"Head","Name":"Head"}]}
            ;
            try avatar.loadModel3Json(model_bytes);

            const motion_bytes =
                \\{"Version":3,"Meta":{"Duration":1.0,"Fps":30.0,"Loop":true},"Curves":[{"Target":"Parameter","Id":"ParamAngleX","Segments":[0.0,0.0,0,1.0,15.0]}]}
            ;
            try avatar.loadMotion3Json(motion_bytes);

            const exp_bytes =
                \\{"Type":"Live2D Expression","Parameters":[{"Id":"ParamMouthForm","Value":0.8,"Blend":"Overwrite"}]}
            ;
            try avatar.loadExp3Json("happy", "happy.exp3.json", exp_bytes);

            const fit = avatar.fitToViewport(1.0);
            try std.testing.expect(fit.scale > 0.0 and std.math.isFinite(fit.scale));

            const emotion = smith.value(core.avatar.Emotion);
            const res = try avatar.step(.{
                .dt = 0.016,
                .emotion = emotion,
                .activity = smith.value(core.avatar.ActivityState),
                .vowels = .{ .a = 0.6, .i = 0.2 },
                .gaze = .{ .x = 0.3, .y = -0.2, .active = true },
                .beat_pulse = 1.0,
                .speech_active = smith.value(bool),
            });
            try std.testing.expect(res.pose.isFinite());
            try std.testing.expect(res.head_rect != null);
        }
    }.property, .{});
}

test "Hiyori Live2D sample model loads textures, pose, idle motion, and clipping masks when fetched" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;
            const model_path = "assets/live2d/Hiyori/Hiyori.model3.json";
            std.Io.Dir.cwd().access(io, model_path, .{}) catch return;

            var avatar = Live2dAvatar.init(gpa, smith.value(u64));
            defer avatar.deinit();

            if (!avatar.tryLoadCubismCore(null)) return;

            try avatar.loadModelFromFile(io, model_path);
            try std.testing.expect(avatar.pose_doc != null);
            try std.testing.expectEqual(@as(usize, 2), avatar.textures.items.len);
            try std.testing.expectEqual(@as(u32, 2048), avatar.textures.items[0].width);
            try std.testing.expectEqual(@as(u32, 2048), avatar.textures.items[0].height);
            try std.testing.expectEqual(@as(u32, 2048), avatar.textures.items[1].width);
            try std.testing.expectEqual(@as(u32, 2048), avatar.textures.items[1].height);

            const emo = smith.value(core.avatar.Emotion);
            const res = try avatar.step(.{
                .dt = 0.016,
                .emotion = emo,
                .gaze = .{ .x = 0.4, .y = -0.2, .active = true },
                .vowels = .{ .a = 0.6 },
                .speech_active = true,
            });
            try std.testing.expect(res.using_cubism_core);
            try std.testing.expect(res.drawables.len > 100 and res.drawables.len < 125);

            const scene = avatar.renderScene();
            try std.testing.expect(scene.canvas.width > 0.5 and std.math.isFinite(scene.canvas.width));
            try std.testing.expect(scene.canvas.height > 0.5 and std.math.isFinite(scene.canvas.height));

            var masked_count: usize = 0;
            for (scene.drawables) |d| {
                if (d.masks.len > 0) masked_count += 1;
                for (d.masks) |m| {
                    try std.testing.expect(m >= 0);
                    try std.testing.expect(@as(usize, @intCast(m)) < scene.all_drawables.len);
                }
                for (d.positions) |p| {
                    try std.testing.expect(std.math.isFinite(p.x) and std.math.isFinite(p.y));
                }
                for (d.uvs) |uv| {
                    try std.testing.expect(std.math.isFinite(uv.x) and std.math.isFinite(uv.y));
                }
            }
            try std.testing.expect(masked_count >= 8);
        }
    }.property, .{ .trials = 1 });
}
