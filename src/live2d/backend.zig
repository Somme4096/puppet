const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const emotions = @import("emotions.zig");
const eye_tracking = @import("eye_tracking.zig");
const spring = @import("spring.zig");
const model_json = @import("model_json.zig");
const cubism_dyn = @import("cubism_dyn.zig");
const png = @import("png.zig");

pub const Vec2 = cubism_dyn.CsmVector2;

pub const DrawableBlendMode = enum {
    normal,
    additive,
    multiplicative,
};

pub const DrawableMesh = struct {
    drawable_index: usize,
    texture_index: u32,
    render_order: i32,
    opacity: f32,
    blend_mode: DrawableBlendMode = .normal,
    double_sided: bool = false,
    is_inverted_mask: bool = false,
    masks: []const c_int = &.{},
    multiply_color: [4]f32 = .{ 1.0, 1.0, 1.0, 1.0 },
    positions: []const Vec2,
    uvs: []const Vec2,
    indices: []const u16,
};

pub const RenderScene = struct {
    drawables: []const DrawableMesh = &.{},
    all_drawables: []const DrawableMesh = &.{},
    textures: []const png.RgbaImage = &.{},
    texture_generation: u64 = 0,
    canvas: cubism_dyn.CanvasInfo = .{},
    using_cubism_core: bool = false,
};

pub const AvatarStepResult = struct {
    pose: core.avatar.AvatarPoseOutput,
    drawables: []const DrawableMesh,
    head_rect: ?eye_tracking.CanvasRect = null,
    using_cubism_core: bool = false,
};

pub const LipSyncHandoff = struct {
    pub const release_duration_s: f32 = 0.200;
    pub const handoff_hold_s: f32 = 0.500;

    release_remaining_s: f32 = 0.0,
    handoff_remaining_s: f32 = 0.0,
    last_forced_value: f32 = 0.0,

    pub fn step(
        self: *LipSyncHandoff,
        dt: f32,
        speaking: bool,
        vowels: core.avatar.VowelWeights,
        gain: f32,
        cap: f32,
        motion_mouth_open: f32,
    ) f32 {
        const safe_dt = core.avatar.clampRange(dt, 0.0, 0.25);
        const safe_gain = core.avatar.clampRange(gain, 0.0, 3.0);
        const safe_cap = core.avatar.clampRange(cap, 0.05, 1.0);
        const motion_val = core.avatar.clamp01(motion_mouth_open);

        if (speaking) {
            const raw = vowels.maxWeight() * safe_gain;
            const target = @min(safe_cap, core.avatar.clamp01(raw));
            self.last_forced_value = target;
            self.release_remaining_s = release_duration_s;
            self.handoff_remaining_s = handoff_hold_s;
            return target;
        }

        if (self.release_remaining_s <= 0.0) {
            if (self.handoff_remaining_s > 0.0) {
                self.handoff_remaining_s = @max(0.0, self.handoff_remaining_s - safe_dt);
                return 0.0;
            }
            return motion_val;
        }

        self.release_remaining_s = @max(0.0, self.release_remaining_s - safe_dt);
        const t = 1.0 - self.release_remaining_s / release_duration_s;
        const blend = smoothstep(t);
        return core.avatar.clamp01(self.last_forced_value * (1.0 - blend) + motion_val * blend);
    }

    pub fn reset(self: *LipSyncHandoff) void {
        self.release_remaining_s = 0.0;
        self.handoff_remaining_s = 0.0;
        self.last_forced_value = 0.0;
    }

    fn smoothstep(t_raw: f32) f32 {
        const t = core.avatar.clamp01(t_raw);
        return t * t * (3.0 - 2.0 * t);
    }
};

