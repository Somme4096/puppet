const std = @import("std");
const prop = @import("prop");

pub const glb_magic: u32 = 0x46546C67;
pub const glb_version: u32 = 2;
pub const chunk_type_json: u32 = 0x4E4F534A;
pub const chunk_type_bin: u32 = 0x004E4942;

pub const GlbError = error{
    TruncatedHeader,
    InvalidMagic,
    UnsupportedGlbVersion,
    InvalidChunkBounds,
    MissingJsonChunk,
    InvalidJson,
    InvalidBufferAccess,
    OutOfBounds,
    InvalidComponentType,
    UnsupportedAccessorType,
};

pub const VrmSpecVersion = enum {
    none,
    vrm0,
    vrm1,
};

pub const Vec2 = [2]f32;
pub const Vec3 = [3]f32;
pub const Vec4 = [4]f32;
pub const Quat = [4]f32;
pub const Mat4 = [16]f32;

pub fn vec3Add(a: Vec3, b: Vec3) Vec3 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}

pub fn vec3Sub(a: Vec3, b: Vec3) Vec3 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

pub fn vec3Scale(v: Vec3, s: f32) Vec3 {
    return .{ v[0] * s, v[1] * s, v[2] * s };
}

pub fn vec3Dot(a: Vec3, b: Vec3) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

pub fn vec3Cross(a: Vec3, b: Vec3) Vec3 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

pub fn vec3LenSq(v: Vec3) f32 {
    return vec3Dot(v, v);
}

pub fn vec3Len(v: Vec3) f32 {
    const sq = vec3LenSq(v);
    if (!std.math.isFinite(sq) or sq <= 0.0) return 0.0;
    return @sqrt(sq);
}

pub fn vec3Normalize(v: Vec3, fallback: Vec3) Vec3 {
    const len = vec3Len(v);
    if (len <= 1e-6) return fallback;
    return vec3Scale(v, 1.0 / len);
}

pub fn vec3Lerp(a: Vec3, b: Vec3, t: f32) Vec3 {
    return .{
        a[0] + (b[0] - a[0]) * t,
        a[1] + (b[1] - a[1]) * t,
        a[2] + (b[2] - a[2]) * t,
    };
}

pub fn vec3IsFinite(v: Vec3) bool {
    return std.math.isFinite(v[0]) and std.math.isFinite(v[1]) and std.math.isFinite(v[2]);
}

pub fn quatIdentity() Quat {
    return .{ 0.0, 0.0, 0.0, 1.0 };
}

pub fn quatNormalize(q: Quat) Quat {
    const sq = q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3];
    if (!std.math.isFinite(sq) or sq <= 1e-12) return quatIdentity();
    const inv = 1.0 / @sqrt(sq);
    return .{ q[0] * inv, q[1] * inv, q[2] * inv, q[3] * inv };
}

pub fn quatMul(a: Quat, b: Quat) Quat {
    return .{
        a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1],
        a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0],
        a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3],
        a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2],
    };
}

pub fn quatRotateVec3(q_in: Quat, v: Vec3) Vec3 {
    const q = quatNormalize(q_in);
    const qv: Vec3 = .{ q[0], q[1], q[2] };
    const t = vec3Scale(vec3Cross(qv, v), 2.0);
    return vec3Add(vec3Add(v, vec3Scale(t, q[3])), vec3Cross(qv, t));
}

pub fn quatFromAxisAngle(axis_in: Vec3, radians: f32) Quat {
    const axis = vec3Normalize(axis_in, .{ 0.0, 1.0, 0.0 });
    const half = radians * 0.5;
    const s = @sin(half);
    return quatNormalize(.{ axis[0] * s, axis[1] * s, axis[2] * s, @cos(half) });
}

pub fn quatFromTo(from_in: Vec3, to_in: Vec3) Quat {
    const from = vec3Normalize(from_in, .{ 0.0, 0.0, 1.0 });
    const to = vec3Normalize(to_in, .{ 0.0, 0.0, 1.0 });
    const d = std.math.clamp(vec3Dot(from, to), -1.0, 1.0);
    if (d > 0.999999) return quatIdentity();
    if (d < -0.999999) {
        var ortho = vec3Cross(.{ 1.0, 0.0, 0.0 }, from);
        if (vec3LenSq(ortho) < 1e-6) {
            ortho = vec3Cross(.{ 0.0, 1.0, 0.0 }, from);
        }
        return quatFromAxisAngle(ortho, std.math.pi);
    }
    const c = vec3Cross(from, to);
    return quatNormalize(.{ c[0], c[1], c[2], 1.0 + d });
}

pub fn mat4Identity() Mat4 {
    return .{
        1.0, 0.0, 0.0, 0.0,
        0.0, 1.0, 0.0, 0.0,
        0.0, 0.0, 1.0, 0.0,
        0.0, 0.0, 0.0, 1.0,
    };
}

pub fn mat4Mul(a: Mat4, b: Mat4) Mat4 {
    var out: Mat4 = undefined;
    for (0..4) |col| {
        for (0..4) |row| {
            var sum: f32 = 0.0;
            for (0..4) |k| {
                sum += a[k * 4 + row] * b[col * 4 + k];
            }
            out[col * 4 + row] = sum;
        }
    }
    return out;
}

pub fn mat4FromTrs(t: Vec3, r_in: Quat, s: Vec3) Mat4 {
    const q = quatNormalize(r_in);
    const x = q[0];
    const y = q[1];
    const z = q[2];
    const w = q[3];

    const x2 = x + x;
    const y2 = y + y;
    const z2 = z + z;
    const xx = x * x2;
    const xy = x * y2;
    const xz = x * z2;
    const yy = y * y2;
    const yz = y * z2;
    const zz = z * z2;
    const wx = w * x2;
    const wy = w * y2;
    const wz = w * z2;

    return .{
        (1.0 - (yy + zz)) * s[0], (xy + wz) * s[0],         (xz - wy) * s[0],         0.0,
        (xy - wz) * s[1],         (1.0 - (xx + zz)) * s[1], (yz + wx) * s[1],         0.0,
        (xz + wy) * s[2],         (yz - wx) * s[2],         (1.0 - (xx + yy)) * s[2], 0.0,
        t[0],                     t[1],                     t[2],                     1.0,
    };
}

pub fn mat4Translation(m: Mat4) Vec3 {
    return .{ m[12], m[13], m[14] };
}

pub fn mat4TransformPoint(m: Mat4, p: Vec3) Vec3 {
    return .{
        m[0] * p[0] + m[4] * p[1] + m[8] * p[2] + m[12],
        m[1] * p[0] + m[5] * p[1] + m[9] * p[2] + m[13],
        m[2] * p[0] + m[6] * p[1] + m[10] * p[2] + m[14],
    };
}

pub fn mat4TransformDir(m: Mat4, d: Vec3) Vec3 {
    return .{
        m[0] * d[0] + m[4] * d[1] + m[8] * d[2],
        m[1] * d[0] + m[5] * d[1] + m[9] * d[2],
        m[2] * d[0] + m[6] * d[1] + m[10] * d[2],
    };
}

pub fn mat4ExtractRotationQuat(m: Mat4) Quat {
    const sx = vec3Len(.{ m[0], m[1], m[2] });
    const sy = vec3Len(.{ m[4], m[5], m[6] });
    const sz = vec3Len(.{ m[8], m[9], m[10] });
    const rx = if (sx > 1e-6) Vec3{ m[0] / sx, m[1] / sx, m[2] / sx } else Vec3{ 1.0, 0.0, 0.0 };
    const ry = if (sy > 1e-6) Vec3{ m[4] / sy, m[5] / sy, m[6] / sy } else Vec3{ 0.0, 1.0, 0.0 };
    const rz = if (sz > 1e-6) Vec3{ m[8] / sz, m[9] / sz, m[10] / sz } else Vec3{ 0.0, 0.0, 1.0 };

    const m00 = rx[0];
    const m10 = rx[1];
    const m20 = rx[2];
    const m01 = ry[0];
    const m11 = ry[1];
    const m21 = ry[2];
    const m02 = rz[0];
    const m12 = rz[1];
    const m22 = rz[2];

    const trace = m00 + m11 + m22;
    if (trace > 0.0) {
        const s = 0.5 / @sqrt(trace + 1.0);
        return quatNormalize(.{ (m21 - m12) * s, (m02 - m20) * s, (m10 - m01) * s, 0.25 / s });
    } else if (m00 > m11 and m00 > m22) {
        const s = 2.0 * @sqrt(@max(1e-8, 1.0 + m00 - m11 - m22));
        return quatNormalize(.{ 0.25 * s, (m01 + m10) / s, (m02 + m20) / s, (m21 - m12) / s });
    } else if (m11 > m22) {
        const s = 2.0 * @sqrt(@max(1e-8, 1.0 + m11 - m00 - m22));
        return quatNormalize(.{ (m01 + m10) / s, 0.25 * s, (m12 + m21) / s, (m02 - m20) / s });
    } else {
        const s = 2.0 * @sqrt(@max(1e-8, 1.0 + m22 - m00 - m11));
        return quatNormalize(.{ (m02 + m20) / s, (m12 + m21) / s, 0.25 * s, (m10 - m01) / s });
    }
}

