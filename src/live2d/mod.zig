const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const emotions = @import("emotions.zig");
pub const eye_tracking = @import("eye_tracking.zig");
pub const spring = @import("spring.zig");
pub const model_json = @import("model_json.zig");
pub const cubism_dyn = @import("cubism_dyn.zig");
pub const backend = @import("backend.zig");

pub const Live2dAvatar = backend.Live2dAvatar;
pub const DrawableMesh = backend.DrawableMesh;
pub const AvatarStepResult = backend.AvatarStepResult;

test "live2d submodules integrate end-to-end across model json, emotions, eye tracking, spring, and backend" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            comptime {
                std.testing.refAllDecls(emotions);
                std.testing.refAllDecls(eye_tracking);
                std.testing.refAllDecls(spring);
                std.testing.refAllDecls(model_json);
                std.testing.refAllDecls(cubism_dyn);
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
