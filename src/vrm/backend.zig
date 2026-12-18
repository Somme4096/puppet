const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const gltf = @import("gltf.zig");
const expression = @import("expression.zig");
const spring_bone = @import("spring_bone.zig");
const animation = @import("animation.zig");

pub const ProjectedTriangle = struct {
    p0: [2]f32,
    p1: [2]f32,
    p2: [2]f32,
    color: [4]u8,
    depth: f32,
};

pub const VrmAvatar = struct {
    gpa: std.mem.Allocator,
    asset: ?gltf.VrmAsset = null,
    expression_mgr: expression.ExpressionManager = .{},
    emote: expression.VrmEmoteController,
    lip_sync: animation.VrmLipSyncBridge = .{},
    blink: animation.BlinkController = .{},
    saccades: animation.IdleEyeSaccades = .{},
    breathing: animation.IdleBreathing = .{},
    look_at: animation.LookAtController = .{
        .max_yaw_deg = 30.0,
        .max_pitch_up_deg = 20.0,
        .max_pitch_down_deg = 20.0,
    },
    spring_world: ?spring_bone.SpringWorld = null,
    camera: animation.CameraController = .{},
    view_control: animation.ViewControlState = .{},
    tracking_mode: animation.TrackingMode = .mouse,
    last_emotion: core.avatar.Emotion = .neutral,
    has_set_emotion: bool = false,
    node_world_matrices: []gltf.Mat4 = &.{},
    projected_triangles: std.ArrayList(ProjectedTriangle) = .empty,
    hit_spheres: [3]animation.HitSphere = .{
        .{ .center = .{ 0.0, 1.46, -0.10 }, .radius = 0.14, .zone = .face },
        .{ .center = .{ 0.0, 1.46, 0.0 }, .radius = 0.22, .zone = .head },
        .{ .center = .{ 0.0, 1.02, 0.0 }, .radius = 0.34, .zone = .body },
    },
    last_pose: core.avatar.AvatarPoseOutput = .{},

    pub fn init(gpa: std.mem.Allocator, maybe_settings: ?core.settings.AppSettings) !VrmAvatar {
        var mgr: expression.ExpressionManager = .{};
        errdefer mgr.deinit(gpa);

        const default_exprs = [_][]const u8{
            "neutral",   "happy", "sad",       "angry",      "surprised", "think",
            "relaxed",   "blink", "blinkLeft", "blinkRight", "aa",        "ee",
            "ih",        "oh",    "ou",        "lookUp",     "lookDown",  "lookLeft",
            "lookRight",
        };
        for (default_exprs) |name| {
            try mgr.registerExpression(gpa, name);
        }

        var emote = try expression.VrmEmoteController.init(gpa);
        errdefer emote.deinit(gpa);

        var avatar: VrmAvatar = .{
            .gpa = gpa,
            .expression_mgr = mgr,
            .emote = emote,
        };

        if (maybe_settings) |settings| {
            avatar.camera.distance = core.avatar.clampRange(settings.model.camera_distance, 0.25, 10.0);
            avatar.camera.fov_deg = core.avatar.clampRange(settings.model.camera_fov_deg, 10.0, 120.0);
            avatar.view_control.set(.camera_distance, avatar.camera.distance);
            avatar.view_control.set(.camera_fov, avatar.camera.fov_deg);
            avatar.view_control.set(.x, settings.model.offset_x);
            avatar.view_control.set(.y, settings.model.offset_y);
        }

        return avatar;
    }

    pub fn deinit(self: *VrmAvatar) void {
        self.unloadModel();
        self.projected_triangles.deinit(self.gpa);
        self.emote.deinit(self.gpa);
        self.expression_mgr.deinit(self.gpa);
    }

    pub fn unloadModel(self: *VrmAvatar) void {
        if (self.spring_world) |*sw| {
            sw.deinit(self.gpa);
            self.spring_world = null;
        }
        if (self.asset) |*a| {
            a.deinit();
            self.asset = null;
        }
        if (self.node_world_matrices.len > 0) {
            self.gpa.free(self.node_world_matrices);
            self.node_world_matrices = &.{};
        }
        self.projected_triangles.clearRetainingCapacity();
    }

    pub fn loadGlb(self: *VrmAvatar, glb_bytes: []const u8) !void {
        var new_asset = try gltf.parseGlb(self.gpa, glb_bytes);
        errdefer new_asset.deinit();

        try validateRenderableMesh(self.gpa, &new_asset);

        const new_mats = try self.gpa.alloc(gltf.Mat4, new_asset.nodes.len);
        errdefer self.gpa.free(new_mats);
        new_asset.computeWorldMatrices(new_mats);

        var new_spring: ?spring_bone.SpringWorld = null;
        if (new_asset.spring_chains.len > 0) {
            new_spring = try spring_bone.SpringWorld.initFromAsset(self.gpa, &new_asset, new_mats);
        }
        errdefer if (new_spring) |*sw| sw.deinit(self.gpa);

        for (new_asset.expressions) |expr| {
            try self.expression_mgr.registerExpression(self.gpa, expr.name);
        }

        if (self.spring_world) |*sw| sw.deinit(self.gpa);
        if (self.asset) |*a| a.deinit();
        if (self.node_world_matrices.len > 0) self.gpa.free(self.node_world_matrices);

        self.asset = new_asset;
        self.node_world_matrices = new_mats;
        self.spring_world = new_spring;

        const bounds = self.computeModelBounds();
        self.camera.frameModel(bounds.min, bounds.max);
        self.view_control.set(.camera_distance, self.camera.distance);
        self.updateHitSpheresFromSkeleton();
    }

    fn computeModelBounds(self: *const VrmAvatar) struct { min: gltf.Vec3, max: gltf.Vec3 } {
        const asset = self.asset orelse return .{
            .min = .{ -0.35, 0.0, -0.25 },
            .max = .{ 0.35, 1.65, 0.25 },
        };

        var min_v: gltf.Vec3 = .{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) };
        var max_v: gltf.Vec3 = .{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
        var any_point = false;

        for (asset.nodes, 0..) |node, node_idx| {
            const world = if (node_idx < self.node_world_matrices.len) self.node_world_matrices[node_idx] else gltf.mat4Identity();
            if (node.mesh) |mesh_idx| {
                if (mesh_idx < asset.meshes.len) {
                    for (asset.meshes[mesh_idx].primitives) |prim| {
                        if (prim.positions_accessor) |pos_acc| {
                            const pts = asset.readAccessorVec3(self.gpa, pos_acc) catch continue;
                            defer self.gpa.free(pts);
                            for (pts) |pt| {
                                const wp = gltf.mat4TransformPoint(world, pt);
                                if (!gltf.vec3IsFinite(wp)) continue;
                                any_point = true;
                                for (0..3) |k| {
                                    min_v[k] = @min(min_v[k], wp[k]);
                                    max_v[k] = @max(max_v[k], wp[k]);
                                }
                            }
                        }
                    }
                }
            } else if (node_idx < self.node_world_matrices.len) {
                const p = gltf.mat4Translation(world);
                if (gltf.vec3IsFinite(p)) {
                    any_point = true;
                    for (0..3) |k| {
                        min_v[k] = @min(min_v[k], p[k]);
                        max_v[k] = @max(max_v[k], p[k]);
                    }
                }
            }
        }

        if (!any_point) {
            return .{ .min = .{ -0.35, 0.0, -0.25 }, .max = .{ 0.35, 1.65, 0.25 } };
        }
        return .{ .min = min_v, .max = max_v };
    }

    fn updateHitSpheresFromSkeleton(self: *VrmAvatar) void {
        const asset = self.asset orelse return;
        if (asset.humanoid.getNode(.head)) |head_idx| {
            if (head_idx < self.node_world_matrices.len) {
                const hp = gltf.mat4Translation(self.node_world_matrices[head_idx]);
                self.hit_spheres[0] = .{ .center = gltf.vec3Add(hp, .{ 0.0, 0.04, -0.10 }), .radius = 0.14, .zone = .face };
                self.hit_spheres[1] = .{ .center = gltf.vec3Add(hp, .{ 0.0, 0.05, 0.0 }), .radius = 0.22, .zone = .head };
            }
        }
        const torso_node = asset.humanoid.getNode(.chest) orelse asset.humanoid.getNode(.spine) orelse asset.humanoid.getNode(.hips);
        if (torso_node) |tid| {
            if (tid < self.node_world_matrices.len) {
                const tp = gltf.mat4Translation(self.node_world_matrices[tid]);
                self.hit_spheres[2] = .{ .center = tp, .radius = 0.32, .zone = .body };
            }
        } else if (asset.humanoid.getNode(.head)) |head_idx| {
            if (head_idx < self.node_world_matrices.len) {
                const hp = gltf.mat4Translation(self.node_world_matrices[head_idx]);
                self.hit_spheres[2] = .{ .center = gltf.vec3Add(hp, .{ 0.0, -0.44, 0.0 }), .radius = 0.32, .zone = .body };
            }
        }
    }

    pub fn step(self: *VrmAvatar, input: core.avatar.AvatarFrameInput) !core.avatar.AvatarPoseOutput {
        const dt = if (std.math.isFinite(input.dt) and input.dt > 0.0) @min(input.dt, 0.25) else (1.0 / 60.0);

        if (!self.has_set_emotion or input.emotion != self.last_emotion) {
            self.last_emotion = input.emotion;
            self.has_set_emotion = true;
            _ = try self.emote.setEmotion(self.gpa, &self.expression_mgr, expression.emotionNameFromCore(input.emotion), 1.0);
        }

        try self.lip_sync.update(self.gpa, &self.expression_mgr, input.vowels, input.speech_active);
        try self.emote.update(self.gpa, &self.expression_mgr, dt, self.lip_sync.is_active);

        const blink_w = self.blink.update(dt, self.emote.isEmoteActive());
        try self.expression_mgr.setValue(self.gpa, "blink", blink_w);

        const breath_sample = self.breathing.update(dt, input.activity);

        const eye_origin = self.hit_spheres[0].center;
        const gaze = input.gaze.clamped();
        const base_focus: gltf.Vec3 = if (gaze.active)
            .{ eye_origin[0] + gaze.x * 1.2, eye_origin[1] + gaze.y * 0.8, eye_origin[2] - 1.5 }
        else
            self.camera.eyePosition();
        const fixation = self.saccades.update(base_focus, dt);
        const look_out = self.look_at.update(eye_origin, fixation, dt);

        try self.expression_mgr.setValue(self.gpa, "lookUp", look_out.look_up);
        try self.expression_mgr.setValue(self.gpa, "lookDown", look_out.look_down);
        try self.expression_mgr.setValue(self.gpa, "lookLeft", look_out.look_left);
        try self.expression_mgr.setValue(self.gpa, "lookRight", look_out.look_right);

        if (self.asset) |*asset| {
            if (self.node_world_matrices.len == asset.nodes.len and asset.nodes.len > 0) {
                asset.computeWorldMatrices(self.node_world_matrices);
                if (self.spring_world) |*sw| {
                    sw.step(dt, asset.nodes, self.node_world_matrices);
                }
                self.updateHitSpheresFromSkeleton();
            }
        }

        const beat = if (std.math.isFinite(input.beat_pulse)) core.avatar.clampRange(input.beat_pulse, -1.0, 1.0) else 0.0;
        const vowels_out: core.avatar.VowelWeights = .{
            .a = self.expression_mgr.getValue("aa") orelse 0.0,
            .e = self.expression_mgr.getValue("ee") orelse 0.0,
            .i = self.expression_mgr.getValue("ih") orelse 0.0,
            .o = self.expression_mgr.getValue("oh") orelse 0.0,
            .u = self.expression_mgr.getValue("ou") orelse 0.0,
        };
        const clamped_vowels = vowels_out.clamped();

        const head_tilt_z: f32 = switch (input.emotion) {
            .happy => 3.0,
            .think, .curious => 5.0,
            .awkward => -4.0,
            else => 0.0,
        };

        const pose: core.avatar.AvatarPoseOutput = .{
            .head_x = core.avatar.clampRange(look_out.yaw_deg * 0.35, -30.0, 30.0),
            .head_y = core.avatar.clampRange(look_out.pitch_deg * 0.35 + breath_sample.head_bob_y * 120.0, -30.0, 30.0),
            .head_z = head_tilt_z,
            .body_x = core.avatar.clampRange(look_out.yaw_deg * 0.12, -15.0, 15.0),
            .body_y = core.avatar.clampRange(breath_sample.chest_pitch_rad * 40.0, -15.0, 15.0),
            .body_z = beat * 1.5,
            .eye_x = look_out.eye_x,
            .eye_y = look_out.eye_y,
            .eye_blink_l = core.avatar.clamp01(1.0 - blink_w),
            .eye_blink_r = core.avatar.clamp01(1.0 - blink_w),
            .mouth_open = clamped_vowels.maxWeight(),
            .vowels = clamped_vowels,
            .breath = breath_sample.breath,
        };
        self.last_pose = pose;
        return pose;
    }

    pub fn projectTriangles(self: *VrmAvatar, viewport_w: f32, viewport_h: f32) ![]const ProjectedTriangle {
        const vw = @max(1.0, viewport_w);
        const vh = @max(1.0, viewport_h);
        self.camera.aspect = vw / vh;
        self.projected_triangles.clearRetainingCapacity();

        if (self.asset) |*asset| {
            for (asset.nodes, 0..) |node, node_idx| {
                const mesh_idx = node.mesh orelse continue;
                if (mesh_idx >= asset.meshes.len) continue;
                const world = if (node_idx < self.node_world_matrices.len) self.node_world_matrices[node_idx] else gltf.mat4Identity();
                for (asset.meshes[mesh_idx].primitives) |prim| {
                    const pos_acc = prim.positions_accessor orelse continue;
                    const positions = asset.readAccessorVec3(self.gpa, pos_acc) catch continue;
                    defer self.gpa.free(positions);

                    var indices_owned: ?[]u32 = null;
                    defer if (indices_owned) |idx_buf| self.gpa.free(idx_buf);
                    if (prim.indices_accessor) |idx_acc| {
                        indices_owned = asset.readAccessorIndices(self.gpa, idx_acc) catch null;
                    }

                    const base_color = if (prim.material) |mid| blk: {
                        if (mid < asset.materials.len) break :blk asset.materials[mid].base_color_factor;
                        break :blk gltf.Vec4{ 0.9, 0.85, 0.85, 1.0 };
                    } else gltf.Vec4{ 0.9, 0.85, 0.85, 1.0 };

                    const tri_count = if (indices_owned) |ib| ib.len / 3 else positions.len / 3;
                    for (0..tri_count) |t| {
                        const idx0 = if (indices_owned) |ib| ib[t * 3] else @as(u32, @intCast(t * 3));
                        const idx1 = if (indices_owned) |ib| ib[t * 3 + 1] else @as(u32, @intCast(t * 3 + 1));
                        const idx2 = if (indices_owned) |ib| ib[t * 3 + 2] else @as(u32, @intCast(t * 3 + 2));
                        if (idx0 >= positions.len or idx1 >= positions.len or idx2 >= positions.len) continue;

                        const w0 = gltf.mat4TransformPoint(world, positions[idx0]);
                        const w1 = gltf.mat4TransformPoint(world, positions[idx1]);
                        const w2 = gltf.mat4TransformPoint(world, positions[idx2]);
                        try self.appendProjectedTri(w0, w1, w2, base_color, vw, vh);
                    }
                }
            }
        }

        std.mem.sort(ProjectedTriangle, self.projected_triangles.items, {}, compareTriangleDepthDesc);
        return self.projected_triangles.items;
    }

    fn appendProjectedTri(
        self: *VrmAvatar,
        w0: gltf.Vec3,
        w1: gltf.Vec3,
        w2: gltf.Vec3,
        rgba: gltf.Vec4,
        vw: f32,
        vh: f32,
    ) !void {
        const p0 = self.camera.projectPoint(w0, vw, vh);
        const p1 = self.camera.projectPoint(w1, vw, vh);
        const p2 = self.camera.projectPoint(w2, vw, vh);
        if (!p0.visible or !p1.visible or !p2.visible) return;
        const n = gltf.vec3Normalize(gltf.vec3Cross(gltf.vec3Sub(w1, w0), gltf.vec3Sub(w2, w0)), .{ 0.0, 0.0, -1.0 });
        const light_dir = gltf.vec3Normalize(.{ 0.3, 0.7, -0.6 }, .{ 0.0, 1.0, 0.0 });
        const shade = 0.55 + 0.45 * @max(0.0, gltf.vec3Dot(n, light_dir));
        const col: [4]u8 = .{
            @intFromFloat(core.avatar.clamp01(rgba[0] * shade) * 255.0),
            @intFromFloat(core.avatar.clamp01(rgba[1] * shade) * 255.0),
            @intFromFloat(core.avatar.clamp01(rgba[2] * shade) * 255.0),
            @intFromFloat(core.avatar.clamp01(rgba[3]) * 255.0),
        };
        try self.projected_triangles.append(self.gpa, .{
            .p0 = .{ p0.x, p0.y },
            .p1 = .{ p1.x, p1.y },
            .p2 = .{ p2.x, p2.y },
            .color = col,
            .depth = (p0.ndc_z + p1.ndc_z + p2.ndc_z) / 3.0,
        });
    }

    pub fn hitTest(self: *const VrmAvatar, screen_x: f32, screen_y: f32, viewport_w: f32, viewport_h: f32) core.avatar.TouchHitZone {
        var cam = self.camera;
        cam.aspect = @max(1.0, viewport_w) / @max(1.0, viewport_h);
        const ray = cam.unprojectRay(screen_x, screen_y, viewport_w, viewport_h);
        return animation.hitTestSpheres(ray, &self.hit_spheres);
    }
};

