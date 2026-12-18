const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const emotions = @import("emotions.zig");
const eye_tracking = @import("eye_tracking.zig");
const spring = @import("spring.zig");
const model_json = @import("model_json.zig");
const cubism_dyn = @import("cubism_dyn.zig");
const png = @import("png.zig");
const physics = @import("physics.zig");

extern "c" fn malloc_trim(pad: usize) c_int;

pub const default_max_texture_dim: u32 = 2048;

pub fn trimProcessHeap() void {
    if (comptime builtin.os.tag == .linux and builtin.link_libc and builtin.abi.isGnu()) {
        _ = malloc_trim(0);
    }
}

pub const Vec2 = cubism_dyn.CsmVector2;

pub const ActiveMotionKind = enum {
    none,
    single,
    idle,
    tap_body,
};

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
    physics_rig: ?physics.PhysicsRig = null,
    active_motion: ?model_json.Motion3Document = null,
    idle_motions: std.ArrayList(model_json.Motion3Document) = .empty,
    tap_body_motions: std.ArrayList(model_json.Motion3Document) = .empty,
    motion_kind: ActiveMotionKind = .none,
    motion_index: usize = 0,
    motion_time_s: f32 = 0.0,
    prev_motion_kind: ActiveMotionKind = .none,
    prev_motion_index: usize = 0,
    prev_motion_time_s: f32 = 0.0,
    fade_elapsed_s: f32 = 0.0,
    fade_duration_s: f32 = 0.5,
    motion_rng: std.Random.DefaultPrng,

    cubism_lib: ?cubism_dyn.Library = null,
    cubism_model: ?cubism_dyn.CubismModel = null,
    canvas_info: cubism_dyn.CanvasInfo = .{},
    last_cubism_error: ?cubism_dyn.LoadError = null,
    cubism_diagnostics: cubism_dyn.LoadDiagnostics = .{},

    textures: std.ArrayList(png.RgbaImage) = .empty,
    texture_generation: u64 = 0,
    max_texture_dim: u32 = default_max_texture_dim,
    all_drawables: std.ArrayList(DrawableMesh) = .empty,
    drawables: std.ArrayList(DrawableMesh) = .empty,
    last_pose: core.avatar.AvatarPoseOutput = .{},

    pub fn init(gpa: std.mem.Allocator, seed: u64) Live2dAvatar {
        return .{
            .gpa = gpa,
            .eye_tracking = eye_tracking.EyeTrackingController.init(seed),
            .motion_rng = std.Random.DefaultPrng.init(seed ^ 0x4D4F_5449_4F4E),
        };
    }

    pub fn deinit(self: *Live2dAvatar) void {
        self.drawables.deinit(self.gpa);
        self.all_drawables.deinit(self.gpa);
        self.clearTextures();
        self.textures.deinit(self.gpa);
        self.expressions.deinit(self.gpa);
        self.clearLoadedMotions();
        self.idle_motions.deinit(self.gpa);
        self.tap_body_motions.deinit(self.gpa);
        if (self.physics_rig) |*pr| pr.deinit(self.gpa);
        if (self.pose_doc) |*p| p.deinit(self.gpa);
        if (self.model_doc) |*d| d.deinit(self.gpa);
        if (self.cubism_model) |*cm| cm.deinit(self.gpa);
        if (self.cubism_lib) |*lib| lib.close();
    }

    fn clearLoadedMotions(self: *Live2dAvatar) void {
        if (self.active_motion) |*m| {
            m.deinit(self.gpa);
            self.active_motion = null;
        }
        for (self.idle_motions.items) |*m| m.deinit(self.gpa);
        self.idle_motions.clearRetainingCapacity();
        for (self.tap_body_motions.items) |*m| m.deinit(self.gpa);
        self.tap_body_motions.clearRetainingCapacity();
        self.motion_kind = .none;
        self.motion_index = 0;
        self.motion_time_s = 0.0;
        self.prev_motion_kind = .none;
        self.prev_motion_index = 0;
        self.prev_motion_time_s = 0.0;
        self.fade_elapsed_s = 0.0;
        self.fade_duration_s = 0.5;
    }

    fn clearTextures(self: *Live2dAvatar) void {
        for (self.textures.items) |*img| {
            img.deinit(self.gpa);
        }
        self.textures.clearRetainingCapacity();
    }

    pub fn hasCpuTexturePixels(self: *const Live2dAvatar) bool {
        for (self.textures.items) |img| {
            if (img.pixels.len > 0) return true;
        }
        return false;
    }

    pub fn releaseTexturePixels(self: *Live2dAvatar) void {
        for (self.textures.items) |*img| {
            if (img.pixels.len > 0) {
                self.gpa.free(img.pixels);
                img.pixels = &.{};
            }
        }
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

    pub fn unloadModel(self: *Live2dAvatar) void {
        self.drawables.clearRetainingCapacity();
        self.all_drawables.clearRetainingCapacity();
        self.clearTextures();
        self.expressions.clear(self.gpa);
        self.clearLoadedMotions();
        if (self.physics_rig) |*pr| {
            pr.deinit(self.gpa);
            self.physics_rig = null;
        }
        if (self.pose_doc) |*p| {
            p.deinit(self.gpa);
            self.pose_doc = null;
        }
        if (self.model_doc) |*d| {
            d.deinit(self.gpa);
            self.model_doc = null;
        }
        if (self.cubism_model) |*cm| {
            cm.deinit(self.gpa);
            self.cubism_model = null;
        }
        self.texture_generation +%= 1;
    }

    pub fn tryLoadCubismCore(self: *Live2dAvatar, explicit_path: ?[]const u8) bool {
        return self.tryLoadCubismCoreOptions(.{
            .explicit_path = explicit_path,
            .gpa = self.gpa,
        });
    }

    pub fn tryLoadCubismCoreOptions(self: *Live2dAvatar, options: cubism_dyn.OpenOptions) bool {
        if (self.cubism_lib != null) return true;
        var diag: cubism_dyn.LoadDiagnostics = .{};
        var opts = options;
        if (opts.gpa == null) opts.gpa = self.gpa;
        if (cubism_dyn.Library.openOptions(opts, &diag)) |lib| {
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

    pub fn loadPhysics3Json(self: *Live2dAvatar, bytes: []const u8) !void {
        var rig = try physics.parsePhysics3(self.gpa, bytes);
        errdefer rig.deinit(self.gpa);
        if (self.physics_rig) |*prev| prev.deinit(self.gpa);
        self.physics_rig = rig;
        if (self.cubism_model) |*cm| {
            try self.physics_rig.?.stabilization(self.gpa, cm);
        }
    }

    pub fn loadMotion3Json(self: *Live2dAvatar, bytes: []const u8) !void {
        const doc = try model_json.parseMotion3(self.gpa, bytes);
        if (self.active_motion) |*prev| prev.deinit(self.gpa);
        self.active_motion = doc;
        self.motion_kind = .single;
        self.motion_index = 0;
        self.motion_time_s = 0.0;
        self.prev_motion_kind = .none;
        self.prev_motion_index = 0;
        self.prev_motion_time_s = 0.0;
        self.fade_duration_s = 0.5;
        self.fade_elapsed_s = 0.5;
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
        if (self.physics_rig) |*rig| {
            rig.invalidateBindings();
        }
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
        if (self.physics_rig) |*prev| {
            prev.deinit(self.gpa);
            self.physics_rig = null;
        }
        self.clearLoadedMotions();
        self.expressions.clear(self.gpa);

        _ = self.tryLoadCubismCoreOptions(.{ .gpa = self.gpa, .io = io });
        const doc = &(self.model_doc orelse return error.MissingModelDocument);

        if (doc.moc) |moc_ref| {
            const moc_path = try model_json.resolveSiblingPath(self.gpa, model3_path, moc_ref);
            defer self.gpa.free(moc_path);
            const moc_bytes = try cwd.readFileAlloc(io, moc_path, self.gpa, .limited(64 * 1024 * 1024));
            defer self.gpa.free(moc_bytes);
            try self.loadMocBytes(moc_bytes);
            if (self.cubism_model) |*cm| {
                if (cm.drawableCount() == 0) return error.EmptyLive2dDrawables;
            } else {
                return error.MissingCubismModel;
            }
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

        if (doc.physics) |phys_ref| {
            const phys_path = try model_json.resolveSiblingPath(self.gpa, model3_path, phys_ref);
            defer self.gpa.free(phys_path);
            if (cwd.readFileAlloc(io, phys_path, self.gpa, .limited(4 * 1024 * 1024))) |phys_bytes| {
                defer self.gpa.free(phys_bytes);
                self.loadPhysics3Json(phys_bytes) catch {};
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

        for (doc.motions.items) |mot_ref| {
            const mot_path = try model_json.resolveSiblingPath(self.gpa, model3_path, mot_ref.file);
            defer self.gpa.free(mot_path);
            const mot_bytes = cwd.readFileAlloc(io, mot_path, self.gpa, .limited(8 * 1024 * 1024)) catch continue;
            defer self.gpa.free(mot_bytes);
            var mot = model_json.parseMotion3(self.gpa, mot_bytes) catch continue;
            errdefer mot.deinit(self.gpa);

            if (std.ascii.eqlIgnoreCase(mot_ref.group, "Idle")) {
                mot.loop = false;
                try self.idle_motions.append(self.gpa, mot);
            } else if (std.ascii.eqlIgnoreCase(mot_ref.group, "TapBody") or std.ascii.eqlIgnoreCase(mot_ref.group, "Tap")) {
                mot.loop = false;
                try self.tap_body_motions.append(self.gpa, mot);
            } else {
                mot.deinit(self.gpa);
            }
        }

        if (self.idle_motions.items.len > 0) {
            self.motion_kind = .idle;
            self.motion_index = 0;
            self.motion_time_s = 0.0;
            self.fade_duration_s = 0.5;
            self.fade_elapsed_s = 0.5;
        } else if (doc.motions.items.len > 0) {
            const fallback_ref = selectIdleMotionRef(doc.motions.items) orelse doc.motions.items[0];
            const mot_path = try model_json.resolveSiblingPath(self.gpa, model3_path, fallback_ref.file);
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

        if (doc.textures.items.len == 0) {
            return error.MissingLive2dTextures;
        }

        var next_textures = try loadTexturesParallel(
            self.gpa,
            io,
            model3_path,
            doc.textures.items,
            self.max_texture_dim,
        );
        errdefer {
            for (next_textures.items) |*img| img.deinit(self.gpa);
            next_textures.deinit(self.gpa);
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
        const head_w = w * 0.52;
        const head_h = h * 0.40;
        const cx = w * 0.50 + self.last_pose.head_x * w * 0.04;
        const cy = h * 0.26 - self.last_pose.head_y * h * 0.03;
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
            .x = w * 0.18,
            .y = h * 0.46,
            .width = w * 0.64,
            .height = h * 0.54,
        };
    }

    pub fn hitTest(self: *const Live2dAvatar, px: f32, py: f32) core.avatar.TouchHitZone {
        if (!std.math.isFinite(px) or !std.math.isFinite(py)) return .none;
        const in_head = self.headBoundsInViewport().contains(px, py);
        const in_body = self.bodyBoundsInViewport().contains(px, py);
        return spring.classifyTouchZone(&.{}, in_head, in_head or in_body);
    }

    pub fn playTapBodyMotion(self: *Live2dAvatar) bool {
        if (self.tap_body_motions.items.len == 0) return false;
        if (self.currentMotionDoc() != null) {
            self.prev_motion_kind = self.motion_kind;
            self.prev_motion_index = self.motion_index;
            self.prev_motion_time_s = self.motion_time_s;
        } else {
            self.prev_motion_kind = .none;
        }
        const n = self.tap_body_motions.items.len;
        var next_idx: usize = 0;
        if (n > 1) {
            next_idx = self.motion_rng.random().uintLessThan(usize, n);
            if (self.motion_kind == .tap_body and next_idx == self.motion_index) {
                next_idx = (next_idx + 1) % n;
            }
        }
        self.motion_kind = .tap_body;
        self.motion_index = next_idx;
        self.motion_time_s = 0.0;
        self.fade_elapsed_s = 0.0;
        self.fade_duration_s = 0.35;
        return true;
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
            if (ev.gesture == .tap and ev.zone == .body) {
                _ = self.playTapBodyMotion();
            }
            return ev;
        }
        return null;
    }

    pub fn onPointerCancel(self: *Live2dAvatar) void {
        self.touch_tracker.cancel();
    }

    fn motionDocFor(self: *const Live2dAvatar, kind: ActiveMotionKind, index: usize) ?*const model_json.Motion3Document {
        return switch (kind) {
            .none => null,
            .single => if (self.active_motion) |*m| m else null,
            .idle => if (index < self.idle_motions.items.len) &self.idle_motions.items[index] else null,
            .tap_body => if (index < self.tap_body_motions.items.len) &self.tap_body_motions.items[index] else null,
        };
    }

    fn currentMotionDoc(self: *const Live2dAvatar) ?*const model_json.Motion3Document {
        return self.motionDocFor(self.motion_kind, self.motion_index);
    }

    fn prevMotionDoc(self: *const Live2dAvatar) ?*const model_json.Motion3Document {
        return self.motionDocFor(self.prev_motion_kind, self.prev_motion_index);
    }

    fn sampleBlendedMotionParam(self: *const Live2dAvatar, param_id: []const u8, fade_w: f32) ?f32 {
        const cur_doc = self.currentMotionDoc();
        const prev_doc = self.prevMotionDoc();
        const cur_val = if (cur_doc) |cd| cd.evaluateParameter(param_id, self.motion_time_s) else null;
        if (prev_doc == null or fade_w >= 0.999) {
            return cur_val;
        }
        const prev_val = prev_doc.?.evaluateParameter(param_id, self.prev_motion_time_s);
        if (cur_val == null and prev_val == null) return null;
        const c = cur_val orelse 0.0;
        const p = prev_val orelse 0.0;
        return p * (1.0 - fade_w) + c * fade_w;
    }

    fn advanceMotionPlayer(self: *Live2dAvatar, safe_dt: f32) f32 {
        self.motion_time_s += safe_dt;
        self.fade_elapsed_s = @min(self.fade_duration_s, self.fade_elapsed_s + safe_dt);

        if (self.motion_kind == .idle or self.motion_kind == .tap_body) {
            if (self.currentMotionDoc()) |cur_doc| {
                if (cur_doc.duration > 0.0 and self.motion_time_s >= cur_doc.duration) {
                    self.prev_motion_kind = self.motion_kind;
                    self.prev_motion_index = self.motion_index;
                    self.prev_motion_time_s = cur_doc.duration;
                    if (self.idle_motions.items.len > 0) {
                        var next_idx: usize = 0;
                        if (self.idle_motions.items.len > 1) {
                            next_idx = self.motion_rng.random().uintLessThan(usize, self.idle_motions.items.len);
                            if (self.motion_kind == .idle and next_idx == self.motion_index) {
                                next_idx = (next_idx + 1) % self.idle_motions.items.len;
                            }
                        }
                        self.motion_kind = .idle;
                        self.motion_index = next_idx;
                        self.motion_time_s = 0.0;
                        self.fade_elapsed_s = 0.0;
                        self.fade_duration_s = 0.5;
                    } else if (self.active_motion != null) {
                        self.motion_kind = .single;
                        self.motion_index = 0;
                        self.motion_time_s = 0.0;
                        self.fade_elapsed_s = 0.0;
                        self.fade_duration_s = 0.5;
                    } else {
                        self.motion_kind = .none;
                    }
                }
            }
        }

        if (self.prev_motion_kind == .none or self.fade_duration_s <= 0.001 or self.fade_elapsed_s >= self.fade_duration_s) {
            return 1.0;
        }
        const u = core.avatar.clamp01(self.fade_elapsed_s / self.fade_duration_s);
        return core.avatar.clamp01(0.5 - 0.5 * @cos(u * std.math.pi));
    }

    pub fn step(self: *Live2dAvatar, input: core.avatar.AvatarFrameInput) !AvatarStepResult {
        const safe_dt = core.avatar.clampRange(input.dt, 0.0, 0.1);
        self.elapsed_s += safe_dt;

        const emo = self.emotion_blender.step(input.emotion, safe_dt);
        if (!self.expressions.activateWeighted(input.emotion.toName(), 1.0)) {
            self.expressions.reset();
        }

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

        const fade_w = self.advanceMotionPlayer(safe_dt);
        if (self.sampleBlendedMotionParam("ParamAngleX", fade_w)) |v| motion_hx = v / 30.0;
        if (self.sampleBlendedMotionParam("ParamAngleY", fade_w)) |v| motion_hy = v / 30.0;
        if (self.sampleBlendedMotionParam("ParamAngleZ", fade_w)) |v| motion_hz = v / 30.0;
        if (self.sampleBlendedMotionParam("ParamBodyAngleX", fade_w)) |v| motion_bx = v / 10.0;
        if (self.sampleBlendedMotionParam("ParamBodyAngleY", fade_w)) |v| motion_by = v / 10.0;
        if (self.sampleBlendedMotionParam("ParamBodyAngleZ", fade_w)) |v| motion_bz = v / 10.0;
        if (self.sampleBlendedMotionParam("ParamMouthOpenY", fade_w)) |v| motion_mouth = v;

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

            if (self.pose_doc) |*pose_doc| {
                for (pose_doc.groups) |group| {
                    for (group.part_ids) |part_id| {
                        cm.setPartOpacityById(part_id, 0.0);
                    }
                }
            }

            const cur_doc_opt = self.currentMotionDoc();
            const prev_doc_opt = self.prevMotionDoc();
            const cross_fading = prev_doc_opt != null and fade_w < 0.999;

            if (cross_fading) {
                applyPrevMotionDoc(
                    cm,
                    prev_doc_opt.?,
                    self.prev_motion_time_s,
                    fade_w,
                    self.prev_motion_kind == .tap_body,
                    cur_doc_opt,
                );
            }
            if (cur_doc_opt) |cur_doc| {
                applyCurMotionDoc(
                    cm,
                    cur_doc,
                    self.motion_time_s,
                    if (cross_fading) fade_w else 1.0,
                    self.motion_kind == .tap_body,
                );
            }

            if (self.pose_doc) |*pose_doc| {
                for (pose_doc.groups) |group| {
                    if (group.part_ids.len == 0) continue;
                    var winner: usize = 0;
                    var best_op: f32 = -1.0;
                    for (group.part_ids, 0..) |part_id, pi| {
                        const op = cm.getPartOpacityById(part_id);
                        if (op > best_op) {
                            best_op = op;
                            winner = pi;
                        }
                    }
                    if (best_op <= 0.001) {
                        winner = 0;
                    }
                    for (group.part_ids, 0..) |part_id, pi| {
                        cm.setPartOpacityById(part_id, if (pi == winner) 1.0 else 0.0);
                    }
                }
            }

            const touch_smile = core.avatar.clamp01(touch_off.eye_squint * 0.7);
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
            setParameterByAliases(cm, &.{ "ParamEyeLSmile", "ParamEyeSmile" }, @max(emo.eye_smile_l, touch_smile));
            setParameterByAliases(cm, &.{ "ParamEyeRSmile", "ParamEyeSmileR" }, @max(emo.eye_smile_r, touch_smile));
            setParameterByAliases(cm, &.{ "ParamBrowLY", "ParamBrowLYY" }, emo.brow_y);
            setParameterByAliases(cm, &.{ "ParamBrowRY", "ParamBrowRY7", "ParamBrowRYY" }, emo.brow_y);
            cm.setParameterById("ParamBrowLAngle", emo.brow_angle);
            setParameterByAliases(cm, &.{ "ParamBrowRAngle", "ParamBrowRAngle2" }, emo.brow_angle);
            cm.setParameterById("ParamBrowLForm", emo.brow_form);
            setParameterByAliases(cm, &.{ "ParamBrowRForm", "ParamBrowRForm2" }, emo.brow_form);
            cm.setParameterById("ParamMouthForm", emo.mouth_form);
            cm.setParameterById("ParamCheek", emo.cheek);
            cm.setParameterById("ParamBreath", pose.breath);
            if (self.cubismParameterAccess()) |access| {
                self.expressions.apply(access);
            }
            cm.setParameterById("ParamMouthOpenY", pose.mouth_open);
            if (self.physics_rig) |*rig| {
                rig.evaluate(self.gpa, cm, safe_dt) catch {};
            } else {
                const hair_sway = core.avatar.clampRange(-pose.head_z * 0.35 - pose.head_x * 0.15, -1.0, 1.0);
                cm.setParameterById("ParamHairFront", cm.getParameterById("ParamHairFront") + hair_sway);
                cm.setParameterById("ParamHairBack", cm.getParameterById("ParamHairBack") + hair_sway * 1.15);
                cm.setParameterById("ParamHairAhoge", cm.getParameterById("ParamHairAhoge") + hair_sway * 0.8);
            }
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

const TextureDecodeSlot = struct {
    path: []u8,
    image: ?png.RgbaImage = null,
    err: ?anyerror = null,
};

const TextureDecodeContext = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    max_dim: u32,
    slots: []TextureDecodeSlot,
    next_index: std.atomic.Value(usize) = .init(0),

    fn runWorker(self: *TextureDecodeContext) void {
        const cwd = std.Io.Dir.cwd();
        while (true) {
            const idx = self.next_index.fetchAdd(1, .acq_rel);
            if (idx >= self.slots.len) break;
            const slot = &self.slots[idx];
            const tex_bytes = cwd.readFileAlloc(self.io, slot.path, self.gpa, .limited(64 * 1024 * 1024)) catch |err| {
                slot.err = err;
                continue;
            };
            defer self.gpa.free(tex_bytes);
            slot.image = png.decodeRgbaMaxDim(self.gpa, tex_bytes, true, self.max_dim) catch |err| {
                slot.err = err;
                continue;
            };
        }
    }
};

fn loadTexturesParallel(
    gpa: std.mem.Allocator,
    io: std.Io,
    model3_path: []const u8,
    tex_refs: []const []u8,
    max_dim: u32,
) !std.ArrayList(png.RgbaImage) {
    var out: std.ArrayList(png.RgbaImage) = .empty;
    errdefer {
        for (out.items) |*img| img.deinit(gpa);
        out.deinit(gpa);
    }
    if (tex_refs.len == 0) return out;

    const slots = try gpa.alloc(TextureDecodeSlot, tex_refs.len);
    var paths_built: usize = 0;
    defer {
        for (slots[0..paths_built]) |*slot| {
            gpa.free(slot.path);
            if (slot.image) |*img| img.deinit(gpa);
        }
        gpa.free(slots);
    }

    for (tex_refs, 0..) |tex_ref, i| {
        slots[i] = .{
            .path = try model_json.resolveSiblingPath(gpa, model3_path, tex_ref),
        };
        paths_built = i + 1;
    }

    var ctx: TextureDecodeContext = .{
        .gpa = gpa,
        .io = io,
        .max_dim = max_dim,
        .slots = slots,
    };

    const extra_workers = @min(tex_refs.len - 1, 3);
    var threads: [3]?std.Thread = .{ null, null, null };
    for (0..extra_workers) |wi| {
        threads[wi] = std.Thread.spawn(.{}, TextureDecodeContext.runWorker, .{&ctx}) catch null;
    }
    ctx.runWorker();
    for (threads) |th_opt| {
        if (th_opt) |th| th.join();
    }

    for (slots) |slot| {
        if (slot.err) |e| return e;
    }

    try out.ensureTotalCapacity(gpa, slots.len);
    for (slots) |*slot| {
        if (slot.image) |img| {
            out.appendAssumeCapacity(img);
            slot.image = null;
        }
    }
    return out;
}

fn setParameterByAliases(cm: *cubism_dyn.CubismModel, ids: []const []const u8, value: f32) void {
    for (ids) |id| {
        if (cm.findParameterIndex(id) != null) {
            cm.setParameterById(id, value);
            return;
        }
    }
}

fn selectIdleMotionRef(motions: []const model_json.Model3MotionRef) ?model_json.Model3MotionRef {
    for (motions) |m| {
        if (std.ascii.eqlIgnoreCase(m.group, "Idle")) return m;
    }
    if (motions.len > 0) return motions[0];
    return null;
}

fn hasMotionCurve(doc_opt: ?*const model_json.Motion3Document, target: model_json.CurveTarget, id: []const u8) bool {
    const doc = doc_opt orelse return false;
    for (doc.curves) |c| {
        if (c.target == target and std.mem.eql(u8, c.id, id)) return true;
    }
    return false;
}

fn applyPrevMotionDoc(
    cm: *cubism_dyn.CubismModel,
    mot: *const model_json.Motion3Document,
    elapsed_s: f32,
    fade_w: f32,
    allow_eyeball: bool,
    cur_doc_opt: ?*const model_json.Motion3Document,
) void {
    const t = mot.sampleTime(elapsed_s);
    for (mot.curves) |*curve| {
        if (!allow_eyeball and (std.mem.eql(u8, curve.id, "ParamEyeBallX") or std.mem.eql(u8, curve.id, "ParamEyeBallY"))) {
            continue;
        }
        const val = curve.evaluate(t);
        const shared = hasMotionCurve(cur_doc_opt, curve.target, curve.id);
        switch (curve.target) {
            .parameter => {
                if (shared) {
                    cm.setParameterById(curve.id, val);
                } else {
                    const def_v = cm.getParameterDefaultById(curve.id);
                    cm.setParameterById(curve.id, def_v * fade_w + val * (1.0 - fade_w));
                }
            },
            .part_opacity => {
                if (shared) {
                    cm.setPartOpacityById(curve.id, val);
                } else {
                    cm.setPartOpacityById(curve.id, val * (1.0 - fade_w));
                }
            },
            else => {},
        }
    }
}

fn applyCurMotionDoc(
    cm: *cubism_dyn.CubismModel,
    mot: *const model_json.Motion3Document,
    elapsed_s: f32,
    blend_w: f32,
    allow_eyeball: bool,
) void {
    const t = mot.sampleTime(elapsed_s);
    for (mot.curves) |*curve| {
        if (!allow_eyeball and (std.mem.eql(u8, curve.id, "ParamEyeBallX") or std.mem.eql(u8, curve.id, "ParamEyeBallY"))) {
            continue;
        }
        const val = curve.evaluate(t);
        switch (curve.target) {
            .parameter => {
                if (blend_w >= 0.999) {
                    cm.setParameterById(curve.id, val);
                } else {
                    const cur_v = cm.getParameterById(curve.id);
                    cm.setParameterById(curve.id, cur_v * (1.0 - blend_w) + val * blend_w);
                }
            },
            .part_opacity => {
                if (blend_w >= 0.999) {
                    cm.setPartOpacityById(curve.id, val);
                } else {
                    const cur_op = cm.getPartOpacityById(curve.id);
                    cm.setPartOpacityById(curve.id, cur_op * (1.0 - blend_w) + val * blend_w);
                }
            },
            else => {},
        }
    }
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

test "Live2dAvatar loads Hiyori multi-motions and physics, triggers TapBody, and resolves PartArmB pose3" {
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
            try std.testing.expect(avatar.physics_rig != null);
            try std.testing.expectEqual(@as(usize, 9), avatar.idle_motions.items.len);
            try std.testing.expectEqual(@as(usize, 1), avatar.tap_body_motions.items.len);
            try std.testing.expectEqual(ActiveMotionKind.idle, avatar.motion_kind);

            const body = avatar.bodyBoundsInViewport();
            const bx = body.x + body.width * 0.5;
            const by = body.y + body.height * 0.5;
            avatar.onPointerDown(bx, by, 100.0);
            const b_tap = avatar.onPointerUp(bx, by, 150.0);
            try std.testing.expect(b_tap != null);
            try std.testing.expectEqual(core.avatar.TouchHitZone.body, b_tap.?.zone);
            try std.testing.expectEqual(ActiveMotionKind.tap_body, avatar.motion_kind);

            for (0..90) |_| {
                const res = try avatar.step(.{ .dt = 0.06, .emotion = .happy });
                try std.testing.expect(res.pose.isFinite());
            }
            try std.testing.expectEqual(ActiveMotionKind.idle, avatar.motion_kind);

            var arm_b_idx: ?usize = null;
            for (avatar.idle_motions.items, 0..) |m, idx| {
                for (m.curves) |c| {
                    if (c.target == .part_opacity and std.mem.eql(u8, c.id, "PartArmB") and c.evaluate(0.1) > 0.5) {
                        arm_b_idx = idx;
                        break;
                    }
                }
                if (arm_b_idx != null) break;
            }
            if (arm_b_idx) |idx| {
                avatar.motion_kind = .idle;
                avatar.motion_index = idx;
                avatar.motion_time_s = 0.1;
                avatar.prev_motion_kind = .none;
                _ = try avatar.step(.{ .dt = 0.016 });
                const cm = &avatar.cubism_model.?;
                try std.testing.expectApproxEqAbs(@as(f32, 0.0), cm.getPartOpacityById("PartArmA"), 1e-4);
                try std.testing.expectApproxEqAbs(@as(f32, 1.0), cm.getPartOpacityById("PartArmB"), 1e-4);
            }
        }
    }.property, .{ .trials = 1 });
}

test "Live2dAvatar releaseTexturePixels frees CPU pixel storage while preserving texture slots and metadata" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var avatar = Live2dAvatar.init(gpa, smith.value(u64));
            defer avatar.deinit();

            const count = smith.valueRangeAtMost(u8, 1, 4);
            for (0..count) |i| {
                const w: u32 = smith.valueRangeAtMost(u32, 2, 16);
                const h: u32 = smith.valueRangeAtMost(u32, 2, 16);
                const px = try gpa.alloc(u8, @as(usize, w) * @as(usize, h) * 4);
                @memset(px, @truncate(i));
                try avatar.textures.append(gpa, .{ .width = w, .height = h, .pixels = px });
            }
            avatar.texture_generation = 1;
            try std.testing.expect(avatar.hasCpuTexturePixels());

            avatar.releaseTexturePixels();
            try std.testing.expect(!avatar.hasCpuTexturePixels());
            try std.testing.expectEqual(@as(usize, count), avatar.textures.items.len);
            for (avatar.textures.items) |img| {
                try std.testing.expect(img.width >= 2 and img.height >= 2);
                try std.testing.expectEqual(@as(usize, 0), img.pixels.len);
            }
        }
    }.property, .{});
}