pub const Live2dAvatar = struct {
    gpa: std.mem.Allocator,
    elapsed_s: f64 = 0.0,
    prev_beat_high: bool = false,

    auto_blink_enabled: bool = true,
    eye_saccades_enabled: bool = true,
    cursor_tracking_enabled: bool = true,
    idle_breathing_enabled: bool = true,
    beat_sync_enabled: bool = false,
    lipsync_enabled: bool = true,
    lipsync_gain: f32 = 0.9,
    lipsync_cap: f32 = 0.7,

    viewport_width: f32 = 360.0,
    viewport_height: f32 = 480.0,
    model_width: f32 = 1000.0,
    model_height: f32 = 1000.0,
    spring_dynamics: spring.SpringDynamics = .{},

    emotion_blender: emotions.EmotionBlender = .{},
    expressions: emotions.ExpressionRegistry = .{},
    eye_tracking: eye_tracking.EyeTrackingController,
    motion_spring: spring.MotionSpringController = .{},
    beat_sync: spring.BeatSyncController = .{},
    touch_tracker: spring.TouchGestureTracker = .{},
    touch_reaction: spring.TouchReaction = .{},
    lip_sync: LipSyncHandoff = .{},

    model_doc: ?model_json.Model3Document = null,
    pose_doc: ?model_json.Pose3Document = null,
    active_motion: ?model_json.Motion3Document = null,
    motion_time_s: f32 = 0.0,

    cubism_lib: ?cubism_dyn.Library = null,
    cubism_model: ?cubism_dyn.CubismModel = null,
    canvas_info: cubism_dyn.CanvasInfo = .{},
    last_cubism_error: ?cubism_dyn.LoadError = null,
    cubism_diagnostics: cubism_dyn.LoadDiagnostics = .{},

    textures: std.ArrayList(png.RgbaImage) = .empty,
    texture_generation: u64 = 0,
    all_drawables: std.ArrayList(DrawableMesh) = .empty,
    drawables: std.ArrayList(DrawableMesh) = .empty,
    last_pose: core.avatar.AvatarPoseOutput = .{},

    pub fn init(gpa: std.mem.Allocator, seed: u64) Live2dAvatar {
        return .{
            .gpa = gpa,
            .eye_tracking = eye_tracking.EyeTrackingController.init(seed),
        };
    }

    pub fn deinit(self: *Live2dAvatar) void {
        self.drawables.deinit(self.gpa);
        self.all_drawables.deinit(self.gpa);
        self.clearTextures();
        self.textures.deinit(self.gpa);
        self.expressions.deinit(self.gpa);
        if (self.active_motion) |*m| m.deinit(self.gpa);
        if (self.pose_doc) |*p| p.deinit(self.gpa);
        if (self.model_doc) |*d| d.deinit(self.gpa);
        if (self.cubism_model) |*cm| cm.deinit(self.gpa);
        if (self.cubism_lib) |*lib| lib.close();
    }

    fn clearTextures(self: *Live2dAvatar) void {
        for (self.textures.items) |*img| {
            img.deinit(self.gpa);
        }
        self.textures.clearRetainingCapacity();
    }

    pub fn applySettings(self: *Live2dAvatar, settings: *const core.settings.AppSettings) void {
        self.auto_blink_enabled = settings.motion.auto_blink;
        self.eye_saccades_enabled = settings.motion.eye_saccades;
        self.cursor_tracking_enabled = settings.motion.cursor_tracking;
        self.idle_breathing_enabled = settings.motion.idle_breathing;
        self.beat_sync_enabled = settings.motion.beat_sync_enabled;
        self.lipsync_enabled = settings.motion.lipsync_enabled;
        self.lipsync_gain = settings.motion.lipsync_gain;
        self.lipsync_cap = settings.motion.lipsync_cap;
        self.viewport_width = @floatFromInt(settings.window.width);
        self.viewport_height = @floatFromInt(settings.window.height);
    }

    pub fn tryLoadCubismCore(self: *Live2dAvatar, explicit_path: ?[]const u8) bool {
        if (self.cubism_lib != null) return true;
        var diag: cubism_dyn.LoadDiagnostics = .{};
        if (cubism_dyn.Library.open(explicit_path, &diag)) |lib| {
            self.cubism_lib = lib;
            self.cubism_diagnostics = diag;
            self.last_cubism_error = null;
            return true;
        } else |err| {
            self.cubism_diagnostics = diag;
            self.last_cubism_error = err;
            return false;
        }
    }

    pub fn loadModel3Json(self: *Live2dAvatar, bytes: []const u8) !void {
        const doc = try model_json.parseModel3(self.gpa, bytes);
        if (self.model_doc) |*prev| prev.deinit(self.gpa);
        self.model_doc = doc;
    }

    pub fn loadPose3Json(self: *Live2dAvatar, bytes: []const u8) !void {
        const doc = try model_json.parsePose3(self.gpa, bytes);
        if (self.pose_doc) |*prev| prev.deinit(self.gpa);
        self.pose_doc = doc;
    }

    pub fn loadMotion3Json(self: *Live2dAvatar, bytes: []const u8) !void {
        const doc = try model_json.parseMotion3(self.gpa, bytes);
        if (self.active_motion) |*prev| prev.deinit(self.gpa);
        self.active_motion = doc;
        self.motion_time_s = 0.0;
    }

    pub fn loadExp3Json(self: *Live2dAvatar, name: []const u8, file_name: []const u8, bytes: []const u8) !void {
        var doc = try model_json.parseExp3(self.gpa, name, file_name, bytes);
        defer doc.deinit(self.gpa);
        const lookup = self.cubismParameterAccess();
        try self.expressions.register(self.gpa, doc.asDef(), lookup);
    }

    pub fn loadMocBytes(self: *Live2dAvatar, moc_bytes: []const u8) !void {
        const lib = &(self.cubism_lib orelse {
            return self.last_cubism_error orelse cubism_dyn.LoadError.CubismCoreLibraryNotFound;
        });
        const cm = try cubism_dyn.CubismModel.initFromMocBytes(self.gpa, &lib.api, moc_bytes);
        if (self.cubism_model) |*prev| prev.deinit(self.gpa);
        self.cubism_model = cm;
        self.drawables.clearRetainingCapacity();
        self.all_drawables.clearRetainingCapacity();
        self.canvas_info = cm.readCanvasInfo();
        self.model_width = self.canvas_info.width * self.canvas_info.pixels_per_unit;
        self.model_height = self.canvas_info.height * self.canvas_info.pixels_per_unit;
    }

    pub fn loadModelFromFile(self: *Live2dAvatar, io: std.Io, model3_path: []const u8) !void {
        const cwd = std.Io.Dir.cwd();
        const model_bytes = try cwd.readFileAlloc(io, model3_path, self.gpa, .limited(8 * 1024 * 1024));
        defer self.gpa.free(model_bytes);

        try self.loadModel3Json(model_bytes);
        if (self.pose_doc) |*prev| {
            prev.deinit(self.gpa);
            self.pose_doc = null;
        }
        if (self.active_motion) |*prev| {
            prev.deinit(self.gpa);
            self.active_motion = null;
        }
        self.expressions.clear(self.gpa);

        _ = self.tryLoadCubismCore(null);
        const doc = &(self.model_doc orelse return error.MissingModelDocument);

        if (doc.moc) |moc_ref| {
            const moc_path = try model_json.resolveSiblingPath(self.gpa, model3_path, moc_ref);
            defer self.gpa.free(moc_path);
            const moc_bytes = try cwd.readFileAlloc(io, moc_path, self.gpa, .limited(64 * 1024 * 1024));
            defer self.gpa.free(moc_bytes);
            try self.loadMocBytes(moc_bytes);
        } else {
            return error.MissingMocReference;
        }

        if (doc.pose) |pose_ref| {
            const pose_path = try model_json.resolveSiblingPath(self.gpa, model3_path, pose_ref);
            defer self.gpa.free(pose_path);
            if (cwd.readFileAlloc(io, pose_path, self.gpa, .limited(2 * 1024 * 1024))) |pose_bytes| {
                defer self.gpa.free(pose_bytes);
                self.loadPose3Json(pose_bytes) catch {};
            } else |_| {}
        }

        for (doc.expressions.items) |exp_ref| {
            const exp_path = try model_json.resolveSiblingPath(self.gpa, model3_path, exp_ref.file);
            defer self.gpa.free(exp_path);
            if (cwd.readFileAlloc(io, exp_path, self.gpa, .limited(2 * 1024 * 1024))) |exp_bytes| {
                defer self.gpa.free(exp_bytes);
                self.loadExp3Json(exp_ref.name, exp_ref.file, exp_bytes) catch {};
            } else |_| {}
        }

        if (selectIdleMotionRef(doc.motions.items)) |mot_ref| {
            const mot_path = try model_json.resolveSiblingPath(self.gpa, model3_path, mot_ref.file);
            defer self.gpa.free(mot_path);
            if (cwd.readFileAlloc(io, mot_path, self.gpa, .limited(8 * 1024 * 1024))) |mot_bytes| {
                defer self.gpa.free(mot_bytes);
                if (self.loadMotion3Json(mot_bytes)) |_| {
                    if (self.active_motion) |*mot| {
                        mot.loop = true;
                    }
                } else |_| {}
            } else |_| {}
        }

        var next_textures: std.ArrayList(png.RgbaImage) = .empty;
        errdefer {
            for (next_textures.items) |*img| img.deinit(self.gpa);
            next_textures.deinit(self.gpa);
        }
        for (doc.textures.items) |tex_ref| {
            const tex_path = try model_json.resolveSiblingPath(self.gpa, model3_path, tex_ref);
            defer self.gpa.free(tex_path);
            const tex_bytes = try cwd.readFileAlloc(io, tex_path, self.gpa, .limited(64 * 1024 * 1024));
            defer self.gpa.free(tex_bytes);
            const decoded = try png.decodeRgba(self.gpa, tex_bytes, true);
            try next_textures.append(self.gpa, decoded);
        }

        self.clearTextures();
        self.textures.deinit(self.gpa);
        self.textures = next_textures;
        self.texture_generation +%= 1;
    }

    pub fn renderScene(self: *const Live2dAvatar) RenderScene {
        return .{
            .drawables = self.drawables.items,
            .all_drawables = self.all_drawables.items,
            .textures = self.textures.items,
            .texture_generation = self.texture_generation,
            .canvas = self.canvas_info,
            .using_cubism_core = self.cubism_model != null,
        };
    }

    pub fn fitToViewport(self: *const Live2dAvatar, offset_y_factor: f32) spring.FitModelResult {
        return spring.fitModel(self.viewport_width, self.viewport_height, self.model_width, self.model_height, offset_y_factor);
    }

    pub fn headBoundsInViewport(self: *const Live2dAvatar) eye_tracking.CanvasRect {
        const w = @max(1.0, self.viewport_width);
        const h = @max(1.0, self.viewport_height);
        const head_w = w * 0.42;
        const head_h = h * 0.30;
        const cx = w * 0.5 + self.last_pose.head_x * w * 0.04;
        const cy = h * 0.28 - self.last_pose.head_y * h * 0.03;
        return .{
            .x = cx - head_w * 0.5,
            .y = cy - head_h * 0.5,
            .width = head_w,
            .height = head_h,
        };
    }

    pub fn bodyBoundsInViewport(self: *const Live2dAvatar) eye_tracking.CanvasRect {
        const w = @max(1.0, self.viewport_width);
        const h = @max(1.0, self.viewport_height);
        return .{
            .x = w * 0.22,
            .y = h * 0.42,
            .width = w * 0.56,
            .height = h * 0.52,
        };
    }

    pub fn hitTest(self: *const Live2dAvatar, px: f32, py: f32) core.avatar.TouchHitZone {
        if (!std.math.isFinite(px) or !std.math.isFinite(py)) return .none;
        const head = self.headBoundsInViewport();
        const body = self.bodyBoundsInViewport();
        const in_head = head.contains(px, py);
        const in_body = body.contains(px, py);

        if (self.drawables.items.len > 0) {
            var in_mesh = false;
            for (self.drawables.items) |mesh| {
                const verts: [*]const f32 = @ptrCast(mesh.positions.ptr);
                if (spring.isPointInMesh(px, py, verts[0 .. mesh.positions.len * 2], mesh.indices)) {
                    in_mesh = true;
                    break;
                }
            }
            return spring.classifyTouchZone(&.{}, in_head, in_mesh or in_head or in_body);
        }

        return spring.classifyTouchZone(&.{}, in_head, in_head or in_body);
    }

    pub fn onPointerDown(self: *Live2dAvatar, px: f32, py: f32, at_ms: f64) void {
        const zone = self.hitTest(px, py);
        const side = pointerSide(px, self.viewport_width);
        self.touch_tracker.down(.{ .x = px, .y = py, .at_ms = at_ms, .zone = zone, .side = side });
    }

    pub fn onPointerMove(self: *Live2dAvatar, px: f32, py: f32, at_ms: f64) ?spring.TouchEvent {
        const zone = self.hitTest(px, py);
        const side = pointerSide(px, self.viewport_width);
        if (self.touch_tracker.move(.{ .x = px, .y = py, .at_ms = at_ms, .zone = zone, .side = side })) |ev| {
            self.touch_reaction.trigger(ev, self.elapsed_s);
            return ev;
        }
        return null;
    }

    pub fn onPointerUp(self: *Live2dAvatar, px: f32, py: f32, at_ms: f64) ?spring.TouchEvent {
        const zone = self.hitTest(px, py);
        const side = pointerSide(px, self.viewport_width);
        if (self.touch_tracker.up(.{ .x = px, .y = py, .at_ms = at_ms, .zone = zone, .side = side })) |ev| {
            self.touch_reaction.trigger(ev, self.elapsed_s);
            return ev;
        }
        return null;
    }

    pub fn onPointerCancel(self: *Live2dAvatar) void {
        self.touch_tracker.cancel();
    }

    pub fn step(self: *Live2dAvatar, input: core.avatar.AvatarFrameInput) !AvatarStepResult {
        const safe_dt = core.avatar.clampRange(input.dt, 0.0, 0.1);
        self.elapsed_s += safe_dt;

        const emo = self.emotion_blender.step(input.emotion, safe_dt);
        _ = self.expressions.activateWeighted(input.emotion.toName(), 1.0);

        const eye_out = self.eye_tracking.step(
            safe_dt,
            input.gaze,
            self.cursor_tracking_enabled,
            self.eye_saccades_enabled,
            self.auto_blink_enabled,
            self.idle_breathing_enabled,
            emo.eye_open_scale,
            emo.eye_open_scale,
        );

        var motion_hx: f32 = 0.0;
        var motion_hy: f32 = 0.0;
        var motion_hz: f32 = 0.0;
        var motion_bx: f32 = 0.0;
        var motion_by: f32 = 0.0;
        var motion_bz: f32 = 0.0;
        var motion_mouth: f32 = 0.0;

        if (self.active_motion) |*mot| {
            self.motion_time_s += safe_dt;
            if (mot.evaluateParameter("ParamAngleX", self.motion_time_s)) |v| motion_hx = v / 30.0;
            if (mot.evaluateParameter("ParamAngleY", self.motion_time_s)) |v| motion_hy = v / 30.0;
            if (mot.evaluateParameter("ParamAngleZ", self.motion_time_s)) |v| motion_hz = v / 30.0;
            if (mot.evaluateParameter("ParamBodyAngleX", self.motion_time_s)) |v| motion_bx = v / 10.0;
            if (mot.evaluateParameter("ParamBodyAngleY", self.motion_time_s)) |v| motion_by = v / 10.0;
            if (mot.evaluateParameter("ParamBodyAngleZ", self.motion_time_s)) |v| motion_bz = v / 10.0;
            if (mot.evaluateParameter("ParamMouthOpenY", self.motion_time_s)) |v| motion_mouth = v;
        }

        const act = activityOffset(input.activity, self.elapsed_s);

        var beat_angles: spring.BeatAngles = .{};
        const beat_high = std.math.isFinite(input.beat_pulse) and input.beat_pulse > 0.5;
        if (self.beat_sync_enabled) {
            if (beat_high and !self.prev_beat_high) {
                self.beat_sync.scheduleBeat(self.elapsed_s * 1000.0, .{});
            }
            beat_angles = self.beat_sync.step(self.elapsed_s * 1000.0, safe_dt, .{});
        }
        self.prev_beat_high = beat_high;

        const touch_off = self.touch_reaction.sample(self.elapsed_s);

        const motion_focus_scale: f32 = if (eye_out.mode == .follow) 0.2 else 1.0;
        const target_pose: spring.SpringPose = .{
            .head_x = core.avatar.clampRange(motion_hx * motion_focus_scale + act.head_x + touch_off.angle_x / 30.0, -1.0, 1.0),
            .head_y = core.avatar.clampRange(motion_hy * motion_focus_scale + act.head_y + (emo.head_pitch_y_deg + beat_angles.y + touch_off.angle_y) / 30.0, -1.0, 1.0),
            .head_z = core.avatar.clampRange(motion_hz * motion_focus_scale + act.head_z + (emo.head_tilt_z_deg + beat_angles.z + touch_off.angle_z) / 30.0, -1.0, 1.0),
            .body_x = core.avatar.clampRange(motion_bx * motion_focus_scale + touch_off.body_angle_x / 10.0, -1.0, 1.0),
            .body_y = core.avatar.clampRange(motion_by * motion_focus_scale + touch_off.body_angle_y / 10.0, -1.0, 1.0),
            .body_z = core.avatar.clampRange(motion_bz * motion_focus_scale + beat_angles.z * 0.25 / 10.0, -1.0, 1.0),
            .mouth_form = core.avatar.clampRange(emo.mouth_form, -1.0, 1.0),
        };

        const spr_out = self.motion_spring.step(target_pose, true, self.spring_dynamics, safe_dt);
        const mouth_open = self.lip_sync.step(
            safe_dt,
            input.speech_active and self.lipsync_enabled,
            input.vowels,
            self.lipsync_gain,
            self.lipsync_cap,
            motion_mouth,
        );

        const squint_remain = 1.0 - touch_off.eye_squint;
        const pose: core.avatar.AvatarPoseOutput = .{
            .head_x = core.avatar.clampRange(spr_out.pose.head_x + eye_out.pose.head_x, -1.0, 1.0),
            .head_y = core.avatar.clampRange(spr_out.pose.head_y + eye_out.pose.head_y, -1.0, 1.0),
            .head_z = core.avatar.clampRange(spr_out.pose.head_z + eye_out.pose.head_z, -1.0, 1.0),
            .body_x = core.avatar.clampRange(spr_out.pose.body_x + eye_out.pose.body_x, -1.0, 1.0),
            .body_y = core.avatar.clampRange(spr_out.pose.body_y, -1.0, 1.0),
            .body_z = core.avatar.clampRange(spr_out.pose.body_z, -1.0, 1.0),
            .eye_x = core.avatar.clampRange(eye_out.pose.eye_x, -1.0, 1.0),
            .eye_y = core.avatar.clampRange(eye_out.pose.eye_y, -1.0, 1.0),
            .eye_blink_l = core.avatar.clamp01(eye_out.blink.left * squint_remain),
            .eye_blink_r = core.avatar.clamp01(eye_out.blink.right * squint_remain),
            .mouth_open = mouth_open,
            .vowels = input.vowels.clamped(),
            .breath = eye_out.breath,
        };
        self.last_pose = pose;

        var using_core = false;
        self.all_drawables.clearRetainingCapacity();
        self.drawables.clearRetainingCapacity();
        if (self.cubism_model) |*cm| {
            using_core = true;
            cm.resetParametersToDefault();

            if (self.active_motion) |*mot| {
                const t = mot.sampleTime(self.motion_time_s);
                for (mot.curves) |*curve| {
                    if (std.mem.eql(u8, curve.id, "ParamEyeBallX") or std.mem.eql(u8, curve.id, "ParamEyeBallY")) {
                        continue;
                    }
                    const val = curve.evaluate(t);
                    switch (curve.target) {
                        .parameter => cm.setParameterById(curve.id, val),
                        .part_opacity => cm.setPartOpacityById(curve.id, val),
                        else => {},
                    }
                }
            }

            if (self.pose_doc) |*pose_doc| {
                for (pose_doc.groups) |group| {
                    for (group.part_ids, 0..) |part_id, pi| {
                        cm.setPartOpacityById(part_id, if (pi == 0) 1.0 else 0.0);
                    }
                }
            }

            cm.setParameterById("ParamAngleX", pose.head_x * 30.0);
            cm.setParameterById("ParamAngleY", pose.head_y * 30.0);
            cm.setParameterById("ParamAngleZ", pose.head_z * 30.0);
            cm.setParameterById("ParamBodyAngleX", pose.body_x * 10.0);
            cm.setParameterById("ParamBodyAngleY", pose.body_y * 10.0);
            cm.setParameterById("ParamBodyAngleZ", pose.body_z * 10.0);
            cm.setParameterById("ParamEyeBallX", pose.eye_x);
            cm.setParameterById("ParamEyeBallY", pose.eye_y);
            cm.setParameterById("ParamEyeLOpen", pose.eye_blink_l);
            cm.setParameterById("ParamEyeROpen", pose.eye_blink_r);
            cm.setParameterById("ParamEyeLSmile", emo.eye_smile_l);
            cm.setParameterById("ParamEyeRSmile", emo.eye_smile_r);
            cm.setParameterById("ParamBrowLY", emo.brow_y);
            cm.setParameterById("ParamBrowRY", emo.brow_y);
            cm.setParameterById("ParamBrowLAngle", emo.brow_angle);
            cm.setParameterById("ParamBrowRAngle", emo.brow_angle);
            cm.setParameterById("ParamBrowLForm", emo.brow_form);
            cm.setParameterById("ParamBrowRForm", emo.brow_form);
            cm.setParameterById("ParamMouthForm", emo.mouth_form);
            cm.setParameterById("ParamCheek", emo.cheek);
            cm.setParameterById("ParamBreath", pose.breath);
            const hair_sway = core.avatar.clampRange(-pose.head_z * 0.35 - pose.head_x * 0.15, -1.0, 1.0);
            cm.setParameterById("ParamHairFront", cm.getParameterById("ParamHairFront") + hair_sway);
            cm.setParameterById("ParamHairBack", cm.getParameterById("ParamHairBack") + hair_sway * 1.15);
            cm.setParameterById("ParamHairAhoge", cm.getParameterById("ParamHairAhoge") + hair_sway * 0.8);
            if (self.cubismParameterAccess()) |access| {
                self.expressions.apply(access);
            }
            cm.setParameterById("ParamMouthOpenY", pose.mouth_open);
            cm.update();

            const d_count = cm.drawableCount();
            for (0..d_count) |idx| {
                const cflags = cm.drawableConstantFlags(idx);
                const blend: DrawableBlendMode = if ((cflags & cubism_dyn.constant_flags.blend_additive) != 0)
                    .additive
                else if ((cflags & cubism_dyn.constant_flags.blend_multiplicative) != 0)
                    .multiplicative
                else
                    .normal;
                const mc = cm.drawableMultiplyColor(idx);
                const opacity = cm.drawableOpacity(idx);
                const positions = cm.drawablePositions(idx);
                const uvs = cm.drawableUvs(idx);
                const indices = cm.drawableIndices(idx);
                const mesh: DrawableMesh = .{
                    .drawable_index = idx,
                    .texture_index = cm.drawableTextureIndex(idx),
                    .render_order = cm.drawableRenderOrder(idx),
                    .opacity = opacity,
                    .blend_mode = blend,
                    .double_sided = (cflags & cubism_dyn.constant_flags.is_double_sided) != 0,
                    .is_inverted_mask = (cflags & cubism_dyn.constant_flags.is_inverted_mask) != 0,
                    .masks = cm.drawableMasks(idx),
                    .multiply_color = .{ mc.x, mc.y, mc.z, mc.w },
                    .positions = positions,
                    .uvs = uvs,
                    .indices = indices,
                };
                try self.all_drawables.append(self.gpa, mesh);
                if (!cm.drawableIsVisible(idx)) continue;
                if (opacity <= 0.001 or positions.len == 0 or indices.len < 3) continue;
                try self.drawables.append(self.gpa, mesh);
            }
            sortDrawablesByRenderOrder(self.drawables.items);
        }

        return .{
            .pose = pose,
            .drawables = self.drawables.items,
            .head_rect = self.headBoundsInViewport(),
            .using_cubism_core = using_core,
        };
    }

    fn cubismParameterAccess(self: *Live2dAvatar) ?emotions.ParameterAccess {
        const cm = &(self.cubism_model orelse return null);
        const Adapter = struct {
            fn getDefault(ctx: *anyopaque, id: []const u8) f32 {
                const m: *cubism_dyn.CubismModel = @ptrCast(@alignCast(ctx));
                return m.getParameterDefaultById(id);
            }

            fn getValue(ctx: *anyopaque, id: []const u8) f32 {
                const m: *cubism_dyn.CubismModel = @ptrCast(@alignCast(ctx));
                return m.getParameterById(id);
            }

            fn setValue(ctx: *anyopaque, id: []const u8, value: f32) void {
                const m: *cubism_dyn.CubismModel = @ptrCast(@alignCast(ctx));
                m.setParameterById(id, value);
            }
        };
        return .{
            .ctx = cm,
            .get_default_fn = Adapter.getDefault,
            .get_value_fn = Adapter.getValue,
            .set_value_fn = Adapter.setValue,
        };
    }
};

