const std = @import("std");
pub const prop = @import("prop");
pub const core = @import("core/mod.zig");
pub const audio = @import("audio/mod.zig");
pub const lipsync = @import("lipsync/mod.zig");
pub const motion = @import("motion/mod.zig");
pub const live2d = @import("live2d/mod.zig");
pub const vrm = @import("vrm/mod.zig");
pub const stream = @import("stream/mod.zig");
pub const acp = @import("acp/mod.zig");
pub const gui = @import("gui/mod.zig");
pub const desktop = @import("desktop/mod.zig");

pub const version = "0.0.0";

pub const default_live2d_model_candidates = [_][]const u8{
    "assets/live2d/Hiyori/Hiyori.model3.json",
    "assets/live2d/hiyori_pro_zh/runtime/hiyori_pro_t11.model3.json",
};

pub fn resolveDefaultLive2dModelPath(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
) ?[]u8 {
    const cwd = std.Io.Dir.cwd();
    for (default_live2d_model_candidates) |cand| {
        if (cwd.access(io, cand, .{})) |_| {
            return gpa.dupe(u8, cand) catch null;
        } else |_| {}
    }

    if (environ_map) |env| {
        if (env.get("XDG_DATA_HOME")) |xdg| {
            if (xdg.len > 0) {
                const p = std.fs.path.join(gpa, &.{ xdg, "puppet", "live2d", "Hiyori", "Hiyori.model3.json" }) catch null;
                if (p) |path| {
                    if (cwd.access(io, path, .{})) |_| {
                        return path;
                    } else |_| {
                        gpa.free(path);
                    }
                }
            }
        }
        if (env.get("HOME")) |home| {
            if (home.len > 0) {
                const p = std.fs.path.join(gpa, &.{ home, ".local", "share", "puppet", "live2d", "Hiyori", "Hiyori.model3.json" }) catch null;
                if (p) |path| {
                    if (cwd.access(io, path, .{})) |_| {
                        return path;
                    } else |_| {
                        gpa.free(path);
                    }
                }
            }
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
    _ = gui;
    _ = desktop;
}

pub const RuntimeSnapshot = struct {
    emotion: core.avatar.Emotion,
    activity: core.avatar.ActivityState,
    pose: core.avatar.AvatarPoseOutput,
    bubble_text: []const u8,
    bubble_visible: bool,
    bubble_opacity: f32,
    pacer_mode: desktop.frame_pacer.Mode,
    target_fps: u16,
    next_sleep_ms: u32,
};

pub const PuppetRuntime = struct {
    gpa: std.mem.Allocator,
    settings: core.settings.AppSettings,
    acp_proxy: acp.transport.ObserverProxy = .{},
    cadence: lipsync.cadence.CadenceGenerator,
    magic: motion.live2d_driver.MagicLive2dDriver,
    live2d_avatar: live2d.Live2dAvatar,
    vrm_avatar: vrm.backend.VrmAvatar,
    bubble: stream.presence_bubble.PresenceBubbleState = .{},
    pacer: desktop.frame_pacer.FramePacer,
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

        return .{
            .gpa = gpa,
            .settings = settings,
            .cadence = lipsync.cadence.CadenceGenerator.fromMotionSettings(settings.motion),
            .magic = drv,
            .live2d_avatar = l2d,
            .vrm_avatar = vrm_av,
            .pacer = desktop.frame_pacer.FramePacer.init(
                desktop.frame_pacer.Config.fromSettings(settings.performance),
                now_ms,
            ),
            .last_step_ms = now_ms,
        };
    }

    pub fn deinit(self: *PuppetRuntime) void {
        self.vrm_avatar.deinit();
        self.live2d_avatar.deinit();
        self.acp_proxy.deinit(self.gpa);
    }

    pub fn applySettings(self: *PuppetRuntime, next: core.settings.AppSettings) void {
        var clean = next;
        clean.sanitize();
        self.settings = clean;
        self.live2d_avatar.applySettings(&clean);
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
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, self.gpa, .limited(64 * 1024 * 1024));
            defer self.gpa.free(bytes);
            try self.vrm_avatar.loadGlb(bytes);
            self.settings.model.kind = .vrm;
        } else {
            try self.live2d_avatar.loadModelFromFile(io, path);
            self.settings.model.kind = .live2d;
        }
        self.settings.model.setModelPath(path);
    }

    pub fn live2dScene(self: *const PuppetRuntime) ?live2d.RenderScene {
        if (self.settings.model.kind != .live2d) return null;
        if (self.live2d_avatar.cubism_model == null) return null;
        if (self.live2d_avatar.textures.items.len == 0) return null;
        return self.live2d_avatar.renderScene();
    }

    pub fn ingestAcpLine(
        self: *PuppetRuntime,
        raw_line: []const u8,
        now_ms: u64,
    ) !acp.mapper.MapperOutput {
        const line = std.mem.trim(u8, raw_line, " \t\r\n");
        if (line.len == 0) return self.acp_proxy.avatar_mapper.snapshot();

        var parsed = try acp.jsonrpc.parseFrame(self.gpa, line);
        defer parsed.deinit();

        const out = switch (parsed.frame) {
            .notification => |note| blk: {
                const method = acp.protocol.Method.fromString(note.method);
                if (method == .session_update) {
                    if (note.params) |p| {
                        const su = try acp.protocol.UpdateSessionNotification.parse(p);
                        break :blk self.acp_proxy.avatar_mapper.onSessionUpdate(su.update);
                    }
                }
                break :blk self.acp_proxy.avatar_mapper.onClientRequest(method);
            },
            .request => |req| blk: {
                const method = acp.protocol.Method.fromString(req.method);
                if (method == .session_request_permission or method == .elicitation_create) {
                    break :blk self.acp_proxy.avatar_mapper.onAgentRequest(method, req.params);
                }
                break :blk self.acp_proxy.avatar_mapper.onClientRequest(method);
            },
            .response => |resp| blk: {
                if (acp.protocol.PromptResponse.parse(resp.result)) |pr| {
                    if (pr.stop_reason != null) {
                        break :blk self.acp_proxy.avatar_mapper.onPromptResponse(pr);
                    }
                } else |_| {}
                break :blk self.acp_proxy.avatar_mapper.snapshot();
            },
            .error_response => self.acp_proxy.avatar_mapper.snapshot(),
        };

        if (out.speech_delta.len > 0) {
            self.cadence.pushText(out.speech_delta);
        }
        self.bubble.thinking = out.bubble_thinking;
        if (out.bubble_snippet) |snippet| {
            self.bubble.setSnippet(snippet);
        }
        self.pacer.setExternalActive(out.wake_active, now_ms);
        if (out.wake_active) {
            self.pacer.markActivity(now_ms);
        }
        return out;
    }

    pub fn step(
        self: *PuppetRuntime,
        dt_raw: f32,
        now_ms: u64,
        gaze: core.avatar.GazeTarget,
    ) !RuntimeSnapshot {
        const dt = if (std.math.isFinite(dt_raw) and dt_raw > 0.0) @min(dt_raw, 0.25) else (1.0 / 60.0);
        const elapsed_ms: u64 = if (now_ms >= self.last_step_ms) now_ms - self.last_step_ms else 0;
        self.last_step_ms = now_ms;
        self.bubble.advanceClock(elapsed_ms);

        const vowels = if (self.settings.motion.lipsync_enabled)
            self.cadence.update(dt)
        else
            core.avatar.VowelWeights{};
        const speaking = self.settings.motion.lipsync_enabled and
            (self.cadence.isSpeaking() or self.acp_proxy.avatar_mapper.speech_active);

        const mapper_snap = self.acp_proxy.avatar_mapper.snapshot();
        const frame_in: core.avatar.AvatarFrameInput = .{
            .dt = dt,
            .emotion = mapper_snap.emotion,
            .activity = mapper_snap.activity,
            .vowels = vowels,
            .gaze = gaze,
            .beat_pulse = 0.0,
            .speech_active = speaking,
        };

        var pose = switch (self.settings.model.kind) {
            .live2d => (try self.live2d_avatar.step(frame_in)).pose,
            .vrm => try self.vrm_avatar.step(frame_in),
        };

        if (self.settings.motion.magic_enabled and self.settings.model.kind == .live2d) {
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

        const bubble_text = self.bubble.snippetSlice();
        const bubble_opacity = self.bubble.opacity();
        const bubble_visible = self.settings.window.show_bubble and
            ((bubble_text.len > 0 and bubble_opacity > 0.0) or self.bubble.thinking);

        return .{
            .emotion = mapper_snap.emotion,
            .activity = mapper_snap.activity,
            .pose = pose,
            .bubble_text = if (bubble_text.len > 0) bubble_text else if (self.bubble.thinking) "..." else "",
            .bubble_visible = bubble_visible,
            .bubble_opacity = bubble_opacity,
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