fn validateRenderableMesh(gpa: std.mem.Allocator, asset: *const gltf.VrmAsset) !void {
    for (asset.nodes) |node| {
        const mesh_idx = node.mesh orelse continue;
        if (mesh_idx >= asset.meshes.len) continue;
        for (asset.meshes[mesh_idx].primitives) |prim| {
            const pos_acc = prim.positions_accessor orelse continue;
            const positions = try asset.readAccessorVec3(gpa, pos_acc);
            defer gpa.free(positions);
            if (prim.indices_accessor) |idx_acc| {
                const indices = try asset.readAccessorIndices(gpa, idx_acc);
                defer gpa.free(indices);
                const tri_count = indices.len / 3;
                for (0..tri_count) |t| {
                    if (indices[t * 3] < positions.len and
                        indices[t * 3 + 1] < positions.len and
                        indices[t * 3 + 2] < positions.len)
                    {
                        return;
                    }
                }
            } else if (positions.len >= 3) {
                return;
            }
        }
    }
    return error.EmptyVrmMesh;
}

fn compareTriangleDepthDesc(_: void, a: ProjectedTriangle, b: ProjectedTriangle) bool {
    return a.depth > b.depth;
}

test "VrmAvatar step produces finite AvatarPoseOutput and rejects meshless GLB assets" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var avatar = try VrmAvatar.init(gpa, core.settings.AppSettings.default());
            defer avatar.deinit();

            const dt = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 1, 100))) / 1000.0;
            const emotion = smith.value(core.avatar.Emotion);
            const activity = smith.value(core.avatar.ActivityState);
            const speech_active = smith.value(bool);

            const pose = try avatar.step(.{
                .dt = dt,
                .emotion = emotion,
                .activity = activity,
                .vowels = .{ .a = 0.6, .e = 0.2, .o = 0.3 },
                .gaze = .{ .x = 0.3, .y = -0.2, .active = true },
                .speech_active = speech_active,
            });
            try std.testing.expect(pose.isFinite());
            try std.testing.expect(pose.eye_blink_l >= 0.0 and pose.eye_blink_l <= 1.0);
            try std.testing.expect(pose.mouth_open >= 0.0 and pose.mouth_open <= 1.0);

            const tris = try avatar.projectTriangles(360.0, 480.0);
            try std.testing.expectEqual(@as(usize, 0), tris.len);

            const empty_glb = try gltf.buildSyntheticGlb(gpa, "{\"asset\":{\"version\":\"2.0\"}}", &.{});
            defer gpa.free(empty_glb);
            try std.testing.expectError(error.EmptyVrmMesh, avatar.loadGlb(empty_glb));
        }
    }.property, .{ .trials = 64 });
}

