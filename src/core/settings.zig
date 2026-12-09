const std = @import("std");
const prop = @import("prop");
const avatar = @import("avatar.zig");

pub const MagicProfile = enum {
    idle_calm,
    speaking_excited,
};

pub const AcpMode = enum {
    client,
    observer_proxy,
};

pub const AcpProtocolPreference = enum {
    auto,
    v1,
    v2,
};

pub const path_capacity: usize = 256;

pub const ModelSettings = struct {
    kind: avatar.AvatarModelType = .live2d,
    model_path_buf: [path_capacity]u8 = @splat(0),
    model_path_len: usize = 0,
    cubism_lib_buf: [path_capacity]u8 = @splat(0),
    cubism_lib_len: usize = 0,
    scale: f32 = 1.0,
    offset_x: f32 = 0.0,
    offset_y: f32 = 0.0,
    camera_distance: f32 = 2.2,
    camera_fov_deg: f32 = 30.0,

    pub fn modelPath(self: *const ModelSettings) []const u8 {
        const len = @min(self.model_path_len, self.model_path_buf.len);
        return self.model_path_buf[0..len];
    }

    pub fn setModelPath(self: *ModelSettings, path: []const u8) void {
        const len = @min(path.len, self.model_path_buf.len);
        @memcpy(self.model_path_buf[0..len], path[0..len]);
        self.model_path_len = len;
    }

    pub fn cubismLibPath(self: *const ModelSettings) []const u8 {
        const len = @min(self.cubism_lib_len, self.cubism_lib_buf.len);
        return self.cubism_lib_buf[0..len];
    }

    pub fn setCubismLibPath(self: *ModelSettings, path: []const u8) void {
        const len = @min(path.len, self.cubism_lib_buf.len);
        @memcpy(self.cubism_lib_buf[0..len], path[0..len]);
        self.cubism_lib_len = len;
    }
};

pub const MotionSettings = struct {
    auto_blink: bool = true,
    eye_saccades: bool = true,
    cursor_tracking: bool = true,
    idle_breathing: bool = true,
    magic_enabled: bool = true,
    magic_profile: MagicProfile = .idle_calm,
    lipsync_enabled: bool = true,
    lipsync_gain: f32 = 0.9,
    lipsync_cap: f32 = 0.7,
    beat_sync_enabled: bool = false,
};

pub const WindowSettings = struct {
    width: u32 = 360,
    height: u32 = 480,
    pos_x: i32 = 64,
    pos_y: i32 = 64,
    always_on_top: bool = true,
    click_through: bool = false,
    alpha_threshold: f32 = 0.15,
    opacity: f32 = 1.0,
    borderless: bool = true,
    show_bubble: bool = true,
};

pub const PerformanceSettings = struct {
    active_fps: u16 = 60,
    idle_fps: u16 = 20,
    idle_timeout_sec: f32 = 3.0,
    pause_when_occluded: bool = true,
    pause_on_fullscreen: bool = true,
};

pub const AcpSettings = struct {
    mode: AcpMode = .client,
    protocol: AcpProtocolPreference = .auto,
    command_buf: [path_capacity]u8 = @splat(0),
    command_len: usize = 0,
    cwd_buf: [path_capacity]u8 = @splat(0),
    cwd_len: usize = 0,
    auto_approve_readonly: bool = false,

    pub fn command(self: *const AcpSettings) []const u8 {
        const len = @min(self.command_len, self.command_buf.len);
        return self.command_buf[0..len];
    }

    pub fn setCommand(self: *AcpSettings, cmd: []const u8) void {
        const len = @min(cmd.len, self.command_buf.len);
        @memcpy(self.command_buf[0..len], cmd[0..len]);
        self.command_len = len;
    }

    pub fn cwd(self: *const AcpSettings) []const u8 {
        const len = @min(self.cwd_len, self.cwd_buf.len);
        return self.cwd_buf[0..len];
    }

    pub fn setCwd(self: *AcpSettings, dir: []const u8) void {
        const len = @min(dir.len, self.cwd_buf.len);
        @memcpy(self.cwd_buf[0..len], dir[0..len]);
        self.cwd_len = len;
    }
};