pub const HumanoidBone = enum {
    hips,
    spine,
    chest,
    upper_chest,
    neck,
    head,
    left_eye,
    right_eye,
    jaw,
    left_shoulder,
    left_upper_arm,
    left_lower_arm,
    left_hand,
    right_shoulder,
    right_upper_arm,
    right_lower_arm,
    right_hand,
    left_upper_leg,
    left_lower_leg,
    left_foot,
    left_toes,
    right_upper_leg,
    right_lower_leg,
    right_foot,
    right_toes,

    pub fn fromString(raw: []const u8) ?HumanoidBone {
        const pairs = .{
            .{ "hips", HumanoidBone.hips },
            .{ "spine", HumanoidBone.spine },
            .{ "chest", HumanoidBone.chest },
            .{ "upperChest", HumanoidBone.upper_chest },
            .{ "neck", HumanoidBone.neck },
            .{ "head", HumanoidBone.head },
            .{ "leftEye", HumanoidBone.left_eye },
            .{ "rightEye", HumanoidBone.right_eye },
            .{ "jaw", HumanoidBone.jaw },
            .{ "leftShoulder", HumanoidBone.left_shoulder },
            .{ "leftUpperArm", HumanoidBone.left_upper_arm },
            .{ "leftLowerArm", HumanoidBone.left_lower_arm },
            .{ "leftHand", HumanoidBone.left_hand },
            .{ "rightShoulder", HumanoidBone.right_shoulder },
            .{ "rightUpperArm", HumanoidBone.right_upper_arm },
            .{ "rightLowerArm", HumanoidBone.right_lower_arm },
            .{ "rightHand", HumanoidBone.right_hand },
            .{ "leftUpperLeg", HumanoidBone.left_upper_leg },
            .{ "leftLowerLeg", HumanoidBone.left_lower_leg },
            .{ "leftFoot", HumanoidBone.left_foot },
            .{ "leftToes", HumanoidBone.left_toes },
            .{ "rightUpperLeg", HumanoidBone.right_upper_leg },
            .{ "rightLowerLeg", HumanoidBone.right_lower_leg },
            .{ "rightFoot", HumanoidBone.right_foot },
            .{ "rightToes", HumanoidBone.right_toes },
        };
        inline for (pairs) |pair| {
            if (std.ascii.eqlIgnoreCase(raw, pair[0])) return pair[1];
        }
        return null;
    }
};

pub const HumanoidMap = struct {
    nodes: [@typeInfo(HumanoidBone).@"enum".field_names.len]?usize = @splat(null),

    pub fn getNode(self: *const HumanoidMap, bone: HumanoidBone) ?usize {
        return self.nodes[@backingInt(bone)];
    }

    pub fn setNode(self: *HumanoidMap, bone: HumanoidBone, node_idx: ?usize) void {
        self.nodes[@backingInt(bone)] = node_idx;
    }

    pub fn count(self: *const HumanoidMap) usize {
        var total: usize = 0;
        for (self.nodes) |entry| {
            if (entry != null) total += 1;
        }
        return total;
    }
};

pub const ComponentType = enum(u32) {
    i8 = 5120,
    u8 = 5121,
    i16 = 5122,
    u16 = 5123,
    u32 = 5125,
    f32 = 5126,

    pub fn fromU32(raw: u32) !ComponentType {
        return switch (raw) {
            5120 => .i8,
            5121 => .u8,
            5122 => .i16,
            5123 => .u16,
            5125 => .u32,
            5126 => .f32,
            else => GlbError.InvalidComponentType,
        };
    }

    pub fn byteSize(self: ComponentType) usize {
        return switch (self) {
            .i8, .u8 => 1,
            .i16, .u16 => 2,
            .u32, .f32 => 4,
        };
    }
};

pub const AccessorType = enum {
    scalar,
    vec2,
    vec3,
    vec4,
    mat4,

    pub fn fromString(raw: []const u8) !AccessorType {
        if (std.mem.eql(u8, raw, "SCALAR")) return .scalar;
        if (std.mem.eql(u8, raw, "VEC2")) return .vec2;
        if (std.mem.eql(u8, raw, "VEC3")) return .vec3;
        if (std.mem.eql(u8, raw, "VEC4")) return .vec4;
        if (std.mem.eql(u8, raw, "MAT4")) return .mat4;
        return GlbError.UnsupportedAccessorType;
    }

    pub fn componentCount(self: AccessorType) usize {
        return switch (self) {
            .scalar => 1,
            .vec2 => 2,
            .vec3 => 3,
            .vec4 => 4,
            .mat4 => 16,
        };
    }
};

pub const BufferViewDef = struct {
    buffer: usize = 0,
    byte_offset: usize = 0,
    byte_length: usize = 0,
    byte_stride: ?usize = null,
};

pub const AccessorDef = struct {
    buffer_view: ?usize = null,
    byte_offset: usize = 0,
    component_type: ComponentType = .f32,
    normalized: bool = false,
    count: usize = 0,
    type_kind: AccessorType = .scalar,
};

pub const NodeDef = struct {
    name: []const u8 = "",
    parent: ?usize = null,
    children: []const usize = &.{},
    mesh: ?usize = null,
    skin: ?usize = null,
    translation: Vec3 = .{ 0.0, 0.0, 0.0 },
    rotation: Quat = .{ 0.0, 0.0, 0.0, 1.0 },
    scale: Vec3 = .{ 1.0, 1.0, 1.0 },
    matrix: ?Mat4 = null,

    pub fn localMatrix(self: *const NodeDef) Mat4 {
        if (self.matrix) |m| return m;
        return mat4FromTrs(self.translation, self.rotation, self.scale);
    }
};

pub const MeshPrimitiveDef = struct {
    positions_accessor: ?usize = null,
    normals_accessor: ?usize = null,
    texcoord0_accessor: ?usize = null,
    joints0_accessor: ?usize = null,
    weights0_accessor: ?usize = null,
    indices_accessor: ?usize = null,
    material: ?usize = null,
    morph_position_accessors: []const usize = &.{},
};

pub const MeshDef = struct {
    name: []const u8 = "",
    primitives: []const MeshPrimitiveDef = &.{},
};

pub const SkinDef = struct {
    joints: []const usize = &.{},
    skeleton: ?usize = null,
    inverse_bind_matrices_accessor: ?usize = null,
};

pub const OutlineWidthMode = enum {
    none,
    world_coordinates,
    screen_coordinates,
};

pub const AlphaMode = enum {
    opaque_mode,
    mask,
    blend,
};

pub const MToonMaterial = struct {
    name: []const u8 = "",
    base_color_factor: Vec4 = .{ 1.0, 1.0, 1.0, 1.0 },
    shade_color_factor: Vec3 = .{ 0.9, 0.9, 0.9 },
    shading_toony_factor: f32 = 0.9,
    shading_shift_factor: f32 = 0.0,
    outline_width_mode: OutlineWidthMode = .none,
    outline_width_factor: f32 = 0.0,
    outline_color_factor: Vec3 = .{ 0.0, 0.0, 0.0 },
    alpha_mode: AlphaMode = .opaque_mode,
    alpha_cutoff: f32 = 0.5,
};

pub const MorphTargetBind = struct {
    node_index: ?usize = null,
    mesh_index: ?usize = null,
    target_index: usize = 0,
    weight: f32 = 1.0,
};

pub const VrmExpressionDef = struct {
    name: []const u8 = "",
    is_binary: bool = false,
    binds: []const MorphTargetBind = &.{},
};

pub const ColliderKind = enum {
    sphere,
    capsule,
};

pub const SpringCollider = struct {
    node: usize = 0,
    kind: ColliderKind = .sphere,
    offset: Vec3 = .{ 0.0, 0.0, 0.0 },
    tail: Vec3 = .{ 0.0, 0.0, 0.0 },
    radius: f32 = 0.05,
};

pub const SpringColliderGroup = struct {
    name: []const u8 = "",
    colliders: []const usize = &.{},
};

pub const SpringJointDef = struct {
    node: usize = 0,
    hit_radius: f32 = 0.02,
    stiffness: f32 = 1.0,
    gravity_power: f32 = 0.0,
    gravity_dir: Vec3 = .{ 0.0, -1.0, 0.0 },
    drag_force: f32 = 0.5,
};

pub const SpringChainDef = struct {
    name: []const u8 = "",
    center_node: ?usize = null,
    joints: []const SpringJointDef = &.{},
    collider_groups: []const usize = &.{},
};

pub const LookAtConfig = struct {
    offset_from_head: Vec3 = .{ 0.0, 0.06, 0.0 },
    range_yaw_inner: f32 = 10.0,
    range_yaw_outer: f32 = 10.0,
    range_pitch_down: f32 = 10.0,
    range_pitch_up: f32 = 10.0,
};

pub const VrmMeta = struct {
    title: []const u8 = "",
    version: []const u8 = "",
    author: []const u8 = "",
};

