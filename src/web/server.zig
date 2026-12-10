const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const RuntimeStatus = struct {
    fps: f32 = 0.0,
    target_fps: u16 = 60,
    emotion: []const u8 = "neutral",
    activity: []const u8 = "idle",
    model_kind: []const u8 = "live2d",
    model_path: []const u8 = "",
    load_outcome: []const u8 = "fallback_procedural",
};

pub const StatusUpdate = struct {
    fps: f32,
    target_fps: u16,
    emotion: core.avatar.Emotion,
    activity: core.avatar.ActivityState,
    model_kind: core.avatar.AvatarModelType,
    model_path: []const u8,
    load_outcome: []const u8,
};

pub const PendingUpdate = struct {
    settings: core.settings.AppSettings,
    save: bool,
};

const PatchModel = struct {
    kind: ?[]const u8 = null,
    model_path: ?[]const u8 = null,
    cubism_lib_path: ?[]const u8 = null,
    scale: ?f32 = null,
    offset_x: ?f32 = null,
    offset_y: ?f32 = null,
    camera_distance: ?f32 = null,
    camera_fov_deg: ?f32 = null,
};

const PatchMotion = struct {
    auto_blink: ?bool = null,
    eye_saccades: ?bool = null,
    cursor_tracking: ?bool = null,
    idle_breathing: ?bool = null,
    magic_enabled: ?bool = null,
    magic_profile: ?[]const u8 = null,
    lipsync_enabled: ?bool = null,
    lipsync_gain: ?f32 = null,
    lipsync_cap: ?f32 = null,
    beat_sync_enabled: ?bool = null,
};

const PatchWindow = struct {
    width: ?u32 = null,
    height: ?u32 = null,
    pos_x: ?i32 = null,
    pos_y: ?i32 = null,
    always_on_top: ?bool = null,
    click_through: ?bool = null,
    alpha_threshold: ?f32 = null,
    opacity: ?f32 = null,
    borderless: ?bool = null,
    show_bubble: ?bool = null,
};

const PatchPerformance = struct {
    active_fps: ?u16 = null,
    idle_fps: ?u16 = null,
    idle_timeout_sec: ?f32 = null,
    pause_when_occluded: ?bool = null,
    pause_on_fullscreen: ?bool = null,
};

const PatchAcp = struct {
    mode: ?[]const u8 = null,
    protocol: ?[]const u8 = null,
    command: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    auto_approve_readonly: ?bool = null,
};

const PatchAppSettings = struct {
    model: ?PatchModel = null,
    motion: ?PatchMotion = null,
    window: ?PatchWindow = null,
    performance: ?PatchPerformance = null,
    acp: ?PatchAcp = null,
};

