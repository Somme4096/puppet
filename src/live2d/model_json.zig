const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const emotions = @import("emotions.zig");

pub const ParseError = error{
    InvalidJsonRoot,
    MissingParameters,
    InvalidExpressionParameter,
    InvalidMotionSegments,
};

pub const Exp3Document = struct {
    name: []u8,
    file_name: []u8,
    fade_in_time: f32 = 0.5,
    fade_out_time: f32 = 0.5,
    parameters: []emotions.ExpressionParameterDef,

    pub fn deinit(self: *Exp3Document, gpa: std.mem.Allocator) void {
        gpa.free(self.name);
        gpa.free(self.file_name);
        for (self.parameters) |p| {
            gpa.free(p.parameter_id);
        }
        gpa.free(self.parameters);
    }

    pub fn asDef(self: *const Exp3Document) emotions.ExpressionDef {
        return .{
            .name = self.name,
            .file_name = self.file_name,
            .parameters = self.parameters,
        };
    }
};

const RawExp3Param = struct {
    Id: ?[]const u8 = null,
    Value: ?f32 = null,
    Blend: ?[]const u8 = null,
};

const RawExp3 = struct {
    Type: ?[]const u8 = null,
    FadeInTime: f32 = 0.5,
    FadeOutTime: f32 = 0.5,
    Parameters: ?[]const RawExp3Param = null,
};