fn selectIdleMotionRef(motions: []const model_json.Model3MotionRef) ?model_json.Model3MotionRef {
    for (motions) |m| {
        if (std.ascii.eqlIgnoreCase(m.group, "Idle")) return m;
    }
    if (motions.len > 0) return motions[0];
    return null;
}

fn pointerSide(px: f32, viewport_width: f32) f32 {
    const w = @max(1.0, if (std.math.isFinite(viewport_width)) viewport_width else 360.0);
    const x = if (std.math.isFinite(px)) px else w * 0.5;
    return core.avatar.clampRange((x / w) * 2.0 - 1.0, -1.0, 1.0);
}

fn activityOffset(activity: core.avatar.ActivityState, elapsed_s: f64) struct { head_x: f32, head_y: f32, head_z: f32 } {
    const t: f32 = @floatCast(@mod(elapsed_s, 60.0));
    return switch (activity) {
        .idle => .{ .head_x = 0.0, .head_y = 0.0, .head_z = 0.0 },
        .thinking => .{ .head_x = 0.06, .head_y = 0.08, .head_z = 0.10 },
        .talking => .{ .head_x = 0.0, .head_y = 0.05 * @sin(t * 7.0), .head_z = 0.04 * @sin(t * 3.1) },
        .working => .{ .head_x = 0.0, .head_y = -0.06, .head_z = 0.03 * @sin(t * 2.0) },
        .alert => .{ .head_x = 0.0, .head_y = 0.10, .head_z = 0.0 },
        .notice => .{ .head_x = -0.08, .head_y = 0.06, .head_z = -0.08 },
    };
}