pub const ConfigBridge = struct {
    mutex: std.Io.Mutex = .init,
    settings: core.settings.AppSettings,
    revision: u64 = 1,
    config_path_buf: [core.settings.path_capacity]u8 = @splat(0),
    config_path_len: usize = 0,
    pending_settings_update: bool = false,
    pending_save: bool = false,
    pending_emotion: ?core.avatar.Emotion = null,
    fps: f32 = 0.0,
    target_fps: u16 = 60,
    emotion: core.avatar.Emotion = .neutral,
    activity: core.avatar.ActivityState = .idle,
    model_kind: core.avatar.AvatarModelType = .live2d,
    model_path_buf: [core.settings.path_capacity]u8 = @splat(0),
    model_path_len: usize = 0,
    load_outcome: []const u8 = "fallback_procedural",

    pub fn init(initial_settings: core.settings.AppSettings, config_path: []const u8) ConfigBridge {
        var clean = initial_settings;
        clean.sanitize();

        var bridge: ConfigBridge = .{
            .settings = clean,
            .target_fps = clean.performance.active_fps,
            .model_kind = clean.model.kind,
        };
        copyFixedPath(&bridge.config_path_buf, &bridge.config_path_len, config_path);
        copyFixedPath(&bridge.model_path_buf, &bridge.model_path_len, clean.model.modelPath());
        return bridge;
    }

    pub fn getRevision(self: *ConfigBridge, io: std.Io) u64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.revision;
    }

    pub fn getSettingsJsonAlloc(self: *ConfigBridge, gpa: std.mem.Allocator, io: std.Io) ![]u8 {
        var settings_copy: core.settings.AppSettings = undefined;
        var revision: u64 = 1;
        var cfg_buf: [core.settings.path_capacity]u8 = undefined;
        var cfg_len: usize = 0;
        var mod_buf: [core.settings.path_capacity]u8 = undefined;
        var mod_len: usize = 0;
        var fps: f32 = 0.0;
        var target_fps: u16 = 60;
        var emotion: core.avatar.Emotion = .neutral;
        var activity: core.avatar.ActivityState = .idle;
        var model_kind: core.avatar.AvatarModelType = .live2d;
        var load_outcome: []const u8 = "fallback_procedural";

        {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            settings_copy = self.settings;
            revision = self.revision;
            cfg_len = @min(self.config_path_len, cfg_buf.len);
            @memcpy(cfg_buf[0..cfg_len], self.config_path_buf[0..cfg_len]);
            mod_len = @min(self.model_path_len, mod_buf.len);
            @memcpy(mod_buf[0..mod_len], self.model_path_buf[0..mod_len]);
            fps = self.fps;
            target_fps = self.target_fps;
            emotion = self.emotion;
            activity = self.activity;
            model_kind = self.model_kind;
            load_outcome = self.load_outcome;
        }

        const settings_json = try settings_copy.toJsonAlloc(gpa);
        defer gpa.free(settings_json);

        var out: std.Io.Writer.Allocating = .init(gpa);
        errdefer out.deinit();
        var jw: std.json.Stringify = .{ .writer = &out.writer };

        try jw.beginObject();
        try jw.objectField("settings");
        try jw.beginWriteRaw();
        try jw.writer.writeAll(settings_json);
        jw.endWriteRaw();
        try jw.objectField("revision");
        try jw.write(revision);
        try jw.objectField("config_path");
        try jw.write(cfg_buf[0..cfg_len]);
        try jw.objectField("status");
        try jw.write(RuntimeStatus{
            .fps = fps,
            .target_fps = target_fps,
            .emotion = emotion.toName(),
            .activity = @tagName(activity),
            .model_kind = @tagName(model_kind),
            .model_path = mod_buf[0..mod_len],
            .load_outcome = load_outcome,
        });
        try jw.endObject();

        return out.toOwnedSlice();
    }

    pub fn getStatusJsonAlloc(self: *ConfigBridge, gpa: std.mem.Allocator, io: std.Io) ![]u8 {
        var mod_buf: [core.settings.path_capacity]u8 = undefined;
        var mod_len: usize = 0;
        var fps: f32 = 0.0;
        var target_fps: u16 = 60;
        var emotion: core.avatar.Emotion = .neutral;
        var activity: core.avatar.ActivityState = .idle;
        var model_kind: core.avatar.AvatarModelType = .live2d;
        var load_outcome: []const u8 = "fallback_procedural";

        {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            mod_len = @min(self.model_path_len, mod_buf.len);
            @memcpy(mod_buf[0..mod_len], self.model_path_buf[0..mod_len]);
            fps = self.fps;
            target_fps = self.target_fps;
            emotion = self.emotion;
            activity = self.activity;
            model_kind = self.model_kind;
            load_outcome = self.load_outcome;
        }

        return std.json.Stringify.valueAlloc(gpa, RuntimeStatus{
            .fps = fps,
            .target_fps = target_fps,
            .emotion = emotion.toName(),
            .activity = @tagName(activity),
            .model_kind = @tagName(model_kind),
            .model_path = mod_buf[0..mod_len],
            .load_outcome = load_outcome,
        }, .{});
    }

    pub fn applyJsonUpdate(self: *ConfigBridge, gpa: std.mem.Allocator, io: std.Io, raw_json: []const u8) !void {
        const val_parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw_json, .{});
        defer val_parsed.deinit();

        if (val_parsed.value != .object) return error.InvalidSettingsJson;

        var wrapped_buf: ?[]u8 = null;
        defer if (wrapped_buf) |b| gpa.free(b);

        const target_slice = if (val_parsed.value.object.get("settings")) |inner| blk: {
            if (inner != .object) return error.InvalidSettingsJson;
            wrapped_buf = try std.json.Stringify.valueAlloc(gpa, inner, .{});
            break :blk wrapped_buf.?;
        } else raw_json;

        const patch_parsed = try std.json.parseFromSlice(PatchAppSettings, gpa, target_slice, .{
            .ignore_unknown_fields = true,
        });
        defer patch_parsed.deinit();

        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var next = self.settings;
        try applyPatch(&next, patch_parsed.value);
        next.sanitize();

        self.settings = next;
        self.revision += 1;
        self.pending_settings_update = true;
        self.pending_save = true;
    }

    pub fn resetToDefault(self: *ConfigBridge, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var next = core.settings.AppSettings.default();
        next.sanitize();
        self.settings = next;
        self.revision += 1;
        self.pending_settings_update = true;
        self.pending_save = true;
    }

    pub fn queueEmotion(self: *ConfigBridge, io: std.Io, emotion: core.avatar.Emotion) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.pending_emotion = emotion;
    }

    pub fn takePendingUpdate(self: *ConfigBridge, io: std.Io) ?PendingUpdate {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.pending_settings_update) return null;
        self.pending_settings_update = false;
        const save = self.pending_save;
        self.pending_save = false;
        return .{
            .settings = self.settings,
            .save = save,
        };
    }

    pub fn takePendingEmotion(self: *ConfigBridge, io: std.Io) ?core.avatar.Emotion {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const emo = self.pending_emotion;
        self.pending_emotion = null;
        return emo;
    }

    pub fn syncFromRuntime(self: *ConfigBridge, io: std.Io, next: *const core.settings.AppSettings) void {
        var clean = next.*;
        clean.sanitize();

        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.settings = clean;
        self.revision += 1;
    }

    pub fn updateStatus(self: *ConfigBridge, io: std.Io, st: StatusUpdate) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.fps = if (std.math.isFinite(st.fps) and st.fps >= 0.0) st.fps else 0.0;
        self.target_fps = st.target_fps;
        self.emotion = st.emotion;
        self.activity = st.activity;
        self.model_kind = st.model_kind;
        copyFixedPath(&self.model_path_buf, &self.model_path_len, st.model_path);
        self.load_outcome = st.load_outcome;
    }
};

fn copyFixedPath(buf: *[core.settings.path_capacity]u8, out_len: *usize, value: []const u8) void {
    const len = @min(value.len, buf.len);
    if (len > 0) {
        @memcpy(buf[0..len], value[0..len]);
    }
    out_len.* = len;
}

