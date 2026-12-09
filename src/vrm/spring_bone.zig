const std = @import("std");
const prop = @import("prop");
const gltf = @import("gltf.zig");

pub const ColliderWorld = struct {
    node: usize = 0,
    kind: gltf.ColliderKind = .sphere,
    local_offset: gltf.Vec3 = .{ 0.0, 0.0, 0.0 },
    local_tail: gltf.Vec3 = .{ 0.0, 0.0, 0.0 },
    world_head: gltf.Vec3 = .{ 0.0, 0.0, 0.0 },
    world_tail: gltf.Vec3 = .{ 0.0, 0.0, 0.0 },
    radius: f32 = 0.05,

    pub fn updateWorld(self: *ColliderWorld, world_matrices: []const gltf.Mat4) void {
        if (self.node >= world_matrices.len) return;
        const m = world_matrices[self.node];
        self.world_head = gltf.mat4TransformPoint(m, self.local_offset);
        self.world_tail = gltf.mat4TransformPoint(m, self.local_tail);
    }
};

pub const SpringJointRuntime = struct {
    node_idx: usize = 0,
    parent_idx: ?usize = null,
    child_idx: ?usize = null,
    hit_radius: f32 = 0.02,
    stiffness: f32 = 1.0,
    gravity_power: f32 = 0.0,
    gravity_dir: gltf.Vec3 = .{ 0.0, -1.0, 0.0 },
    drag_force: f32 = 0.5,
    bone_axis: gltf.Vec3 = .{ 0.0, -1.0, 0.0 },
    bone_length: f32 = 0.07,
    initial_local_rot: gltf.Quat = .{ 0.0, 0.0, 0.0, 1.0 },
    current_tail: gltf.Vec3 = .{ 0.0, -0.07, 0.0 },
    prev_tail: gltf.Vec3 = .{ 0.0, -0.07, 0.0 },
    world_rot: gltf.Quat = .{ 0.0, 0.0, 0.0, 1.0 },
};

pub const SpringChainRuntime = struct {
    center_node: ?usize = null,
    joints: []SpringJointRuntime = &.{},
    collider_indices: []usize = &.{},
};

