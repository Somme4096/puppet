const builtin = @import("builtin");
const std = @import("std");
const build_options = @import("build_options");
pub const prop = @import("prop");
pub const core = @import("core/mod.zig");
pub const audio = @import("audio/mod.zig");
pub const lipsync = @import("lipsync/mod.zig");
pub const motion = @import("motion/mod.zig");
pub const live2d = @import("live2d/mod.zig");
pub const vrm = @import("vrm/mod.zig");
pub const stream = @import("stream/mod.zig");
pub const acp = @import("acp/mod.zig");
pub const desktop = @import("desktop/mod.zig");
pub const web = @import("web/mod.zig");

pub const version = build_options.version;

pub const default_live2d_model_candidates = [_][]const u8{
    "Hiyori/Hiyori.model3.json",
    "hiyori_pro_zh/runtime/hiyori_pro_t11.model3.json",
};

pub const LoadOutcome = enum {
    loaded_requested,
    loaded_default_hiyori,
    fallback_hiyori,
    fallback_procedural,
};

pub fn platformCubismLibName() []const u8 {
    return switch (builtin.os.tag) {
        .macos => "libLive2DCubismCore.dylib",
        .windows => "Live2DCubismCore.dll",
        else => "libLive2DCubismCore.so",
    };
}

fn tryExistingPathAlloc(gpa: std.mem.Allocator, io: std.Io, parts: []const []const u8) ?[]u8 {
    const joined = std.fs.path.resolve(gpa, parts) catch return null;
    if (std.Io.Dir.cwd().access(io, joined, .{})) |_| {
        return joined;
    } else |_| {
        gpa.free(joined);
        return null;
    }
}

fn resolveLive2dRelativeAsset(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
    rel_under_live2d: []const u8,
) ?[]u8 {
    if (tryExistingPathAlloc(gpa, io, &.{ "assets", "live2d", rel_under_live2d })) |found| {
        return found;
    }

    if (std.process.executableDirPathAlloc(io, gpa)) |exe_dir| {
        defer gpa.free(exe_dir);
        const rel_prefixes = [_][]const []const u8{
            &.{ exe_dir, "assets", "live2d", rel_under_live2d },
            &.{ exe_dir, "..", "assets", "live2d", rel_under_live2d },
            &.{ exe_dir, "..", "..", "assets", "live2d", rel_under_live2d },
        };
        for (rel_prefixes) |parts| {
            if (tryExistingPathAlloc(gpa, io, parts)) |found| {
                return found;
            }
        }
    } else |_| {}

    if (environ_map) |env| {
        if (env.get("XDG_DATA_HOME")) |xdg| {
            if (xdg.len > 0) {
                if (tryExistingPathAlloc(gpa, io, &.{ xdg, "puppet", "live2d", rel_under_live2d })) |found| {
                    return found;
                }
            }
        }
        if (env.get("HOME")) |home| {
            if (home.len > 0) {
                if (tryExistingPathAlloc(gpa, io, &.{ home, ".local", "share", "puppet", "live2d", rel_under_live2d })) |found| {
                    return found;
                }
            }
        }
    }
    return null;
}

pub fn resolveDefaultCubismLibPath(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
) ?[]u8 {
    return resolveLive2dRelativeAsset(gpa, io, environ_map, platformCubismLibName());
}

pub fn resolveDefaultLive2dModelPath(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
) ?[]u8 {
    for (default_live2d_model_candidates) |cand| {
        if (resolveLive2dRelativeAsset(gpa, io, environ_map, cand)) |found| {
            return found;
        }
    }
    return null;
}

comptime {
    _ = core;
    _ = audio;
    _ = lipsync;
    _ = motion;
    _ = live2d;
    _ = vrm;
    _ = stream;
    _ = acp;
    _ = desktop;
    _ = web;
}

pub const RuntimeSnapshot = struct {
    emotion: core.avatar.Emotion,
    activity: core.avatar.ActivityState,
    pose: core.avatar.AvatarPoseOutput,
    pacer_mode: desktop.frame_pacer.Mode,
    target_fps: u16,
    next_sleep_ms: u32,
};