pub fn parseExp3(
    gpa: std.mem.Allocator,
    name: []const u8,
    file_name: []const u8,
    bytes: []const u8,
) !Exp3Document {
    const parsed = try std.json.parseFromSlice(RawExp3, gpa, bytes, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();

    const raw_params = parsed.value.Parameters orelse return ParseError.MissingParameters;

    const owned_name = try gpa.dupe(u8, name);
    errdefer gpa.free(owned_name);

    const owned_file = try gpa.dupe(u8, file_name);
    errdefer gpa.free(owned_file);

    const params = try gpa.alloc(emotions.ExpressionParameterDef, raw_params.len);
    var built: usize = 0;
    errdefer {
        for (params[0..built]) |p| gpa.free(p.parameter_id);
        gpa.free(params);
    }

    for (raw_params, 0..) |rp, idx| {
        const id = rp.Id orelse return ParseError.InvalidExpressionParameter;
        const val = rp.Value orelse return ParseError.InvalidExpressionParameter;
        if (!std.math.isFinite(val)) return ParseError.InvalidExpressionParameter;
        const blend = if (rp.Blend) |b| emotions.BlendMode.fromString(b) else .overwrite;
        params[idx] = .{
            .parameter_id = try gpa.dupe(u8, id),
            .value = val,
            .blend = blend,
        };
        built += 1;
    }

    return .{
        .name = owned_name,
        .file_name = owned_file,
        .fade_in_time = core.avatar.clampRange(parsed.value.FadeInTime, 0.0, 10.0),
        .fade_out_time = core.avatar.clampRange(parsed.value.FadeOutTime, 0.0, 10.0),
        .parameters = params,
    };
}

pub fn blendExpressionValues(
    definitions: []const emotions.ExpressionDef,
    weights: []const f32,
    parameter_id: []const u8,
    base_value: f32,
) f32 {
    var value = if (std.math.isFinite(base_value)) base_value else 0.0;
    const n = @min(definitions.len, weights.len);
    for (0..n) |i| {
        const w = core.avatar.clamp01(weights[i]);
        if (w <= 0.0) continue;
        for (definitions[i].parameters) |p| {
            if (!std.mem.eql(u8, p.parameter_id, parameter_id)) continue;
            const target = if (std.math.isFinite(p.value)) p.value else 0.0;
            value = switch (p.blend) {
                .overwrite => value + (target - value) * w,
                .add => value + target * w,
                .multiply => value * (1.0 + (target - 1.0) * w),
            };
        }
    }
    return if (std.math.isFinite(value)) value else 0.0;
}

pub const SegmentKind = enum(u8) {
    linear = 0,
    bezier = 1,
    stepped = 2,
    inverse_stepped = 3,
};

pub const MotionSegment = struct {
    kind: SegmentKind,
    t0: f32,
    v0: f32,
    c1_t: f32 = 0.0,
    c1_v: f32 = 0.0,
    c2_t: f32 = 0.0,
    c2_v: f32 = 0.0,
    t1: f32,
    v1: f32,

    pub fn evaluate(self: MotionSegment, time_s: f32) f32 {
        return switch (self.kind) {
            .linear => blk: {
                const span = self.t1 - self.t0;
                if (span <= 1e-6) break :blk self.v1;
                const u = core.avatar.clamp01((time_s - self.t0) / span);
                break :blk self.v0 + (self.v1 - self.v0) * u;
            },
            .bezier => evaluateBezierSegment(self, time_s),
            .stepped => if (time_s < self.t1) self.v0 else self.v1,
            .inverse_stepped => if (time_s > self.t0) self.v1 else self.v0,
        };
    }
};

fn evaluateBezierSegment(seg: MotionSegment, target_t: f32) f32 {
    if (target_t <= seg.t0) return seg.v0;
    if (target_t >= seg.t1) return seg.v1;

    var lo: f32 = 0.0;
    var hi: f32 = 1.0;
    var u: f32 = 0.5;
    for (0..20) |_| {
        u = (lo + hi) * 0.5;
        const bt = cubicBezier(seg.t0, seg.c1_t, seg.c2_t, seg.t1, u);
        if (bt < target_t) {
            lo = u;
        } else {
            hi = u;
        }
    }
    return cubicBezier(seg.v0, seg.c1_v, seg.c2_v, seg.v1, u);
}

fn cubicBezier(p0: f32, p1: f32, p2: f32, p3: f32, u: f32) f32 {
    const inv = 1.0 - u;
    const inv2 = inv * inv;
    const u_sq = u * u;
    return inv2 * inv * p0 + 3.0 * inv2 * u * p1 + 3.0 * inv * u_sq * p2 + u_sq * u * p3;
}

pub const CurveTarget = enum {
    model,
    parameter,
    part_opacity,
    other,

    pub fn fromString(raw: []const u8) CurveTarget {
        if (std.ascii.eqlIgnoreCase(raw, "Parameter")) return .parameter;
        if (std.ascii.eqlIgnoreCase(raw, "PartOpacity")) return .part_opacity;
        if (std.ascii.eqlIgnoreCase(raw, "Model")) return .model;
        return .other;
    }
};

pub const MotionCurve = struct {
    target: CurveTarget,
    id: []u8,
    fade_in_time: ?f32 = null,
    fade_out_time: ?f32 = null,
    segments: []MotionSegment,

    pub fn deinit(self: *MotionCurve, gpa: std.mem.Allocator) void {
        gpa.free(self.id);
        gpa.free(self.segments);
    }

    pub fn evaluate(self: *const MotionCurve, time_s: f32) f32 {
        if (self.segments.len == 0) return 0.0;
        const first = self.segments[0];
        if (time_s <= first.t0) return first.v0;

        for (self.segments) |seg| {
            if (time_s <= seg.t1) {
                return seg.evaluate(time_s);
            }
        }
        return self.segments[self.segments.len - 1].v1;
    }
};

pub const Motion3Document = struct {
    version: u32 = 3,
    duration: f32 = 0.0,
    fps: f32 = 30.0,
    loop: bool = false,
    are_beziers_restricted: bool = true,
    fade_in_time: f32 = 0.5,
    fade_out_time: f32 = 0.5,
    curves: []MotionCurve,

    pub fn deinit(self: *Motion3Document, gpa: std.mem.Allocator) void {
        for (self.curves) |*c| {
            c.deinit(gpa);
        }
        gpa.free(self.curves);
    }

    pub fn sampleTime(self: *const Motion3Document, elapsed_s: f32) f32 {
        const safe_t = @max(0.0, if (std.math.isFinite(elapsed_s)) elapsed_s else 0.0);
        if (self.duration <= 0.0) return safe_t;
        if (self.loop) return @mod(safe_t, self.duration);
        return @min(safe_t, self.duration);
    }

    pub fn evaluateParameter(self: *const Motion3Document, parameter_id: []const u8, elapsed_s: f32) ?f32 {
        const t = self.sampleTime(elapsed_s);
        for (self.curves) |*c| {
            if (c.target == .parameter and std.mem.eql(u8, c.id, parameter_id)) {
                return c.evaluate(t);
            }
        }
        return null;
    }
};

const RawMotionMeta = struct {
    Duration: f32 = 0.0,
    Fps: f32 = 30.0,
    Loop: bool = false,
    AreBeziersRestricted: bool = true,
    FadeInTime: f32 = 0.5,
    FadeOutTime: f32 = 0.5,
};

const RawMotionCurve = struct {
    Target: []const u8 = "Parameter",
    Id: []const u8 = "",
    FadeInTime: ?f32 = null,
    FadeOutTime: ?f32 = null,
    Segments: []const f32 = &.{},
};

const RawMotion3 = struct {
    Version: u32 = 3,
    Meta: ?RawMotionMeta = null,
    Curves: ?[]const RawMotionCurve = null,
};

pub fn parseMotion3(gpa: std.mem.Allocator, bytes: []const u8) !Motion3Document {
    const parsed = try std.json.parseFromSlice(RawMotion3, gpa, bytes, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();

    const meta = parsed.value.Meta orelse RawMotionMeta{};
    const raw_curves = parsed.value.Curves orelse &[_]RawMotionCurve{};

    const curves = try gpa.alloc(MotionCurve, raw_curves.len);
    var built: usize = 0;
    errdefer {
        for (curves[0..built]) |*c| c.deinit(gpa);
        gpa.free(curves);
    }

    for (raw_curves, 0..) |rc, idx| {
        const segs = try parseSegments(gpa, rc.Segments);
        errdefer gpa.free(segs);

        const id = try gpa.dupe(u8, rc.Id);
        curves[idx] = .{
            .target = CurveTarget.fromString(rc.Target),
            .id = id,
            .fade_in_time = rc.FadeInTime,
            .fade_out_time = rc.FadeOutTime,
            .segments = segs,
        };
        built += 1;
    }

    return .{
        .version = parsed.value.Version,
        .duration = @max(0.0, if (std.math.isFinite(meta.Duration)) meta.Duration else 0.0),
        .fps = @max(1.0, if (std.math.isFinite(meta.Fps)) meta.Fps else 30.0),
        .loop = meta.Loop,
        .are_beziers_restricted = meta.AreBeziersRestricted,
        .fade_in_time = core.avatar.clampRange(meta.FadeInTime, 0.0, 10.0),
        .fade_out_time = core.avatar.clampRange(meta.FadeOutTime, 0.0, 10.0),
        .curves = curves,
    };
}

fn parseSegments(gpa: std.mem.Allocator, raw: []const f32) ![]MotionSegment {
    if (raw.len == 0) return gpa.alloc(MotionSegment, 0);
    if (raw.len < 2) return ParseError.InvalidMotionSegments;

    var list: std.ArrayList(MotionSegment) = .empty;
    errdefer list.deinit(gpa);

    var cur_t = raw[0];
    var cur_v = raw[1];
    if (!std.math.isFinite(cur_t) or !std.math.isFinite(cur_v)) {
        return ParseError.InvalidMotionSegments;
    }

    if (raw.len == 2) {
        try list.append(gpa, .{
            .kind = .linear,
            .t0 = cur_t,
            .v0 = cur_v,
            .t1 = cur_t,
            .v1 = cur_v,
        });
        return list.toOwnedSlice(gpa);
    }

    var pos: usize = 2;
    while (pos < raw.len) {
        const kind_f = raw[pos];
        pos += 1;
        if (!std.math.isFinite(kind_f)) return ParseError.InvalidMotionSegments;
        const kind_int: i32 = @intFromFloat(kind_f);
        switch (kind_int) {
            0, 2, 3 => {
                if (pos + 2 > raw.len) return ParseError.InvalidMotionSegments;
                const t1 = raw[pos];
                const v1 = raw[pos + 1];
                pos += 2;
                if (!std.math.isFinite(t1) or !std.math.isFinite(v1)) return ParseError.InvalidMotionSegments;
                const kind: SegmentKind = switch (kind_int) {
                    0 => .linear,
                    2 => .stepped,
                    else => .inverse_stepped,
                };
                try list.append(gpa, .{
                    .kind = kind,
                    .t0 = cur_t,
                    .v0 = cur_v,
                    .t1 = t1,
                    .v1 = v1,
                });
                cur_t = t1;
                cur_v = v1;
            },
            1 => {
                if (pos + 6 > raw.len) return ParseError.InvalidMotionSegments;
                const c1t = raw[pos];
                const c1v = raw[pos + 1];
                const c2t = raw[pos + 2];
                const c2v = raw[pos + 3];
                const t1 = raw[pos + 4];
                const v1 = raw[pos + 5];
                pos += 6;
                if (!std.math.isFinite(c1t) or !std.math.isFinite(c1v) or
                    !std.math.isFinite(c2t) or !std.math.isFinite(c2v) or
                    !std.math.isFinite(t1) or !std.math.isFinite(v1))
                {
                    return ParseError.InvalidMotionSegments;
                }
                try list.append(gpa, .{
                    .kind = .bezier,
                    .t0 = cur_t,
                    .v0 = cur_v,
                    .c1_t = c1t,
                    .c1_v = c1v,
                    .c2_t = c2t,
                    .c2_v = c2v,
                    .t1 = t1,
                    .v1 = v1,
                });
                cur_t = t1;
                cur_v = v1;
            },
            else => return ParseError.InvalidMotionSegments,
        }
    }

    return list.toOwnedSlice(gpa);
}

pub const Model3ExpressionRef = struct {
    name: []u8,
    file: []u8,
};

pub const Model3MotionRef = struct {
    group: []u8,
    file: []u8,
    fade_in_time: ?f32 = null,
    fade_out_time: ?f32 = null,
};

pub const Model3HitArea = struct {
    id: []u8,
    name: []u8,
};

pub const Model3Document = struct {
    version: u32 = 3,
    moc: ?[]u8 = null,
    physics: ?[]u8 = null,
    pose: ?[]u8 = null,
    display_info: ?[]u8 = null,
    textures: std.ArrayList([]u8) = .empty,
    expressions: std.ArrayList(Model3ExpressionRef) = .empty,
    motions: std.ArrayList(Model3MotionRef) = .empty,
    hit_areas: std.ArrayList(Model3HitArea) = .empty,
    eye_blink_param_ids: std.ArrayList([]u8) = .empty,
    lip_sync_param_ids: std.ArrayList([]u8) = .empty,

    pub fn deinit(self: *Model3Document, gpa: std.mem.Allocator) void {
        if (self.moc) |s| gpa.free(s);
        if (self.physics) |s| gpa.free(s);
        if (self.pose) |s| gpa.free(s);
        if (self.display_info) |s| gpa.free(s);

        for (self.textures.items) |s| gpa.free(s);
        self.textures.deinit(gpa);

        for (self.expressions.items) |e| {
            gpa.free(e.name);
            gpa.free(e.file);
        }
        self.expressions.deinit(gpa);

        for (self.motions.items) |m| {
            gpa.free(m.group);
            gpa.free(m.file);
        }
        self.motions.deinit(gpa);

        for (self.hit_areas.items) |h| {
            gpa.free(h.id);
            gpa.free(h.name);
        }
        self.hit_areas.deinit(gpa);

        for (self.eye_blink_param_ids.items) |s| gpa.free(s);
        self.eye_blink_param_ids.deinit(gpa);

        for (self.lip_sync_param_ids.items) |s| gpa.free(s);
        self.lip_sync_param_ids.deinit(gpa);
    }
};

pub fn parseModel3(gpa: std.mem.Allocator, bytes: []const u8) !Model3Document {
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, bytes, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();

    if (parsed.value != .object) return ParseError.InvalidJsonRoot;
    const root = parsed.value.object;

    var doc: Model3Document = .{};
    errdefer doc.deinit(gpa);

    if (root.get("Version")) |ver| {
        if (ver == .integer and ver.integer >= 0) {
            doc.version = @intCast(ver.integer);
        }
    }

    if (root.get("FileReferences")) |refs_val| {
        if (refs_val == .object) {
            const refs = refs_val.object;
            if (jsonGetString(refs, "Moc")) |s| doc.moc = try gpa.dupe(u8, s);
            if (jsonGetString(refs, "Physics")) |s| doc.physics = try gpa.dupe(u8, s);
            if (jsonGetString(refs, "Pose")) |s| doc.pose = try gpa.dupe(u8, s);
            if (jsonGetString(refs, "DisplayInfo")) |s| doc.display_info = try gpa.dupe(u8, s);

            if (refs.get("Textures")) |tex_val| {
                if (tex_val == .array) {
                    for (tex_val.array.items) |item| {
                        if (item == .string and item.string.len > 0) {
                            try doc.textures.append(gpa, try gpa.dupe(u8, item.string));
                        }
                    }
                }
            }

            if (refs.get("Expressions")) |exp_val| {
                if (exp_val == .array) {
                    for (exp_val.array.items) |item| {
                        if (item == .string and item.string.len > 0) {
                            const f = try gpa.dupe(u8, item.string);
                            errdefer gpa.free(f);
                            const n = try gpa.dupe(u8, baseStem(item.string));
                            try doc.expressions.append(gpa, .{ .name = n, .file = f });
                        } else if (item == .object) {
                            const file_s = jsonGetString(item.object, "File") orelse continue;
                            const name_s = jsonGetString(item.object, "Name") orelse baseStem(file_s);
                            const f = try gpa.dupe(u8, file_s);
                            errdefer gpa.free(f);
                            const n = try gpa.dupe(u8, name_s);
                            try doc.expressions.append(gpa, .{ .name = n, .file = f });
                        }
                    }
                }
            }

            if (refs.get("Motions")) |mot_val| {
                if (mot_val == .object) {
                    var it = mot_val.object.iterator();
                    while (it.next()) |entry| {
                        const group_name = entry.key_ptr.*;
                        if (entry.value_ptr.* != .array) continue;
                        for (entry.value_ptr.array.items) |item| {
                            if (item != .object) continue;
                            const file_s = jsonGetString(item.object, "File") orelse continue;
                            const g = try gpa.dupe(u8, group_name);
                            errdefer gpa.free(g);
                            const f = try gpa.dupe(u8, file_s);
                            try doc.motions.append(gpa, .{
                                .group = g,
                                .file = f,
                                .fade_in_time = jsonGetFloat(item.object, "FadeInTime"),
                                .fade_out_time = jsonGetFloat(item.object, "FadeOutTime"),
                            });
                        }
                    }
                }
            }
        }
    }

    if (root.get("HitAreas")) |ha_val| {
        if (ha_val == .array) {
            for (ha_val.array.items) |item| {
                if (item != .object) continue;
                const id_s = jsonGetString(item.object, "Id") orelse "";
                const name_s = jsonGetString(item.object, "Name") orelse id_s;
                if (id_s.len == 0 and name_s.len == 0) continue;
                const id = try gpa.dupe(u8, id_s);
                errdefer gpa.free(id);
                const name = try gpa.dupe(u8, name_s);
                try doc.hit_areas.append(gpa, .{ .id = id, .name = name });
            }
        }
    }

    if (root.get("Groups")) |grp_val| {
        if (grp_val == .array) {
            for (grp_val.array.items) |item| {
                if (item != .object) continue;
                const name_s = jsonGetString(item.object, "Name") orelse continue;
                const ids_val = item.object.get("Ids") orelse continue;
                if (ids_val != .array) continue;
                const is_blink = std.ascii.eqlIgnoreCase(name_s, "EyeBlink");
                const is_lip = std.ascii.eqlIgnoreCase(name_s, "LipSync");
                if (!is_blink and !is_lip) continue;
                for (ids_val.array.items) |id_item| {
                    if (id_item != .string or id_item.string.len == 0) continue;
                    const duped = try gpa.dupe(u8, id_item.string);
                    if (is_blink) {
                        try doc.eye_blink_param_ids.append(gpa, duped);
                    } else {
                        try doc.lip_sync_param_ids.append(gpa, duped);
                    }
                }
            }
        }
    }

    return doc;
}

pub const ValidationStatus = enum {
    valid,
    warning,
    invalid,
};

pub const ValidationSeverity = enum {
    @"error",
    warning,
};

pub const ValidationIssueCode = enum {
    multiple_settings_files,
    missing_settings_file,
    invalid_settings_json,
    missing_moc_reference,
    invalid_moc_header,
    moc_too_large,
    moc_performance_risk,
    missing_reference,
    case_mismatch,
    invalid_resource_json,
    missing_display_info,
    unreferenced_expressions,
    unreferenced_motions,
};

pub const ValidationIssue = struct {
    code: ValidationIssueCode,
    severity: ValidationSeverity,
};

pub const MocCheckResult = struct {
    valid_header: bool = false,
    version: u8 = 0,
    size_bytes: usize = 0,
    too_large: bool = false,
    performance_risk: bool = false,
};

pub fn checkMocHeader(moc_bytes: []const u8) MocCheckResult {
    const valid_hdr = moc_bytes.len >= 5 and std.mem.eql(u8, moc_bytes[0..4], "MOC3");
    const ver: u8 = if (moc_bytes.len >= 5) moc_bytes[4] else 0;
    const size_mb = @as(f64, @floatFromInt(moc_bytes.len)) / (1024.0 * 1024.0);
    return .{
        .valid_header = valid_hdr,
        .version = ver,
        .size_bytes = moc_bytes.len,
        .too_large = size_mb > 100.0,
        .performance_risk = size_mb > 30.0 and size_mb <= 100.0,
    };
}

pub const ValidationReport = struct {
    status: ValidationStatus = .valid,
    entry_point: ?[]u8 = null,
    textures_discovered: usize = 0,
    textures_referenced: usize = 0,
    expressions_discovered: usize = 0,
    expressions_referenced: usize = 0,
    motions_discovered: usize = 0,
    motions_referenced: usize = 0,
    issues: std.ArrayList(ValidationIssue) = .empty,

    pub fn deinit(self: *ValidationReport, gpa: std.mem.Allocator) void {
        if (self.entry_point) |ep| gpa.free(ep);
        self.issues.deinit(gpa);
    }

    pub fn updateStatus(self: *ValidationReport) void {
        var has_warning = false;
        for (self.issues.items) |issue| {
            if (issue.severity == .@"error") {
                self.status = .invalid;
                return;
            }
            if (issue.severity == .warning) has_warning = true;
        }
        self.status = if (has_warning) .warning else .valid;
    }
};

pub fn isIgnoredArchivePath(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, "__MACOSX") or std.mem.startsWith(u8, seg, "._")) return true;
    }
    return false;
}