pub const SpringWorld = struct {
    colliders: []ColliderWorld = &.{},
    chains: []SpringChainRuntime = &.{},

    pub fn initFromAsset(
        gpa: std.mem.Allocator,
        asset: *const gltf.VrmAsset,
        world_matrices: []const gltf.Mat4,
    ) !SpringWorld {
        var cols = try gpa.alloc(ColliderWorld, asset.spring_colliders.len);
        errdefer gpa.free(cols);

        for (asset.spring_colliders, 0..) |c, i| {
            cols[i] = .{
                .node = c.node,
                .kind = c.kind,
                .local_offset = c.offset,
                .local_tail = c.tail,
                .radius = @max(0.0, c.radius),
            };
            cols[i].updateWorld(world_matrices);
        }

        var chains = try gpa.alloc(SpringChainRuntime, asset.spring_chains.len);
        var built_chains: usize = 0;
        errdefer {
            for (0..built_chains) |k| {
                gpa.free(chains[k].joints);
                gpa.free(chains[k].collider_indices);
            }
            gpa.free(chains);
        }

        for (asset.spring_chains, 0..) |chain_def, ci| {
            var joints = try gpa.alloc(SpringJointRuntime, chain_def.joints.len);
            errdefer gpa.free(joints);

            for (chain_def.joints, 0..) |jd, ji| {
                const node_idx = @min(jd.node, if (asset.nodes.len > 0) asset.nodes.len - 1 else 0);
                const parent_idx = if (node_idx < asset.nodes.len) asset.nodes[node_idx].parent else null;
                const next_child: ?usize = if (ji + 1 < chain_def.joints.len)
                    chain_def.joints[ji + 1].node
                else if (node_idx < asset.nodes.len and asset.nodes[node_idx].children.len > 0)
                    asset.nodes[node_idx].children[0]
                else
                    null;

                const init_rot = if (node_idx < asset.nodes.len) asset.nodes[node_idx].rotation else gltf.quatIdentity();
                var bone_axis: gltf.Vec3 = .{ 0.0, -1.0, 0.0 };
                var bone_len: f32 = 0.07;
                if (next_child) |cid| {
                    if (cid < asset.nodes.len) {
                        const child_pos = asset.nodes[cid].translation;
                        const len = gltf.vec3Len(child_pos);
                        if (len > 1e-4) {
                            bone_axis = gltf.vec3Scale(child_pos, 1.0 / len);
                            bone_len = len;
                        }
                    }
                }

                const head_pos = if (node_idx < world_matrices.len) gltf.mat4Translation(world_matrices[node_idx]) else gltf.Vec3{ 0.0, 0.0, 0.0 };
                const world_rot = if (node_idx < world_matrices.len) gltf.mat4ExtractRotationQuat(world_matrices[node_idx]) else init_rot;
                const tail_pos = gltf.vec3Add(head_pos, gltf.vec3Scale(gltf.quatRotateVec3(world_rot, bone_axis), bone_len));

                joints[ji] = .{
                    .node_idx = node_idx,
                    .parent_idx = parent_idx,
                    .child_idx = next_child,
                    .hit_radius = @max(0.0, jd.hit_radius),
                    .stiffness = @max(0.0, jd.stiffness),
                    .gravity_power = @max(0.0, jd.gravity_power),
                    .gravity_dir = gltf.vec3Normalize(jd.gravity_dir, .{ 0.0, -1.0, 0.0 }),
                    .drag_force = std.math.clamp(jd.drag_force, 0.0, 1.0),
                    .bone_axis = bone_axis,
                    .bone_length = bone_len,
                    .initial_local_rot = init_rot,
                    .current_tail = tail_pos,
                    .prev_tail = tail_pos,
                    .world_rot = world_rot,
                };
            }

            var col_list: std.ArrayList(usize) = .empty;
            errdefer col_list.deinit(gpa);
            for (chain_def.collider_groups) |cg_idx| {
                if (cg_idx < asset.spring_collider_groups.len) {
                    for (asset.spring_collider_groups[cg_idx].colliders) |cid| {
                        if (cid < cols.len) try col_list.append(gpa, cid);
                    }
                }
            }

            chains[ci] = .{
                .center_node = chain_def.center_node,
                .joints = joints,
                .collider_indices = try col_list.toOwnedSlice(gpa),
            };
            built_chains += 1;
        }

        return .{
            .colliders = cols,
            .chains = chains,
        };
    }

    pub fn deinit(self: *SpringWorld, gpa: std.mem.Allocator) void {
        for (self.chains) |chain| {
            gpa.free(chain.joints);
            gpa.free(chain.collider_indices);
        }
        gpa.free(self.chains);
        gpa.free(self.colliders);
        self.* = .{};
    }

    pub fn reset(self: *SpringWorld, world_matrices: []const gltf.Mat4) void {
        for (self.colliders) |*col| {
            col.updateWorld(world_matrices);
        }
        for (self.chains) |*chain| {
            for (chain.joints) |*joint| {
                const head_pos = if (joint.node_idx < world_matrices.len)
                    gltf.mat4Translation(world_matrices[joint.node_idx])
                else
                    gltf.Vec3{ 0.0, 0.0, 0.0 };
                const world_rot = if (joint.node_idx < world_matrices.len)
                    gltf.mat4ExtractRotationQuat(world_matrices[joint.node_idx])
                else
                    joint.initial_local_rot;
                const tail = gltf.vec3Add(head_pos, gltf.vec3Scale(gltf.quatRotateVec3(world_rot, joint.bone_axis), joint.bone_length));
                joint.current_tail = tail;
                joint.prev_tail = tail;
                joint.world_rot = world_rot;
            }
        }
    }

    pub fn step(self: *SpringWorld, dt_raw: f32, nodes: []const gltf.NodeDef, world_matrices: []gltf.Mat4) void {
        if (!std.math.isFinite(dt_raw) or dt_raw <= 0.0) return;
        const total_dt = @min(dt_raw, 0.2);
        const substeps: usize = @intFromFloat(@ceil(total_dt / 0.033));
        const steps = @max(@as(usize, 1), @min(@as(usize, 6), substeps));
        const sub_dt = total_dt / @as(f32, @floatFromInt(steps));

        for (0..steps) |_| {
            for (self.colliders) |*col| {
                col.updateWorld(world_matrices);
            }
            for (self.chains) |*chain| {
                for (chain.joints) |*joint| {
                    if (joint.node_idx >= world_matrices.len or joint.node_idx >= nodes.len) continue;
                    const parent_rot = if (joint.parent_idx) |pid| blk: {
                        if (pid < world_matrices.len) break :blk gltf.mat4ExtractRotationQuat(world_matrices[pid]);
                        break :blk gltf.quatIdentity();
                    } else gltf.quatIdentity();

                    const head_pos = gltf.mat4Translation(world_matrices[joint.node_idx]);
                    stepJointIndexed(joint, head_pos, parent_rot, self.colliders, chain.collider_indices, sub_dt);

                    const local_pos = nodes[joint.node_idx].translation;
                    const world_scale = nodes[joint.node_idx].scale;
                    const new_world = gltf.mat4FromTrs(head_pos, joint.world_rot, world_scale);
                    world_matrices[joint.node_idx] = new_world;
                    if (joint.child_idx) |cid| {
                        if (cid < world_matrices.len and cid < nodes.len) {
                            const child_local = gltf.mat4FromTrs(nodes[cid].translation, nodes[cid].rotation, nodes[cid].scale);
                            world_matrices[cid] = gltf.mat4Mul(new_world, child_local);
                        }
                    }
                    _ = local_pos;
                }
            }
        }
    }
};