pub const VrmAsset = struct {
    arena: std.heap.ArenaAllocator,
    spec_version: VrmSpecVersion = .none,
    meta: VrmMeta = .{},
    bin_chunk: []const u8 = &.{},
    nodes: []const NodeDef = &.{},
    scene_roots: []const usize = &.{},
    meshes: []const MeshDef = &.{},
    skins: []const SkinDef = &.{},
    buffer_views: []const BufferViewDef = &.{},
    accessors: []const AccessorDef = &.{},
    materials: []const MToonMaterial = &.{},
    humanoid: HumanoidMap = .{},
    look_at: LookAtConfig = .{},
    expressions: []const VrmExpressionDef = &.{},
    spring_colliders: []const SpringCollider = &.{},
    spring_collider_groups: []const SpringColliderGroup = &.{},
    spring_chains: []const SpringChainDef = &.{},

    pub fn deinit(self: *VrmAsset) void {
        self.arena.deinit();
    }

    pub fn computeWorldMatrices(self: *const VrmAsset, out_matrices: []Mat4) void {
        const n = @min(self.nodes.len, out_matrices.len);
        for (0..n) |i| {
            out_matrices[i] = self.nodes[i].localMatrix();
        }
        for (self.scene_roots) |root| {
            if (root < n) {
                self.propagateWorld(root, mat4Identity(), out_matrices[0..n], 0);
            }
        }
        for (0..n) |i| {
            if (self.nodes[i].parent == null and !containsIndex(self.scene_roots, i)) {
                self.propagateWorld(i, mat4Identity(), out_matrices[0..n], 0);
            }
        }
    }

    fn propagateWorld(self: *const VrmAsset, idx: usize, parent_world: Mat4, out_matrices: []Mat4, depth: usize) void {
        if (idx >= out_matrices.len or depth > out_matrices.len) return;
        const local = self.nodes[idx].localMatrix();
        const world = mat4Mul(parent_world, local);
        out_matrices[idx] = world;
        for (self.nodes[idx].children) |child| {
            self.propagateWorld(child, world, out_matrices, depth + 1);
        }
    }

    pub fn findExpression(self: *const VrmAsset, name: []const u8) ?*const VrmExpressionDef {
        for (self.expressions) |*expr| {
            if (std.ascii.eqlIgnoreCase(expr.name, name)) return expr;
        }
        return null;
    }

    pub fn readAccessorVec2(self: *const VrmAsset, gpa: std.mem.Allocator, accessor_idx: usize) ![]Vec2 {
        const acc = try self.getAccessor(accessor_idx);
        if (acc.type_kind != .vec2) return GlbError.UnsupportedAccessorType;
        var out = try gpa.alloc(Vec2, acc.count);
        errdefer gpa.free(out);
        for (0..acc.count) |i| {
            const base = try self.elementSlice(acc, i);
            out[i] = .{
                try readComponentAsFloat(base, 0, acc.component_type, acc.normalized),
                try readComponentAsFloat(base, 1, acc.component_type, acc.normalized),
            };
        }
        return out;
    }

    pub fn readAccessorVec3(self: *const VrmAsset, gpa: std.mem.Allocator, accessor_idx: usize) ![]Vec3 {
        const acc = try self.getAccessor(accessor_idx);
        if (acc.type_kind != .vec3) return GlbError.UnsupportedAccessorType;
        var out = try gpa.alloc(Vec3, acc.count);
        errdefer gpa.free(out);
        for (0..acc.count) |i| {
            const base = try self.elementSlice(acc, i);
            out[i] = .{
                try readComponentAsFloat(base, 0, acc.component_type, acc.normalized),
                try readComponentAsFloat(base, 1, acc.component_type, acc.normalized),
                try readComponentAsFloat(base, 2, acc.component_type, acc.normalized),
            };
        }
        return out;
    }

    pub fn readAccessorVec4(self: *const VrmAsset, gpa: std.mem.Allocator, accessor_idx: usize) ![]Vec4 {
        const acc = try self.getAccessor(accessor_idx);
        if (acc.type_kind != .vec4) return GlbError.UnsupportedAccessorType;
        var out = try gpa.alloc(Vec4, acc.count);
        errdefer gpa.free(out);
        for (0..acc.count) |i| {
            const base = try self.elementSlice(acc, i);
            out[i] = .{
                try readComponentAsFloat(base, 0, acc.component_type, acc.normalized),
                try readComponentAsFloat(base, 1, acc.component_type, acc.normalized),
                try readComponentAsFloat(base, 2, acc.component_type, acc.normalized),
                try readComponentAsFloat(base, 3, acc.component_type, acc.normalized),
            };
        }
        return out;
    }

    pub fn readAccessorWeights(self: *const VrmAsset, gpa: std.mem.Allocator, accessor_idx: usize) ![]Vec4 {
        return self.readAccessorVec4(gpa, accessor_idx);
    }

    pub fn readAccessorJoints(self: *const VrmAsset, gpa: std.mem.Allocator, accessor_idx: usize) ![][4]u16 {
        const acc = try self.getAccessor(accessor_idx);
        if (acc.type_kind != .vec4) return GlbError.UnsupportedAccessorType;
        var out = try gpa.alloc([4]u16, acc.count);
        errdefer gpa.free(out);
        for (0..acc.count) |i| {
            const base = try self.elementSlice(acc, i);
            out[i] = .{
                try readComponentAsU16(base, 0, acc.component_type),
                try readComponentAsU16(base, 1, acc.component_type),
                try readComponentAsU16(base, 2, acc.component_type),
                try readComponentAsU16(base, 3, acc.component_type),
            };
        }
        return out;
    }

    pub fn readAccessorIndices(self: *const VrmAsset, gpa: std.mem.Allocator, accessor_idx: usize) ![]u32 {
        const acc = try self.getAccessor(accessor_idx);
        if (acc.type_kind != .scalar) return GlbError.UnsupportedAccessorType;
        var out = try gpa.alloc(u32, acc.count);
        errdefer gpa.free(out);
        for (0..acc.count) |i| {
            const base = try self.elementSlice(acc, i);
            out[i] = try readComponentAsU32(base, 0, acc.component_type);
        }
        return out;
    }

    pub fn readAccessorMat4(self: *const VrmAsset, gpa: std.mem.Allocator, accessor_idx: usize) ![]Mat4 {
        const acc = try self.getAccessor(accessor_idx);
        if (acc.type_kind != .mat4) return GlbError.UnsupportedAccessorType;
        var out = try gpa.alloc(Mat4, acc.count);
        errdefer gpa.free(out);
        for (0..acc.count) |i| {
            const base = try self.elementSlice(acc, i);
            for (0..16) |k| {
                out[i][k] = try readComponentAsFloat(base, k, acc.component_type, acc.normalized);
            }
        }
        return out;
    }

    fn getAccessor(self: *const VrmAsset, idx: usize) !AccessorDef {
        if (idx >= self.accessors.len) return GlbError.OutOfBounds;
        return self.accessors[idx];
    }

    fn elementSlice(self: *const VrmAsset, acc: AccessorDef, element_idx: usize) ![]const u8 {
        const bv_idx = acc.buffer_view orelse return GlbError.InvalidBufferAccess;
        if (bv_idx >= self.buffer_views.len) return GlbError.OutOfBounds;
        const bv = self.buffer_views[bv_idx];
        if (bv.buffer != 0) return GlbError.InvalidBufferAccess;
        const elem_bytes = acc.component_type.byteSize() * acc.type_kind.componentCount();
        const stride = bv.byte_stride orelse elem_bytes;
        if (stride < elem_bytes) return GlbError.InvalidBufferAccess;
        const bv_end = std.math.add(usize, bv.byte_offset, bv.byte_length) catch return GlbError.OutOfBounds;
        if (bv_end > self.bin_chunk.len) return GlbError.OutOfBounds;
        const rel_off = std.math.add(usize, acc.byte_offset, std.math.mul(usize, element_idx, stride) catch return GlbError.OutOfBounds) catch return GlbError.OutOfBounds;
        const rel_end = std.math.add(usize, rel_off, elem_bytes) catch return GlbError.OutOfBounds;
        if (rel_end > bv.byte_length) return GlbError.OutOfBounds;
        const abs_start = bv.byte_offset + rel_off;
        return self.bin_chunk[abs_start .. abs_start + elem_bytes];
    }
};

fn readComponentAsFloat(bytes: []const u8, idx: usize, comp: ComponentType, normalized: bool) !f32 {
    const sz = comp.byteSize();
    const off = idx * sz;
    if (off + sz > bytes.len) return GlbError.OutOfBounds;
    return switch (comp) {
        .f32 => blk: {
            const bits = std.mem.readInt(u32, bytes[off..][0..4], .little);
            const val: f32 = @bitCast(bits);
            break :blk if (std.math.isFinite(val)) val else 0.0;
        },
        .u8 => blk: {
            const v: f32 = @floatFromInt(bytes[off]);
            break :blk if (normalized) v / 255.0 else v;
        },
        .i8 => blk: {
            const signed: i8 = @bitCast(bytes[off]);
            const v: f32 = @floatFromInt(signed);
            break :blk if (normalized) @max(-1.0, v / 127.0) else v;
        },
        .u16 => blk: {
            const v: f32 = @floatFromInt(std.mem.readInt(u16, bytes[off..][0..2], .little));
            break :blk if (normalized) v / 65535.0 else v;
        },
        .i16 => blk: {
            const v: f32 = @floatFromInt(std.mem.readInt(i16, bytes[off..][0..2], .little));
            break :blk if (normalized) @max(-1.0, v / 32767.0) else v;
        },
        .u32 => @floatFromInt(std.mem.readInt(u32, bytes[off..][0..4], .little)),
    };
}