pub const PuppetRuntime = struct {
    gpa: std.mem.Allocator,
    settings: core.settings.AppSettings,
    acp_engine: acp.AcpEngine = .{},
    cadence: lipsync.cadence.CadenceGenerator,
    magic: motion.live2d_driver.MagicLive2dDriver,
    live2d_avatar: live2d.Live2dAvatar,
    vrm_avatar: vrm.backend.VrmAvatar,
    pacer: desktop.frame_pacer.FramePacer,
    headpat: core.avatar.HeadpatController = .{},
    hovering_head: bool = false,
    active_model_kind: core.avatar.AvatarModelType = .live2d,
    active_model_path_buf: [core.settings.path_capacity]u8 = @splat(0),
    active_model_path_len: usize = 0,
    last_step_ms: u64 = 0,

    pub fn init(
        gpa: std.mem.Allocator,
        initial_settings: core.settings.AppSettings,
        seed: u64,
        now_ms: u64,
    ) !PuppetRuntime {
        var settings = initial_settings;
        settings.sanitize();

        var l2d = live2d.Live2dAvatar.init(gpa, seed);
        errdefer l2d.deinit();
        l2d.applySettings(&settings);

        const cubism_path = settings.model.cubismLibPath();
        _ = l2d.tryLoadCubismCore(if (cubism_path.len > 0) cubism_path else null);

        var vrm_av = try vrm.backend.VrmAvatar.init(gpa, settings);
        errdefer vrm_av.deinit();

        const drv = motion.live2d_driver.MagicLive2dDriver.initStarted(.{
            .profile = settings.motion.magic_profile,
            .seed = @truncate(seed ^ 0xA5A55A5A),
        });

        var out: PuppetRuntime = .{
            .gpa = gpa,
            .settings = settings,
            .acp_engine = .{
                .auto_approve_readonly = settings.acp.auto_approve_readonly,
            },
            .cadence = lipsync.cadence.CadenceGenerator.fromMotionSettings(settings.motion),
            .magic = drv,
            .live2d_avatar = l2d,
            .vrm_avatar = vrm_av,
            .pacer = desktop.frame_pacer.FramePacer.init(
                desktop.frame_pacer.Config.fromSettings(settings.performance),
                now_ms,
            ),
            .active_model_kind = settings.model.kind,
            .last_step_ms = now_ms,
        };
        out.setActiveModel(settings.model.kind, settings.model.modelPath());
        return out;
    }

    pub fn activeModelPath(self: *const PuppetRuntime) []const u8 {
        const len = @min(self.active_model_path_len, self.active_model_path_buf.len);
        return self.active_model_path_buf[0..len];
    }

    fn setActiveModel(self: *PuppetRuntime, kind: core.avatar.AvatarModelType, path: []const u8) void {
        self.active_model_kind = kind;
        const len = @min(path.len, self.active_model_path_buf.len);
        if (len > 0) {
            @memcpy(self.active_model_path_buf[0..len], path[0..len]);
        }
        self.active_model_path_len = len;
    }

    pub fn deinit(self: *PuppetRuntime) void {
        self.vrm_avatar.deinit();
        self.live2d_avatar.deinit();
        self.acp_engine.deinit(self.gpa);
    }

    pub fn setPreviewEmotion(self: *PuppetRuntime, emotion: core.avatar.Emotion) void {
        self.acp_engine.emotion = emotion;
    }

    pub fn resetAcpState(self: *PuppetRuntime) void {
        self.acp_engine.reset(self.gpa);
        self.acp_engine.auto_approve_readonly = self.settings.acp.auto_approve_readonly;
    }

    pub fn applySettings(self: *PuppetRuntime, next: core.settings.AppSettings) void {
        var clean = next;
        clean.sanitize();
        self.settings = clean;
        self.acp_engine.auto_approve_readonly = clean.acp.auto_approve_readonly;
        self.live2d_avatar.applySettings(&clean);
        self.magic.switchProfile(clean.motion.magic_profile);
        self.magic.playing = clean.motion.magic_enabled;
        if (self.vrm_avatar.asset == null) {
            self.vrm_avatar.camera.distance = core.avatar.clampRange(clean.model.camera_distance, 0.25, 10.0);
        }
        self.vrm_avatar.camera.fov_deg = core.avatar.clampRange(clean.model.camera_fov_deg, 10.0, 120.0);
        self.vrm_avatar.view_control.set(.camera_distance, self.vrm_avatar.camera.distance);
        self.vrm_avatar.view_control.set(.camera_fov, self.vrm_avatar.camera.fov_deg);
        self.vrm_avatar.view_control.set(.x, clean.model.offset_x);
        self.vrm_avatar.view_control.set(.y, clean.model.offset_y);
        self.pacer.updateConfig(desktop.frame_pacer.Config.fromSettings(clean.performance));
        self.cadence.config = (.{
            .cap = clean.motion.lipsync_cap,
            .gain = clean.motion.lipsync_gain,
        });
        const cubism_path = clean.model.cubismLibPath();
        if (cubism_path.len > 0) {
            _ = self.live2d_avatar.tryLoadCubismCore(cubism_path);
        }
    }

    pub fn loadModelFile(self: *PuppetRuntime, io: std.Io, path: []const u8) !void {
        if (endsWithIgnoreCase(path, ".vrm") or endsWithIgnoreCase(path, ".glb")) {
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, self.gpa, .limited(128 * 1024 * 1024));
            defer self.gpa.free(bytes);
            try self.vrm_avatar.loadGlb(bytes);
            self.settings.model.kind = .vrm;
            self.settings.model.setModelPath(path);
            self.setActiveModel(.vrm, path);
        } else {
            self.ensureCubismLoaded(io, null);
            try self.live2d_avatar.loadModelFromFile(io, path);
            self.settings.model.kind = .live2d;
            self.settings.model.setModelPath(path);
            self.setActiveModel(.live2d, path);
        }
    }

    pub fn live2dScene(self: *const PuppetRuntime) ?live2d.RenderScene {
        if (self.active_model_kind != .live2d) return null;
        if (self.live2d_avatar.cubism_model == null) return null;
        if (self.live2d_avatar.textures.items.len == 0) return null;
        return self.live2d_avatar.renderScene();
    }

    pub fn releaseUploadedTexturePixels(self: *PuppetRuntime) void {
        self.live2d_avatar.releaseTexturePixels();
        live2d.backend.trimProcessHeap();
    }

    pub fn hasRenderableScene(self: *const PuppetRuntime) bool {
        return switch (self.active_model_kind) {
            .live2d => self.live2dScene() != null,
            .vrm => self.vrm_avatar.asset != null,
        };
    }

    pub fn onPointerDown(self: *PuppetRuntime, px: f32, py: f32, at_ms: f64) void {
        if (self.active_model_kind == .live2d) {
            self.live2d_avatar.onPointerDown(px, py, at_ms);
        }
    }

    pub fn onPointerMove(self: *PuppetRuntime, px: f32, py: f32, at_ms: f64) void {
        if (self.active_model_kind == .live2d) {
            _ = self.live2d_avatar.onPointerMove(px, py, at_ms);
        }
    }

    pub fn onPointerUp(self: *PuppetRuntime, px: f32, py: f32, at_ms: f64) void {
        if (self.active_model_kind == .live2d) {
            _ = self.live2d_avatar.onPointerUp(px, py, at_ms);
        }
    }

    pub fn onPointerCancel(self: *PuppetRuntime) void {
        if (self.active_model_kind == .live2d) {
            self.live2d_avatar.onPointerCancel();
        }
    }

    fn ensureCubismLoaded(self: *PuppetRuntime, io: std.Io, environ_map: ?*const std.process.Environ.Map) void {
        if (self.live2d_avatar.cubism_lib != null) return;
        const explicit = self.settings.model.cubismLibPath();
        if (explicit.len > 0 and self.live2d_avatar.tryLoadCubismCore(explicit)) {
            return;
        }
        if (resolveDefaultCubismLibPath(self.gpa, io, environ_map)) |lib_path| {
            defer self.gpa.free(lib_path);
            if (self.live2d_avatar.tryLoadCubismCore(lib_path)) {
                return;
            }
        }
        _ = self.live2d_avatar.tryLoadCubismCore(null);
    }

    pub fn loadDefaultHiyori(
        self: *PuppetRuntime,
        io: std.Io,
        environ_map: ?*const std.process.Environ.Map,
    ) !void {
        self.ensureCubismLoaded(io, environ_map);
        const hiyori_path = resolveDefaultLive2dModelPath(self.gpa, io, environ_map) orelse return error.DefaultHiyoriNotFound;
        defer self.gpa.free(hiyori_path);
        try self.live2d_avatar.loadModelFromFile(io, hiyori_path);
        self.setActiveModel(.live2d, hiyori_path);
    }

    pub fn loadModelWithFallback(
        self: *PuppetRuntime,
        io: std.Io,
        environ_map: ?*const std.process.Environ.Map,
        requested_path: ?[]const u8,
    ) LoadOutcome {
        self.ensureCubismLoaded(io, environ_map);
        if (requested_path) |raw| {
            const path = std.mem.trim(u8, raw, " \t\r\n");
            if (path.len > 0) {
                if (self.loadModelFile(io, path)) |_| {
                    if (self.hasRenderableScene()) {
                        return .loaded_requested;
                    }
                } else |_| {}

                if (self.loadDefaultHiyori(io, environ_map)) |_| {
                    if (self.hasRenderableScene()) {
                        return .fallback_hiyori;
                    }
                } else |_| {}
                return .fallback_procedural;
            }
        }

        if (self.loadDefaultHiyori(io, environ_map)) |_| {
            if (self.hasRenderableScene()) {
                return .loaded_default_hiyori;
            }
        } else |_| {}
        return .fallback_procedural;
    }

    pub fn ingestAcpLine(
        self: *PuppetRuntime,
        raw_line: []const u8,
        now_ms: u64,
    ) !acp.IngestOutput {
        const out = try self.acp_engine.ingestLine(self.gpa, raw_line);
        if (out.speech_delta.len > 0) {
            self.cadence.pushText(out.speech_delta);
        }
        self.pacer.setExternalActive(out.wake_active, now_ms);
        if (out.wake_active) {
            self.pacer.markActivity(now_ms);
        }
        return out;
    }

    pub fn setHeadHover(self: *PuppetRuntime, hovering: bool) void {
        self.hovering_head = hovering;
    }

    pub fn isHeadpatActive(self: *const PuppetRuntime) bool {
        return self.headpat.active;
    }

    pub fn step(
        self: *PuppetRuntime,
        dt_raw: f32,
        now_ms: u64,
        gaze: core.avatar.GazeTarget,
    ) !RuntimeSnapshot {
        const dt = if (std.math.isFinite(dt_raw) and dt_raw > 0.0) @min(dt_raw, 0.25) else (1.0 / 60.0);
        self.last_step_ms = now_ms;

        const vowels = if (self.settings.motion.lipsync_enabled)
            self.cadence.update(dt)
        else
            core.avatar.VowelWeights{};
        const speaking = self.settings.motion.lipsync_enabled and
            (self.cadence.isSpeaking() or self.acp_engine.speech_active);

        const mapper_snap = self.acp_engine.snapshot();
        const headpat_active = self.headpat.step(self.hovering_head, dt);
        const effective_emotion: core.avatar.Emotion = if (headpat_active) .happy else mapper_snap.emotion;
        const frame_in: core.avatar.AvatarFrameInput = .{
            .dt = dt,
            .emotion = effective_emotion,
            .activity = mapper_snap.activity,
            .vowels = vowels,
            .gaze = gaze,
            .beat_pulse = 0.0,
            .speech_active = speaking,
        };

        var pose = switch (self.active_model_kind) {
            .live2d => (try self.live2d_avatar.step(frame_in)).pose,
            .vrm => try self.vrm_avatar.step(frame_in),
        };

        if (self.settings.motion.magic_enabled and self.active_model_kind == .live2d) {
            var magic_pose: core.avatar.AvatarPoseOutput = .{};
            self.magic.stepAvatarFrame(frame_in, if (speaking) 0.9 else 0.0, &magic_pose);
            pose.head_x = core.avatar.clampRange(pose.head_x * 0.55 + magic_pose.head_x * 0.45, -30.0, 30.0);
            pose.head_y = core.avatar.clampRange(pose.head_y * 0.55 + magic_pose.head_y * 0.45, -30.0, 30.0);
            pose.head_z = core.avatar.clampRange(pose.head_z * 0.55 + magic_pose.head_z * 0.45, -30.0, 30.0);
        }

        self.pacer.recordFrame(now_ms);
        const mode = self.pacer.mode(now_ms);
        const fps = self.pacer.targetFps(now_ms);
        const sleep_ms = self.pacer.nextSleepMs(now_ms);

        return .{
            .emotion = effective_emotion,
            .activity = mapper_snap.activity,
            .pose = pose,
            .pacer_mode = mode,
            .target_fps = fps,
            .next_sleep_ms = sleep_ms,
        };
    }
};