pub fn constrainLength(head_pos: gltf.Vec3, tail_pos: gltf.Vec3, fallback_dir: gltf.Vec3, bone_length: f32) gltf.Vec3 {
    const len = if (std.math.isFinite(bone_length) and bone_length >= 0.0) bone_length else 0.0;
    const dir = gltf.vec3Sub(tail_pos, head_pos);
    const unit = gltf.vec3Normalize(dir, fallback_dir);
    return gltf.vec3Add(head_pos, gltf.vec3Scale(unit, len));
}

pub fn resolveCollider(pos: gltf.Vec3, hit_radius: f32, col: ColliderWorld) gltf.Vec3 {
    if (!gltf.vec3IsFinite(pos) or !gltf.vec3IsFinite(col.world_head)) return pos;
    const closest: gltf.Vec3 = switch (col.kind) {
        .sphere => col.world_head,
        .capsule => blk: {
            if (!gltf.vec3IsFinite(col.world_tail)) break :blk col.world_head;
            const seg = gltf.vec3Sub(col.world_tail, col.world_head);
            const seg_len_sq = gltf.vec3LenSq(seg);
            const t = if (seg_len_sq > 1e-8)
                std.math.clamp(gltf.vec3Dot(gltf.vec3Sub(pos, col.world_head), seg) / seg_len_sq, 0.0, 1.0)
            else
                0.0;
            break :blk gltf.vec3Add(col.world_head, gltf.vec3Scale(seg, t));
        },
    };

    const r = @max(0.0, hit_radius) + @max(0.0, col.radius);
    const diff = gltf.vec3Sub(pos, closest);
    const dist = gltf.vec3Len(diff);
    if (dist < r) {
        const push_dir = if (dist > 1e-6) gltf.vec3Scale(diff, 1.0 / dist) else gltf.Vec3{ 0.0, 1.0, 0.0 };
        return gltf.vec3Add(closest, gltf.vec3Scale(push_dir, r));
    }
    return pos;
}