fn applyPatch(dst: *core.settings.AppSettings, patch: PatchAppSettings) !void {
    if (patch.model) |m| {
        if (m.kind) |k| {
            dst.model.kind = std.meta.stringToEnum(core.avatar.AvatarModelType, k) orelse return error.InvalidSettingsValue;
        }
        if (m.model_path) |p| dst.model.setModelPath(p);
        if (m.cubism_lib_path) |p| dst.model.setCubismLibPath(p);
        if (m.scale) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.model.scale = v;
        }
        if (m.offset_x) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.model.offset_x = v;
        }
        if (m.offset_y) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.model.offset_y = v;
        }
        if (m.camera_distance) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.model.camera_distance = v;
        }
        if (m.camera_fov_deg) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.model.camera_fov_deg = v;
        }
    }

    if (patch.motion) |m| {
        if (m.auto_blink) |v| dst.motion.auto_blink = v;
        if (m.eye_saccades) |v| dst.motion.eye_saccades = v;
        if (m.cursor_tracking) |v| dst.motion.cursor_tracking = v;
        if (m.idle_breathing) |v| dst.motion.idle_breathing = v;
        if (m.magic_enabled) |v| dst.motion.magic_enabled = v;
        if (m.magic_profile) |p| {
            dst.motion.magic_profile = std.meta.stringToEnum(core.settings.MagicProfile, p) orelse return error.InvalidSettingsValue;
        }
        if (m.lipsync_enabled) |v| dst.motion.lipsync_enabled = v;
        if (m.lipsync_gain) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.motion.lipsync_gain = v;
        }
        if (m.lipsync_cap) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.motion.lipsync_cap = v;
        }
        if (m.beat_sync_enabled) |v| dst.motion.beat_sync_enabled = v;
    }

    if (patch.window) |w| {
        if (w.width) |v| dst.window.width = v;
        if (w.height) |v| dst.window.height = v;
        if (w.pos_x) |v| dst.window.pos_x = v;
        if (w.pos_y) |v| dst.window.pos_y = v;
        if (w.always_on_top) |v| dst.window.always_on_top = v;
        if (w.click_through) |v| dst.window.click_through = v;
        if (w.alpha_threshold) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.window.alpha_threshold = v;
        }
        if (w.opacity) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.window.opacity = v;
        }
        if (w.borderless) |v| dst.window.borderless = v;
        if (w.show_bubble) |v| dst.window.show_bubble = v;
    }

    if (patch.performance) |p| {
        if (p.active_fps) |v| dst.performance.active_fps = v;
        if (p.idle_fps) |v| dst.performance.idle_fps = v;
        if (p.idle_timeout_sec) |v| {
            if (!std.math.isFinite(v)) return error.InvalidSettingsValue;
            dst.performance.idle_timeout_sec = v;
        }
        if (p.pause_when_occluded) |v| dst.performance.pause_when_occluded = v;
        if (p.pause_on_fullscreen) |v| dst.performance.pause_on_fullscreen = v;
    }

    if (patch.acp) |a| {
        if (a.mode) |m| {
            dst.acp.mode = std.meta.stringToEnum(core.settings.AcpMode, m) orelse return error.InvalidSettingsValue;
        }
        if (a.protocol) |pr| {
            dst.acp.protocol = std.meta.stringToEnum(core.settings.AcpProtocolPreference, pr) orelse return error.InvalidSettingsValue;
        }
        if (a.command) |c| dst.acp.setCommand(c);
        if (a.cwd) |c| dst.acp.setCwd(c);
        if (a.auto_approve_readonly) |v| dst.acp.auto_approve_readonly = v;
    }
}

pub const ConfigServerOptions = struct {
    port: u16 = 4173,
    fallback_ephemeral: bool = true,
    dist_dir: ?[]const u8 = null,
};

const cors_headers = [_]std.http.Header{
    .{ .name = "Access-Control-Allow-Origin", .value = "*" },
    .{ .name = "Access-Control-Allow-Methods", .value = "GET, POST, PUT, OPTIONS" },
    .{ .name = "Access-Control-Allow-Headers", .value = "Content-Type" },
};

const json_api_headers = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "application/json; charset=utf-8" },
    .{ .name = "Cache-Control", .value = "no-store" },
    .{ .name = "Access-Control-Allow-Origin", .value = "*" },
    .{ .name = "Access-Control-Allow-Methods", .value = "GET, POST, PUT, OPTIONS" },
    .{ .name = "Access-Control-Allow-Headers", .value = "Content-Type" },
};