fn readComponentAsU16(bytes: []const u8, idx: usize, comp: ComponentType) !u16 {
    const sz = comp.byteSize();
    const off = idx * sz;
    if (off + sz > bytes.len) return GlbError.OutOfBounds;
    return switch (comp) {
        .u8 => bytes[off],
        .u16 => std.mem.readInt(u16, bytes[off..][0..2], .little),
        .u32 => @truncate(std.mem.readInt(u32, bytes[off..][0..4], .little)),
        else => GlbError.InvalidComponentType,
    };
}

fn readComponentAsU32(bytes: []const u8, idx: usize, comp: ComponentType) !u32 {
    const sz = comp.byteSize();
    const off = idx * sz;
    if (off + sz > bytes.len) return GlbError.OutOfBounds;
    return switch (comp) {
        .u8 => bytes[off],
        .u16 => std.mem.readInt(u16, bytes[off..][0..2], .little),
        .u32 => std.mem.readInt(u32, bytes[off..][0..4], .little),
        else => GlbError.InvalidComponentType,
    };
}

pub fn parseGlb(gpa: std.mem.Allocator, bytes: []const u8) !VrmAsset {
    if (bytes.len < 12) return GlbError.TruncatedHeader;
    const magic = std.mem.readInt(u32, bytes[0..4], .little);
    if (magic != glb_magic) return GlbError.InvalidMagic;
    const version = std.mem.readInt(u32, bytes[4..8], .little);
    if (version != glb_version) return GlbError.UnsupportedGlbVersion;
    const total_len = std.mem.readInt(u32, bytes[8..12], .little);
    if (total_len < 12 or total_len > bytes.len) return GlbError.InvalidChunkBounds;

    var json_slice: ?[]const u8 = null;
    var bin_slice: []const u8 = &.{};
    var offset: usize = 12;

    while (offset < total_len) {
        if (offset + 8 > total_len) return GlbError.InvalidChunkBounds;
        const chunk_len = std.mem.readInt(u32, bytes[offset..][0..4], .little);
        const chunk_type = std.mem.readInt(u32, bytes[offset + 4 ..][0..4], .little);
        const payload_start = offset + 8;
        const payload_end = std.math.add(usize, payload_start, chunk_len) catch return GlbError.InvalidChunkBounds;
        if (payload_end > total_len) return GlbError.InvalidChunkBounds;

        const payload = bytes[payload_start..payload_end];
        if (chunk_type == chunk_type_json and json_slice == null) {
            json_slice = std.mem.trimEnd(u8, payload, " \x00\t\r\n");
        } else if (chunk_type == chunk_type_bin and bin_slice.len == 0) {
            bin_slice = payload;
        }
        offset = payload_end;
    }

    const raw_json = json_slice orelse return GlbError.MissingJsonChunk;
    return parseGltfJson(gpa, raw_json, bin_slice);
}

pub fn parseGltfJson(gpa: std.mem.Allocator, json_bytes: []const u8, bin_bytes: []const u8) !VrmAsset {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, json_bytes, .{
        .ignore_unknown_fields = true,
    }) catch return GlbError.InvalidJson;
    defer parsed.deinit();

    if (parsed.value != .object) return GlbError.InvalidJson;
    const root = parsed.value.object;

    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const alloc = arena.allocator();

    const bin_copy = try alloc.dupe(u8, bin_bytes);
    const buffer_views = try parseBufferViews(alloc, root);
    const accessors = try parseAccessors(alloc, root);
    const nodes = try parseNodes(alloc, root);
    const scene_roots = try parseSceneRoots(alloc, root, nodes.len);
    const meshes = try parseMeshes(alloc, root);
    const skins = try parseSkins(alloc, root);
    const materials = try parseMaterials(alloc, root);

    var spec_version: VrmSpecVersion = .none;
    var meta: VrmMeta = .{};
    var humanoid: HumanoidMap = .{};
    var look_at: LookAtConfig = .{};
    var expressions: []const VrmExpressionDef = &.{};
    var spring_colliders: []const SpringCollider = &.{};
    var spring_collider_groups: []const SpringColliderGroup = &.{};
    var spring_chains: []const SpringChainDef = &.{};

    if (getObjectField(root, "extensions")) |exts| {
        if (getObjectField(exts, "VRMC_vrm")) |vrm1| {
            spec_version = .vrm1;
            meta = try parseVrm1Meta(alloc, vrm1);
            humanoid = parseVrm1Humanoid(vrm1, nodes.len);
            look_at = parseVrm1LookAt(vrm1);
            expressions = try parseVrm1Expressions(alloc, vrm1);
            if (getObjectField(exts, "VRMC_springBone")) |sb1| {
                const parsed_sb = try parseVrm1SpringBone(alloc, sb1);
                spring_colliders = parsed_sb.colliders;
                spring_collider_groups = parsed_sb.groups;
                spring_chains = parsed_sb.chains;
            }
        } else if (getObjectField(exts, "VRM")) |vrm0| {
            spec_version = .vrm0;
            meta = try parseVrm0Meta(alloc, vrm0);
            humanoid = parseVrm0Humanoid(vrm0, nodes.len);
            look_at = parseVrm0LookAt(vrm0);
            expressions = try parseVrm0Expressions(alloc, vrm0);
            if (getObjectField(vrm0, "secondaryAnimation")) |sec| {
                const parsed_sb = try parseVrm0SpringBone(alloc, sec, nodes);
                spring_colliders = parsed_sb.colliders;
                spring_collider_groups = parsed_sb.groups;
                spring_chains = parsed_sb.chains;
            }
        }
    }

    return .{
        .arena = arena,
        .spec_version = spec_version,
        .meta = meta,
        .bin_chunk = bin_copy,
        .nodes = nodes,
        .scene_roots = scene_roots,
        .meshes = meshes,
        .skins = skins,
        .buffer_views = buffer_views,
        .accessors = accessors,
        .materials = materials,
        .humanoid = humanoid,
        .look_at = look_at,
        .expressions = expressions,
        .spring_colliders = spring_colliders,
        .spring_collider_groups = spring_collider_groups,
        .spring_chains = spring_chains,
    };
}

fn containsIndex(slice: []const usize, target: usize) bool {
    for (slice) |item| {
        if (item == target) return true;
    }
    return false;
}

fn getObjectField(obj: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    const val = obj.get(key) orelse return null;
    return if (val == .object) val.object else null;
}

fn getArrayField(obj: std.json.ObjectMap, key: []const u8) ?[]const std.json.Value {
    const val = obj.get(key) orelse return null;
    return if (val == .array) val.array.items else null;
}

fn getStringField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = obj.get(key) orelse return null;
    return if (val == .string) val.string else null;
}

fn getBoolField(obj: std.json.ObjectMap, key: []const u8) ?bool {
    const val = obj.get(key) orelse return null;
    return if (val == .bool) val.bool else null;
}

fn jsonAsUsize(val: std.json.Value) ?usize {
    return switch (val) {
        .integer => |i| if (i >= 0) @intCast(i) else null,
        .float => |f| if (std.math.isFinite(f) and f >= 0.0) @intFromFloat(f) else null,
        else => null,
    };
}

fn getUsizeField(obj: std.json.ObjectMap, key: []const u8) ?usize {
    const val = obj.get(key) orelse return null;
    return jsonAsUsize(val);
}

fn jsonAsF32(val: std.json.Value) ?f32 {
    return switch (val) {
        .float => |f| blk: {
            const c: f32 = @floatCast(f);
            break :blk if (std.math.isFinite(c)) c else null;
        },
        .integer => |i| @floatFromInt(i),
        .number_string => |s| std.fmt.parseFloat(f32, s) catch null,
        else => null,
    };
}

fn getF32Field(obj: std.json.ObjectMap, key: []const u8) ?f32 {
    const val = obj.get(key) orelse return null;
    return jsonAsF32(val);
}

fn parseVec3Array(obj: std.json.ObjectMap, key: []const u8, fallback: Vec3) Vec3 {
    const arr = getArrayField(obj, key) orelse return fallback;
    if (arr.len < 3) return fallback;
    return .{
        jsonAsF32(arr[0]) orelse fallback[0],
        jsonAsF32(arr[1]) orelse fallback[1],
        jsonAsF32(arr[2]) orelse fallback[2],
    };
}