pub fn stepJoint(
    joint: *SpringJointRuntime,
    head_pos: gltf.Vec3,
    parent_rot: gltf.Quat,
    colliders: []const ColliderWorld,
    dt_raw: f32,
) void {
    if (!std.math.isFinite(dt_raw) or dt_raw <= 0.0 or !gltf.vec3IsFinite(head_pos)) return;
    const dt = @min(dt_raw, 0.05);
    const rest_rot = gltf.quatMul(parent_rot, joint.initial_local_rot);
    const rest_dir = gltf.vec3Normalize(gltf.quatRotateVec3(rest_rot, joint.bone_axis), .{ 0.0, -1.0, 0.0 });
    const bone_len = if (std.math.isFinite(joint.bone_length) and joint.bone_length >= 0.0) joint.bone_length else 0.0;

    if (!gltf.vec3IsFinite(joint.current_tail) or !gltf.vec3IsFinite(joint.prev_tail) or
        gltf.vec3Len(gltf.vec3Sub(joint.current_tail, head_pos)) > @max(2.0, bone_len * 16.0))
    {
        const reset_tail = gltf.vec3Add(head_pos, gltf.vec3Scale(rest_dir, bone_len));
        joint.current_tail = reset_tail;
        joint.prev_tail = reset_tail;
    }

    const drag = std.math.clamp(joint.drag_force, 0.0, 1.0);
    const stiff = if (std.math.isFinite(joint.stiffness) and joint.stiffness >= 0.0) @min(joint.stiffness, 100.0) else 1.0;
    const grav_pow = if (std.math.isFinite(joint.gravity_power) and joint.gravity_power >= 0.0) @min(joint.gravity_power, 100.0) else 0.0;
    const grav_dir = gltf.vec3Normalize(joint.gravity_dir, .{ 0.0, -1.0, 0.0 });

    const inertia = gltf.vec3Scale(gltf.vec3Sub(joint.current_tail, joint.prev_tail), 1.0 - drag);
    const stiffness_force = gltf.vec3Scale(rest_dir, stiff * dt);
    const external_force = gltf.vec3Scale(grav_dir, grav_pow * dt);
    var next_tail = gltf.vec3Add(gltf.vec3Add(joint.current_tail, inertia), gltf.vec3Add(stiffness_force, external_force));

    next_tail = constrainLength(head_pos, next_tail, rest_dir, bone_len);
    for (colliders) |col| {
        next_tail = resolveCollider(next_tail, joint.hit_radius, col);
        next_tail = constrainLength(head_pos, next_tail, rest_dir, bone_len);
    }

    if (!gltf.vec3IsFinite(next_tail)) {
        next_tail = gltf.vec3Add(head_pos, gltf.vec3Scale(rest_dir, bone_len));
        joint.prev_tail = next_tail;
        joint.current_tail = next_tail;
    } else {
        joint.prev_tail = joint.current_tail;
        joint.current_tail = next_tail;
    }

    const actual_dir = gltf.vec3Normalize(gltf.vec3Sub(joint.current_tail, head_pos), rest_dir);
    const delta_rot = gltf.quatFromTo(rest_dir, actual_dir);
    joint.world_rot = gltf.quatNormalize(gltf.quatMul(delta_rot, rest_rot));
}

fn stepJointIndexed(
    joint: *SpringJointRuntime,
    head_pos: gltf.Vec3,
    parent_rot: gltf.Quat,
    all_colliders: []const ColliderWorld,
    indices: []const usize,
    dt_raw: f32,
) void {
    if (!std.math.isFinite(dt_raw) or dt_raw <= 0.0 or !gltf.vec3IsFinite(head_pos)) return;
    const dt = @min(dt_raw, 0.05);
    const rest_rot = gltf.quatMul(parent_rot, joint.initial_local_rot);
    const rest_dir = gltf.vec3Normalize(gltf.quatRotateVec3(rest_rot, joint.bone_axis), .{ 0.0, -1.0, 0.0 });
    const bone_len = if (std.math.isFinite(joint.bone_length) and joint.bone_length >= 0.0) joint.bone_length else 0.0;

    if (!gltf.vec3IsFinite(joint.current_tail) or !gltf.vec3IsFinite(joint.prev_tail) or
        gltf.vec3Len(gltf.vec3Sub(joint.current_tail, head_pos)) > @max(2.0, bone_len * 16.0))
    {
        const reset_tail = gltf.vec3Add(head_pos, gltf.vec3Scale(rest_dir, bone_len));
        joint.current_tail = reset_tail;
        joint.prev_tail = reset_tail;
    }

    const drag = std.math.clamp(joint.drag_force, 0.0, 1.0);
    const stiff = if (std.math.isFinite(joint.stiffness) and joint.stiffness >= 0.0) @min(joint.stiffness, 100.0) else 1.0;
    const grav_pow = if (std.math.isFinite(joint.gravity_power) and joint.gravity_power >= 0.0) @min(joint.gravity_power, 100.0) else 0.0;
    const grav_dir = gltf.vec3Normalize(joint.gravity_dir, .{ 0.0, -1.0, 0.0 });

    const inertia = gltf.vec3Scale(gltf.vec3Sub(joint.current_tail, joint.prev_tail), 1.0 - drag);
    const stiffness_force = gltf.vec3Scale(rest_dir, stiff * dt);
    const external_force = gltf.vec3Scale(grav_dir, grav_pow * dt);
    var next_tail = gltf.vec3Add(gltf.vec3Add(joint.current_tail, inertia), gltf.vec3Add(stiffness_force, external_force));

    next_tail = constrainLength(head_pos, next_tail, rest_dir, bone_len);
    for (indices) |cid| {
        if (cid >= all_colliders.len) continue;
        next_tail = resolveCollider(next_tail, joint.hit_radius, all_colliders[cid]);
        next_tail = constrainLength(head_pos, next_tail, rest_dir, bone_len);
    }

    if (!gltf.vec3IsFinite(next_tail)) {
        next_tail = gltf.vec3Add(head_pos, gltf.vec3Scale(rest_dir, bone_len));
        joint.prev_tail = next_tail;
        joint.current_tail = next_tail;
    } else {
        joint.prev_tail = joint.current_tail;
        joint.current_tail = next_tail;
    }

    const actual_dir = gltf.vec3Normalize(gltf.vec3Sub(joint.current_tail, head_pos), rest_dir);
    const delta_rot = gltf.quatFromTo(rest_dir, actual_dir);
    joint.world_rot = gltf.quatNormalize(gltf.quatMul(delta_rot, rest_rot));
}

