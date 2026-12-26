const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const acp = @import("../acp/mod.zig");
const avatars = @import("avatars.zig");

const SerializedAvatarCard = struct {
    id: []const u8,
    name: []const u8,
    kind: []const u8,
    builtin: bool,
    active: bool,
};

pub const RuntimeStatus = struct {
    fps: f32 = 0.0,
    target_fps: u16 = 60,
    pacer_mode: []const u8 = "active",
    emotion: []const u8 = "neutral",
    activity: []const u8 = "idle",
    model_kind: []const u8 = "live2d",
    model_path: []const u8 = "",
    requested_model_path: []const u8 = "",
    load_outcome: []const u8 = "unloaded",
    last_load_error: []const u8 = "",
    cubism_loaded: bool = false,
    cubism_lib_path: []const u8 = "",
    window_width: u32 = 450,
    window_height: u32 = 600,
    acp_running: bool = false,
    acp_protocol: u16 = 2,
    acp_processed_frames: u64 = 0,
    tts_pending_jobs: usize = 0,
    tts_completed_clips: u64 = 0,
    tts_failed_jobs: u64 = 0,
    tts_last_error: []const u8 = "",
    tts_playing: bool = false,
};

pub const StatusSnapshot = struct {
    fps: f32,
    target_fps: u16,
    pacer_mode: []const u8 = "active",
    emotion: core.avatar.Emotion,
    activity: core.avatar.ActivityState,
    model_kind: core.avatar.AvatarModelType,
    model_path: []const u8,
    requested_model_path: []const u8 = "",
    load_outcome: []const u8,
    last_load_error: []const u8 = "",
    cubism_loaded: bool = false,
    cubism_lib_path: []const u8 = "",
    window_width: u32 = 450,
    window_height: u32 = 600,
    acp_running: bool = false,
    acp_protocol: u16 = 2,
    acp_processed_frames: u64 = 0,
    tts_pending_jobs: usize = 0,
    tts_completed_clips: u64 = 0,
    tts_failed_jobs: u64 = 0,
    tts_last_error: []const u8 = "",
    tts_playing: bool = false,
};

pub const PendingActions = struct {
    settings: ?core.settings.AppSettings = null,
    preview_emotion: ?core.avatar.Emotion = null,
    reload_model: bool = false,
    reset_view: bool = false,
    reset_acp: bool = false,
    shutdown: bool = false,
    tts_test_buf: [1024]u8 = @splat(0),
    tts_test_len: usize = 0,

    pub fn ttsTestText(self: *const PendingActions) []const u8 {
        const len = @min(self.tts_test_len, self.tts_test_buf.len);
        return self.tts_test_buf[0..len];
    }
};

const StoredConfigFileEntry = struct {
    path: []const u8,
    size: u64,
    active: bool,
    role: []const u8,
};