fn sortDrawablesByRenderOrder(items: []DrawableMesh) void {
    if (items.len < 2) return;
    for (1..items.len) |i| {
        const key = items[i];
        var j = i;
        while (j > 0 and items[j - 1].render_order > key.render_order) : (j -= 1) {
            items[j] = items[j - 1];
        }
        items[j] = key;
    }
}

test "Live2dAvatar runs cleanly without CubismCore and produces finite pose outputs" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var avatar = Live2dAvatar.init(gpa, smith.value(u64));
            defer avatar.deinit();

            var settings = core.settings.AppSettings.default();
            settings.motion.beat_sync_enabled = smith.value(bool);
            settings.motion.auto_blink = smith.value(bool);
            settings.sanitize();
            avatar.applySettings(&settings);

            try std.testing.expect(!avatar.tryLoadCubismCore("/nonexistent/cubism/lib.so"));
            try std.testing.expectEqual(cubism_dyn.LoadError.CubismCoreLibraryNotFound, avatar.last_cubism_error.?);

            const emotion = smith.value(core.avatar.Emotion);
            const activity = smith.value(core.avatar.ActivityState);
            const speech = smith.value(bool);
            const vowel_a = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;
            const gaze_x = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -1000, 1000))) / 1000.0;
            const gaze_y = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -1000, 1000))) / 1000.0;

            var last_res: AvatarStepResult = undefined;
            for (0..10) |frame| {
                last_res = try avatar.step(.{
                    .dt = 0.016,
                    .emotion = emotion,
                    .activity = activity,
                    .vowels = .{ .a = vowel_a },
                    .gaze = .{ .x = gaze_x, .y = gaze_y, .active = true },
                    .beat_pulse = if (frame == 0 or frame == 5) 1.0 else 0.0,
                    .speech_active = speech,
                });
                try std.testing.expect(last_res.pose.isFinite());
                try std.testing.expect(!last_res.using_cubism_core);
                try std.testing.expectEqual(@as(usize, 0), last_res.drawables.len);
            }
        }
    }.property, .{});
}