test "spring bone Verlet solver preserves bone length recovers from NaN and stays finite" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const bone_len = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 20, 300))) / 1000.0;
            const stiff = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 500))) / 100.0;
            const grav = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 300))) / 100.0;
            const drag = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 100))) / 100.0;
            const inject_nan = smith.value(bool);

            var joint: SpringJointRuntime = .{
                .bone_length = bone_len,
                .stiffness = stiff,
                .gravity_power = grav,
                .drag_force = drag,
                .current_tail = if (inject_nan) .{ std.math.nan(f32), 0.0, 0.0 } else .{ 0.0, -bone_len, 0.0 },
                .prev_tail = .{ 0.0, -bone_len, 0.0 },
            };
            const head: gltf.Vec3 = .{ 0.0, 1.0, 0.0 };
            const cols = [_]ColliderWorld{.{
                .kind = .sphere,
                .world_head = .{ 0.0, 1.0 - bone_len * 0.5, 0.05 },
                .radius = 0.04,
            }};

            for (0..12) |_| {
                stepJoint(&joint, head, gltf.quatIdentity(), &cols, 1.0 / 60.0);
                try std.testing.expect(gltf.vec3IsFinite(joint.current_tail));
                try std.testing.expect(gltf.vec3IsFinite(joint.prev_tail));
                const actual_len = gltf.vec3Len(gltf.vec3Sub(joint.current_tail, head));
                try std.testing.expectApproxEqAbs(bone_len, actual_len, 1e-4);
            }
        }
    }.property, .{});
}

test "sphere and capsule colliders push points outside combined hit radius" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const is_capsule = smith.value(bool);
            const hit_r = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 5, 50))) / 1000.0;
            const col_r = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 20, 150))) / 1000.0;
            const px = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 200))) / 1000.0;
            const py = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 200))) / 1000.0;
            const pz = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -200, 200))) / 1000.0;

            const col: ColliderWorld = .{
                .kind = if (is_capsule) .capsule else .sphere,
                .world_head = .{ 0.0, 0.0, 0.0 },
                .world_tail = .{ 0.0, 0.2, 0.0 },
                .radius = col_r,
            };
            const out = resolveCollider(.{ px, py, pz }, hit_r, col);
            try std.testing.expect(gltf.vec3IsFinite(out));

            const min_r = hit_r + col_r - 1e-5;
            if (!is_capsule) {
                try std.testing.expect(gltf.vec3Len(out) >= min_r);
            } else {
                const seg_t = std.math.clamp(out[1] / 0.2, 0.0, 1.0);
                const closest: gltf.Vec3 = .{ 0.0, 0.2 * seg_t, 0.0 };
                try std.testing.expect(gltf.vec3Len(gltf.vec3Sub(out, closest)) >= min_r);
            }
        }
    }.property, .{});
}