pub fn resolveArchivePath(gpa: std.mem.Allocator, settings_path: []const u8, reference: []const u8) ![]u8 {
    var segs: std.ArrayList([]const u8) = .empty;
    defer segs.deinit(gpa);

    const slash_idx = std.mem.lastIndexOfAny(u8, settings_path, "/\\");
    if (slash_idx) |idx| {
        var base_it = std.mem.tokenizeAny(u8, settings_path[0..idx], "/\\");
        while (base_it.next()) |s| {
            if (std.mem.eql(u8, s, ".")) continue;
            if (std.mem.eql(u8, s, "..")) {
                if (segs.items.len > 0) _ = segs.pop();
                continue;
            }
            try segs.append(gpa, s);
        }
    }

    var ref_it = std.mem.tokenizeAny(u8, reference, "/\\");
    while (ref_it.next()) |s| {
        if (std.mem.eql(u8, s, ".")) continue;
        if (std.mem.eql(u8, s, "..")) {
            if (segs.items.len > 0) _ = segs.pop();
            continue;
        }
        try segs.append(gpa, s);
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (segs.items, 0..) |s, i| {
        if (i > 0) try out.append(gpa, '/');
        try out.appendSlice(gpa, s);
    }
    return out.toOwnedSlice(gpa);
}

pub fn validateModelArchive(
    gpa: std.mem.Allocator,
    entry_paths: []const []const u8,
    model3_bytes_opt: ?[]const u8,
    moc_bytes_opt: ?[]const u8,
) !ValidationReport {
    var report: ValidationReport = .{};
    errdefer report.deinit(gpa);

    var settings_count: usize = 0;
    var moc_count: usize = 0;
    var first_settings: ?[]const u8 = null;

    for (entry_paths) |p| {
        if (isIgnoredArchivePath(p)) continue;
        if (endsWithIgnoreCase(p, ".model3.json")) {
            settings_count += 1;
            if (first_settings == null) first_settings = p;
        } else if (endsWithIgnoreCase(p, ".moc3")) {
            moc_count += 1;
        } else if (endsWithIgnoreCase(p, ".png")) {
            report.textures_discovered += 1;
        } else if (endsWithIgnoreCase(p, ".exp3.json")) {
            report.expressions_discovered += 1;
        } else if (endsWithIgnoreCase(p, ".motion3.json")) {
            report.motions_discovered += 1;
        }
    }

    if (first_settings) |ep| {
        report.entry_point = try gpa.dupe(u8, ep);
        if (settings_count > 1) {
            try report.issues.append(gpa, .{ .code = .multiple_settings_files, .severity = .warning });
        }
    } else if (moc_count != 1) {
        try report.issues.append(gpa, .{ .code = .missing_settings_file, .severity = .@"error" });
    }

    if (first_settings != null and model3_bytes_opt != null) {
        var parsed_model = parseModel3(gpa, model3_bytes_opt.?) catch {
            try report.issues.append(gpa, .{ .code = .invalid_settings_json, .severity = .@"error" });
            report.updateStatus();
            return report;
        };
        defer parsed_model.deinit(gpa);

        const ep = first_settings.?;
        if (parsed_model.moc) |moc_ref| {
            try checkArchiveReference(gpa, &report, entry_paths, ep, moc_ref, .@"error");
        } else {
            try report.issues.append(gpa, .{ .code = .missing_moc_reference, .severity = .@"error" });
        }

        report.textures_referenced = parsed_model.textures.items.len;
        if (parsed_model.textures.items.len == 0) {
            try report.issues.append(gpa, .{ .code = .missing_reference, .severity = .@"error" });
        }
        for (parsed_model.textures.items) |tex| {
            try checkArchiveReference(gpa, &report, entry_paths, ep, tex, .@"error");
        }

        if (parsed_model.physics) |phys| {
            try checkArchiveReference(gpa, &report, entry_paths, ep, phys, .warning);
        }
        if (parsed_model.pose) |pose| {
            try checkArchiveReference(gpa, &report, entry_paths, ep, pose, .warning);
        }
        if (parsed_model.display_info) |cdi| {
            const resolved = try resolveArchivePath(gpa, ep, cdi);
            defer gpa.free(resolved);
            if (!containsPath(entry_paths, resolved)) {
                try report.issues.append(gpa, .{ .code = .missing_display_info, .severity = .warning });
            }
        }

        report.expressions_referenced = parsed_model.expressions.items.len;
        for (parsed_model.expressions.items) |exp| {
            try checkArchiveReference(gpa, &report, entry_paths, ep, exp.file, .warning);
        }
        report.motions_referenced = parsed_model.motions.items.len;
        for (parsed_model.motions.items) |mot| {
            try checkArchiveReference(gpa, &report, entry_paths, ep, mot.file, .warning);
        }
    }

    if (moc_bytes_opt) |moc_bytes| {
        const moc_check = checkMocHeader(moc_bytes);
        if (!moc_check.valid_header) {
            try report.issues.append(gpa, .{ .code = .invalid_moc_header, .severity = .@"error" });
        }
        if (moc_check.too_large) {
            try report.issues.append(gpa, .{ .code = .moc_too_large, .severity = .@"error" });
        } else if (moc_check.performance_risk) {
            try report.issues.append(gpa, .{ .code = .moc_performance_risk, .severity = .warning });
        }
    }

    report.updateStatus();
    return report;
}

fn checkArchiveReference(
    gpa: std.mem.Allocator,
    report: *ValidationReport,
    entry_paths: []const []const u8,
    settings_path: []const u8,
    reference: []const u8,
    severity: ValidationSeverity,
) !void {
    const expected = try resolveArchivePath(gpa, settings_path, reference);
    defer gpa.free(expected);

    if (containsPath(entry_paths, expected)) return;

    for (entry_paths) |p| {
        if (std.ascii.eqlIgnoreCase(p, expected)) {
            try report.issues.append(gpa, .{ .code = .case_mismatch, .severity = severity });
            return;
        }
    }
    try report.issues.append(gpa, .{ .code = .missing_reference, .severity = severity });
}

fn containsPath(paths: []const []const u8, needle: []const u8) bool {
    for (paths) |p| {
        if (std.mem.eql(u8, p, needle)) return true;
    }
    return false;
}

fn jsonGetString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = obj.get(key) orelse return null;
    if (val == .string and val.string.len > 0) return val.string;
    return null;
}