const SerializedModel = struct {
    kind: []const u8 = "live2d",
    model_path: []const u8 = "",
    cubism_lib_path: []const u8 = "",
    scale: f32 = 1.0,
    offset_x: f32 = 0.0,
    offset_y: f32 = 0.0,
    camera_distance: f32 = 2.2,
    camera_fov_deg: f32 = 30.0,
};

const SerializedMotion = struct {
    auto_blink: bool = true,
    eye_saccades: bool = true,
    cursor_tracking: bool = true,
    idle_breathing: bool = true,
    magic_enabled: bool = true,
    magic_profile: []const u8 = "idle_calm",
    lipsync_enabled: bool = true,
    lipsync_gain: f32 = 0.9,
    lipsync_cap: f32 = 0.7,
    beat_sync_enabled: bool = false,
};

const SerializedWindow = struct {
    width: u32 = 360,
    height: u32 = 480,
    pos_x: i32 = 64,
    pos_y: i32 = 64,
    always_on_top: bool = true,
    click_through: bool = false,
    alpha_threshold: f32 = 0.15,
    opacity: f32 = 1.0,
    borderless: bool = true,
    show_bubble: bool = true,
};

const SerializedPerformance = struct {
    active_fps: u16 = 60,
    idle_fps: u16 = 20,
    idle_timeout_sec: f32 = 3.0,
    pause_when_occluded: bool = true,
    pause_on_fullscreen: bool = true,
};

const SerializedAcp = struct {
    mode: []const u8 = "client",
    protocol: []const u8 = "auto",
    command: []const u8 = "",
    cwd: []const u8 = "",
    auto_approve_readonly: bool = false,
};

const SerializedAppSettings = struct {
    model: SerializedModel = .{},
    motion: SerializedMotion = .{},
    window: SerializedWindow = .{},
    performance: SerializedPerformance = .{},
    acp: SerializedAcp = .{},
};

