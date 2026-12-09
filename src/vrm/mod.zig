const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const gltf = @import("gltf.zig");
pub const expression = @import("expression.zig");
pub const spring_bone = @import("spring_bone.zig");
pub const animation = @import("animation.zig");
pub const backend = @import("backend.zig");

test "vrm end-to-end synthetic GLB expression spring bone and camera pipeline" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const stiffness = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 20, 300))) / 100.0;
            const blink_suppress = smith.value(bool);

            var bin: [36]u8 = undefined;
            const verts = [_]f32{ -0.25, 1.2, 0.0, 0.25, 1.2, 0.0, 0.0, 1.7, 0.0 };
            for (verts, 0..) |f, i| {
                std.mem.writeInt(u32, bin[i * 4 ..][0..4], @bitCast(f), .little);
            }

            const json = try std.fmt.allocPrint(
                gpa,
                "{{\"asset\":{{\"version\":\"2.0\"}},\"scene\":0,\"scenes\":[{{\"nodes\":[0]}}],\"nodes\":[{{\"name\":\"hips\",\"children\":[1,2]}},{{\"name\":\"head\",\"mesh\":0,\"translation\":[0,1.4,0]}},{{\"name\":\"ribbon\",\"translation\":[0,1.3,-0.1]}}],\"meshes\":[{{\"primitives\":[{{\"attributes\":{{\"POSITION\":0}}}}]}}],\"bufferViews\":[{{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36}}],\"accessors\":[{{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"}}],\"extensions\":{{\"VRMC_vrm\":{{\"specVersion\":\"1.0\",\"meta\":{{\"name\":\"E2E\"}},\"humanoid\":{{\"humanBones\":{{\"hips\":{{\"node\":0}},\"head\":{{\"node\":1}}}}}},\"expressions\":{{\"preset\":{{\"happy\":{{\"morphTargetBinds\":[{{\"node\":1,\"index\":0,\"weight\":1.0}}]}}}}}}}},\"VRMC_springBone\":{{\"colliders\":[{{\"node\":1,\"shape\":{{\"capsule\":{{\"offset\":[0,0,0],\"tail\":[0,0.2,0],\"radius\":0.1}}}}}}],\"colliderGroups\":[{{\"colliders\":[0]}}],\"springs\":[{{\"name\":\"ribbon\",\"joints\":[{{\"node\":2,\"hitRadius\":0.02,\"stiffness\":{d:.2},\"gravityPower\":0.4,\"gravityDir\":[0,-1,0],\"dragForce\":0.5}}],\"colliderGroups\":[0]}}]}}}}}}",
                .{stiffness},
            );
            defer gpa.free(json);

            const glb = try gltf.buildSyntheticGlb(gpa, json, &bin);
            defer gpa.free(glb);

            var avatar = try backend.VrmAvatar.init(gpa, core.settings.AppSettings.default());
            defer avatar.deinit();
            try avatar.loadGlb(glb);

            const pose = try avatar.step(.{
                .dt = 1.0 / 60.0,
                .emotion = .happy,
                .activity = .talking,
                .vowels = .{ .a = 0.8 },
                .speech_active = !blink_suppress,
            });
            try std.testing.expect(pose.isFinite());

            const tris = try avatar.projectTriangles(360.0, 480.0);
            try std.testing.expectEqual(@as(usize, 1), tris.len);

            var blink_ctrl: animation.BlinkController = .{};
            const bw = blink_ctrl.update(0.05, blink_suppress);
            try std.testing.expect(bw >= 0.0 and bw <= 1.0);

            const resolved = spring_bone.resolveCollider(.{ 0.0, 0.0, 0.0 }, 0.02, .{
                .kind = .sphere,
                .world_head = .{ 0.0, 0.0, 0.0 },
                .radius = 0.05,
            });
            try std.testing.expect(gltf.vec3Len(resolved) >= 0.069);
            try std.testing.expect(expression.easeInOutCubic(0.5) >= 0.49);
        }
    }.property, .{ .trials = 48 });
}