pub const ConfigStore = struct {
    gpa: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    config_dir: []u8,
    primary_file: []u8,
    loaded: core.settings.LoadedConfigSet,
    disk_fingerprint: u64 = 0,
    revision: u64 = 1,
    acp_inbox: ?*acp.AcpInbox = null,
    pending_settings_sync: bool = false,
    pending_reload_model: bool = false,
    pending_emotion: ?core.avatar.Emotion = null,
    pending_reset_view: bool = false,
    pending_reset_acp: bool = false,
    pending_shutdown: bool = false,
    pending_tts_test_buf: [1024]u8 = @splat(0),
    pending_tts_test_len: usize = 0,
    fps: f32 = 0.0,
    target_fps: u16 = 60,
    pacer_mode: []const u8 = "active",
    emotion: core.avatar.Emotion = .neutral,
    activity: core.avatar.ActivityState = .idle,
    model_kind: core.avatar.AvatarModelType = .live2d,
    model_path_buf: [core.settings.path_capacity]u8 = @splat(0),
    model_path_len: usize = 0,
    requested_model_path_buf: [core.settings.path_capacity]u8 = @splat(0),
    requested_model_path_len: usize = 0,
    load_outcome: []const u8 = "unloaded",
    last_load_error: []const u8 = "",
    cubism_loaded: bool = false,
    cubism_lib_path_buf: [core.settings.path_capacity]u8 = @splat(0),
    cubism_lib_path_len: usize = 0,
    window_width: u32 = 450,
    window_height: u32 = 600,
    acp_running: bool = false,
    acp_protocol: u16 = 2,
    acp_processed_frames: u64 = 0,
    tts_pending_jobs: usize = 0,
    tts_completed_clips: u64 = 0,
    tts_failed_jobs: u64 = 0,
    tts_last_error_buf: [96]u8 = @splat(0),
    tts_last_error_len: usize = 0,
    tts_playing: bool = false,

    pub fn initFromDir(
        gpa: std.mem.Allocator,
        io: std.Io,
        config_dir: []const u8,
        bootstrap_if_missing: bool,
        acp_inbox: ?*acp.AcpInbox,
        diag: ?*core.toml.Diagnostic,
    ) !ConfigStore {
        const dir_copy = try gpa.dupe(u8, config_dir);
        errdefer gpa.free(dir_copy);

        const primary_copy = try std.fmt.allocPrint(gpa, "{s}/{s}", .{
            config_dir,
            core.settings.primary_file_name,
        });
        errdefer gpa.free(primary_copy);

        var loaded = try core.settings.loadConfigSetFromDir(gpa, io, config_dir, bootstrap_if_missing, diag);
        errdefer loaded.deinit(gpa);

        var store: ConfigStore = .{
            .gpa = gpa,
            .config_dir = dir_copy,
            .primary_file = primary_copy,
            .loaded = loaded,
            .acp_inbox = acp_inbox,
            .target_fps = loaded.settings.performance.active_fps,
            .model_kind = loaded.settings.model.kind,
            .window_width = loaded.settings.window.width,
            .window_height = loaded.settings.window.height,
        };
        copyFixedPath(&store.model_path_buf, &store.model_path_len, loaded.settings.model.modelPath());
        copyFixedPath(&store.requested_model_path_buf, &store.requested_model_path_len, loaded.settings.model.modelPath());
        store.refreshFingerprintUnlocked(io);
        return store;
    }

    fn refreshFingerprintUnlocked(self: *ConfigStore, io: std.Io) void {
        self.disk_fingerprint = core.settings.computeConfigDirFingerprint(
            self.gpa,
            io,
            self.config_dir,
            &self.loaded,
        );
    }

    pub fn pollDiskChanges(self: *ConfigStore, io: std.Io) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        const fp = core.settings.computeConfigDirFingerprint(
            self.gpa,
            io,
            self.config_dir,
            &self.loaded,
        );
        if (fp == self.disk_fingerprint) return false;

        if (core.settings.loadConfigSetFromDir(self.gpa, io, self.config_dir, false, null)) |next_loaded| {
            self.loaded.deinit(self.gpa);
            self.loaded = next_loaded;
            self.refreshFingerprintUnlocked(io);
            self.revision += 1;
            self.pending_settings_sync = true;
            return true;
        } else |_| {
            return false;
        }
    }

    pub fn deinit(self: *ConfigStore) void {
        self.loaded.deinit(self.gpa);
        self.gpa.free(self.primary_file);
        self.gpa.free(self.config_dir);
    }

    pub fn getRevision(self: *ConfigStore, io: std.Io) u64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.revision;
    }

    pub fn getSettings(self: *ConfigStore, io: std.Io) core.settings.AppSettings {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.loaded.settings;
    }

    const StatusScratchBuffers = struct {
        model_path: [core.settings.path_capacity]u8 = undefined,
        requested_path: [core.settings.path_capacity]u8 = undefined,
        cubism_path: [core.settings.path_capacity]u8 = undefined,
        tts_last_error: [96]u8 = undefined,
    };

    fn statusUnlocked(self: *const ConfigStore, scratch: *StatusScratchBuffers) RuntimeStatus {
        const mod_len = @min(self.model_path_len, scratch.model_path.len);
        if (mod_len > 0) {
            @memcpy(scratch.model_path[0..mod_len], self.model_path_buf[0..mod_len]);
        }
        const req_len = @min(self.requested_model_path_len, scratch.requested_path.len);
        if (req_len > 0) {
            @memcpy(scratch.requested_path[0..req_len], self.requested_model_path_buf[0..req_len]);
        }
        const cub_len = @min(self.cubism_lib_path_len, scratch.cubism_path.len);
        if (cub_len > 0) {
            @memcpy(scratch.cubism_path[0..cub_len], self.cubism_lib_path_buf[0..cub_len]);
        }
        const tts_err_len = @min(self.tts_last_error_len, scratch.tts_last_error.len);
        if (tts_err_len > 0) {
            @memcpy(scratch.tts_last_error[0..tts_err_len], self.tts_last_error_buf[0..tts_err_len]);
        }
        return .{
            .fps = self.fps,
            .target_fps = self.target_fps,
            .pacer_mode = self.pacer_mode,
            .emotion = self.emotion.toName(),
            .activity = @tagName(self.activity),
            .model_kind = @tagName(self.model_kind),
            .model_path = scratch.model_path[0..mod_len],
            .requested_model_path = scratch.requested_path[0..req_len],
            .load_outcome = self.load_outcome,
            .last_load_error = self.last_load_error,
            .cubism_loaded = self.cubism_loaded,
            .cubism_lib_path = scratch.cubism_path[0..cub_len],
            .window_width = self.window_width,
            .window_height = self.window_height,
            .acp_running = self.acp_running,
            .acp_protocol = self.acp_protocol,
            .acp_processed_frames = self.acp_processed_frames,
            .tts_pending_jobs = self.tts_pending_jobs,
            .tts_completed_clips = self.tts_completed_clips,
            .tts_failed_jobs = self.tts_failed_jobs,
            .tts_last_error = scratch.tts_last_error[0..tts_err_len],
            .tts_playing = self.tts_playing,
        };
    }

    pub fn getStatusJsonAlloc(self: *ConfigStore, gpa: std.mem.Allocator, io: std.Io) ![]u8 {
        var scratch: StatusScratchBuffers = .{};
        const st = blk: {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            break :blk self.statusUnlocked(&scratch);
        };
        return std.json.Stringify.valueAlloc(gpa, st, .{});
    }

    pub fn getConfigEnvelopeJsonAlloc(self: *ConfigStore, gpa: std.mem.Allocator, io: std.Io) ![]u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        const settings_json = try self.loaded.settings.toJsonAlloc(gpa);
        defer gpa.free(settings_json);

        var scratch: StatusScratchBuffers = .{};
        const status = self.statusUnlocked(&scratch);

        var out: std.Io.Writer.Allocating = .init(gpa);
        errdefer out.deinit();
        var jw: std.json.Stringify = .{ .writer = &out.writer };

        try jw.beginObject();
        try jw.objectField("config_dir");
        try jw.write(self.config_dir);
        try jw.objectField("primary_file");
        try jw.write(self.primary_file);
        try jw.objectField("config_path");
        try jw.write(self.primary_file);
        try jw.objectField("includes");
        try jw.write(self.loaded.includes);
        try jw.objectField("loaded_files");
        try jw.write(self.loaded.loaded_files);
        try jw.objectField("revision");
        try jw.write(self.revision);
        try jw.objectField("settings");
        try jw.beginWriteRaw();
        try jw.writer.writeAll(settings_json);
        jw.endWriteRaw();
        try jw.objectField("status");
        try jw.write(status);
        try jw.endObject();

        return out.toOwnedSlice();
    }

    pub fn listFilesJsonAlloc(self: *ConfigStore, gpa: std.mem.Allocator, io: std.Io) ![]u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        const files = try core.settings.listConfigFilesAlloc(gpa, io, self.config_dir, &self.loaded);
        defer core.settings.freeConfigFileList(gpa, files);

        var entries = try gpa.alloc(StoredConfigFileEntry, files.len);
        defer gpa.free(entries);
        for (files, 0..) |f, idx| {
            entries[idx] = .{
                .path = f.rel_path,
                .size = f.size,
                .active = f.active,
                .role = @tagName(f.role),
            };
        }

        var out: std.Io.Writer.Allocating = .init(gpa);
        errdefer out.deinit();
        var jw: std.json.Stringify = .{ .writer = &out.writer };

        try jw.beginObject();
        try jw.objectField("config_dir");
        try jw.write(self.config_dir);
        try jw.objectField("primary_file");
        try jw.write(core.settings.primary_file_name);
        try jw.objectField("includes");
        try jw.write(self.loaded.includes);
        try jw.objectField("loaded_files");
        try jw.write(self.loaded.loaded_files);
        try jw.objectField("revision");
        try jw.write(self.revision);
        try jw.objectField("files");
        try jw.write(entries);
        try jw.endObject();

        return out.toOwnedSlice();
    }

    pub fn readFileAlloc(
        self: *ConfigStore,
        gpa: std.mem.Allocator,
        io: std.Io,
        rel_path: []const u8,
    ) ![]u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return core.settings.readConfigFileAlloc(gpa, io, self.config_dir, rel_path);
    }

    pub fn writeFile(
        self: *ConfigStore,
        io: std.Io,
        rel_path: []const u8,
        content: []const u8,
        diag: ?*core.toml.Diagnostic,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        const next_loaded = try core.settings.writeConfigFileValidated(
            self.gpa,
            io,
            self.config_dir,
            rel_path,
            content,
            diag,
        );
        self.loaded.deinit(self.gpa);
        self.loaded = next_loaded;
        self.refreshFingerprintUnlocked(io);
        self.revision += 1;
        self.pending_settings_sync = true;
        self.pending_reload_model = true;
    }

    pub fn deleteFile(
        self: *ConfigStore,
        io: std.Io,
        rel_path: []const u8,
        diag: ?*core.toml.Diagnostic,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        const next_loaded = try core.settings.deleteConfigFile(
            self.gpa,
            io,
            self.config_dir,
            rel_path,
            diag,
        );
        self.loaded.deinit(self.gpa);
        self.loaded = next_loaded;
        self.refreshFingerprintUnlocked(io);
        self.revision += 1;
        self.pending_settings_sync = true;
        self.pending_reload_model = true;
    }

    pub fn reloadFromDisk(
        self: *ConfigStore,
        io: std.Io,
        diag: ?*core.toml.Diagnostic,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        const next_loaded = try core.settings.loadConfigSetFromDir(
            self.gpa,
            io,
            self.config_dir,
            false,
            diag,
        );
        self.loaded.deinit(self.gpa);
        self.loaded = next_loaded;
        self.refreshFingerprintUnlocked(io);
        self.revision += 1;
        self.pending_settings_sync = true;
        self.pending_reload_model = true;
    }

    pub fn applyStructuredJson(
        self: *ConfigStore,
        gpa: std.mem.Allocator,
        io: std.Io,
        raw_json: []const u8,
        replace_all: bool,
    ) !void {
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

        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var candidate = if (replace_all)
            core.settings.AppSettings.default()
        else
            self.loaded.settings;
        try candidate.applyJsonPatch(gpa, target_slice);

        const next_loaded = try core.settings.savePrimarySettingsToDir(
            self.gpa,
            io,
            self.config_dir,
            &candidate,
            true,
            null,
        );
        self.loaded.deinit(self.gpa);
        self.loaded = next_loaded;
        self.refreshFingerprintUnlocked(io);
        self.revision += 1;
        self.pending_settings_sync = true;
    }

    pub fn resetPrimaryToDefault(
        self: *ConfigStore,
        io: std.Io,
        diag: ?*core.toml.Diagnostic,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        const defaults = core.settings.AppSettings.default();
        const next_loaded = try core.settings.savePrimarySettingsToDir(
            self.gpa,
            io,
            self.config_dir,
            &defaults,
            true,
            diag,
        );
        self.loaded.deinit(self.gpa);
        self.loaded = next_loaded;
        self.refreshFingerprintUnlocked(io);
        self.revision += 1;
        self.pending_settings_sync = true;
        self.pending_reload_model = true;
    }

    pub fn syncWindowFromRuntime(
        self: *ConfigStore,
        io: std.Io,
        window: core.settings.WindowSettings,
    ) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var next = self.loaded.settings;
        next.window = window;
        next.sanitize();
        if (core.settings.savePrimarySettingsToDir(self.gpa, io, self.config_dir, &next, true, null)) |reloaded| {
            self.loaded.deinit(self.gpa);
            self.loaded = reloaded;
            self.refreshFingerprintUnlocked(io);
        } else |_| {
            self.loaded.settings = next;
        }
        self.window_width = self.loaded.settings.window.width;
        self.window_height = self.loaded.settings.window.height;
        self.revision += 1;
    }

    pub fn queueEmotion(self: *ConfigStore, io: std.Io, emotion: core.avatar.Emotion) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.pending_emotion = emotion;
    }

    pub fn queueResetView(self: *ConfigStore, io: std.Io) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var next = self.loaded.settings;
        next.model.scale = 1.0;
        next.model.offset_x = 0.0;
        next.model.offset_y = 0.0;
        next.model.camera_distance = 2.2;
        next.model.camera_fov_deg = 30.0;
        next.sanitize();

        const next_loaded = try core.settings.savePrimarySettingsToDir(
            self.gpa,
            io,
            self.config_dir,
            &next,
            true,
            null,
        );
        self.loaded.deinit(self.gpa);
        self.loaded = next_loaded;
        self.refreshFingerprintUnlocked(io);
        self.revision += 1;
        self.pending_reset_view = true;
        self.pending_settings_sync = true;
    }

    pub fn queueAcpReset(self: *ConfigStore, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.pending_reset_acp = true;
    }

    pub fn queueShutdown(self: *ConfigStore, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.pending_shutdown = true;
    }

    pub fn queueTtsTest(self: *ConfigStore, io: std.Io, text: []const u8) void {
        const trimmed = std.mem.trim(u8, text, " \t\r\n");
        if (trimmed.len == 0) return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const len = utf8TruncateLen(trimmed, self.pending_tts_test_buf.len);
        @memcpy(self.pending_tts_test_buf[0..len], trimmed[0..len]);
        self.pending_tts_test_len = len;
    }

    pub fn ingestAcpPayload(
        self: *ConfigStore,
        gpa: std.mem.Allocator,
        io: std.Io,
        payload: []const u8,
    ) !usize {
        var unpacked: std.ArrayList([]u8) = .empty;
        defer {
            for (unpacked.items) |f| gpa.free(f);
            unpacked.deinit(gpa);
        }
        _ = try acp.protocol.unpackPayloadFramesAlloc(gpa, payload, &unpacked);
        if (unpacked.items.len == 0) return error.EmptyAcpPayload;

        for (unpacked.items) |frame_str| {
            if (acp.protocol.parseFrame(gpa, frame_str)) |pf_val| {
                var pf = pf_val;
                pf.deinit();
            } else |rpc_err| {
                var ce = acp.protocol.parseCompanionEvent(gpa, frame_str) catch return rpc_err;
                ce.deinit();
            }
        }

        const inbox_ptr = blk: {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            break :blk self.acp_inbox;
        };
        const inbox = inbox_ptr orelse return error.AcpInboxUnavailable;
        for (unpacked.items) |frame_str| {
            try inbox.push(self.gpa, io, frame_str);
        }
        return unpacked.items.len;
    }

    pub fn takePendingActions(self: *ConfigStore, io: std.Io) PendingActions {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var out: PendingActions = .{
            .preview_emotion = self.pending_emotion,
            .reload_model = self.pending_reload_model,
            .reset_view = self.pending_reset_view,
            .reset_acp = self.pending_reset_acp,
            .shutdown = self.pending_shutdown,
        };
        if (self.pending_settings_sync) {
            out.settings = self.loaded.settings;
        }
        if (self.pending_tts_test_len > 0) {
            const len = @min(self.pending_tts_test_len, out.tts_test_buf.len);
            @memcpy(out.tts_test_buf[0..len], self.pending_tts_test_buf[0..len]);
            out.tts_test_len = len;
            self.pending_tts_test_len = 0;
        }
        self.pending_settings_sync = false;
        self.pending_reload_model = false;
        self.pending_emotion = null;
        self.pending_reset_view = false;
        self.pending_reset_acp = false;
        self.pending_shutdown = false;
        return out;
    }

    pub fn updateStatus(self: *ConfigStore, io: std.Io, st: StatusSnapshot) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.fps = if (std.math.isFinite(st.fps) and st.fps >= 0.0) st.fps else 0.0;
        self.target_fps = st.target_fps;
        self.pacer_mode = st.pacer_mode;
        self.emotion = st.emotion;
        self.activity = st.activity;
        self.model_kind = st.model_kind;
        copyFixedPath(&self.model_path_buf, &self.model_path_len, st.model_path);
        copyFixedPath(&self.requested_model_path_buf, &self.requested_model_path_len, st.requested_model_path);
        self.load_outcome = st.load_outcome;
        self.last_load_error = st.last_load_error;
        self.cubism_loaded = st.cubism_loaded;
        copyFixedPath(&self.cubism_lib_path_buf, &self.cubism_lib_path_len, st.cubism_lib_path);
        self.window_width = st.window_width;
        self.window_height = st.window_height;
        self.acp_running = st.acp_running;
        self.acp_protocol = st.acp_protocol;
        self.acp_processed_frames = st.acp_processed_frames;
        self.tts_pending_jobs = st.tts_pending_jobs;
        self.tts_completed_clips = st.tts_completed_clips;
        self.tts_failed_jobs = st.tts_failed_jobs;
        const err_len = @min(st.tts_last_error.len, self.tts_last_error_buf.len);
        if (err_len > 0) @memcpy(self.tts_last_error_buf[0..err_len], st.tts_last_error[0..err_len]);
        self.tts_last_error_len = err_len;
        self.tts_playing = st.tts_playing;
    }

    fn activateModelUnlocked(
        self: *ConfigStore,
        io: std.Io,
        kind: core.avatar.AvatarModelType,
        model_path: []const u8,
    ) !void {
        var next = self.loaded.settings;
        next.model.kind = kind;
        next.model.setModelPath(model_path);
        next.sanitize();

        const reloaded = try core.settings.savePrimarySettingsToDir(
            self.gpa,
            io,
            self.config_dir,
            &next,
            true,
            null,
        );
        self.loaded.deinit(self.gpa);
        self.loaded = reloaded;
        self.refreshFingerprintUnlocked(io);
        self.revision += 1;
        self.pending_settings_sync = true;
        self.pending_reload_model = true;
    }

    pub fn listAvatarsJsonAlloc(self: *ConfigStore, gpa: std.mem.Allocator, io: std.Io) ![]u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        const list = try avatars.listAvatarsAlloc(gpa, io, self.config_dir, self.loaded.settings.model);
        defer avatars.freeAvatarList(gpa, list);

        var cards = try gpa.alloc(SerializedAvatarCard, list.len);
        defer gpa.free(cards);
        for (list, 0..) |item, idx| {
            cards[idx] = .{
                .id = item.id,
                .name = item.name,
                .kind = @tagName(item.kind),
                .builtin = item.builtin,
                .active = item.active,
            };
        }

        const settings_json = try self.loaded.settings.toJsonAlloc(gpa);
        defer gpa.free(settings_json);

        var out: std.Io.Writer.Allocating = .init(gpa);
        errdefer out.deinit();
        var jw: std.json.Stringify = .{ .writer = &out.writer };

        try jw.beginObject();
        try jw.objectField("config_dir");
        try jw.write(self.config_dir);
        try jw.objectField("revision");
        try jw.write(self.revision);
        try jw.objectField("avatars");
        try jw.write(cards);
        try jw.objectField("settings");
        try jw.beginWriteRaw();
        try jw.writer.writeAll(settings_json);
        jw.endWriteRaw();
        try jw.endObject();

        return out.toOwnedSlice();
    }

    pub fn getAvatarThumbnailAlloc(
        self: *ConfigStore,
        gpa: std.mem.Allocator,
        io: std.Io,
        avatar_id: []const u8,
    ) !avatars.ThumbnailPayload {
        var cubism_buf: [core.settings.path_capacity]u8 = undefined;
        var cubism_len: usize = 0;
        var entry = blk: {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            copyFixedPath(&cubism_buf, &cubism_len, self.loaded.settings.model.cubismLibPath());
            break :blk try avatars.findAvatarByIdAlloc(
                gpa,
                io,
                self.config_dir,
                self.loaded.settings.model,
                avatar_id,
            );
        };
        defer entry.deinit(gpa);
        const explicit_cubism: ?[]const u8 = if (cubism_len > 0) cubism_buf[0..cubism_len] else null;
        return avatars.getOrRenderThumbnailWithCubismAlloc(gpa, io, self.config_dir, entry, explicit_cubism);
    }

    pub fn selectAvatarById(
        self: *ConfigStore,
        gpa: std.mem.Allocator,
        io: std.Io,
        avatar_id: []const u8,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var entry = try avatars.findAvatarByIdAlloc(
            gpa,
            io,
            self.config_dir,
            self.loaded.settings.model,
            avatar_id,
        );
        defer entry.deinit(gpa);

        const target_path: []const u8 = if (entry.builtin) "" else entry.model_path;
        try self.activateModelUnlocked(io, entry.kind, target_path);
    }

    pub fn uploadAvatarArchiveOrVrm(
        self: *ConfigStore,
        gpa: std.mem.Allocator,
        io: std.Io,
        raw_filename: []const u8,
        payload: []const u8,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var entry = try avatars.uploadSingleOrZip(gpa, io, self.config_dir, raw_filename, payload);
        defer entry.deinit(gpa);

        try self.activateModelUnlocked(io, entry.kind, entry.model_path);
    }

    pub fn uploadAvatarFolderFile(
        self: *ConfigStore,
        gpa: std.mem.Allocator,
        io: std.Io,
        slug: []const u8,
        rel_path: []const u8,
        payload: []const u8,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try avatars.writeFolderFile(gpa, io, self.config_dir, slug, rel_path, payload);
    }

    pub fn finalizeAvatarFolder(
        self: *ConfigStore,
        gpa: std.mem.Allocator,
        io: std.Io,
        slug: []const u8,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var entry = try avatars.finalizeFolderUpload(gpa, io, self.config_dir, slug);
        defer entry.deinit(gpa);

        try self.activateModelUnlocked(io, entry.kind, entry.model_path);
    }

    pub fn deleteAvatar(
        self: *ConfigStore,
        gpa: std.mem.Allocator,
        io: std.Io,
        avatar_id: []const u8,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var was_active = false;
        if (avatars.findAvatarByIdAlloc(gpa, io, self.config_dir, self.loaded.settings.model, avatar_id)) |found| {
            var e = found;
            was_active = e.active;
            e.deinit(gpa);
        } else |_| {}

        try avatars.deleteAvatarById(gpa, io, self.config_dir, avatar_id);
        if (was_active) {
            try self.activateModelUnlocked(io, .live2d, "");
        }
    }
};