fn endsWithIgnoreCase(haystack: []const u8, suffix: []const u8) bool {
    if (haystack.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[haystack.len - suffix.len ..], suffix);
}

test "PuppetRuntime integrates ACP v1/v2 updates, cadence lip-sync, avatar pose, and adaptive FPS" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var cfg = core.settings.AppSettings.default();
            cfg.model.kind = smith.value(core.avatar.AvatarModelType);
            cfg.motion.magic_enabled = smith.value(bool);

            var rt = try PuppetRuntime.init(gpa, cfg, smith.value(u64), 1000);
            defer rt.deinit();

            const msg_chunk =
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"messageId\":\"m1\",\"content\":{\"type\":\"text\",\"text\":\"Hello world!\"}}}}";
            const out_talk = try rt.ingestAcpLine(msg_chunk, 1016);
            try std.testing.expectEqual(core.avatar.ActivityState.talking, out_talk.activity);
            const snap_talk = try rt.step(0.032, 1048, .{ .x = 0.2, .y = -0.1, .active = true });
            try std.testing.expect(snap_talk.pose.isFinite());
            try std.testing.expect(snap_talk.pose.mouth_open > 0.01);
            try std.testing.expectEqual(desktop.frame_pacer.Mode.active, snap_talk.pacer_mode);
            try std.testing.expectEqual(cfg.performance.active_fps, snap_talk.target_fps);

            const perm_req =
                "{\"jsonrpc\":\"2.0\",\"id\":42,\"method\":\"session/request_permission\",\"params\":{\"sessionId\":\"s1\"}}";
            const out_perm = try rt.ingestAcpLine(perm_req, 1100);
            try std.testing.expectEqual(core.avatar.Emotion.question, out_perm.emotion);
            try std.testing.expectEqual(core.avatar.ActivityState.alert, out_perm.activity);

            const idle_update =
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"state_update\",\"state\":\"idle\",\"stopReason\":\"end_turn\"}}}";
            const out_idle = try rt.ingestAcpLine(idle_update, 1200);
            try std.testing.expectEqual(core.avatar.ActivityState.idle, out_idle.activity);

            const snap_idle = try rt.step(0.016, 6000, .{});
            try std.testing.expect(snap_idle.pose.isFinite());
            try std.testing.expectEqual(desktop.frame_pacer.Mode.idle, snap_idle.pacer_mode);
            try std.testing.expectEqual(cfg.performance.idle_fps, snap_idle.target_fps);
        }
    }.property, .{});
}