pub const AppSettings = struct {
    model: ModelSettings = .{},
    motion: MotionSettings = .{},
    window: WindowSettings = .{},
    performance: PerformanceSettings = .{},
    acp: AcpSettings = .{},

    pub fn default() AppSettings {
        return .{};
    }

    pub fn sanitize(self: *AppSettings) void {
        self.model.model_path_len = @min(self.model.model_path_len, path_capacity);
        self.model.cubism_lib_len = @min(self.model.cubism_lib_len, path_capacity);
        self.model.scale = avatar.clampRange(self.model.scale, 0.25, 4.0);
        self.model.offset_x = avatar.clampRange(self.model.offset_x, -2.0, 2.0);
        self.model.offset_y = avatar.clampRange(self.model.offset_y, -2.0, 2.0);
        self.model.camera_distance = avatar.clampRange(self.model.camera_distance, 0.5, 10.0);
        self.model.camera_fov_deg = avatar.clampRange(self.model.camera_fov_deg, 15.0, 90.0);

        self.motion.lipsync_gain = avatar.clampRange(self.motion.lipsync_gain, 0.1, 3.0);
        self.motion.lipsync_cap = avatar.clampRange(self.motion.lipsync_cap, 0.1, 1.0);

        self.window.width = @max(@as(u32, 160), @min(@as(u32, 3840), self.window.width));
        self.window.height = @max(@as(u32, 160), @min(@as(u32, 2160), self.window.height));
        self.window.pos_x = @max(@as(i32, -4096), @min(@as(i32, 8192), self.window.pos_x));
        self.window.pos_y = @max(@as(i32, -4096), @min(@as(i32, 8192), self.window.pos_y));
        self.window.alpha_threshold = avatar.clampRange(self.window.alpha_threshold, 0.0, 0.95);
        self.window.opacity = avatar.clampRange(self.window.opacity, 0.1, 1.0);

        self.performance.active_fps = @max(@as(u16, 15), @min(@as(u16, 240), self.performance.active_fps));
        self.performance.idle_fps = @max(@as(u16, 1), @min(self.performance.active_fps, self.performance.idle_fps));
        self.performance.idle_timeout_sec = avatar.clampRange(self.performance.idle_timeout_sec, 0.2, 60.0);

        self.acp.command_len = @min(self.acp.command_len, path_capacity);
        self.acp.cwd_len = @min(self.acp.cwd_len, path_capacity);
    }

    pub fn toJsonAlloc(self: *const AppSettings, gpa: std.mem.Allocator) ![]u8 {
        var copy = self.*;
        copy.sanitize();
        const payload: SerializedAppSettings = .{
            .model = .{
                .kind = @tagName(copy.model.kind),
                .model_path = copy.model.modelPath(),
                .cubism_lib_path = copy.model.cubismLibPath(),
                .scale = copy.model.scale,
                .offset_x = copy.model.offset_x,
                .offset_y = copy.model.offset_y,
                .camera_distance = copy.model.camera_distance,
                .camera_fov_deg = copy.model.camera_fov_deg,
            },
            .motion = .{
                .auto_blink = copy.motion.auto_blink,
                .eye_saccades = copy.motion.eye_saccades,
                .cursor_tracking = copy.motion.cursor_tracking,
                .idle_breathing = copy.motion.idle_breathing,
                .magic_enabled = copy.motion.magic_enabled,
                .magic_profile = @tagName(copy.motion.magic_profile),
                .lipsync_enabled = copy.motion.lipsync_enabled,
                .lipsync_gain = copy.motion.lipsync_gain,
                .lipsync_cap = copy.motion.lipsync_cap,
                .beat_sync_enabled = copy.motion.beat_sync_enabled,
            },
            .window = .{
                .width = copy.window.width,
                .height = copy.window.height,
                .pos_x = copy.window.pos_x,
                .pos_y = copy.window.pos_y,
                .always_on_top = copy.window.always_on_top,
                .click_through = copy.window.click_through,
                .alpha_threshold = copy.window.alpha_threshold,
                .opacity = copy.window.opacity,
                .borderless = copy.window.borderless,
                .show_bubble = copy.window.show_bubble,
            },
            .performance = .{
                .active_fps = copy.performance.active_fps,
                .idle_fps = copy.performance.idle_fps,
                .idle_timeout_sec = copy.performance.idle_timeout_sec,
                .pause_when_occluded = copy.performance.pause_when_occluded,
                .pause_on_fullscreen = copy.performance.pause_on_fullscreen,
            },
            .acp = .{
                .mode = @tagName(copy.acp.mode),
                .protocol = @tagName(copy.acp.protocol),
                .command = copy.acp.command(),
                .cwd = copy.acp.cwd(),
                .auto_approve_readonly = copy.acp.auto_approve_readonly,
            },
        };
        return std.json.Stringify.valueAlloc(gpa, payload, .{});
    }

    pub fn fromJsonSlice(gpa: std.mem.Allocator, bytes: []const u8) !AppSettings {
        const parsed = try std.json.parseFromSlice(SerializedAppSettings, gpa, bytes, .{
            .ignore_unknown_fields = true,
        });
        defer parsed.deinit();
        const s = parsed.value;

        var out: AppSettings = .default();
        out.model.kind = std.meta.stringToEnum(avatar.AvatarModelType, s.model.kind) orelse .live2d;
        out.model.setModelPath(s.model.model_path);
        out.model.setCubismLibPath(s.model.cubism_lib_path);
        out.model.scale = s.model.scale;
        out.model.offset_x = s.model.offset_x;
        out.model.offset_y = s.model.offset_y;
        out.model.camera_distance = s.model.camera_distance;
        out.model.camera_fov_deg = s.model.camera_fov_deg;

        out.motion.auto_blink = s.motion.auto_blink;
        out.motion.eye_saccades = s.motion.eye_saccades;
        out.motion.cursor_tracking = s.motion.cursor_tracking;
        out.motion.idle_breathing = s.motion.idle_breathing;
        out.motion.magic_enabled = s.motion.magic_enabled;
        out.motion.magic_profile = std.meta.stringToEnum(MagicProfile, s.motion.magic_profile) orelse .idle_calm;
        out.motion.lipsync_enabled = s.motion.lipsync_enabled;
        out.motion.lipsync_gain = s.motion.lipsync_gain;
        out.motion.lipsync_cap = s.motion.lipsync_cap;
        out.motion.beat_sync_enabled = s.motion.beat_sync_enabled;

        out.window.width = s.window.width;
        out.window.height = s.window.height;
        out.window.pos_x = s.window.pos_x;
        out.window.pos_y = s.window.pos_y;
        out.window.always_on_top = s.window.always_on_top;
        out.window.click_through = s.window.click_through;
        out.window.alpha_threshold = s.window.alpha_threshold;
        out.window.opacity = s.window.opacity;
        out.window.borderless = s.window.borderless;
        out.window.show_bubble = s.window.show_bubble;

        out.performance.active_fps = s.performance.active_fps;
        out.performance.idle_fps = s.performance.idle_fps;
        out.performance.idle_timeout_sec = s.performance.idle_timeout_sec;
        out.performance.pause_when_occluded = s.performance.pause_when_occluded;
        out.performance.pause_on_fullscreen = s.performance.pause_on_fullscreen;

        out.acp.mode = std.meta.stringToEnum(AcpMode, s.acp.mode) orelse .client;
        out.acp.protocol = std.meta.stringToEnum(AcpProtocolPreference, s.acp.protocol) orelse .auto;
        out.acp.setCommand(s.acp.command);
        out.acp.setCwd(s.acp.cwd);
        out.acp.auto_approve_readonly = s.acp.auto_approve_readonly;

        out.sanitize();
        return out;
    }

    pub fn resolveConfigPathAlloc(gpa: std.mem.Allocator, environ_map: *const std.process.Environ.Map) ![]u8 {
        if (environ_map.get("XDG_CONFIG_HOME")) |xdg| {
            if (xdg.len > 0) {
                return std.fmt.allocPrint(gpa, "{s}/puppet/settings.json", .{xdg});
            }
        }
        if (environ_map.get("HOME")) |home| {
            if (home.len > 0) {
                return std.fmt.allocPrint(gpa, "{s}/.config/puppet/settings.json", .{home});
            }
        }
        return gpa.dupe(u8, "puppet-settings.json");
    }
};

