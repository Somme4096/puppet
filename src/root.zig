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

pub const default_live2d_model_candidates = live2d.sdk_assets.default_model_candidates;

pub const LoadOutcome = enum {
    loaded_requested,
    loaded_default_hiyori,
};

pub fn platformCubismLibName() []const u8 {
    return live2d.sdk_assets.platformCubismLibName();
}

pub fn resolveDefaultCubismLibPath(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
) ?[]u8 {
    return live2d.sdk_assets.resolveDefaultCubismLibPathAlloc(gpa, io, environ_map);
}

pub fn resolveDefaultLive2dModelPath(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
) ?[]u8 {
    return live2d.sdk_assets.resolveDefaultModelPathAlloc(gpa, io, environ_map);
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
    playback: audio.player.PlaybackTimeline,
    magic: motion.live2d_driver.MagicLive2dDriver,
    live2d_avatar: live2d.Live2dAvatar,
    vrm_avatar: vrm.backend.VrmAvatar,
    pacer: desktop.frame_pacer.FramePacer,
    headpat: core.avatar.HeadpatController = .{},
    hovering_head: bool = false,
    allow_sdk_bootstrap: bool = false,
    sdk_bootstrapped: bool = false,
    last_load_error: ?[]const u8 = null,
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

        const out: PuppetRuntime = .{
            .gpa = gpa,
            .settings = settings,
            .acp_engine = .{
                .auto_approve_readonly = settings.acp.auto_approve_readonly,
            },
            .cadence = lipsync.cadence.CadenceGenerator.fromMotionSettings(settings.motion),
            .playback = audio.player.PlaybackTimeline.fromMotionSettings(settings.motion),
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
        self.playback.deinit(self.gpa);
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
        self.cadence.reset();
        self.playback.clear(self.gpa);
    }

    pub fn enqueueAudioClip(self: *PuppetRuntime, clip: audio.pcm.DecodedAudio) !void {
        self.cadence.reset();
        try self.playback.enqueueClip(self.gpa, clip);
    }

    pub fn clearAudioPlayback(self: *PuppetRuntime) void {
        self.playback.clear(self.gpa);
    }

    pub fn takeNewlyStartedAudioClip(self: *PuppetRuntime) ?audio.player.StartedClip {
        return self.playback.takeNewlyStartedClip();
    }

    pub fn takeNextDeviceAudioClip(self: *PuppetRuntime, active_device_rate: u32) ?audio.player.StartedClip {
        return self.playback.takeNextDeviceClip(active_device_rate);
    }

    pub fn isAudioPlaying(self: *const PuppetRuntime) bool {
        return self.playback.isActive();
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
        self.playback.applyMotionSettings(clean.motion);
        const cubism_path = clean.model.cubismLibPath();
        if (cubism_path.len > 0) {
            _ = self.live2d_avatar.tryLoadCubismCore(cubism_path);
        }
    }

    pub fn loadModelFile(self: *PuppetRuntime, io: std.Io, path: []const u8) !void {
        return self.loadModelFileWithEnv(io, null, path);
    }

    pub fn loadModelFileWithEnv(
        self: *PuppetRuntime,
        io: std.Io,
        environ_map: ?*const std.process.Environ.Map,
        path: []const u8,
    ) !void {
        if (endsWithIgnoreCase(path, ".vrm") or endsWithIgnoreCase(path, ".glb")) {
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, self.gpa, .limited(128 * 1024 * 1024));
            defer self.gpa.free(bytes);
            try self.vrm_avatar.loadGlb(bytes);
            const tris = try self.vrm_avatar.projectTriangles(
                @floatFromInt(@max(@as(u32, 160), self.settings.window.width)),
                @floatFromInt(@max(@as(u32, 160), self.settings.window.height)),
            );
            if (tris.len == 0) return error.EmptyVrmMesh;
            self.live2d_avatar.unloadModel();
            self.settings.model.kind = .vrm;
            self.settings.model.setModelPath(path);
            self.setActiveModel(.vrm, path);
        } else {
            self.ensureCubismLoaded(io, environ_map);
            try self.live2d_avatar.loadModelFromFile(io, path);
            _ = try self.live2d_avatar.step(.{ .dt = 0.0, .emotion = self.acp_engine.emotion });
            if (self.live2d_avatar.drawables.items.len == 0) return error.EmptyLive2dDrawables;
            self.vrm_avatar.unloadModel();
            self.settings.model.kind = .live2d;
            self.settings.model.setModelPath(path);
            self.setActiveModel(.live2d, path);
        }
    }

    pub fn live2dScene(self: *const PuppetRuntime) ?live2d.RenderScene {
        if (self.active_model_kind != .live2d) return null;
        if (self.live2d_avatar.cubism_model == null) return null;
        if (self.live2d_avatar.textures.items.len == 0) return null;
        if (self.live2d_avatar.drawables.items.len == 0) return null;
        return self.live2d_avatar.renderScene();
    }

    pub fn releaseUploadedTexturePixels(self: *PuppetRuntime) void {
        self.live2d_avatar.releaseTexturePixels();
        live2d.backend.trimProcessHeap();
    }

    pub fn hasRenderableScene(self: *const PuppetRuntime) bool {
        return switch (self.active_model_kind) {
            .live2d => self.live2dScene() != null,
            .vrm => self.vrm_avatar.asset != null and self.vrm_avatar.projected_triangles.items.len > 0,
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

    fn tryOpenLocalCubism(
        self: *PuppetRuntime,
        io: std.Io,
        environ_map: ?*const std.process.Environ.Map,
    ) bool {
        if (self.live2d_avatar.cubism_lib != null) return true;
        const explicit = self.settings.model.cubismLibPath();
        if (explicit.len > 0 and self.live2d_avatar.tryLoadCubismCoreOptions(.{
            .explicit_path = explicit,
            .gpa = self.gpa,
            .io = io,
            .environ_map = environ_map,
        })) {
            return true;
        }
        if (resolveDefaultCubismLibPath(self.gpa, io, environ_map)) |lib_path| {
            defer self.gpa.free(lib_path);
            if (self.live2d_avatar.tryLoadCubismCoreOptions(.{
                .explicit_path = lib_path,
                .gpa = self.gpa,
                .io = io,
                .environ_map = environ_map,
            })) {
                return true;
            }
        }
        return self.live2d_avatar.tryLoadCubismCoreOptions(.{
            .gpa = self.gpa,
            .io = io,
            .environ_map = environ_map,
        });
    }

    pub fn cubismLoadedPath(self: *const PuppetRuntime) []const u8 {
        if (self.live2d_avatar.cubism_lib == null) return "";
        return self.live2d_avatar.cubism_diagnostics.loadedPath();
    }

    fn ensureCubismLoaded(self: *PuppetRuntime, io: std.Io, environ_map: ?*const std.process.Environ.Map) void {
        if (self.tryOpenLocalCubism(io, environ_map)) return;
        if (self.allow_sdk_bootstrap) {
            const prov = live2d.sdk_assets.ensureSdkProvisionedDetailed(self.gpa, io, environ_map, true, false);
            if (prov.bootstrapped) self.sdk_bootstrapped = true;
            if (prov.ok) {
                _ = self.tryOpenLocalCubism(io, environ_map);
            }
        }
    }

    pub fn loadDefaultHiyori(
        self: *PuppetRuntime,
        io: std.Io,
        environ_map: ?*const std.process.Environ.Map,
    ) !void {
        self.ensureCubismLoaded(io, environ_map);
        var hiyori_path = resolveDefaultLive2dModelPath(self.gpa, io, environ_map);
        if (hiyori_path == null and self.allow_sdk_bootstrap) {
            const prov = live2d.sdk_assets.ensureSdkProvisionedDetailed(
                self.gpa,
                io,
                environ_map,
                self.live2d_avatar.cubism_lib == null,
                true,
            );
            if (prov.bootstrapped) self.sdk_bootstrapped = true;
            if (prov.ok) {
                _ = self.tryOpenLocalCubism(io, environ_map);
                hiyori_path = resolveDefaultLive2dModelPath(self.gpa, io, environ_map);
            }
        }
        const model_path = hiyori_path orelse return error.DefaultHiyoriNotFound;
        defer self.gpa.free(model_path);
        try self.live2d_avatar.loadModelFromFile(io, model_path);
        _ = try self.live2d_avatar.step(.{ .dt = 0.0, .emotion = self.acp_engine.emotion });
        if (self.live2d_avatar.drawables.items.len == 0) return error.EmptyLive2dDrawables;
        self.vrm_avatar.unloadModel();
        self.setActiveModel(.live2d, model_path);
    }

    pub fn loadModel(
        self: *PuppetRuntime,
        io: std.Io,
        environ_map: ?*const std.process.Environ.Map,
        requested_path: ?[]const u8,
    ) !LoadOutcome {
        self.last_load_error = null;

        if (requested_path) |raw| {
            const path = std.mem.trim(u8, raw, " \t\r\n");
            if (path.len > 0) {
                self.loadModelFileWithEnv(io, environ_map, path) catch |err| {
                    self.last_load_error = @errorName(err);
                    return err;
                };
                if (!self.hasRenderableScene()) {
                    self.last_load_error = "EmptyRenderableScene";
                    return error.EmptyRenderableScene;
                }
                return .loaded_requested;
            }
        }

        if (self.settings.model.kind == .vrm) {
            self.last_load_error = "MissingVrmModelPath";
            return error.MissingVrmModelPath;
        }

        self.loadDefaultHiyori(io, environ_map) catch |err| {
            self.last_load_error = @errorName(err);
            return err;
        };
        if (!self.hasRenderableScene()) {
            self.last_load_error = "EmptyRenderableScene";
            return error.EmptyRenderableScene;
        }
        return .loaded_default_hiyori;
    }

    pub fn ingestAcpLine(
        self: *PuppetRuntime,
        raw_line: []const u8,
        now_ms: u64,
    ) !acp.IngestOutput {
        const out = try self.acp_engine.ingestLine(self.gpa, raw_line);
        if (out.cancelled) {
            self.cadence.reset();
            self.playback.clear(self.gpa);
        } else if (out.audio_base64.len > 0) {
            self.cadence.reset();
        } else if (out.speech_delta.len > 0 and !out.turn_received_audio and !self.settings.tts.enabled) {
            self.cadence.pushText(out.speech_delta);
        }
        const keep_awake = out.wake_active or self.playback.isActive();
        self.pacer.setExternalActive(keep_awake, now_ms);
        if (keep_awake) {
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
        return self.stepWithAudioDelta(dt_raw, dt_raw, now_ms, gaze);
    }

    pub fn stepWithAudioDelta(
        self: *PuppetRuntime,
        dt_raw: f32,
        audio_dt_raw: f32,
        now_ms: u64,
        gaze: core.avatar.GazeTarget,
    ) !RuntimeSnapshot {
        const dt = if (std.math.isFinite(dt_raw) and dt_raw > 0.0) @min(dt_raw, 0.25) else (1.0 / 60.0);
        const audio_dt = if (std.math.isFinite(audio_dt_raw) and audio_dt_raw >= 0.0) audio_dt_raw else dt;
        self.last_step_ms = now_ms;

        const audio_active = self.playback.isActive();
        const audio_step = if (audio_active)
            self.playback.step(self.gpa, audio_dt)
        else
            audio.player.PlaybackStep{};
        const vowels = if (!self.settings.motion.lipsync_enabled)
            core.avatar.VowelWeights{}
        else if (audio_active)
            audio_step.vowels
        else
            self.cadence.update(dt);
        const speaking = self.settings.motion.lipsync_enabled and
            (if (audio_active) audio_step.speaking else (self.cadence.isSpeaking() or self.acp_engine.speech_active));

        if (audio_active) {
            self.pacer.markActivity(now_ms);
        }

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

            const audio_samples = try gpa.alloc(f32, 3200);
            for (audio_samples, 0..) |*slot, idx| {
                const t = @as(f32, @floatFromInt(idx)) / 16000.0;
                slot.* = 0.35 * (@sin(2.0 * std.math.pi * 780.0 * t) + @sin(2.0 * std.math.pi * 1150.0 * t));
            }
            try rt.enqueueAudioClip(.{
                .sample_rate = 16000,
                .channels = 1,
                .samples = audio_samples,
            });
            try std.testing.expect(rt.isAudioPlaying());
            const snap_audio = try rt.step(0.032, 6032, .{});
            try std.testing.expect(snap_audio.pose.isFinite());
            try std.testing.expect(snap_audio.pose.mouth_open > 0.01);
        }
    }.property, .{});
}