test "PuppetRuntime loadModelWithFallback defaults to Hiyori and recovers on broken paths" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;
            const cfg = core.settings.AppSettings.default();
            var rt = try PuppetRuntime.init(gpa, cfg, smith.value(u64), 1000);
            defer rt.deinit();

            const has_hiyori = blk: {
                const p = resolveDefaultLive2dModelPath(gpa, io, null) orelse break :blk false;
                gpa.free(p);
                break :blk true;
            };
            const has_core = blk: {
                const p = resolveDefaultCubismLibPath(gpa, io, null) orelse break :blk false;
                gpa.free(p);
                break :blk true;
            };

            const out_default = rt.loadModelWithFallback(io, null, null);
            try std.testing.expectEqualStrings("", rt.settings.model.modelPath());

            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();
            const vrm_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/sample.vrm", .{tmp.sub_path});
            defer gpa.free(vrm_path);
            const json_chunk = "{\"asset\":{\"version\":\"2.0\"}} ";
            var glb: std.ArrayList(u8) = .empty;
            defer glb.deinit(gpa);
            try glb.appendSlice(gpa, "glTF");
            var hdr_nums: [4]u8 = undefined;
            std.mem.writeInt(u32, &hdr_nums, 2, .little);
            try glb.appendSlice(gpa, &hdr_nums);
            std.mem.writeInt(u32, &hdr_nums, @intCast(12 + 8 + json_chunk.len), .little);
            try glb.appendSlice(gpa, &hdr_nums);
            std.mem.writeInt(u32, &hdr_nums, @intCast(json_chunk.len), .little);
            try glb.appendSlice(gpa, &hdr_nums);
            std.mem.writeInt(u32, &hdr_nums, 0x4E4F534A, .little);
            try glb.appendSlice(gpa, &hdr_nums);
            try glb.appendSlice(gpa, json_chunk);
            try tmp.dir.writeFile(io, .{ .sub_path = "sample.vrm", .data = glb.items });

            const out_vrm = rt.loadModelWithFallback(io, null, vrm_path);
            try std.testing.expectEqual(LoadOutcome.loaded_requested, out_vrm);
            try std.testing.expectEqual(core.avatar.AvatarModelType.vrm, rt.active_model_kind);
            try std.testing.expect(rt.hasRenderableScene());

            const out_broken = rt.loadModelWithFallback(io, null, "/nonexistent/broken.model3.json");
            if (has_hiyori and has_core) {
                try std.testing.expectEqual(LoadOutcome.loaded_default_hiyori, out_default);
                try std.testing.expectEqual(LoadOutcome.fallback_hiyori, out_broken);
                try std.testing.expectEqual(core.avatar.AvatarModelType.live2d, rt.active_model_kind);
                try std.testing.expect(rt.hasRenderableScene());
            } else {
                try std.testing.expectEqual(LoadOutcome.fallback_procedural, out_default);
                try std.testing.expectEqual(LoadOutcome.fallback_procedural, out_broken);
            }
        }
    }.property, .{ .trials = 1 });
}