fn safeWord(smith: *std.testing.Smith, buf: []u8) []const u8 {
    const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789_/-.";
    const len = smith.valueRangeAtMost(u8, 0, @intCast(buf.len));
    for (buf[0..len]) |*slot| {
        const idx = smith.valueRangeAtMost(u8, 0, @intCast(alphabet.len - 1));
        slot.* = alphabet[idx];
    }
    return buf[0..len];
}

test "settings sanitize is idempotent and enforces safe bounds" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var s: AppSettings = .default();
            s.model.scale = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -5000, 10000))) / 1000.0;
            s.model.camera_distance = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -2000, 20000))) / 1000.0;
            s.model.camera_fov_deg = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -500, 1500))) / 10.0;
            s.motion.lipsync_gain = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -1000, 5000))) / 1000.0;
            s.motion.lipsync_cap = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -1000, 3000))) / 1000.0;
            s.window.width = smith.value(u16);
            s.window.height = smith.value(u16);
            s.window.opacity = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -1000, 3000))) / 1000.0;
            s.performance.active_fps = smith.valueRangeAtMost(u16, 1, 500);
            s.performance.idle_fps = smith.valueRangeAtMost(u16, 0, 500);

            s.sanitize();
            const once = s;
            s.sanitize();

            try std.testing.expectEqual(once.model.scale, s.model.scale);
            try std.testing.expect(s.model.scale >= 0.25 and s.model.scale <= 4.0);
            try std.testing.expect(s.window.width >= 160 and s.window.width <= 3840);
            try std.testing.expect(s.window.height >= 160 and s.window.height <= 2160);
            try std.testing.expect(s.performance.active_fps >= 15 and s.performance.active_fps <= 240);
            try std.testing.expect(s.performance.idle_fps >= 1 and s.performance.idle_fps <= s.performance.active_fps);
        }
    }.property, .{});
}