fn jsonGetFloat(obj: std.json.ObjectMap, key: []const u8) ?f32 {
    const val = obj.get(key) orelse return null;
    return switch (val) {
        .float => @floatCast(val.float),
        .integer => @floatFromInt(val.integer),
        .number_string => std.fmt.parseFloat(f32, val.number_string) catch null,
        else => null,
    };
}

pub fn baseStem(path: []const u8) []const u8 {
    const after_slash = if (std.mem.lastIndexOfAny(u8, path, "/\\")) |idx| path[idx + 1 ..] else path;
    if (std.mem.indexOfScalar(u8, after_slash, '.')) |dot| return after_slash[0..dot];
    return after_slash;
}

pub fn resolveSiblingPath(gpa: std.mem.Allocator, base_file_path: []const u8, relative_ref: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(relative_ref)) {
        return gpa.dupe(u8, relative_ref);
    }
    if (std.fs.path.dirname(base_file_path)) |dir| {
        if (dir.len > 0) {
            return std.fs.path.join(gpa, &.{ dir, relative_ref });
        }
    }
    return gpa.dupe(u8, relative_ref);
}

pub const Pose3Group = struct {
    part_ids: [][]u8,

    pub fn deinit(self: *Pose3Group, gpa: std.mem.Allocator) void {
        for (self.part_ids) |id| {
            gpa.free(id);
        }
        gpa.free(self.part_ids);
    }
};