fn parseVec3Object(obj: std.json.ObjectMap, key: []const u8, fallback: Vec3) Vec3 {
    const sub = getObjectField(obj, key) orelse return fallback;
    return .{
        getF32Field(sub, "x") orelse fallback[0],
        getF32Field(sub, "y") orelse fallback[1],
        getF32Field(sub, "z") orelse fallback[2],
    };
}

fn parseVec4Array(obj: std.json.ObjectMap, key: []const u8, fallback: Vec4) Vec4 {
    const arr = getArrayField(obj, key) orelse return fallback;
    if (arr.len < 4) return fallback;
    return .{
        jsonAsF32(arr[0]) orelse fallback[0],
        jsonAsF32(arr[1]) orelse fallback[1],
        jsonAsF32(arr[2]) orelse fallback[2],
        jsonAsF32(arr[3]) orelse fallback[3],
    };
}

fn parseBufferViews(alloc: std.mem.Allocator, root: std.json.ObjectMap) ![]const BufferViewDef {
    const arr = getArrayField(root, "bufferViews") orelse return &.{};
    var out = try alloc.alloc(BufferViewDef, arr.len);
    for (arr, 0..) |item, i| {
        if (item != .object) {
            out[i] = .{};
            continue;
        }
        const o = item.object;
        out[i] = .{
            .buffer = getUsizeField(o, "buffer") orelse 0,
            .byte_offset = getUsizeField(o, "byteOffset") orelse 0,
            .byte_length = getUsizeField(o, "byteLength") orelse 0,
            .byte_stride = getUsizeField(o, "byteStride"),
        };
    }
    return out;
}

fn parseAccessors(alloc: std.mem.Allocator, root: std.json.ObjectMap) ![]const AccessorDef {
    const arr = getArrayField(root, "accessors") orelse return &.{};
    var out = try alloc.alloc(AccessorDef, arr.len);
    for (arr, 0..) |item, i| {
        if (item != .object) return GlbError.InvalidJson;
        const o = item.object;
        const comp_raw = getUsizeField(o, "componentType") orelse return GlbError.InvalidComponentType;
        const type_raw = getStringField(o, "type") orelse return GlbError.UnsupportedAccessorType;
        out[i] = .{
            .buffer_view = getUsizeField(o, "bufferView"),
            .byte_offset = getUsizeField(o, "byteOffset") orelse 0,
            .component_type = try ComponentType.fromU32(@intCast(comp_raw)),
            .normalized = getBoolField(o, "normalized") orelse false,
            .count = getUsizeField(o, "count") orelse 0,
            .type_kind = try AccessorType.fromString(type_raw),
        };
    }
    return out;
}

fn parseNodes(alloc: std.mem.Allocator, root: std.json.ObjectMap) ![]const NodeDef {
    const arr = getArrayField(root, "nodes") orelse return &.{};
    var out = try alloc.alloc(NodeDef, arr.len);
    for (arr, 0..) |item, i| {
        out[i] = .{};
        if (item != .object) continue;
        const o = item.object;
        if (getStringField(o, "name")) |name| {
            out[i].name = try alloc.dupe(u8, name);
        }
        out[i].mesh = getUsizeField(o, "mesh");
        out[i].skin = getUsizeField(o, "skin");
        out[i].translation = parseVec3Array(o, "translation", .{ 0.0, 0.0, 0.0 });
        out[i].rotation = quatNormalize(parseVec4Array(o, "rotation", .{ 0.0, 0.0, 0.0, 1.0 }));
        out[i].scale = parseVec3Array(o, "scale", .{ 1.0, 1.0, 1.0 });
        if (getArrayField(o, "matrix")) |m_arr| {
            if (m_arr.len >= 16) {
                var mat: Mat4 = undefined;
                for (0..16) |k| {
                    mat[k] = jsonAsF32(m_arr[k]) orelse if (k % 5 == 0) 1.0 else 0.0;
                }
                out[i].matrix = mat;
            }
        }
        if (getArrayField(o, "children")) |c_arr| {
            var kids: std.ArrayList(usize) = .empty;
            for (c_arr) |cv| {
                if (jsonAsUsize(cv)) |cid| {
                    if (cid < arr.len and cid != i) {
                        try kids.append(alloc, cid);
                    }
                }
            }
            out[i].children = try kids.toOwnedSlice(alloc);
        }
    }
    for (out, 0..) |node, parent_idx| {
        for (node.children) |cid| {
            if (out[cid].parent == null) {
                out[cid].parent = parent_idx;
            }
        }
    }
    return out;
}

fn parseSceneRoots(alloc: std.mem.Allocator, root: std.json.ObjectMap, node_count: usize) ![]const usize {
    const scenes = getArrayField(root, "scenes") orelse return &.{};
    if (scenes.len == 0) return &.{};
    const scene_idx = @min(getUsizeField(root, "scene") orelse 0, scenes.len - 1);
    if (scenes[scene_idx] != .object) return &.{};
    const nodes_arr = getArrayField(scenes[scene_idx].object, "nodes") orelse return &.{};
    var roots: std.ArrayList(usize) = .empty;
    for (nodes_arr) |nv| {
        if (jsonAsUsize(nv)) |nid| {
            if (nid < node_count) try roots.append(alloc, nid);
        }
    }
    return try roots.toOwnedSlice(alloc);
}

fn parseMeshes(alloc: std.mem.Allocator, root: std.json.ObjectMap) ![]const MeshDef {
    const arr = getArrayField(root, "meshes") orelse return &.{};
    var out = try alloc.alloc(MeshDef, arr.len);
    for (arr, 0..) |item, i| {
        out[i] = .{};
        if (item != .object) continue;
        const o = item.object;
        if (getStringField(o, "name")) |name| {
            out[i].name = try alloc.dupe(u8, name);
        }
        const prim_arr = getArrayField(o, "primitives") orelse continue;
        var prims = try alloc.alloc(MeshPrimitiveDef, prim_arr.len);
        for (prim_arr, 0..) |pv, pi| {
            prims[pi] = .{};
            if (pv != .object) continue;
            const po = pv.object;
            prims[pi].indices_accessor = getUsizeField(po, "indices");
            prims[pi].material = getUsizeField(po, "material");
            if (getObjectField(po, "attributes")) |attrs| {
                prims[pi].positions_accessor = getUsizeField(attrs, "POSITION");
                prims[pi].normals_accessor = getUsizeField(attrs, "NORMAL");
                prims[pi].texcoord0_accessor = getUsizeField(attrs, "TEXCOORD_0");
                prims[pi].joints0_accessor = getUsizeField(attrs, "JOINTS_0");
                prims[pi].weights0_accessor = getUsizeField(attrs, "WEIGHTS_0");
            }
            if (getArrayField(po, "targets")) |targets| {
                var morphs: std.ArrayList(usize) = .empty;
                for (targets) |tv| {
                    if (tv == .object) {
                        if (getUsizeField(tv.object, "POSITION")) |acc_idx| {
                            try morphs.append(alloc, acc_idx);
                        }
                    }
                }
                prims[pi].morph_position_accessors = try morphs.toOwnedSlice(alloc);
            }
        }
        out[i].primitives = prims;
    }
    return out;
}

fn parseSkins(alloc: std.mem.Allocator, root: std.json.ObjectMap) ![]const SkinDef {
    const arr = getArrayField(root, "skins") orelse return &.{};
    var out = try alloc.alloc(SkinDef, arr.len);
    for (arr, 0..) |item, i| {
        out[i] = .{};
        if (item != .object) continue;
        const o = item.object;
        out[i].skeleton = getUsizeField(o, "skeleton");
        out[i].inverse_bind_matrices_accessor = getUsizeField(o, "inverseBindMatrices");
        if (getArrayField(o, "joints")) |j_arr| {
            var joints: std.ArrayList(usize) = .empty;
            for (j_arr) |jv| {
                if (jsonAsUsize(jv)) |jid| try joints.append(alloc, jid);
            }
            out[i].joints = try joints.toOwnedSlice(alloc);
        }
    }
    return out;
}

fn parseMaterials(alloc: std.mem.Allocator, root: std.json.ObjectMap) ![]const MToonMaterial {
    const arr = getArrayField(root, "materials") orelse return &.{};
    var out = try alloc.alloc(MToonMaterial, arr.len);
    for (arr, 0..) |item, i| {
        out[i] = .{};
        if (item != .object) continue;
        const o = item.object;
        if (getStringField(o, "name")) |name| {
            out[i].name = try alloc.dupe(u8, name);
        }
        if (getObjectField(o, "pbrMetallicRoughness")) |pbr| {
            out[i].base_color_factor = parseVec4Array(pbr, "baseColorFactor", .{ 1.0, 1.0, 1.0, 1.0 });
        }
        if (getStringField(o, "alphaMode")) |am| {
            if (std.mem.eql(u8, am, "MASK")) out[i].alpha_mode = .mask else if (std.mem.eql(u8, am, "BLEND")) out[i].alpha_mode = .blend;
        }
        out[i].alpha_cutoff = getF32Field(o, "alphaCutoff") orelse 0.5;
        if (getObjectField(o, "extensions")) |exts| {
            if (getObjectField(exts, "VRMC_materials_mtoon")) |mt| {
                out[i].shade_color_factor = parseVec3Array(mt, "shadeColorFactor", out[i].shade_color_factor);
                out[i].shading_toony_factor = getF32Field(mt, "shadingToonyFactor") orelse 0.9;
                out[i].shading_shift_factor = getF32Field(mt, "shadingShiftFactor") orelse 0.0;
                out[i].outline_width_factor = getF32Field(mt, "outlineWidthFactor") orelse 0.0;
                out[i].outline_color_factor = parseVec3Array(mt, "outlineColorFactor", .{ 0.0, 0.0, 0.0 });
                if (getStringField(mt, "outlineWidthMode")) |owm| {
                    if (std.mem.eql(u8, owm, "worldCoordinates")) {
                        out[i].outline_width_mode = .world_coordinates;
                    } else if (std.mem.eql(u8, owm, "screenCoordinates")) {
                        out[i].outline_width_mode = .screen_coordinates;
                    }
                }
            }
        }
    }
    return out;
}