test "PuppetRuntime switches to happy expression after sustained head hover without cursor tracking" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var cfg = core.settings.AppSettings.default();
            cfg.model.kind = smith.value(core.avatar.AvatarModelType);
            cfg.motion.cursor_tracking = false;

            var rt = try PuppetRuntime.init(gpa, cfg, smith.value(u64), 1000);
            defer rt.deinit();

            const base_emotion = smith.value(core.avatar.Emotion);
            rt.setPreviewEmotion(base_emotion);

            rt.setHeadHover(true);
            var now_ms: u64 = 1000;
            for (0..10) |_| {
                now_ms += 50;
                const s = try rt.step(0.05, now_ms, .{ .active = false });
                try std.testing.expect(s.pose.isFinite());
                try std.testing.expectEqual(base_emotion, s.emotion);
            }
            try std.testing.expect(!rt.isHeadpatActive());

            var happy_snap: RuntimeSnapshot = undefined;
            for (0..25) |_| {
                now_ms += 50;
                happy_snap = try rt.step(0.05, now_ms, .{ .active = false });
                try std.testing.expect(happy_snap.pose.isFinite());
            }
            try std.testing.expect(rt.isHeadpatActive());
            try std.testing.expectEqual(core.avatar.Emotion.happy, happy_snap.emotion);
            if (cfg.model.kind == .live2d) {
                try std.testing.expect(rt.live2d_avatar.emotion_blender.current.mouth_form > 0.4);
                try std.testing.expect(rt.live2d_avatar.emotion_blender.current.eye_smile_l > 0.4);
            }

            rt.setHeadHover(false);
            var after_snap = happy_snap;
            for (0..20) |_| {
                now_ms += 50;
                after_snap = try rt.step(0.05, now_ms, .{ .active = false });
                try std.testing.expect(after_snap.pose.isFinite());
            }
            try std.testing.expect(!rt.isHeadpatActive());
            try std.testing.expectEqual(base_emotion, after_snap.emotion);
        }
    }.property, .{});
}