pub const Pose3Document = struct {
    fade_in_time: f32 = 0.5,
    groups: []Pose3Group,

    pub fn deinit(self: *Pose3Document, gpa: std.mem.Allocator) void {
        for (self.groups) |*g| {
            g.deinit(gpa);
        }
        gpa.free(self.groups);
    }
};

const RawPose3Entry = struct {
    Id: ?[]const u8 = null,
};

const RawPose3 = struct {
    FadeInTime: f32 = 0.5,
    Groups: ?[]const []const RawPose3Entry = null,
};

pub fn parsePose3(gpa: std.mem.Allocator, bytes: []const u8) !Pose3Document {
    const parsed = try std.json.parseFromSlice(RawPose3, gpa, bytes, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();

    const raw_groups = parsed.value.Groups orelse &[_][]const RawPose3Entry{};
    const groups = try gpa.alloc(Pose3Group, raw_groups.len);
    var built_groups: usize = 0;
    errdefer {
        for (groups[0..built_groups]) |*g| g.deinit(gpa);
        gpa.free(groups);
    }

    for (raw_groups, 0..) |rg, gi| {
        var ids: std.ArrayList([]u8) = .empty;
        errdefer {
            for (ids.items) |id| gpa.free(id);
            ids.deinit(gpa);
        }
        for (rg) |entry| {
            const raw_id = entry.Id orelse continue;
            if (raw_id.len == 0) continue;
            try ids.append(gpa, try gpa.dupe(u8, raw_id));
        }
        groups[gi] = .{ .part_ids = try ids.toOwnedSlice(gpa) };
        built_groups += 1;
    }

    return .{
        .fade_in_time = core.avatar.clampRange(parsed.value.FadeInTime, 0.0, 10.0),
        .groups = groups,
    };
}

fn endsWithIgnoreCase(haystack: []const u8, suffix: []const u8) bool {
    if (haystack.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[haystack.len - suffix.len ..], suffix);
}

test "model3, exp3, and motion3 parsers handle valid JSON and bezier/linear keyframe evaluation" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const model_json_bytes =
                \\{"Version":3,"FileReferences":{"Moc":"avatar.moc3","Textures":["tex/00.png"],"Expressions":[{"Name":"Happy","File":"exp/happy.exp3.json"}],"Motions":{"Idle":[{"File":"mot/idle.motion3.json"}]}},"HitAreas":[{"Id":"HitHead","Name":"Head"}]}
            ;
            var model_doc = try parseModel3(gpa, model_json_bytes);
            defer model_doc.deinit(gpa);
            try std.testing.expectEqualStrings("avatar.moc3", model_doc.moc.?);
            try std.testing.expectEqual(@as(usize, 1), model_doc.textures.items.len);
            try std.testing.expectEqual(@as(usize, 1), model_doc.expressions.items.len);
            try std.testing.expectEqual(@as(usize, 1), model_doc.motions.items.len);

            const exp_json_bytes =
                \\{"Type":"Live2D Expression","FadeInTime":0.4,"Parameters":[{"Id":"ParamMouthForm","Value":0.8,"Blend":"Add"}]}
            ;
            var exp_doc = try parseExp3(gpa, "Happy", "happy.exp3.json", exp_json_bytes);
            defer exp_doc.deinit(gpa);
            const defs = [_]emotions.ExpressionDef{exp_doc.asDef()};
            const w = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;
            const blended = blendExpressionValues(&defs, &[_]f32{w}, "ParamMouthForm", 0.1);
            try std.testing.expectApproxEqAbs(0.1 + 0.8 * w, blended, 1e-4);

            const motion_json_bytes =
                \\{"Version":3,"Meta":{"Duration":2.0,"Fps":30.0,"Loop":true},"Curves":[{"Target":"Parameter","Id":"ParamAngleX","Segments":[0.0,0.0,0,1.0,10.0,1,1.3,10.0,1.7,20.0,2.0,20.0]}]}
            ;
            var mot_doc = try parseMotion3(gpa, motion_json_bytes);
            defer mot_doc.deinit(gpa);
            const t = @as(f32, @floatFromInt(smith.valueRangeAtMost(u16, 0, 4000))) / 1000.0;
            const v = mot_doc.evaluateParameter("ParamAngleX", t).?;
            try std.testing.expect(std.math.isFinite(v));
            try std.testing.expect(v >= -0.001 and v <= 20.001);
        }
    }.property, .{});
}