test "settings json serialization roundtrips cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var s: AppSettings = .default();
            s.model.kind = smith.value(avatar.AvatarModelType);
            s.motion.magic_profile = smith.value(MagicProfile);
            s.acp.mode = smith.value(AcpMode);
            s.acp.protocol = smith.value(AcpProtocolPreference);
            s.window.always_on_top = smith.value(bool);
            s.window.click_through = smith.value(bool);
            s.performance.active_fps = smith.valueRangeAtMost(u16, 20, 144);
            s.performance.idle_fps = smith.valueRangeAtMost(u16, 1, 20);

            var path_buf: [32]u8 = undefined;
            var cmd_buf: [32]u8 = undefined;
            s.model.setModelPath(safeWord(smith, &path_buf));
            s.acp.setCommand(safeWord(smith, &cmd_buf));
            s.sanitize();

            const json = try s.toJsonAlloc(gpa);
            defer gpa.free(json);
            const round = try AppSettings.fromJsonSlice(gpa, json);

            try std.testing.expectEqual(s.model.kind, round.model.kind);
            try std.testing.expectEqual(s.motion.magic_profile, round.motion.magic_profile);
            try std.testing.expectEqual(s.acp.mode, round.acp.mode);
            try std.testing.expectEqual(s.acp.protocol, round.acp.protocol);
            try std.testing.expectEqual(s.window.always_on_top, round.window.always_on_top);
            try std.testing.expectEqual(s.window.click_through, round.window.click_through);
            try std.testing.expectEqual(s.performance.active_fps, round.performance.active_fps);
            try std.testing.expectEqual(s.performance.idle_fps, round.performance.idle_fps);
            try std.testing.expectEqualStrings(s.model.modelPath(), round.model.modelPath());
            try std.testing.expectEqualStrings(s.acp.command(), round.acp.command());
        }
    }.property, .{});
}

test "resolveConfigPathAlloc prefers XDG_CONFIG_HOME then HOME then local fallback" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var map: std.process.Environ.Map = .init(gpa);
            defer map.deinit();

            const branch = smith.valueRangeAtMost(u8, 0, 2);
            if (branch == 0) {
                try map.put("XDG_CONFIG_HOME", "/tmp/xdg");
                try map.put("HOME", "/tmp/home");
                const p = try AppSettings.resolveConfigPathAlloc(gpa, &map);
                defer gpa.free(p);
                try std.testing.expectEqualStrings("/tmp/xdg/puppet/settings.json", p);
            } else if (branch == 1) {
                try map.put("HOME", "/tmp/home");
                const p = try AppSettings.resolveConfigPathAlloc(gpa, &map);
                defer gpa.free(p);
                try std.testing.expectEqualStrings("/tmp/home/.config/puppet/settings.json", p);
            } else {
                const p = try AppSettings.resolveConfigPathAlloc(gpa, &map);
                defer gpa.free(p);
                try std.testing.expectEqualStrings("puppet-settings.json", p);
            }
        }
    }.property, .{});
}