fn utf8TruncateLen(s: []const u8, max_bytes: usize) usize {
    if (s.len <= max_bytes) return s.len;
    var cut = max_bytes;
    while (cut > 0 and (s[cut] & 0xC0) == 0x80) {
        cut -= 1;
    }
    return cut;
}

fn copyFixedPath(buf: *[core.settings.path_capacity]u8, out_len: *usize, value: []const u8) void {
    const len = @min(value.len, buf.len);
    if (len > 0) {
        @memcpy(buf[0..len], value[0..len]);
    }
    out_len.* = len;
}

test "ConfigStore persists TOML file-set edits, structured patches, runtime actions, and ACP ingestion" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();
            const cfg_dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/puppet", .{tmp.sub_path});
            defer gpa.free(cfg_dir);

            var inbox: acp.AcpInbox = .{};
            defer inbox.deinit(gpa);

            var diag: core.toml.Diagnostic = .{};
            var store = try ConfigStore.initFromDir(gpa, io, cfg_dir, true, &inbox, &diag);
            defer store.deinit();

            const target_fps = smith.valueRangeAtMost(u16, 30, 120);
            const patch = try std.fmt.allocPrint(
                gpa,
                "{{\"performance\":{{\"active_fps\":{d}}},\"model\":{{\"scale\":1.75}}}}",
                .{target_fps},
            );
            defer gpa.free(patch);
            try store.applyStructuredJson(gpa, io, patch, false);

            try store.writeFile(io, "conf.d/10-window.toml", "[window]\nopacity = 0.8\n", &diag);
            const s = store.getSettings(io);
            try std.testing.expectEqual(target_fps, s.performance.active_fps);
            try std.testing.expectApproxEqAbs(@as(f32, 0.8), s.window.opacity, 1e-3);

            try store.queueResetView(io);
            store.queueEmotion(io, .happy);
            store.queueShutdown(io);

            const actions = store.takePendingActions(io);
            try std.testing.expect(actions.reset_view);
            try std.testing.expect(actions.shutdown);
            try std.testing.expectEqual(core.avatar.Emotion.happy, actions.preview_emotion.?);
            try std.testing.expectApproxEqAbs(@as(f32, 1.0), actions.settings.?.model.scale, 1e-3);

            const count = try store.ingestAcpPayload(
                gpa,
                io,
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/cancel\",\"params\":{\"sessionId\":\"s1\"}}\n",
            );
            try std.testing.expectEqual(@as(usize, 1), count);

            try std.testing.expect(!store.pollDiskChanges(io));
            try tmp.dir.writeFile(
                io,
                .{ .sub_path = "puppet/conf.d/90-external.toml", .data = "[model]\nscale = 2.25\n" },
            );
            try std.testing.expect(store.pollDiskChanges(io));
            const disk_actions = store.takePendingActions(io);
            try std.testing.expectApproxEqAbs(@as(f32, 2.25), disk_actions.settings.?.model.scale, 1e-3);
        }
    }.property, .{ .trials = 8 });
}