test "archive path resolution and validator detect valid models, missing files, and bad MOC headers" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const resolved = try resolveArchivePath(gpa, "chars/hiyori/hiyori.model3.json", "../shared/idle.motion3.json");
            defer gpa.free(resolved);
            try std.testing.expectEqualStrings("chars/shared/idle.motion3.json", resolved);

            const model_json_bytes =
                \\{"Version":3,"FileReferences":{"Moc":"avatar.moc3","Textures":["tex/00.png"]}}
            ;
            const good_paths = [_][]const u8{ "model/hiyori.model3.json", "model/avatar.moc3", "model/tex/00.png" };
            const valid_moc = [_]u8{ 'M', 'O', 'C', '3', 4, 0, 0, 0 };
            const bad_moc = [_]u8{ 'B', 'A', 'D', '0', 1, 0, 0, 0 };
            const use_valid_moc = smith.value(bool);

            var report = try validateModelArchive(
                gpa,
                &good_paths,
                model_json_bytes,
                if (use_valid_moc) &valid_moc else &bad_moc,
            );
            defer report.deinit(gpa);

            if (use_valid_moc) {
                try std.testing.expectEqual(ValidationStatus.valid, report.status);
            } else {
                try std.testing.expectEqual(ValidationStatus.invalid, report.status);
            }
        }
    }.property, .{});
}