fn parseVrm1Meta(alloc: std.mem.Allocator, vrm1: std.json.ObjectMap) !VrmMeta {
    const meta = getObjectField(vrm1, "meta") orelse return .{};
    var out: VrmMeta = .{};
    if (getStringField(meta, "name")) |s| out.title = try alloc.dupe(u8, s);
    if (getStringField(meta, "version")) |s| out.version = try alloc.dupe(u8, s);
    if (getArrayField(meta, "authors")) |authors| {
        if (authors.len > 0 and authors[0] == .string) {
            out.author = try alloc.dupe(u8, authors[0].string);
        }
    }
    return out;
}

fn parseVrm0Meta(alloc: std.mem.Allocator, vrm0: std.json.ObjectMap) !VrmMeta {
    const meta = getObjectField(vrm0, "meta") orelse return .{};
    var out: VrmMeta = .{};
    if (getStringField(meta, "title")) |s| out.title = try alloc.dupe(u8, s);
    if (getStringField(meta, "version")) |s| out.version = try alloc.dupe(u8, s);
    if (getStringField(meta, "author")) |s| out.author = try alloc.dupe(u8, s);
    return out;
}

fn parseVrm1Humanoid(vrm1: std.json.ObjectMap, node_count: usize) HumanoidMap {
    var map: HumanoidMap = .{};
    const hum = getObjectField(vrm1, "humanoid") orelse return map;
    const bones = getObjectField(hum, "humanBones") orelse return map;
    var it = bones.iterator();
    while (it.next()) |entry| {
        const bone = HumanoidBone.fromString(entry.key_ptr.*) orelse continue;
        if (entry.value_ptr.* != .object) continue;
        if (getUsizeField(entry.value_ptr.object, "node")) |nid| {
            if (nid < node_count) map.setNode(bone, nid);
        }
    }
    return map;
}

fn parseVrm0Humanoid(vrm0: std.json.ObjectMap, node_count: usize) HumanoidMap {
    var map: HumanoidMap = .{};
    const hum = getObjectField(vrm0, "humanoid") orelse return map;
    const bones = getArrayField(hum, "humanBones") orelse return map;
    for (bones) |entry| {
        if (entry != .object) continue;
        const o = entry.object;
        const name = getStringField(o, "bone") orelse continue;
        const bone = HumanoidBone.fromString(name) orelse continue;
        if (getUsizeField(o, "node")) |nid| {
            if (nid < node_count) map.setNode(bone, nid);
        }
    }
    return map;
}

fn parseVrm1LookAt(vrm1: std.json.ObjectMap) LookAtConfig {
    var cfg: LookAtConfig = .{};
    const la = getObjectField(vrm1, "lookAt") orelse return cfg;
    cfg.offset_from_head = parseVec3Array(la, "offsetFromHeadBone", cfg.offset_from_head);
    if (getObjectField(la, "rangeMapHorizontalInner")) |r| cfg.range_yaw_inner = getF32Field(r, "outputScale") orelse cfg.range_yaw_inner;
    if (getObjectField(la, "rangeMapHorizontalOuter")) |r| cfg.range_yaw_outer = getF32Field(r, "outputScale") orelse cfg.range_yaw_outer;
    if (getObjectField(la, "rangeMapVerticalDown")) |r| cfg.range_pitch_down = getF32Field(r, "outputScale") orelse cfg.range_pitch_down;
    if (getObjectField(la, "rangeMapVerticalUp")) |r| cfg.range_pitch_up = getF32Field(r, "outputScale") orelse cfg.range_pitch_up;
    return cfg;
}

fn parseVrm0LookAt(vrm0: std.json.ObjectMap) LookAtConfig {
    var cfg: LookAtConfig = .{};
    const fp = getObjectField(vrm0, "firstPerson") orelse return cfg;
    cfg.offset_from_head = parseVec3Object(fp, "firstPersonBoneOffset", cfg.offset_from_head);
    if (getObjectField(fp, "lookAtHorizontalInner")) |r| cfg.range_yaw_inner = getF32Field(r, "yRange") orelse cfg.range_yaw_inner;
    if (getObjectField(fp, "lookAtHorizontalOuter")) |r| cfg.range_yaw_outer = getF32Field(r, "yRange") orelse cfg.range_yaw_outer;
    if (getObjectField(fp, "lookAtVerticalDown")) |r| cfg.range_pitch_down = getF32Field(r, "yRange") orelse cfg.range_pitch_down;
    if (getObjectField(fp, "lookAtVerticalUp")) |r| cfg.range_pitch_up = getF32Field(r, "yRange") orelse cfg.range_pitch_up;
    return cfg;
}

fn parseVrm1ExpressionGroup(
    alloc: std.mem.Allocator,
    group: std.json.ObjectMap,
    out: *std.ArrayList(VrmExpressionDef),
) !void {
    var it = group.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.* != .object) continue;
        const eo = entry.value_ptr.object;
        var binds: std.ArrayList(MorphTargetBind) = .empty;
        if (getArrayField(eo, "morphTargetBinds")) |b_arr| {
            for (b_arr) |bv| {
                if (bv != .object) continue;
                const bo = bv.object;
                try binds.append(alloc, .{
                    .node_index = getUsizeField(bo, "node"),
                    .target_index = getUsizeField(bo, "index") orelse 0,
                    .weight = std.math.clamp(getF32Field(bo, "weight") orelse 1.0, 0.0, 1.0),
                });
            }
        }
        try out.append(alloc, .{
            .name = try alloc.dupe(u8, entry.key_ptr.*),
            .is_binary = getBoolField(eo, "isBinary") orelse false,
            .binds = try binds.toOwnedSlice(alloc),
        });
    }
}

fn parseVrm1Expressions(alloc: std.mem.Allocator, vrm1: std.json.ObjectMap) ![]const VrmExpressionDef {
    const exprs = getObjectField(vrm1, "expressions") orelse return &.{};
    var out: std.ArrayList(VrmExpressionDef) = .empty;
    if (getObjectField(exprs, "preset")) |preset| {
        try parseVrm1ExpressionGroup(alloc, preset, &out);
    }
    if (getObjectField(exprs, "custom")) |custom| {
        try parseVrm1ExpressionGroup(alloc, custom, &out);
    }
    return try out.toOwnedSlice(alloc);
}

fn normalizeVrm0PresetName(preset: []const u8, fallback_name: []const u8) []const u8 {
    if (std.ascii.eqlIgnoreCase(preset, "joy")) return "happy";
    if (std.ascii.eqlIgnoreCase(preset, "angry")) return "angry";
    if (std.ascii.eqlIgnoreCase(preset, "sorrow")) return "sad";
    if (std.ascii.eqlIgnoreCase(preset, "fun")) return "relaxed";
    if (std.ascii.eqlIgnoreCase(preset, "neutral")) return "neutral";
    if (std.ascii.eqlIgnoreCase(preset, "a")) return "aa";
    if (std.ascii.eqlIgnoreCase(preset, "i")) return "ih";
    if (std.ascii.eqlIgnoreCase(preset, "u")) return "ou";
    if (std.ascii.eqlIgnoreCase(preset, "e")) return "ee";
    if (std.ascii.eqlIgnoreCase(preset, "o")) return "oh";
    if (std.ascii.eqlIgnoreCase(preset, "blink")) return "blink";
    if (std.ascii.eqlIgnoreCase(preset, "blink_l")) return "blinkLeft";
    if (std.ascii.eqlIgnoreCase(preset, "blink_r")) return "blinkRight";
    if (std.ascii.eqlIgnoreCase(preset, "lookup")) return "lookUp";
    if (std.ascii.eqlIgnoreCase(preset, "lookdown")) return "lookDown";
    if (std.ascii.eqlIgnoreCase(preset, "lookleft")) return "lookLeft";
    if (std.ascii.eqlIgnoreCase(preset, "lookright")) return "lookRight";
    if (preset.len > 0 and !std.ascii.eqlIgnoreCase(preset, "unknown")) return preset;
    return fallback_name;
}