test "Live2dAvatar lip-sync handoff closes mouth after speech and touch gestures trigger reaction" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var avatar = Live2dAvatar.init(gpa, smith.value(u64));
            defer avatar.deinit();

            const speak_res = try avatar.step(.{
                .dt = 0.016,
                .vowels = .{ .a = 0.9 },
                .speech_active = true,
            });
            try std.testing.expect(speak_res.pose.mouth_open > 0.1);

            var post_res = speak_res;
            for (0..30) |_| {
                post_res = try avatar.step(.{
                    .dt = 0.016,
                    .vowels = .{ .a = 0.9 },
                    .speech_active = false,
                });
            }
            try std.testing.expectApproxEqAbs(@as(f32, 0.0), post_res.pose.mouth_open, 1e-4);

            const head = avatar.headBoundsInViewport();
            const cx = head.x + head.width * 0.5;
            const cy = head.y + head.height * 0.5;
            avatar.onPointerDown(cx, cy, 100.0);
            const tap = avatar.onPointerUp(cx + 1.0, cy + 1.0, 150.0);
            try std.testing.expect(tap != null);
            try std.testing.expectEqual(spring.TouchGesture.tap, tap.?.gesture);
            try std.testing.expectEqual(core.avatar.TouchHitZone.head, tap.?.zone);
        }
    }.property, .{});
}