test "parsePose3 and resolveSiblingPath handle Hiyori arm groups and absolute or relative paths" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const pose_bytes =
                \\{"Type":"Live2D Pose","FadeInTime":0.5,"Groups":[[{"Id":"PartArmA","Link":[]},{"Id":"PartArmB","Link":[]}]]}
            ;
            var pose_doc = try parsePose3(gpa, pose_bytes);
            defer pose_doc.deinit(gpa);
            try std.testing.expectEqual(@as(usize, 1), pose_doc.groups.len);
            try std.testing.expectEqual(@as(usize, 2), pose_doc.groups[0].part_ids.len);
            try std.testing.expectEqualStrings("PartArmA", pose_doc.groups[0].part_ids[0]);
            try std.testing.expectEqualStrings("PartArmB", pose_doc.groups[0].part_ids[1]);

            const use_abs = smith.value(bool);
            const base = if (use_abs) "/opt/models/Hiyori/Hiyori.model3.json" else "assets/live2d/Hiyori/Hiyori.model3.json";
            const expected = if (use_abs) "/opt/models/Hiyori/Hiyori.2048/texture_00.png" else "assets/live2d/Hiyori/Hiyori.2048/texture_00.png";
            const resolved = try resolveSiblingPath(gpa, base, "Hiyori.2048/texture_00.png");
            defer gpa.free(resolved);
            try std.testing.expectEqualStrings(expected, resolved);
        }
    }.property, .{});
}