const missing_dist_html =
    \\<!doctype html>
    \\<html lang="en">
    \\<head>
    \\<meta charset="utf-8" />
    \\<meta name="viewport" content="width=device-width, initial-scale=1" />
    \\<title>Puppet Web Configuration</title>
    \\<style>
    \\body{font-family:system-ui,-apple-system,sans-serif;background:#0f1115;color:#eef2f8;margin:0;padding:40px 24px;line-height:1.5}
    \\main{max-width:680px;margin:0 auto;background:#171a21;border:1px solid #2b3140;border-radius:12px;padding:24px}
    \\code{background:#232836;padding:2px 6px;border-radius:4px}
    \\</style>
    \\</head>
    \\<body>
    \\<main>
    \\<h1>Puppet Web Configuration UI Not Built</h1>
    \\<p>The native HTTP config server is running, but <code>web/dist/index.html</code> was not found.</p>
    \\<p>Build the frontend with <code>pnpm --dir web build</code> and reload this page.</p>
    \\<p>API endpoints available: <code>/api/health</code>, <code>/api/settings</code>, <code>/api/settings/reset</code>, <code>/api/preview/emotion</code>, <code>/api/status</code>.</p>
    \\</main>
    \\</body>
    \\</html>
;

pub const ConfigServer = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    bridge: *ConfigBridge,
    listener: std.Io.net.Server,
    port: u16,
    dist_dir: ?[]u8,
    stop_requested: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    pub fn start(
        gpa: std.mem.Allocator,
        io: std.Io,
        bridge: *ConfigBridge,
        options: ConfigServerOptions,
    ) !*ConfigServer {
        const listener = blk: {
            const addr = try std.Io.net.IpAddress.parseIp4("127.0.0.1", options.port);
            break :blk addr.listen(io, .{ .reuse_address = true }) catch |err| {
                if (err == error.AddressInUse and options.fallback_ephemeral and options.port != 0) {
                    const ephem = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
                    break :blk try ephem.listen(io, .{ .reuse_address = true });
                }
                return err;
            };
        };
        errdefer {
            var l = listener;
            l.deinit(io);
        }

        const bound_port = listener.socket.address.getPort();
        const dist_dir = resolveDistDirAlloc(gpa, io, options.dist_dir);
        errdefer if (dist_dir) |d| gpa.free(d);

        const srv = try gpa.create(ConfigServer);
        errdefer gpa.destroy(srv);

        srv.* = .{
            .gpa = gpa,
            .io = io,
            .bridge = bridge,
            .listener = listener,
            .port = bound_port,
            .dist_dir = dist_dir,
        };
        srv.thread = try std.Thread.spawn(.{}, acceptLoop, .{srv});
        return srv;
    }

    pub fn stop(self: *ConfigServer) void {
        if (!self.stop_requested.swap(true, .seq_cst)) {
            if (std.Io.net.IpAddress.parseIp4("127.0.0.1", self.port)) |addr| {
                if (addr.connect(self.io, .{ .mode = .stream })) |s| {
                    s.close(self.io);
                } else |_| {}
            } else |_| {}
        }
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
    }

    pub fn deinit(self: *ConfigServer) void {
        self.stop();
        self.listener.deinit(self.io);
        if (self.dist_dir) |d| self.gpa.free(d);
        self.gpa.destroy(self);
    }

    fn acceptLoop(self: *ConfigServer) void {
        while (!self.stop_requested.load(.seq_cst)) {
            var stream = self.listener.accept(self.io) catch |err| {
                if (self.stop_requested.load(.seq_cst)) break;
                switch (err) {
                    error.ConnectionAborted, error.SocketNotListening, error.Canceled => break,
                    else => continue,
                }
            };
            defer stream.close(self.io);
            if (self.stop_requested.load(.seq_cst)) break;
            self.handleConnection(&stream);
        }
    }

    fn handleConnection(self: *ConfigServer, stream: *std.Io.net.Stream) void {
        var r_buf: [8192]u8 = undefined;
        var w_buf: [8192]u8 = undefined;
        var net_reader = stream.reader(self.io, &r_buf);
        var net_writer = stream.writer(self.io, &w_buf);
        var http_server = std.http.Server.init(&net_reader.interface, &net_writer.interface);

        var req = http_server.receiveHead() catch return;
        const method = req.head.method;

        var target_buf: [2048]u8 = undefined;
        if (req.head.target.len > target_buf.len) {
            req.respond("{\"error\":{\"message\":\"URI too long\",\"code\":414}}", .{
                .status = .uri_too_long,
                .keep_alive = false,
                .extra_headers = &json_api_headers,
            }) catch {};
            return;
        }
        @memcpy(target_buf[0..req.head.target.len], req.head.target);
        const target = target_buf[0..req.head.target.len];
        const q_idx = std.mem.indexOfAny(u8, target, "?#") orelse target.len;
        const path = target[0..q_idx];

        if (method == .OPTIONS) {
            req.respond("", .{
                .status = .no_content,
                .keep_alive = false,
                .extra_headers = &cors_headers,
            }) catch {};
            return;
        }

        if (std.mem.eql(u8, path, "/api/health")) {
            if (method != .GET and method != .HEAD) {
                respondJsonError(&req, .method_not_allowed, "Method not allowed");
                return;
            }
            const rev = self.bridge.getRevision(self.io);
            var hbuf: [160]u8 = undefined;
            const payload = std.fmt.bufPrint(&hbuf, "{{\"status\":\"ok\",\"port\":{d},\"revision\":{d}}}", .{ self.port, rev }) catch return;
            req.respond(payload, .{
                .status = .ok,
                .keep_alive = false,
                .extra_headers = &json_api_headers,
            }) catch {};
            return;
        }

        if (std.mem.eql(u8, path, "/api/status")) {
            if (method != .GET and method != .HEAD) {
                respondJsonError(&req, .method_not_allowed, "Method not allowed");
                return;
            }
            const json = self.bridge.getStatusJsonAlloc(self.gpa, self.io) catch {
                respondJsonError(&req, .internal_server_error, "Failed to serialize status");
                return;
            };
            defer self.gpa.free(json);
            req.respond(json, .{
                .status = .ok,
                .keep_alive = false,
                .extra_headers = &json_api_headers,
            }) catch {};
            return;
        }

        if (std.mem.eql(u8, path, "/api/settings")) {
            if (method == .GET or method == .HEAD) {
                const json = self.bridge.getSettingsJsonAlloc(self.gpa, self.io) catch {
                    respondJsonError(&req, .internal_server_error, "Failed to serialize settings");
                    return;
                };
                defer self.gpa.free(json);
                req.respond(json, .{
                    .status = .ok,
                    .keep_alive = false,
                    .extra_headers = &json_api_headers,
                }) catch {};
                return;
            }
            if (method == .PUT or method == .POST) {
                const body = readRequestBodyAlloc(self.gpa, &req) catch |err| {
                    switch (err) {
                        error.StreamTooLong => respondJsonError(&req, .payload_too_large, "Payload too large"),
                        else => respondJsonError(&req, .bad_request, "Failed to read request body"),
                    }
                    return;
                };
                defer self.gpa.free(body);

                self.bridge.applyJsonUpdate(self.gpa, self.io, body) catch {
                    respondJsonError(&req, .bad_request, "Invalid settings JSON");
                    return;
                };

                const json = self.bridge.getSettingsJsonAlloc(self.gpa, self.io) catch {
                    respondJsonError(&req, .internal_server_error, "Failed to serialize settings");
                    return;
                };
                defer self.gpa.free(json);
                req.respond(json, .{
                    .status = .ok,
                    .keep_alive = false,
                    .extra_headers = &json_api_headers,
                }) catch {};
                return;
            }
            respondJsonError(&req, .method_not_allowed, "Method not allowed");
            return;
        }

        if (std.mem.eql(u8, path, "/api/settings/reset")) {
            if (method != .POST) {
                respondJsonError(&req, .method_not_allowed, "Method not allowed");
                return;
            }
            const body = readRequestBodyAlloc(self.gpa, &req) catch null;
            if (body) |b| self.gpa.free(b);

            self.bridge.resetToDefault(self.io);
            const json = self.bridge.getSettingsJsonAlloc(self.gpa, self.io) catch {
                respondJsonError(&req, .internal_server_error, "Failed to serialize settings");
                return;
            };
            defer self.gpa.free(json);
            req.respond(json, .{
                .status = .ok,
                .keep_alive = false,
                .extra_headers = &json_api_headers,
            }) catch {};
            return;
        }

        if (std.mem.eql(u8, path, "/api/preview/emotion")) {
            if (method != .POST) {
                respondJsonError(&req, .method_not_allowed, "Method not allowed");
                return;
            }
            const body = readRequestBodyAlloc(self.gpa, &req) catch {
                respondJsonError(&req, .bad_request, "Failed to read request body");
                return;
            };
            defer self.gpa.free(body);

            const EmotionPayload = struct {
                emotion: []const u8,
            };
            const parsed = std.json.parseFromSlice(EmotionPayload, self.gpa, body, .{
                .ignore_unknown_fields = true,
            }) catch {
                respondJsonError(&req, .bad_request, "Invalid emotion JSON");
                return;
            };
            defer parsed.deinit();

            const emo = parseEmotionToken(parsed.value.emotion) orelse {
                respondJsonError(&req, .bad_request, "Unknown emotion");
                return;
            };

            self.bridge.queueEmotion(self.io, emo);
            var ebuf: [96]u8 = undefined;
            const resp = std.fmt.bufPrint(&ebuf, "{{\"ok\":true,\"emotion\":\"{s}\"}}", .{emo.toName()}) catch return;
            req.respond(resp, .{
                .status = .ok,
                .keep_alive = false,
                .extra_headers = &json_api_headers,
            }) catch {};
            return;
        }

        if (std.mem.startsWith(u8, path, "/api/")) {
            respondJsonError(&req, .not_found, "API route not found");
            return;
        }

        if (method != .GET and method != .HEAD) {
            respondJsonError(&req, .method_not_allowed, "Method not allowed");
            return;
        }

        self.serveStaticAsset(&req, path);
    }

    fn serveStaticAsset(self: *ConfigServer, req: *std.http.Server.Request, path: []const u8) void {
        var rel_buf: [2048]u8 = undefined;
        const rel_path = sanitizeAssetPath(path, &rel_buf) orelse {
            respondJsonError(req, .forbidden, "Forbidden path");
            return;
        };

        const is_index = std.mem.eql(u8, rel_path, "index.html");
        const is_spa_route = is_index or isSpaRoutePath(rel_path);

        if (self.dist_dir) |dist_path| {
            var dir = std.Io.Dir.cwd().openDir(self.io, dist_path, .{}) catch {
                if (is_spa_route) {
                    respondHtml(req, missing_dist_html);
                } else {
                    respondJsonError(req, .not_found, "Static asset not found");
                }
                return;
            };
            defer dir.close(self.io);

            if (dir.readFileAlloc(self.io, rel_path, self.gpa, .limited(16 * 1024 * 1024))) |bytes| {
                defer self.gpa.free(bytes);
                const mime = mimeTypeForPath(rel_path);
                const cache = cacheControlForPath(rel_path);
                const headers = [_]std.http.Header{
                    .{ .name = "Content-Type", .value = mime },
                    .{ .name = "Cache-Control", .value = cache },
                };
                req.respond(bytes, .{
                    .status = .ok,
                    .keep_alive = false,
                    .extra_headers = &headers,
                }) catch {};
                return;
            } else |_| {}

            if (is_spa_route) {
                if (dir.readFileAlloc(self.io, "index.html", self.gpa, .limited(4 * 1024 * 1024))) |index_bytes| {
                    defer self.gpa.free(index_bytes);
                    respondHtml(req, index_bytes);
                    return;
                } else |_| {
                    respondHtml(req, missing_dist_html);
                    return;
                }
            }

            respondJsonError(req, .not_found, "Static asset not found");
            return;
        }

        if (is_spa_route) {
            respondHtml(req, missing_dist_html);
        } else {
            respondJsonError(req, .not_found, "Static asset not found");
        }
    }
};

fn readRequestBodyAlloc(gpa: std.mem.Allocator, req: *std.http.Server.Request) ![]u8 {
    var body_buf: [4096]u8 = undefined;
    const body_reader = try req.readerExpectContinue(&body_buf);
    return body_reader.allocRemaining(gpa, .limited(1024 * 1024));
}

fn respondJsonError(req: *std.http.Server.Request, status: std.http.Status, msg: []const u8) void {
    var buf: [256]u8 = undefined;
    const payload = std.fmt.bufPrint(&buf, "{{\"error\":{{\"message\":\"{s}\",\"code\":{d}}}}}", .{ msg, @backingInt(status) }) catch
        "{\"error\":{\"message\":\"Error\",\"code\":500}}";
    req.respond(payload, .{
        .status = status,
        .keep_alive = false,
        .extra_headers = &json_api_headers,
    }) catch {};
}

fn respondHtml(req: *std.http.Server.Request, html: []const u8) void {
    const headers = [_]std.http.Header{
        .{ .name = "Content-Type", .value = "text/html; charset=utf-8" },
        .{ .name = "Cache-Control", .value = "no-cache" },
    };
    req.respond(html, .{
        .status = .ok,
        .keep_alive = false,
        .extra_headers = &headers,
    }) catch {};
}

pub fn parseEmotionToken(raw: []const u8) ?core.avatar.Emotion {
    if (core.avatar.Emotion.fromString(raw)) |e| return e;
    if (std.ascii.eqlIgnoreCase(raw, "sleep")) return .neutral;
    return null;
}

pub fn resolveDistDirAlloc(gpa: std.mem.Allocator, io: std.Io, override_dir: ?[]const u8) ?[]u8 {
    if (override_dir) |d| {
        if (d.len == 0) return null;
        return gpa.dupe(u8, d) catch null;
    }
    if (dirHasIndex(gpa, io, "web/dist")) {
        return gpa.dupe(u8, "web/dist") catch null;
    }
    if (std.process.executableDirPathAlloc(io, gpa)) |exe_dir| {
        defer gpa.free(exe_dir);
        const rel_prefixes = [_][]const []const u8{
            &.{ exe_dir, "web", "dist" },
            &.{ exe_dir, "..", "web", "dist" },
            &.{ exe_dir, "..", "..", "web", "dist" },
        };
        for (rel_prefixes) |parts| {
            const joined = std.fs.path.resolve(gpa, parts) catch continue;
            if (dirHasIndex(gpa, io, joined)) {
                return joined;
            }
            gpa.free(joined);
        }
    } else |_| {}
    return null;
}

fn dirHasIndex(gpa: std.mem.Allocator, io: std.Io, dir_path: []const u8) bool {
    const index_path = std.fs.path.resolve(gpa, &.{ dir_path, "index.html" }) catch return false;
    defer gpa.free(index_path);
    std.Io.Dir.cwd().access(io, index_path, .{}) catch return false;
    return true;
}

pub fn sanitizeAssetPath(raw_path: []const u8, out_buf: []u8) ?[]const u8 {
    if (raw_path.len == 0 or raw_path[0] != '/') return null;

    var out_len: usize = 0;
    var i: usize = 1;
    while (i < raw_path.len) {
        const ch = raw_path[i];
        var decoded: u8 = ch;
        if (ch == '%') {
            if (i + 2 >= raw_path.len) return null;
            const hi = hexDigit(raw_path[i + 1]) orelse return null;
            const lo = hexDigit(raw_path[i + 2]) orelse return null;
            decoded = (hi << 4) | lo;
            i += 3;
        } else {
            i += 1;
        }
        if (decoded == 0 or decoded == '\\') return null;
        if (out_len >= out_buf.len) return null;
        out_buf[out_len] = decoded;
        out_len += 1;
    }

    const decoded_slice = out_buf[0..out_len];
    if (decoded_slice.len == 0) return "index.html";

    var seg_it = std.mem.splitScalar(u8, decoded_slice, '/');
    while (seg_it.next()) |seg| {
        if (std.mem.eql(u8, seg, "..") or std.mem.eql(u8, seg, ".")) {
            return null;
        }
    }

    const trimmed = std.mem.trim(u8, decoded_slice, "/");
    if (trimmed.len == 0) return "index.html";
    return trimmed;
}

fn hexDigit(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

fn isSpaRoutePath(rel_path: []const u8) bool {
    if (std.mem.eql(u8, rel_path, "index.html")) return true;
    const base = std.fs.path.basename(rel_path);
    return std.mem.indexOfScalar(u8, base, '.') == null;
}

pub fn cacheControlForPath(rel_path: []const u8) []const u8 {
    if (std.mem.eql(u8, rel_path, "index.html")) return "no-cache";
    return "public, max-age=31536000, immutable";
}

pub fn mimeTypeForPath(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(ext, ".html")) return "text/html; charset=utf-8";
    if (std.ascii.eqlIgnoreCase(ext, ".js") or std.ascii.eqlIgnoreCase(ext, ".mjs")) return "application/javascript";
    if (std.ascii.eqlIgnoreCase(ext, ".css")) return "text/css";
    if (std.ascii.eqlIgnoreCase(ext, ".svg")) return "image/svg+xml";
    if (std.ascii.eqlIgnoreCase(ext, ".png")) return "image/png";
    if (std.ascii.eqlIgnoreCase(ext, ".jpg") or std.ascii.eqlIgnoreCase(ext, ".jpeg")) return "image/jpeg";
    if (std.ascii.eqlIgnoreCase(ext, ".webp")) return "image/webp";
    if (std.ascii.eqlIgnoreCase(ext, ".ico")) return "image/x-icon";
    if (std.ascii.eqlIgnoreCase(ext, ".json") or std.ascii.eqlIgnoreCase(ext, ".map")) return "application/json";
    if (std.ascii.eqlIgnoreCase(ext, ".webmanifest")) return "application/manifest+json";
    if (std.ascii.eqlIgnoreCase(ext, ".woff")) return "font/woff";
    if (std.ascii.eqlIgnoreCase(ext, ".woff2")) return "font/woff2";
    if (std.ascii.eqlIgnoreCase(ext, ".wasm")) return "application/wasm";
    return "application/octet-stream";
}

const TestHttpReply = struct {
    status: std.http.Status,
    content_type: []u8,
    cache_control: []u8,
    allow_origin: []u8,
    body: []u8,

    fn deinit(self: *TestHttpReply, gpa: std.mem.Allocator) void {
        gpa.free(self.content_type);
        gpa.free(self.cache_control);
        gpa.free(self.allow_origin);
        gpa.free(self.body);
    }
};

fn testHttpRequest(
    gpa: std.mem.Allocator,
    io: std.Io,
    port: u16,
    method: std.http.Method,
    path: []const u8,
    payload: ?[]const u8,
) !TestHttpReply {
    const url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}{s}", .{ port, path });
    defer gpa.free(url);
    const uri = try std.Uri.parse(url);

    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();

    var req = try client.request(method, uri, .{
        .keep_alive = false,
        .headers = .{
            .content_type = if (payload != null) .{ .override = "application/json" } else .default,
        },
    });
    defer req.deinit();

    if (payload) |p| {
        req.transfer_encoding = .{ .content_length = p.len };
        var bw = try req.sendBodyUnflushed(&.{});
        try bw.writer.writeAll(p);
        try bw.end();
        try req.connection.?.flush();
    } else {
        try req.sendBodiless();
    }

    var response = try req.receiveHead(&.{});
    const status = response.head.status;
    const ct = try gpa.dupe(u8, response.head.content_type orelse "");
    errdefer gpa.free(ct);

    var cc_slice: []const u8 = "";
    var acao_slice: []const u8 = "";
    var hit = response.head.iterateHeaders();
    while (hit.next()) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "cache-control")) {
            cc_slice = h.value;
        } else if (std.ascii.eqlIgnoreCase(h.name, "access-control-allow-origin")) {
            acao_slice = h.value;
        }
    }
    const cc = try gpa.dupe(u8, cc_slice);
    errdefer gpa.free(cc);
    const acao = try gpa.dupe(u8, acao_slice);
    errdefer gpa.free(acao);

    var body_writer: std.Io.Writer.Allocating = .init(gpa);
    errdefer body_writer.deinit();

    if (method != .HEAD and status != .no_content) {
        var transfer_buf: [4096]u8 = undefined;
        const body_reader = response.reader(&transfer_buf);
        _ = try body_reader.streamRemaining(&body_writer.writer);
    }

    return .{
        .status = status,
        .content_type = ct,
        .cache_control = cc,
        .allow_origin = acao,
        .body = try body_writer.toOwnedSlice(),
    };
}