test "VrmAvatar loadGlb projects mesh triangles and resolves head hit testing" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var avatar = try VrmAvatar.init(gpa, null);
            defer avatar.deinit();

            const scale_y = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 10, 40))) / 100.0;
            var bin: [36]u8 = undefined;
            const verts = [_]f32{ -0.2, -0.15, 0.0, 0.2, -0.15, 0.0, 0.0, -0.15 + scale_y, 0.0 };
            for (verts, 0..) |f, i| {
                std.mem.writeInt(u32, bin[i * 4 ..][0..4], @bitCast(f), .little);
            }

            const json =
                "{\"asset\":{\"version\":\"2.0\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}]," ++
                "\"nodes\":[{\"name\":\"head\",\"mesh\":0,\"translation\":[0,1.45,0]}]," ++
                "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0}}]}]," ++
                "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36}]," ++
                "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"}]," ++
                "\"extensions\":{\"VRMC_vrm\":{\"specVersion\":\"1.0\",\"humanoid\":{\"humanBones\":{\"head\":{\"node\":0}}}}}}";

            const glb = try gltf.buildSyntheticGlb(gpa, json, &bin);
            defer gpa.free(glb);
            try avatar.loadGlb(glb);

            _ = try avatar.step(.{ .dt = 1.0 / 60.0, .emotion = .happy });
            const tris = try avatar.projectTriangles(400.0, 400.0);
            try std.testing.expectEqual(@as(usize, 1), tris.len);

            const proj = avatar.camera.projectPoint(avatar.hit_spheres[0].center, 400.0, 400.0);
            const hit = avatar.hitTest(proj.x, proj.y, 400.0, 400.0);
            try std.testing.expectEqual(core.avatar.TouchHitZone.face, hit);
        }
    }.property, .{ .trials = 32 });
}