fn parseVrm0Expressions(alloc: std.mem.Allocator, vrm0: std.json.ObjectMap) ![]const VrmExpressionDef {
    const master = getObjectField(vrm0, "blendShapeMaster") orelse return &.{};
    const groups = getArrayField(master, "blendShapeGroups") orelse return &.{};
    var out: std.ArrayList(VrmExpressionDef) = .empty;
    for (groups) |gv| {
        if (gv != .object) continue;
        const go = gv.object;
        const raw_name = getStringField(go, "name") orelse "";
        const preset_name = getStringField(go, "presetName") orelse "";
        const norm_name = normalizeVrm0PresetName(preset_name, raw_name);
        if (norm_name.len == 0) continue;

        var binds: std.ArrayList(MorphTargetBind) = .empty;
        if (getArrayField(go, "binds")) |b_arr| {
            for (b_arr) |bv| {
                if (bv != .object) continue;
                const bo = bv.object;
                const w = (getF32Field(bo, "weight") orelse 100.0) / 100.0;
                try binds.append(alloc, .{
                    .mesh_index = getUsizeField(bo, "mesh"),
                    .target_index = getUsizeField(bo, "index") orelse 0,
                    .weight = std.math.clamp(w, 0.0, 1.0),
                });
            }
        }
        try out.append(alloc, .{
            .name = try alloc.dupe(u8, norm_name),
            .is_binary = getBoolField(go, "isBinary") orelse false,
            .binds = try binds.toOwnedSlice(alloc),
        });
    }
    return try out.toOwnedSlice(alloc);
}

const ParsedSpringBone = struct {
    colliders: []const SpringCollider,
    groups: []const SpringColliderGroup,
    chains: []const SpringChainDef,
};

fn parseVrm1SpringBone(alloc: std.mem.Allocator, sb1: std.json.ObjectMap) !ParsedSpringBone {
    var colliders: std.ArrayList(SpringCollider) = .empty;
    if (getArrayField(sb1, "colliders")) |c_arr| {
        for (c_arr) |cv| {
            if (cv != .object) continue;
            const co = cv.object;
            var col: SpringCollider = .{ .node = getUsizeField(co, "node") orelse 0 };
            if (getObjectField(co, "shape")) |shape| {
                if (getObjectField(shape, "capsule")) |cap| {
                    col.kind = .capsule;
                    col.offset = parseVec3Array(cap, "offset", .{ 0.0, 0.0, 0.0 });
                    col.tail = parseVec3Array(cap, "tail", .{ 0.0, 0.0, 0.0 });
                    col.radius = @max(0.0, getF32Field(cap, "radius") orelse 0.05);
                } else if (getObjectField(shape, "sphere")) |sph| {
                    col.kind = .sphere;
                    col.offset = parseVec3Array(sph, "offset", .{ 0.0, 0.0, 0.0 });
                    col.radius = @max(0.0, getF32Field(sph, "radius") orelse 0.05);
                }
            }
            try colliders.append(alloc, col);
        }
    }

    var groups: std.ArrayList(SpringColliderGroup) = .empty;
    if (getArrayField(sb1, "colliderGroups")) |g_arr| {
        for (g_arr) |gv| {
            if (gv != .object) continue;
            const go = gv.object;
            const name = if (getStringField(go, "name")) |s| try alloc.dupe(u8, s) else "";
            var c_ids: std.ArrayList(usize) = .empty;
            if (getArrayField(go, "colliders")) |ids| {
                for (ids) |idv| {
                    if (jsonAsUsize(idv)) |cid| try c_ids.append(alloc, cid);
                }
            }
            try groups.append(alloc, .{ .name = name, .colliders = try c_ids.toOwnedSlice(alloc) });
        }
    }

    var chains: std.ArrayList(SpringChainDef) = .empty;
    if (getArrayField(sb1, "springs")) |s_arr| {
        for (s_arr) |sv| {
            if (sv != .object) continue;
            const so = sv.object;
            const name = if (getStringField(so, "name")) |s| try alloc.dupe(u8, s) else "";
            var joints: std.ArrayList(SpringJointDef) = .empty;
            if (getArrayField(so, "joints")) |j_arr| {
                for (j_arr) |jv| {
                    if (jv != .object) continue;
                    const jo = jv.object;
                    try joints.append(alloc, .{
                        .node = getUsizeField(jo, "node") orelse 0,
                        .hit_radius = @max(0.0, getF32Field(jo, "hitRadius") orelse 0.02),
                        .stiffness = @max(0.0, getF32Field(jo, "stiffness") orelse 1.0),
                        .gravity_power = @max(0.0, getF32Field(jo, "gravityPower") orelse 0.0),
                        .gravity_dir = vec3Normalize(parseVec3Array(jo, "gravityDir", .{ 0.0, -1.0, 0.0 }), .{ 0.0, -1.0, 0.0 }),
                        .drag_force = std.math.clamp(getF32Field(jo, "dragForce") orelse 0.5, 0.0, 1.0),
                    });
                }
            }
            var cg_ids: std.ArrayList(usize) = .empty;
            if (getArrayField(so, "colliderGroups")) |cg_arr| {
                for (cg_arr) |cgv| {
                    if (jsonAsUsize(cgv)) |cgid| try cg_ids.append(alloc, cgid);
                }
            }
            try chains.append(alloc, .{
                .name = name,
                .center_node = getUsizeField(so, "center"),
                .joints = try joints.toOwnedSlice(alloc),
                .collider_groups = try cg_ids.toOwnedSlice(alloc),
            });
        }
    }

    return .{
        .colliders = try colliders.toOwnedSlice(alloc),
        .groups = try groups.toOwnedSlice(alloc),
        .chains = try chains.toOwnedSlice(alloc),
    };
}

fn parseVrm0SpringBone(alloc: std.mem.Allocator, sec: std.json.ObjectMap, nodes: []const NodeDef) !ParsedSpringBone {
    var colliders: std.ArrayList(SpringCollider) = .empty;
    var groups: std.ArrayList(SpringColliderGroup) = .empty;
    if (getArrayField(sec, "colliderGroups")) |g_arr| {
        for (g_arr) |gv| {
            if (gv != .object) continue;
            const go = gv.object;
            const node_idx = getUsizeField(go, "node") orelse 0;
            var c_ids: std.ArrayList(usize) = .empty;
            if (getArrayField(go, "colliders")) |c_arr| {
                for (c_arr) |cv| {
                    if (cv != .object) continue;
                    const co = cv.object;
                    const idx = colliders.items.len;
                    try colliders.append(alloc, .{
                        .node = node_idx,
                        .kind = .sphere,
                        .offset = parseVec3Object(co, "offset", .{ 0.0, 0.0, 0.0 }),
                        .radius = @max(0.0, getF32Field(co, "radius") orelse 0.05),
                    });
                    try c_ids.append(alloc, idx);
                }
            }
            try groups.append(alloc, .{ .colliders = try c_ids.toOwnedSlice(alloc) });
        }
    }

    var chains: std.ArrayList(SpringChainDef) = .empty;
    if (getArrayField(sec, "boneGroups")) |bg_arr| {
        for (bg_arr) |bgv| {
            if (bgv != .object) continue;
            const bgo = bgv.object;
            const name = if (getStringField(bgo, "comment")) |s| try alloc.dupe(u8, s) else "";
            const stiffness = @max(0.0, getF32Field(bgo, "stiffness") orelse getF32Field(bgo, "stiffiness") orelse 1.0);
            const gravity_power = @max(0.0, getF32Field(bgo, "gravityPower") orelse 0.0);
            const gravity_dir = vec3Normalize(parseVec3Object(bgo, "gravityDir", .{ 0.0, -1.0, 0.0 }), .{ 0.0, -1.0, 0.0 });
            const drag_force = std.math.clamp(getF32Field(bgo, "dragForce") orelse 0.4, 0.0, 1.0);
            const hit_radius = @max(0.0, getF32Field(bgo, "hitRadius") orelse 0.02);
            const center_raw = bgo.get("center");
            const center_node: ?usize = if (center_raw) |cr| blk: {
                if (cr == .integer and cr.integer >= 0) break :blk @intCast(cr.integer);
                break :blk null;
            } else null;

            var cg_ids: std.ArrayList(usize) = .empty;
            if (getArrayField(bgo, "colliderGroups")) |cg_arr| {
                for (cg_arr) |cgv| {
                    if (jsonAsUsize(cgv)) |cgid| try cg_ids.append(alloc, cgid);
                }
            }
            const shared_cgs = try cg_ids.toOwnedSlice(alloc);

            if (getArrayField(bgo, "bones")) |bones| {
                for (bones) |bv| {
                    const root_bone = jsonAsUsize(bv) orelse continue;
                    var joints: std.ArrayList(SpringJointDef) = .empty;
                    var cur: ?usize = root_bone;
                    var depth: usize = 0;
                    while (cur) |nid| : (depth += 1) {
                        if (nid >= nodes.len or depth > nodes.len) break;
                        try joints.append(alloc, .{
                            .node = nid,
                            .hit_radius = hit_radius,
                            .stiffness = stiffness,
                            .gravity_power = gravity_power,
                            .gravity_dir = gravity_dir,
                            .drag_force = drag_force,
                        });
                        cur = if (nodes[nid].children.len > 0) nodes[nid].children[0] else null;
                    }
                    if (joints.items.len > 0) {
                        try chains.append(alloc, .{
                            .name = name,
                            .center_node = center_node,
                            .joints = try joints.toOwnedSlice(alloc),
                            .collider_groups = shared_cgs,
                        });
                    }
                }
            }
        }
    }

    return .{
        .colliders = try colliders.toOwnedSlice(alloc),
        .groups = try groups.toOwnedSlice(alloc),
        .chains = try chains.toOwnedSlice(alloc),
    };
}