test "mimeTypeForPath, cacheControlForPath, and sanitizeAssetPath enforce static safety" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const exts = [_]struct { path: []const u8, mime: []const u8 }{
                .{ .path = "index.html", .mime = "text/html; charset=utf-8" },
                .{ .path = "assets/app.js", .mime = "application/javascript" },
                .{ .path = "assets/app.mjs", .mime = "application/javascript" },
                .{ .path = "assets/app.css", .mime = "text/css" },
                .{ .path = "logo.svg", .mime = "image/svg+xml" },
                .{ .path = "icon.png", .mime = "image/png" },
                .{ .path = "photo.jpg", .mime = "image/jpeg" },
                .{ .path = "avatar.webp", .mime = "image/webp" },
                .{ .path = "favicon.ico", .mime = "image/x-icon" },
                .{ .path = "data.json", .mime = "application/json" },
                .{ .path = "font.woff", .mime = "font/woff" },
                .{ .path = "font.woff2", .mime = "font/woff2" },
                .{ .path = "mod.wasm", .mime = "application/wasm" },
                .{ .path = "app.js.map", .mime = "application/json" },
                .{ .path = "blob.bin", .mime = "application/octet-stream" },
            };
            const pick = exts[smith.valueRangeAtMost(u8, 0, exts.len - 1)];
            try std.testing.expectEqualStrings(pick.mime, mimeTypeForPath(pick.path));
            try std.testing.expectEqualStrings("no-cache", cacheControlForPath("index.html"));
            try std.testing.expectEqualStrings("public, max-age=31536000, immutable", cacheControlForPath("assets/app.js"));

            var buf: [256]u8 = undefined;
            try std.testing.expectEqualStrings("index.html", sanitizeAssetPath("/", &buf).?);
            try std.testing.expectEqualStrings("assets/app.js", sanitizeAssetPath("/assets/app.js", &buf).?);
            try std.testing.expect(sanitizeAssetPath("/../etc/passwd", &buf) == null);
            try std.testing.expect(sanitizeAssetPath("/assets/../../secret", &buf) == null);
            try std.testing.expect(sanitizeAssetPath("/%2e%2e/secret", &buf) == null);
            try std.testing.expect(sanitizeAssetPath("/bad\\path", &buf) == null);
        }
    }.property, .{});
}