test "PuppetRuntime loadModel loads valid VRM or Hiyori and fails fast on invalid or missing models" {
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

            if (has_hiyori and has_core) {
                const out_default = try rt.loadModel(io, null, null);
                try std.testing.expectEqual(LoadOutcome.loaded_default_hiyori, out_default);
                try std.testing.expect(rt.hasRenderableScene());
            } else {
                try std.testing.expectError(
                    if (!has_hiyori) error.DefaultHiyoriNotFound else error.CubismCoreLibraryNotFound,
                    rt.loadModel(io, null, null),
                );
            }
            try std.testing.expectEqualStrings("", rt.settings.model.modelPath());

            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();
            const vrm_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/sample.vrm", .{tmp.sub_path});
            defer gpa.free(vrm_path);
            var vrm_bin: [36]u8 = undefined;
            const vrm_verts = [_]f32{ -0.2, 1.2, 0.0, 0.2, 1.2, 0.0, 0.0, 1.55, 0.0 };
            for (vrm_verts, 0..) |f, i| {
                std.mem.writeInt(u32, vrm_bin[i * 4 ..][0..4], @bitCast(f), .little);
            }
            const json_chunk =
                "{\"asset\":{\"version\":\"2.0\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}]," ++
                "\"nodes\":[{\"name\":\"head\",\"mesh\":0}]," ++
                "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0}}]}]," ++
                "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36}]," ++
                "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"}]}";
            const valid_glb = try vrm.gltf.buildSyntheticGlb(gpa, json_chunk, &vrm_bin);
            defer gpa.free(valid_glb);
            try tmp.dir.writeFile(io, .{ .sub_path = "sample.vrm", .data = valid_glb });

            const out_vrm = try rt.loadModel(io, null, vrm_path);
            try std.testing.expectEqual(LoadOutcome.loaded_requested, out_vrm);
            try std.testing.expectEqual(core.avatar.AvatarModelType.vrm, rt.active_model_kind);
            try std.testing.expect(rt.hasRenderableScene());

            const empty_vrm_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/empty.vrm", .{tmp.sub_path});
            defer gpa.free(empty_vrm_path);
            const empty_glb = try vrm.gltf.buildSyntheticGlb(gpa, "{\"asset\":{\"version\":\"2.0\"}}", &.{});
            defer gpa.free(empty_glb);
            try tmp.dir.writeFile(io, .{ .sub_path = "empty.vrm", .data = empty_glb });
            try std.testing.expectError(error.EmptyVrmMesh, rt.loadModel(io, null, empty_vrm_path));
            try std.testing.expectEqualStrings("EmptyVrmMesh", rt.last_load_error.?);

            try std.testing.expectError(error.FileNotFound, rt.loadModel(io, null, "/nonexistent/broken.model3.json"));
            try std.testing.expectEqualStrings("FileNotFound", rt.last_load_error.?);

            rt.settings.model.kind = .vrm;
            rt.settings.model.setModelPath("");
            try std.testing.expectError(error.MissingVrmModelPath, rt.loadModel(io, null, null));
            try std.testing.expectEqualStrings("MissingVrmModelPath", rt.last_load_error.?);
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