pub fn buildSyntheticGlb(gpa: std.mem.Allocator, json_bytes: []const u8, bin_bytes: []const u8) ![]u8 {
    const json_pad = (4 - (json_bytes.len % 4)) % 4;
    const bin_pad = (4 - (bin_bytes.len % 4)) % 4;
    const json_chunk_len = json_bytes.len + json_pad;
    const bin_chunk_len = bin_bytes.len + bin_pad;
    const has_bin = bin_bytes.len > 0;
    const total_len: usize = 12 + 8 + json_chunk_len + if (has_bin) (8 + bin_chunk_len) else 0;

    var buf = try gpa.alloc(u8, total_len);
    std.mem.writeInt(u32, buf[0..4], glb_magic, .little);
    std.mem.writeInt(u32, buf[4..8], glb_version, .little);
    std.mem.writeInt(u32, buf[8..12], @intCast(total_len), .little);

    std.mem.writeInt(u32, buf[12..16], @intCast(json_chunk_len), .little);
    std.mem.writeInt(u32, buf[16..20], chunk_type_json, .little);
    @memcpy(buf[20 .. 20 + json_bytes.len], json_bytes);
    for (0..json_pad) |i| {
        buf[20 + json_bytes.len + i] = ' ';
    }

    if (has_bin) {
        const bin_off = 20 + json_chunk_len;
        std.mem.writeInt(u32, buf[bin_off..][0..4], @intCast(bin_chunk_len), .little);
        std.mem.writeInt(u32, buf[bin_off + 4 ..][0..4], chunk_type_bin, .little);
        @memcpy(buf[bin_off + 8 .. bin_off + 8 + bin_bytes.len], bin_bytes);
        for (0..bin_pad) |i| {
            buf[bin_off + 8 + bin_bytes.len + i] = 0;
        }
    }
    return buf;
}

test "synthetic VRM 1.0 GLB parses metadata humanoid expressions spring bones and vertex accessors" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const vx = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 500))) / 100.0;
            const stiffness = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 10, 400))) / 100.0;
            const happy_w = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 100))) / 100.0;

            var bin: [42]u8 = undefined;
            const verts = [_]f32{ vx, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0 };
            for (verts, 0..) |f, i| {
                std.mem.writeInt(u32, bin[i * 4 ..][0..4], @bitCast(f), .little);
            }
            const indices = [_]u16{ 0, 1, 2 };
            for (indices, 0..) |idx, i| {
                std.mem.writeInt(u16, bin[36 + i * 2 ..][0..2], idx, .little);
            }

            const json = try std.fmt.allocPrint(
                gpa,
                "{{\"asset\":{{\"version\":\"2.0\"}},\"scene\":0,\"scenes\":[{{\"nodes\":[0]}}],\"nodes\":[{{\"name\":\"hips\",\"children\":[1,2]}},{{\"name\":\"head\",\"mesh\":0,\"translation\":[0,1.4,0]}},{{\"name\":\"hair\",\"translation\":[0,1.5,-0.1]}}],\"meshes\":[{{\"primitives\":[{{\"attributes\":{{\"POSITION\":0}},\"indices\":1}}]}}],\"bufferViews\":[{{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36}},{{\"buffer\":0,\"byteOffset\":36,\"byteLength\":6}}],\"accessors\":[{{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"}},{{\"bufferView\":1,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"}}],\"extensions\":{{\"VRMC_vrm\":{{\"specVersion\":\"1.0\",\"meta\":{{\"name\":\"TestAvatar\",\"version\":\"1.0\",\"authors\":[\"Puppet\"]}},\"humanoid\":{{\"humanBones\":{{\"hips\":{{\"node\":0}},\"head\":{{\"node\":1}}}}}},\"expressions\":{{\"preset\":{{\"happy\":{{\"isBinary\":false,\"morphTargetBinds\":[{{\"node\":1,\"index\":0,\"weight\":{d:.3}}}]}}}}}}}},\"VRMC_springBone\":{{\"colliders\":[{{\"node\":1,\"shape\":{{\"sphere\":{{\"offset\":[0,0,0],\"radius\":0.15}}}}}}],\"colliderGroups\":[{{\"name\":\"head\",\"colliders\":[0]}}],\"springs\":[{{\"name\":\"hair\",\"joints\":[{{\"node\":2,\"hitRadius\":0.03,\"stiffness\":{d:.3},\"gravityPower\":0.2,\"gravityDir\":[0,-1,0],\"dragForce\":0.4}}],\"colliderGroups\":[0]}}]}}}}}}",
                .{ happy_w, stiffness },
            );
            defer gpa.free(json);

            const glb = try buildSyntheticGlb(gpa, json, &bin);
            defer gpa.free(glb);

            var asset = try parseGlb(gpa, glb);
            defer asset.deinit();

            try std.testing.expectEqual(VrmSpecVersion.vrm1, asset.spec_version);
            try std.testing.expectEqualStrings("TestAvatar", asset.meta.title);
            try std.testing.expectEqual(@as(?usize, 1), asset.humanoid.getNode(.head));
            try std.testing.expectEqual(@as(?usize, 0), asset.humanoid.getNode(.hips));
            try std.testing.expect(asset.findExpression("happy") != null);
            try std.testing.expectApproxEqAbs(happy_w, asset.findExpression("happy").?.binds[0].weight, 0.002);
            try std.testing.expectEqual(@as(usize, 1), asset.spring_chains.len);
            try std.testing.expectApproxEqAbs(stiffness, asset.spring_chains[0].joints[0].stiffness, 0.002);

            const pos = try asset.readAccessorVec3(gpa, 0);
            defer gpa.free(pos);
            try std.testing.expectEqual(@as(usize, 3), pos.len);
            try std.testing.expectApproxEqAbs(vx, pos[0][0], 1e-5);

            const idx_read = try asset.readAccessorIndices(gpa, 1);
            defer gpa.free(idx_read);
            try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, idx_read);
        }
    }.property, .{ .trials = 64 });
}

test "synthetic VRM 0.0 GLB normalizes blendShapeGroups and rejects malformed containers" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const raw_weight = smith.valueRangeAtMost(u8, 0, 100);
            const json = try std.fmt.allocPrint(
                gpa,
                "{{\"asset\":{{\"version\":\"2.0\"}},\"nodes\":[{{\"name\":\"hips\",\"children\":[1]}},{{\"name\":\"hair\",\"translation\":[0,1.2,0]}}],\"extensions\":{{\"VRM\":{{\"meta\":{{\"title\":\"LegacyVrm\"}},\"humanoid\":{{\"humanBones\":[{{\"bone\":\"hips\",\"node\":0}}]}},\"blendShapeMaster\":{{\"blendShapeGroups\":[{{\"name\":\"Joy\",\"presetName\":\"joy\",\"binds\":[{{\"mesh\":0,\"index\":0,\"weight\":{d}}}]}}]}},\"secondaryAnimation\":{{\"colliderGroups\":[{{\"node\":0,\"colliders\":[{{\"offset\":{{\"x\":0,\"y\":0,\"z\":0}},\"radius\":0.2}}]}}],\"boneGroups\":[{{\"comment\":\"tail\",\"stiffiness\":1.5,\"gravityPower\":0.1,\"gravityDir\":{{\"x\":0,\"y\":-1,\"z\":0}},\"dragForce\":0.5,\"hitRadius\":0.02,\"bones\":[1],\"colliderGroups\":[0]}}]}}}}}}}}",
                .{raw_weight},
            );
            defer gpa.free(json);

            const glb = try buildSyntheticGlb(gpa, json, &.{});
            defer gpa.free(glb);

            var asset = try parseGlb(gpa, glb);
            defer asset.deinit();

            try std.testing.expectEqual(VrmSpecVersion.vrm0, asset.spec_version);
            try std.testing.expectEqualStrings("LegacyVrm", asset.meta.title);
            const happy = asset.findExpression("happy") orelse return error.TestUnexpectedResult;
            try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(raw_weight)) / 100.0, happy.binds[0].weight, 1e-4);
            try std.testing.expectEqual(@as(usize, 1), asset.spring_chains.len);

            var bad: [16]u8 = undefined;
            smith.bytes(&bad);
            if (std.mem.readInt(u32, bad[0..4], .little) != glb_magic) {
                try std.testing.expectError(GlbError.InvalidMagic, parseGlb(gpa, &bad));
            }
        }
    }.property, .{ .trials = 64 });
}