test "ConfigServer handles HTTP API CRUD, emotion preview, CORS, and static asset serving over loopback" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();

            try tmp.dir.createDirPath(io, "assets");
            try tmp.dir.writeFile(io, .{ .sub_path = "index.html", .data = "<!doctype html><html><body>Puppet UI</body></html>" });
            try tmp.dir.writeFile(io, .{ .sub_path = "assets/app.js", .data = "console.log('puppet');" });
            try tmp.dir.writeFile(io, .{ .sub_path = "assets/style.css", .data = "body{color:#fff}" });

            const dist_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
            defer gpa.free(dist_path);

            var bridge = ConfigBridge.init(core.settings.AppSettings.default(), "/tmp/test-puppet-settings.json");
            const srv = try ConfigServer.start(gpa, io, &bridge, .{
                .port = 0,
                .fallback_ephemeral = true,
                .dist_dir = dist_path,
            });
            defer srv.deinit();

            var health = try testHttpRequest(gpa, io, srv.port, .GET, "/api/health", null);
            defer health.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, health.status);
            try std.testing.expectEqualStrings("*", health.allow_origin);
            try std.testing.expect(std.mem.indexOf(u8, health.body, "\"status\":\"ok\"") != null);

            var opt_reply = try testHttpRequest(gpa, io, srv.port, .OPTIONS, "/api/settings", null);
            defer opt_reply.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.no_content, opt_reply.status);
            try std.testing.expectEqualStrings("*", opt_reply.allow_origin);

            var get_cfg = try testHttpRequest(gpa, io, srv.port, .GET, "/api/settings", null);
            defer get_cfg.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, get_cfg.status);
            try std.testing.expect(std.mem.indexOf(u8, get_cfg.body, "\"config_path\":\"/tmp/test-puppet-settings.json\"") != null);

            const next_scale = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 50, 250))) / 100.0;
            var mod_cfg = core.settings.AppSettings.default();
            mod_cfg.model.scale = next_scale;
            mod_cfg.window.always_on_top = smith.value(bool);
            const put_payload = try mod_cfg.toJsonAlloc(gpa);
            defer gpa.free(put_payload);

            var put_cfg = try testHttpRequest(gpa, io, srv.port, .PUT, "/api/settings", put_payload);
            defer put_cfg.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, put_cfg.status);

            const pending = bridge.takePendingUpdate(io).?;
            try std.testing.expect(pending.save);
            try std.testing.expectApproxEqAbs(next_scale, pending.settings.model.scale, 1e-4);
            try std.testing.expectEqual(mod_cfg.window.always_on_top, pending.settings.window.always_on_top);

            var bad_put = try testHttpRequest(gpa, io, srv.port, .PUT, "/api/settings", "{malformed");
            defer bad_put.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.bad_request, bad_put.status);

            const emo = smith.value(core.avatar.Emotion);
            const emo_body = try std.fmt.allocPrint(gpa, "{{\"emotion\":\"{s}\"}}", .{emo.toName()});
            defer gpa.free(emo_body);
            var emo_reply = try testHttpRequest(gpa, io, srv.port, .POST, "/api/preview/emotion", emo_body);
            defer emo_reply.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, emo_reply.status);
            try std.testing.expectEqual(emo, bridge.takePendingEmotion(io).?);

            var reset_reply = try testHttpRequest(gpa, io, srv.port, .POST, "/api/settings/reset", "{}");
            defer reset_reply.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, reset_reply.status);
            const reset_pending = bridge.takePendingUpdate(io).?;
            try std.testing.expectApproxEqAbs(@as(f32, 1.0), reset_pending.settings.model.scale, 1e-4);

            var status_reply = try testHttpRequest(gpa, io, srv.port, .GET, "/api/status", null);
            defer status_reply.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, status_reply.status);

            var root_page = try testHttpRequest(gpa, io, srv.port, .GET, "/", null);
            defer root_page.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, root_page.status);
            try std.testing.expectEqualStrings("text/html; charset=utf-8", root_page.content_type);
            try std.testing.expectEqualStrings("no-cache", root_page.cache_control);

            var js_asset = try testHttpRequest(gpa, io, srv.port, .GET, "/assets/app.js", null);
            defer js_asset.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, js_asset.status);
            try std.testing.expectEqualStrings("application/javascript", js_asset.content_type);
            try std.testing.expectEqualStrings("public, max-age=31536000, immutable", js_asset.cache_control);

            var css_asset = try testHttpRequest(gpa, io, srv.port, .GET, "/assets/style.css", null);
            defer css_asset.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, css_asset.status);
            try std.testing.expectEqualStrings("text/css", css_asset.content_type);

            var spa_route = try testHttpRequest(gpa, io, srv.port, .GET, "/motion", null);
            defer spa_route.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, spa_route.status);
            try std.testing.expectEqualStrings("text/html; charset=utf-8", spa_route.content_type);

            var traversal = try testHttpRequest(gpa, io, srv.port, .GET, "/../etc/passwd", null);
            defer traversal.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.forbidden, traversal.status);
        }
    }.property, .{ .trials = 8 });
}

test "ConfigServer serves fallback HTML when web/dist is missing" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            _ = smith;
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var bridge = ConfigBridge.init(core.settings.AppSettings.default(), "");
            const srv = try ConfigServer.start(gpa, io, &bridge, .{
                .port = 0,
                .fallback_ephemeral = true,
                .dist_dir = "",
            });
            defer srv.deinit();

            var root_page = try testHttpRequest(gpa, io, srv.port, .GET, "/", null);
            defer root_page.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, root_page.status);
            try std.testing.expectEqualStrings("text/html; charset=utf-8", root_page.content_type);
            try std.testing.expect(std.mem.indexOf(u8, root_page.body, "pnpm --dir web build") != null);
        }
    }.property, .{ .trials = 4 });
}
