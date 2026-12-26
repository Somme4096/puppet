const std = @import("std");
const prop = @import("prop");
const avatar = @import("avatar.zig");
const toml = @import("toml.zig");

pub const primary_file_name = "config.toml";
pub const dropin_dir_name = "conf.d";

pub const MagicProfile = enum {
    idle_calm,
    speaking_excited,
};

pub const AcpProtocolPreference = enum {
    auto,
    v1,
    v2,
};

pub const AcpTransport = enum {
    stdio,
    http,
    websocket,
};

pub const TtsProtocol = enum {
    openai,
    elevenlabs,
    azure,
    google,
    voicevox,
    fish_audio,
    cartesia,
};

pub const path_capacity: usize = 512;
pub const host_capacity: usize = 64;
pub const tts_field_capacity: usize = 128;
pub const tts_lang_capacity: usize = 32;
pub const max_segmentation_keywords: usize = 32;
pub const segmentation_keyword_capacity: usize = 32;

pub const default_segmentation_keywords = [_][]const u8{ "\n", ".", "!", "?", "。", "！", "？" };

pub fn defaultSegmentationKeywordsBuf() [max_segmentation_keywords][segmentation_keyword_capacity]u8 {
    var bufs: [max_segmentation_keywords][segmentation_keyword_capacity]u8 = @splat(@splat(0));
    for (default_segmentation_keywords, 0..) |kw, idx| {
        @memcpy(bufs[idx][0..kw.len], kw);
    }
    return bufs;
}

pub fn defaultSegmentationKeywordsLens() [max_segmentation_keywords]u8 {
    var lens: [max_segmentation_keywords]u8 = @splat(0);
    for (default_segmentation_keywords, 0..) |kw, idx| {
        lens[idx] = @intCast(kw.len);
    }
    return lens;
}

/// Decodes common escape sequences (`\n`, `\r`, `\t`, `\\`) into `out` without splitting UTF-8 codepoints.
pub fn unescapeSegmentationKeyword(raw: []const u8, out: *[segmentation_keyword_capacity]u8) usize {
    var i: usize = 0;
    var out_len: usize = 0;
    while (i < raw.len and out_len < out.len) {
        if (raw[i] == '\\' and i + 1 < raw.len) {
            const decoded: ?u8 = switch (raw[i + 1]) {
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                '\\' => '\\',
                else => null,
            };
            if (decoded) |b| {
                out[out_len] = b;
                out_len += 1;
                i += 2;
                continue;
            }
        }
        const b = raw[i];
        const seq_len: usize = if (b < 0x80) 1 else (std.unicode.utf8ByteSequenceLength(b) catch 1);
        if (i + seq_len > raw.len or out_len + seq_len > out.len) break;
        @memcpy(out[out_len .. out_len + seq_len], raw[i .. i + seq_len]);
        out_len += seq_len;
        i += seq_len;
    }
    return out_len;
}

fn copyBoundedString(comptime cap: usize, buf: *[cap]u8, out_len: *usize, value: []const u8) void {
    const len = @min(value.len, buf.len);
    if (len > 0 and value.ptr != @as([*]const u8, buf)) {
        std.mem.copyForwards(u8, buf[0..len], value[0..len]);
    }
    out_len.* = len;
}

fn defaultHostBuf() [host_capacity]u8 {
    var buf: [host_capacity]u8 = @splat(0);
    const literal = "127.0.0.1";
    @memcpy(buf[0..literal.len], literal);
    return buf;
}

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
        copyBoundedString(path_capacity, &self.model_path_buf, &self.model_path_len, path);
    }

    pub fn cubismLibPath(self: *const ModelSettings) []const u8 {
        const len = @min(self.cubism_lib_len, self.cubism_lib_buf.len);
        return self.cubism_lib_buf[0..len];
    }

    pub fn setCubismLibPath(self: *ModelSettings, path: []const u8) void {
        copyBoundedString(path_capacity, &self.cubism_lib_buf, &self.cubism_lib_len, path);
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
    width: u32 = 450,
    height: u32 = 600,
    pos_x: i32 = 64,
    pos_y: i32 = 64,
    always_on_top: bool = true,
    click_through: bool = false,
    alpha_threshold: f32 = 0.15,
    opacity: f32 = 1.0,
    borderless: bool = true,
    sdl_path_buf: [path_capacity]u8 = @splat(0),
    sdl_path_len: usize = 0,

    pub fn sdlPath(self: *const WindowSettings) []const u8 {
        const len = @min(self.sdl_path_len, self.sdl_path_buf.len);
        return self.sdl_path_buf[0..len];
    }

    pub fn setSdlPath(self: *WindowSettings, path: []const u8) void {
        copyBoundedString(path_capacity, &self.sdl_path_buf, &self.sdl_path_len, path);
    }
};

pub const PerformanceSettings = struct {
    active_fps: u16 = 60,
    idle_fps: u16 = 20,
    idle_timeout_sec: f32 = 3.0,
    pause_when_occluded: bool = true,
    pause_on_fullscreen: bool = true,
};

pub const AcpSettings = struct {
    enabled: bool = true,
    transport: AcpTransport = .stdio,
    protocol: AcpProtocolPreference = .auto,
    command_buf: [path_capacity]u8 = @splat(0),
    command_len: usize = 0,
    cwd_buf: [path_capacity]u8 = @splat(0),
    cwd_len: usize = 0,
    url_buf: [path_capacity]u8 = @splat(0),
    url_len: usize = 0,
    auth_token_buf: [path_capacity]u8 = @splat(0),
    auth_token_len: usize = 0,
    auto_approve_readonly: bool = false,

    pub fn command(self: *const AcpSettings) []const u8 {
        const len = @min(self.command_len, self.command_buf.len);
        return self.command_buf[0..len];
    }

    pub fn setCommand(self: *AcpSettings, cmd: []const u8) void {
        copyBoundedString(path_capacity, &self.command_buf, &self.command_len, cmd);
    }

    pub fn cwd(self: *const AcpSettings) []const u8 {
        const len = @min(self.cwd_len, self.cwd_buf.len);
        return self.cwd_buf[0..len];
    }

    pub fn setCwd(self: *AcpSettings, dir: []const u8) void {
        copyBoundedString(path_capacity, &self.cwd_buf, &self.cwd_len, dir);
    }

    pub fn url(self: *const AcpSettings) []const u8 {
        const len = @min(self.url_len, self.url_buf.len);
        return self.url_buf[0..len];
    }

    pub fn setUrl(self: *AcpSettings, endpoint: []const u8) void {
        copyBoundedString(path_capacity, &self.url_buf, &self.url_len, endpoint);
    }

    pub fn authToken(self: *const AcpSettings) []const u8 {
        const len = @min(self.auth_token_len, self.auth_token_buf.len);
        return self.auth_token_buf[0..len];
    }

    pub fn setAuthToken(self: *AcpSettings, token: []const u8) void {
        copyBoundedString(path_capacity, &self.auth_token_buf, &self.auth_token_len, token);
    }
};

pub const TtsSegmentationSettings = struct {
    enabled: bool = true,
    keywords_buf: [max_segmentation_keywords][segmentation_keyword_capacity]u8 = defaultSegmentationKeywordsBuf(),
    keywords_lens: [max_segmentation_keywords]u8 = defaultSegmentationKeywordsLens(),
    keywords_count: usize = default_segmentation_keywords.len,

    pub fn keywordCount(self: *const TtsSegmentationSettings) usize {
        return @min(self.keywords_count, max_segmentation_keywords);
    }

    pub fn keyword(self: *const TtsSegmentationSettings, idx: usize) []const u8 {
        if (idx >= self.keywordCount()) return "";
        const len = @min(@as(usize, self.keywords_lens[idx]), segmentation_keyword_capacity);
        return self.keywords_buf[idx][0..len];
    }

    pub fn setKeywords(self: *TtsSegmentationSettings, items: []const []const u8) void {
        self.keywords_buf = @splat(@splat(0));
        self.keywords_lens = @splat(0);
        self.keywords_count = 0;

        for (items) |raw| {
            if (self.keywords_count >= max_segmentation_keywords) break;
            var decoded: [segmentation_keyword_capacity]u8 = @splat(0);
            const len = unescapeSegmentationKeyword(raw, &decoded);
            if (len == 0) continue;
            const candidate = decoded[0..len];

            var dup = false;
            for (0..self.keywords_count) |existing_idx| {
                if (std.mem.eql(u8, self.keyword(existing_idx), candidate)) {
                    dup = true;
                    break;
                }
            }
            if (dup) continue;

            const slot = self.keywords_count;
            @memcpy(self.keywords_buf[slot][0..len], candidate);
            self.keywords_lens[slot] = @intCast(len);
            self.keywords_count += 1;
        }
    }
};

pub const TtsSettings = struct {
    enabled: bool = false,
    protocol: TtsProtocol = .openai,
    url_buf: [path_capacity]u8 = @splat(0),
    url_len: usize = 0,
    api_key_buf: [path_capacity]u8 = @splat(0),
    api_key_len: usize = 0,
    model_buf: [tts_field_capacity]u8 = @splat(0),
    model_len: usize = 0,
    voice_buf: [tts_field_capacity]u8 = @splat(0),
    voice_len: usize = 0,
    language_buf: [tts_lang_capacity]u8 = @splat(0),
    language_len: usize = 0,
    instructions_buf: [path_capacity]u8 = @splat(0),
    instructions_len: usize = 0,
    speed: f32 = 1.0,
    volume: f32 = 1.0,
    segmentation: TtsSegmentationSettings = .{},

    pub fn url(self: *const TtsSettings) []const u8 {
        const len = @min(self.url_len, self.url_buf.len);
        return self.url_buf[0..len];
    }

    pub fn setUrl(self: *TtsSettings, value: []const u8) void {
        copyBoundedString(path_capacity, &self.url_buf, &self.url_len, value);
    }

    pub fn apiKey(self: *const TtsSettings) []const u8 {
        const len = @min(self.api_key_len, self.api_key_buf.len);
        return self.api_key_buf[0..len];
    }

    pub fn setApiKey(self: *TtsSettings, value: []const u8) void {
        copyBoundedString(path_capacity, &self.api_key_buf, &self.api_key_len, value);
    }

    pub fn model(self: *const TtsSettings) []const u8 {
        const len = @min(self.model_len, self.model_buf.len);
        return self.model_buf[0..len];
    }

    pub fn setModel(self: *TtsSettings, value: []const u8) void {
        copyBoundedString(tts_field_capacity, &self.model_buf, &self.model_len, value);
    }

    pub fn voice(self: *const TtsSettings) []const u8 {
        const len = @min(self.voice_len, self.voice_buf.len);
        return self.voice_buf[0..len];
    }

    pub fn setVoice(self: *TtsSettings, value: []const u8) void {
        copyBoundedString(tts_field_capacity, &self.voice_buf, &self.voice_len, value);
    }

    pub fn language(self: *const TtsSettings) []const u8 {
        const len = @min(self.language_len, self.language_buf.len);
        return self.language_buf[0..len];
    }

    pub fn setLanguage(self: *TtsSettings, value: []const u8) void {
        copyBoundedString(tts_lang_capacity, &self.language_buf, &self.language_len, value);
    }

    pub fn instructions(self: *const TtsSettings) []const u8 {
        const len = @min(self.instructions_len, self.instructions_buf.len);
        return self.instructions_buf[0..len];
    }

    pub fn setInstructions(self: *TtsSettings, value: []const u8) void {
        copyBoundedString(path_capacity, &self.instructions_buf, &self.instructions_len, value);
    }
};

pub const WebSettings = struct {
    host_buf: [host_capacity]u8 = defaultHostBuf(),
    host_len: usize = "127.0.0.1".len,
    port: u16 = 4173,
    fallback_ephemeral: bool = true,
    open_browser: bool = false,
    static_dir_buf: [path_capacity]u8 = @splat(0),
    static_dir_len: usize = 0,

    pub fn host(self: *const WebSettings) []const u8 {
        const len = @min(self.host_len, self.host_buf.len);
        return self.host_buf[0..len];
    }

    pub fn setHost(self: *WebSettings, addr: []const u8) void {
        copyBoundedString(host_capacity, &self.host_buf, &self.host_len, addr);
    }

    pub fn staticDir(self: *const WebSettings) []const u8 {
        const len = @min(self.static_dir_len, self.static_dir_buf.len);
        return self.static_dir_buf[0..len];
    }

    pub fn setStaticDir(self: *WebSettings, dir: []const u8) void {
        copyBoundedString(path_capacity, &self.static_dir_buf, &self.static_dir_len, dir);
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
    width: u32 = 450,
    height: u32 = 600,
    pos_x: i32 = 64,
    pos_y: i32 = 64,
    always_on_top: bool = true,
    click_through: bool = false,
    alpha_threshold: f32 = 0.15,
    opacity: f32 = 1.0,
    borderless: bool = true,
    sdl_path: []const u8 = "",
};

const SerializedPerformance = struct {
    active_fps: u16 = 60,
    idle_fps: u16 = 20,
    idle_timeout_sec: f32 = 3.0,
    pause_when_occluded: bool = true,
    pause_on_fullscreen: bool = true,
};

const SerializedAcp = struct {
    enabled: bool = true,
    transport: []const u8 = "stdio",
    protocol: []const u8 = "auto",
    command: []const u8 = "",
    cwd: []const u8 = "",
    url: []const u8 = "",
    auth_token: []const u8 = "",
    auto_approve_readonly: bool = false,
};

const SerializedTtsSegmentation = struct {
    enabled: bool = true,
    keywords: []const []const u8 = &default_segmentation_keywords,
};

const SerializedTts = struct {
    enabled: bool = false,
    protocol: []const u8 = "openai",
    url: []const u8 = "",
    api_key: []const u8 = "",
    model: []const u8 = "",
    voice: []const u8 = "",
    language: []const u8 = "",
    instructions: []const u8 = "",
    speed: f32 = 1.0,
    volume: f32 = 1.0,
    segmentation: SerializedTtsSegmentation = .{},
};

const SerializedWeb = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 4173,
    fallback_ephemeral: bool = true,
    open_browser: bool = false,
    static_dir: []const u8 = "",
};

const SerializedAppSettings = struct {
    model: SerializedModel = .{},
    motion: SerializedMotion = .{},
    window: SerializedWindow = .{},
    performance: SerializedPerformance = .{},
    acp: SerializedAcp = .{},
    tts: SerializedTts = .{},
    web: SerializedWeb = .{},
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
    sdl_path: ?[]const u8 = null,
};

const PatchPerformance = struct {
    active_fps: ?u16 = null,
    idle_fps: ?u16 = null,
    idle_timeout_sec: ?f32 = null,
    pause_when_occluded: ?bool = null,
    pause_on_fullscreen: ?bool = null,
};

const PatchAcp = struct {
    enabled: ?bool = null,
    transport: ?[]const u8 = null,
    protocol: ?[]const u8 = null,
    command: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    url: ?[]const u8 = null,
    auth_token: ?[]const u8 = null,
    auto_approve_readonly: ?bool = null,
};

const PatchTtsSegmentation = struct {
    enabled: ?bool = null,
    keywords: ?[]const []const u8 = null,
};

const PatchTts = struct {
    enabled: ?bool = null,
    protocol: ?[]const u8 = null,
    url: ?[]const u8 = null,
    api_key: ?[]const u8 = null,
    model: ?[]const u8 = null,
    voice: ?[]const u8 = null,
    language: ?[]const u8 = null,
    instructions: ?[]const u8 = null,
    speed: ?f32 = null,
    volume: ?f32 = null,
    segmentation: ?PatchTtsSegmentation = null,
};

const PatchWeb = struct {
    host: ?[]const u8 = null,
    port: ?u16 = null,
    fallback_ephemeral: ?bool = null,
    open_browser: ?bool = null,
    static_dir: ?[]const u8 = null,
};

const PatchAppSettings = struct {
    model: ?PatchModel = null,
    motion: ?PatchMotion = null,
    window: ?PatchWindow = null,
    performance: ?PatchPerformance = null,
    acp: ?PatchAcp = null,
    tts: ?PatchTts = null,
    web: ?PatchWeb = null,
};

const TomlModelPatch = struct {
    kind: ?avatar.AvatarModelType = null,
    model_path: ?[]const u8 = null,
    cubism_lib_path: ?[]const u8 = null,
    scale: ?f32 = null,
    offset_x: ?f32 = null,
    offset_y: ?f32 = null,
    camera_distance: ?f32 = null,
    camera_fov_deg: ?f32 = null,
};

const TomlMotionPatch = struct {
    auto_blink: ?bool = null,
    eye_saccades: ?bool = null,
    cursor_tracking: ?bool = null,
    idle_breathing: ?bool = null,
    magic_enabled: ?bool = null,
    magic_profile: ?MagicProfile = null,
    lipsync_enabled: ?bool = null,
    lipsync_gain: ?f32 = null,
    lipsync_cap: ?f32 = null,
    beat_sync_enabled: ?bool = null,
};

const TomlWindowPatch = struct {
    width: ?u32 = null,
    height: ?u32 = null,
    pos_x: ?i32 = null,
    pos_y: ?i32 = null,
    always_on_top: ?bool = null,
    click_through: ?bool = null,
    alpha_threshold: ?f32 = null,
    opacity: ?f32 = null,
    borderless: ?bool = null,
    sdl_path: ?[]const u8 = null,
};

const TomlPerformancePatch = struct {
    active_fps: ?u16 = null,
    idle_fps: ?u16 = null,
    idle_timeout_sec: ?f32 = null,
    pause_when_occluded: ?bool = null,
    pause_on_fullscreen: ?bool = null,
};

const TomlAcpPatch = struct {
    enabled: ?bool = null,
    transport: ?AcpTransport = null,
    protocol: ?AcpProtocolPreference = null,
    command: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    url: ?[]const u8 = null,
    auth_token: ?[]const u8 = null,
    auto_approve_readonly: ?bool = null,
};

const TomlTtsSegmentationPatch = struct {
    enabled: ?bool = null,
    keywords: ?[]const []const u8 = null,
};

const TomlTtsPatch = struct {
    enabled: ?bool = null,
    protocol: ?TtsProtocol = null,
    url: ?[]const u8 = null,
    api_key: ?[]const u8 = null,
    model: ?[]const u8 = null,
    voice: ?[]const u8 = null,
    language: ?[]const u8 = null,
    instructions: ?[]const u8 = null,
    speed: ?f32 = null,
    volume: ?f32 = null,
    segmentation: ?TomlTtsSegmentationPatch = null,
};

const TomlWebPatch = struct {
    host: ?[]const u8 = null,
    port: ?u16 = null,
    fallback_ephemeral: ?bool = null,
    open_browser: ?bool = null,
    static_dir: ?[]const u8 = null,
};

const TomlConfigPatch = struct {
    includes: ?[]const []const u8 = null,
    model: ?TomlModelPatch = null,
    motion: ?TomlMotionPatch = null,
    window: ?TomlWindowPatch = null,
    performance: ?TomlPerformancePatch = null,
    acp: ?TomlAcpPatch = null,
    tts: ?TomlTtsPatch = null,
    web: ?TomlWebPatch = null,
};

pub const ConfigError = error{
    InvalidEnumValue,
    OutOfRange,
    NestedIncludesNotAllowed,
    SelfIncludeNotAllowed,
    InvalidRelativeTomlPath,
    IncludedFileNotFound,
    CannotDeletePrimaryConfig,
    ConfigFileStillIncluded,
};

fn setDiag(diag: ?*toml.Diagnostic, line: usize, message: []const u8) void {
    if (diag) |d| {
        d.* = .{ .line = line, .message = message };
    }
}

fn ensureFiniteF32(v: f32, diag: ?*toml.Diagnostic) error{OutOfRange}!f32 {
    if (!std.math.isFinite(v)) {
        setDiag(diag, 1, "expected finite floating-point number");
        return error.OutOfRange;
    }
    return v;
}

pub fn validateRelativeTomlPath(rel_path: []const u8) ConfigError!void {
    if (rel_path.len == 0 or rel_path.len > path_capacity) return error.InvalidRelativeTomlPath;
    if (!std.mem.endsWith(u8, rel_path, ".toml")) return error.InvalidRelativeTomlPath;
    if (rel_path[0] == '/' or rel_path[rel_path.len - 1] == '/') return error.InvalidRelativeTomlPath;

    var seg_count: usize = 0;
    var it = std.mem.splitScalar(u8, rel_path, '/');
    while (it.next()) |seg| {
        seg_count += 1;
        if (seg_count > 4) return error.InvalidRelativeTomlPath;
        if (seg.len == 0) return error.InvalidRelativeTomlPath;
        if (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return error.InvalidRelativeTomlPath;
        if (std.mem.eql(u8, seg, ".toml")) return error.InvalidRelativeTomlPath;
        for (seg) |c| {
            const ok = std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '.';
            if (!ok) return error.InvalidRelativeTomlPath;
        }
    }
}

pub const AppSettings = struct {
    model: ModelSettings = .{},
    motion: MotionSettings = .{},
    window: WindowSettings = .{},
    performance: PerformanceSettings = .{},
    acp: AcpSettings = .{},
    tts: TtsSettings = .{},
    web: WebSettings = .{},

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
        self.window.sdl_path_len = @min(self.window.sdl_path_len, path_capacity);

        self.performance.active_fps = @max(@as(u16, 15), @min(@as(u16, 240), self.performance.active_fps));
        self.performance.idle_fps = @max(@as(u16, 1), @min(self.performance.active_fps, self.performance.idle_fps));
        self.performance.idle_timeout_sec = avatar.clampRange(self.performance.idle_timeout_sec, 0.2, 60.0);

        self.acp.command_len = @min(self.acp.command_len, path_capacity);
        self.acp.cwd_len = @min(self.acp.cwd_len, path_capacity);
        self.acp.url_len = @min(self.acp.url_len, path_capacity);
        self.acp.auth_token_len = @min(self.acp.auth_token_len, path_capacity);

        self.tts.url_len = @min(self.tts.url_len, path_capacity);
        self.tts.api_key_len = @min(self.tts.api_key_len, path_capacity);
        self.tts.model_len = @min(self.tts.model_len, tts_field_capacity);
        self.tts.voice_len = @min(self.tts.voice_len, tts_field_capacity);
        self.tts.language_len = @min(self.tts.language_len, tts_lang_capacity);
        self.tts.instructions_len = @min(self.tts.instructions_len, path_capacity);
        self.tts.speed = avatar.clampRange(self.tts.speed, 0.25, 4.0);
        self.tts.volume = avatar.clampRange(self.tts.volume, 0.0, 2.0);
        self.tts.segmentation.keywords_count = @min(self.tts.segmentation.keywords_count, max_segmentation_keywords);
        for (0..self.tts.segmentation.keywords_count) |idx| {
            self.tts.segmentation.keywords_lens[idx] = @min(
                self.tts.segmentation.keywords_lens[idx],
                @as(u8, @intCast(segmentation_keyword_capacity)),
            );
        }

        self.web.host_len = @min(self.web.host_len, host_capacity);
        if (std.mem.trim(u8, self.web.host(), " \t\r\n").len == 0) {
            self.web.setHost("127.0.0.1");
        }
        self.web.static_dir_len = @min(self.web.static_dir_len, path_capacity);
    }

    pub fn toTomlAlloc(self: *const AppSettings, gpa: std.mem.Allocator) ![]u8 {
        return self.toTomlWithIncludesAlloc(gpa, &.{});
    }

    pub fn toTomlWithIncludesAlloc(
        self: *const AppSettings,
        gpa: std.mem.Allocator,
        includes: []const []const u8,
    ) ![]u8 {
        var copy = self.*;
        copy.sanitize();

        var out: std.Io.Writer.Allocating = .init(gpa);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeAll("# puppet configuration\n");
        if (includes.len > 0) {
            try toml.writeStringArrayField(w, "includes", includes);
        }
        try w.writeByte('\n');

        try toml.writeSection(w, "model");
        try toml.writeStringField(w, "kind", @tagName(copy.model.kind));
        try toml.writeStringField(w, "model_path", copy.model.modelPath());
        try toml.writeStringField(w, "cubism_lib_path", copy.model.cubismLibPath());
        try toml.writeFloatField(w, "scale", copy.model.scale);
        try toml.writeFloatField(w, "offset_x", copy.model.offset_x);
        try toml.writeFloatField(w, "offset_y", copy.model.offset_y);
        try toml.writeFloatField(w, "camera_distance", copy.model.camera_distance);
        try toml.writeFloatField(w, "camera_fov_deg", copy.model.camera_fov_deg);
        try w.writeByte('\n');

        try toml.writeSection(w, "motion");
        try toml.writeBoolField(w, "auto_blink", copy.motion.auto_blink);
        try toml.writeBoolField(w, "eye_saccades", copy.motion.eye_saccades);
        try toml.writeBoolField(w, "cursor_tracking", copy.motion.cursor_tracking);
        try toml.writeBoolField(w, "idle_breathing", copy.motion.idle_breathing);
        try toml.writeBoolField(w, "magic_enabled", copy.motion.magic_enabled);
        try toml.writeStringField(w, "magic_profile", @tagName(copy.motion.magic_profile));
        try toml.writeBoolField(w, "lipsync_enabled", copy.motion.lipsync_enabled);
        try toml.writeFloatField(w, "lipsync_gain", copy.motion.lipsync_gain);
        try toml.writeFloatField(w, "lipsync_cap", copy.motion.lipsync_cap);
        try toml.writeBoolField(w, "beat_sync_enabled", copy.motion.beat_sync_enabled);
        try w.writeByte('\n');

        try toml.writeSection(w, "window");
        try toml.writeIntField(w, "width", copy.window.width);
        try toml.writeIntField(w, "height", copy.window.height);
        try toml.writeIntField(w, "pos_x", copy.window.pos_x);
        try toml.writeIntField(w, "pos_y", copy.window.pos_y);
        try toml.writeBoolField(w, "always_on_top", copy.window.always_on_top);
        try toml.writeBoolField(w, "click_through", copy.window.click_through);
        try toml.writeFloatField(w, "alpha_threshold", copy.window.alpha_threshold);
        try toml.writeFloatField(w, "opacity", copy.window.opacity);
        try toml.writeBoolField(w, "borderless", copy.window.borderless);
        try toml.writeStringField(w, "sdl_path", copy.window.sdlPath());
        try w.writeByte('\n');

        try toml.writeSection(w, "performance");
        try toml.writeIntField(w, "active_fps", copy.performance.active_fps);
        try toml.writeIntField(w, "idle_fps", copy.performance.idle_fps);
        try toml.writeFloatField(w, "idle_timeout_sec", copy.performance.idle_timeout_sec);
        try toml.writeBoolField(w, "pause_when_occluded", copy.performance.pause_when_occluded);
        try toml.writeBoolField(w, "pause_on_fullscreen", copy.performance.pause_on_fullscreen);
        try w.writeByte('\n');

        try toml.writeSection(w, "acp");
        try toml.writeBoolField(w, "enabled", copy.acp.enabled);
        try toml.writeStringField(w, "transport", @tagName(copy.acp.transport));
        try toml.writeStringField(w, "protocol", @tagName(copy.acp.protocol));
        try toml.writeStringField(w, "command", copy.acp.command());
        try toml.writeStringField(w, "cwd", copy.acp.cwd());
        try toml.writeStringField(w, "url", copy.acp.url());
        try toml.writeStringField(w, "auth_token", copy.acp.authToken());
        try toml.writeBoolField(w, "auto_approve_readonly", copy.acp.auto_approve_readonly);
        try w.writeByte('\n');

        try toml.writeSection(w, "tts");
        try toml.writeBoolField(w, "enabled", copy.tts.enabled);
        try toml.writeStringField(w, "protocol", @tagName(copy.tts.protocol));
        try toml.writeStringField(w, "url", copy.tts.url());
        try toml.writeStringField(w, "api_key", copy.tts.apiKey());
        try toml.writeStringField(w, "model", copy.tts.model());
        try toml.writeStringField(w, "voice", copy.tts.voice());
        try toml.writeStringField(w, "language", copy.tts.language());
        try toml.writeStringField(w, "instructions", copy.tts.instructions());
        try toml.writeFloatField(w, "speed", copy.tts.speed);
        try toml.writeFloatField(w, "volume", copy.tts.volume);
        try w.writeByte('\n');

        try toml.writeSection(w, "tts.segmentation");
        try toml.writeBoolField(w, "enabled", copy.tts.segmentation.enabled);
        var toml_kw_slices: [max_segmentation_keywords][]const u8 = undefined;
        const toml_kw_count = copy.tts.segmentation.keywordCount();
        for (0..toml_kw_count) |idx| {
            toml_kw_slices[idx] = copy.tts.segmentation.keyword(idx);
        }
        try toml.writeStringArrayField(w, "keywords", toml_kw_slices[0..toml_kw_count]);
        try w.writeByte('\n');

        try toml.writeSection(w, "web");
        try toml.writeStringField(w, "host", copy.web.host());
        try toml.writeIntField(w, "port", copy.web.port);
        try toml.writeBoolField(w, "fallback_ephemeral", copy.web.fallback_ephemeral);
        try toml.writeBoolField(w, "open_browser", copy.web.open_browser);
        try toml.writeStringField(w, "static_dir", copy.web.staticDir());

        return out.toOwnedSlice();
    }

    pub fn applyTomlSliceWithIncludes(
        self: *AppSettings,
        gpa: std.mem.Allocator,
        bytes: []const u8,
        allow_includes: bool,
        out_includes: ?*std.ArrayList([]u8),
        diag: ?*toml.Diagnostic,
    ) !void {
        var parsed = try toml.parseStruct(TomlConfigPatch, gpa, bytes, true, diag);
        defer parsed.deinit();
        const patch = parsed.value;

        var next = self.*;
        if (patch.includes) |list| {
            if (!allow_includes) {
                setDiag(diag, 1, "includes is only permitted in primary config.toml");
                return error.NestedIncludesNotAllowed;
            }
            for (list) |rel| {
                validateRelativeTomlPath(rel) catch |err| {
                    setDiag(diag, 1, "invalid relative .toml include path");
                    return err;
                };
                if (std.mem.eql(u8, rel, primary_file_name)) {
                    setDiag(diag, 1, "config.toml cannot include itself");
                    return error.SelfIncludeNotAllowed;
                }
                if (out_includes) |dst| {
                    const copy = try gpa.dupe(u8, rel);
                    errdefer gpa.free(copy);
                    try dst.append(gpa, copy);
                }
            }
        }

        if (patch.model) |m| {
            if (m.kind) |v| next.model.kind = v;
            if (m.model_path) |p| next.model.setModelPath(p);
            if (m.cubism_lib_path) |p| next.model.setCubismLibPath(p);
            if (m.scale) |v| next.model.scale = try ensureFiniteF32(v, diag);
            if (m.offset_x) |v| next.model.offset_x = try ensureFiniteF32(v, diag);
            if (m.offset_y) |v| next.model.offset_y = try ensureFiniteF32(v, diag);
            if (m.camera_distance) |v| next.model.camera_distance = try ensureFiniteF32(v, diag);
            if (m.camera_fov_deg) |v| next.model.camera_fov_deg = try ensureFiniteF32(v, diag);
        }
        if (patch.motion) |m| {
            if (m.auto_blink) |v| next.motion.auto_blink = v;
            if (m.eye_saccades) |v| next.motion.eye_saccades = v;
            if (m.cursor_tracking) |v| next.motion.cursor_tracking = v;
            if (m.idle_breathing) |v| next.motion.idle_breathing = v;
            if (m.magic_enabled) |v| next.motion.magic_enabled = v;
            if (m.magic_profile) |v| next.motion.magic_profile = v;
            if (m.lipsync_enabled) |v| next.motion.lipsync_enabled = v;
            if (m.lipsync_gain) |v| next.motion.lipsync_gain = try ensureFiniteF32(v, diag);
            if (m.lipsync_cap) |v| next.motion.lipsync_cap = try ensureFiniteF32(v, diag);
            if (m.beat_sync_enabled) |v| next.motion.beat_sync_enabled = v;
        }
        if (patch.window) |w| {
            if (w.width) |v| next.window.width = v;
            if (w.height) |v| next.window.height = v;
            if (w.pos_x) |v| next.window.pos_x = v;
            if (w.pos_y) |v| next.window.pos_y = v;
            if (w.always_on_top) |v| next.window.always_on_top = v;
            if (w.click_through) |v| next.window.click_through = v;
            if (w.alpha_threshold) |v| next.window.alpha_threshold = try ensureFiniteF32(v, diag);
            if (w.opacity) |v| next.window.opacity = try ensureFiniteF32(v, diag);
            if (w.borderless) |v| next.window.borderless = v;
            if (w.sdl_path) |p| next.window.setSdlPath(p);
        }
        if (patch.performance) |p| {
            if (p.active_fps) |v| next.performance.active_fps = v;
            if (p.idle_fps) |v| next.performance.idle_fps = v;
            if (p.idle_timeout_sec) |v| next.performance.idle_timeout_sec = try ensureFiniteF32(v, diag);
            if (p.pause_when_occluded) |v| next.performance.pause_when_occluded = v;
            if (p.pause_on_fullscreen) |v| next.performance.pause_on_fullscreen = v;
        }
        if (patch.acp) |a| {
            if (a.enabled) |v| next.acp.enabled = v;
            if (a.transport) |v| next.acp.transport = v;
            if (a.protocol) |v| next.acp.protocol = v;
            if (a.command) |c| next.acp.setCommand(c);
            if (a.cwd) |c| next.acp.setCwd(c);
            if (a.url) |u| next.acp.setUrl(u);
            if (a.auth_token) |tok| next.acp.setAuthToken(tok);
            if (a.auto_approve_readonly) |v| next.acp.auto_approve_readonly = v;
        }
        if (patch.tts) |t| {
            if (t.enabled) |v| next.tts.enabled = v;
            if (t.protocol) |v| next.tts.protocol = v;
            if (t.url) |v| next.tts.setUrl(v);
            if (t.api_key) |v| next.tts.setApiKey(v);
            if (t.model) |v| next.tts.setModel(v);
            if (t.voice) |v| next.tts.setVoice(v);
            if (t.language) |v| next.tts.setLanguage(v);
            if (t.instructions) |v| next.tts.setInstructions(v);
            if (t.speed) |v| next.tts.speed = try ensureFiniteF32(v, diag);
            if (t.volume) |v| next.tts.volume = try ensureFiniteF32(v, diag);
            if (t.segmentation) |seg| {
                if (seg.enabled) |v| next.tts.segmentation.enabled = v;
                if (seg.keywords) |kws| next.tts.segmentation.setKeywords(kws);
            }
        }
        if (patch.web) |wb| {
            if (wb.host) |h| next.web.setHost(h);
            if (wb.port) |v| next.web.port = v;
            if (wb.fallback_ephemeral) |v| next.web.fallback_ephemeral = v;
            if (wb.open_browser) |v| next.web.open_browser = v;
            if (wb.static_dir) |d| next.web.setStaticDir(d);
        }

        next.sanitize();
        self.* = next;
    }

    pub fn applyTomlSlice(
        self: *AppSettings,
        gpa: std.mem.Allocator,
        bytes: []const u8,
        allow_includes: bool,
        diag: ?*toml.Diagnostic,
    ) !void {
        try self.applyTomlSliceWithIncludes(gpa, bytes, allow_includes, null, diag);
    }

    pub fn fromTomlSlice(
        gpa: std.mem.Allocator,
        bytes: []const u8,
        diag: ?*toml.Diagnostic,
    ) !AppSettings {
        var out: AppSettings = .default();
        try out.applyTomlSlice(gpa, bytes, true, diag);
        return out;
    }

    pub fn toJsonAlloc(self: *const AppSettings, gpa: std.mem.Allocator) ![]u8 {
        var copy = self.*;
        copy.sanitize();
        var json_kw_slices: [max_segmentation_keywords][]const u8 = undefined;
        const json_kw_count = copy.tts.segmentation.keywordCount();
        for (0..json_kw_count) |idx| {
            json_kw_slices[idx] = copy.tts.segmentation.keyword(idx);
        }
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
                .sdl_path = copy.window.sdlPath(),
            },
            .performance = .{
                .active_fps = copy.performance.active_fps,
                .idle_fps = copy.performance.idle_fps,
                .idle_timeout_sec = copy.performance.idle_timeout_sec,
                .pause_when_occluded = copy.performance.pause_when_occluded,
                .pause_on_fullscreen = copy.performance.pause_on_fullscreen,
            },
            .acp = .{
                .enabled = copy.acp.enabled,
                .transport = @tagName(copy.acp.transport),
                .protocol = @tagName(copy.acp.protocol),
                .command = copy.acp.command(),
                .cwd = copy.acp.cwd(),
                .url = copy.acp.url(),
                .auth_token = copy.acp.authToken(),
                .auto_approve_readonly = copy.acp.auto_approve_readonly,
            },
            .tts = .{
                .enabled = copy.tts.enabled,
                .protocol = @tagName(copy.tts.protocol),
                .url = copy.tts.url(),
                .api_key = copy.tts.apiKey(),
                .model = copy.tts.model(),
                .voice = copy.tts.voice(),
                .language = copy.tts.language(),
                .instructions = copy.tts.instructions(),
                .speed = copy.tts.speed,
                .volume = copy.tts.volume,
                .segmentation = .{
                    .enabled = copy.tts.segmentation.enabled,
                    .keywords = json_kw_slices[0..json_kw_count],
                },
            },
            .web = .{
                .host = copy.web.host(),
                .port = copy.web.port,
                .fallback_ephemeral = copy.web.fallback_ephemeral,
                .open_browser = copy.web.open_browser,
                .static_dir = copy.web.staticDir(),
            },
        };
        return std.json.Stringify.valueAlloc(gpa, payload, .{});
    }

    pub fn applyJsonPatch(self: *AppSettings, gpa: std.mem.Allocator, bytes: []const u8) !void {
        const parsed = try std.json.parseFromSlice(PatchAppSettings, gpa, bytes, .{
            .ignore_unknown_fields = true,
        });
        defer parsed.deinit();
        const patch = parsed.value;

        var next = self.*;
        if (patch.model) |m| {
            if (m.kind) |k| {
                next.model.kind = std.meta.stringToEnum(avatar.AvatarModelType, k) orelse return error.InvalidEnumValue;
            }
            if (m.model_path) |p| next.model.setModelPath(p);
            if (m.cubism_lib_path) |p| next.model.setCubismLibPath(p);
            if (m.scale) |v| next.model.scale = v;
            if (m.offset_x) |v| next.model.offset_x = v;
            if (m.offset_y) |v| next.model.offset_y = v;
            if (m.camera_distance) |v| next.model.camera_distance = v;
            if (m.camera_fov_deg) |v| next.model.camera_fov_deg = v;
        }
        if (patch.motion) |m| {
            if (m.auto_blink) |v| next.motion.auto_blink = v;
            if (m.eye_saccades) |v| next.motion.eye_saccades = v;
            if (m.cursor_tracking) |v| next.motion.cursor_tracking = v;
            if (m.idle_breathing) |v| next.motion.idle_breathing = v;
            if (m.magic_enabled) |v| next.motion.magic_enabled = v;
            if (m.magic_profile) |mp| {
                next.motion.magic_profile = std.meta.stringToEnum(MagicProfile, mp) orelse return error.InvalidEnumValue;
            }
            if (m.lipsync_enabled) |v| next.motion.lipsync_enabled = v;
            if (m.lipsync_gain) |v| next.motion.lipsync_gain = v;
            if (m.lipsync_cap) |v| next.motion.lipsync_cap = v;
            if (m.beat_sync_enabled) |v| next.motion.beat_sync_enabled = v;
        }
        if (patch.window) |w| {
            if (w.width) |v| next.window.width = v;
            if (w.height) |v| next.window.height = v;
            if (w.pos_x) |v| next.window.pos_x = v;
            if (w.pos_y) |v| next.window.pos_y = v;
            if (w.always_on_top) |v| next.window.always_on_top = v;
            if (w.click_through) |v| next.window.click_through = v;
            if (w.alpha_threshold) |v| next.window.alpha_threshold = v;
            if (w.opacity) |v| next.window.opacity = v;
            if (w.borderless) |v| next.window.borderless = v;
            if (w.sdl_path) |p| next.window.setSdlPath(p);
        }
        if (patch.performance) |p| {
            if (p.active_fps) |v| next.performance.active_fps = v;
            if (p.idle_fps) |v| next.performance.idle_fps = v;
            if (p.idle_timeout_sec) |v| next.performance.idle_timeout_sec = v;
            if (p.pause_when_occluded) |v| next.performance.pause_when_occluded = v;
            if (p.pause_on_fullscreen) |v| next.performance.pause_on_fullscreen = v;
        }
        if (patch.acp) |a| {
            if (a.enabled) |v| next.acp.enabled = v;
            if (a.transport) |tr| {
                next.acp.transport = std.meta.stringToEnum(AcpTransport, tr) orelse return error.InvalidEnumValue;
            }
            if (a.protocol) |pr| {
                next.acp.protocol = std.meta.stringToEnum(AcpProtocolPreference, pr) orelse return error.InvalidEnumValue;
            }
            if (a.command) |c| next.acp.setCommand(c);
            if (a.cwd) |c| next.acp.setCwd(c);
            if (a.url) |u| next.acp.setUrl(u);
            if (a.auth_token) |tok| next.acp.setAuthToken(tok);
            if (a.auto_approve_readonly) |v| next.acp.auto_approve_readonly = v;
        }
        if (patch.tts) |t| {
            if (t.enabled) |v| next.tts.enabled = v;
            if (t.protocol) |pr| {
                next.tts.protocol = std.meta.stringToEnum(TtsProtocol, pr) orelse return error.InvalidEnumValue;
            }
            if (t.url) |v| next.tts.setUrl(v);
            if (t.api_key) |v| next.tts.setApiKey(v);
            if (t.model) |v| next.tts.setModel(v);
            if (t.voice) |v| next.tts.setVoice(v);
            if (t.language) |v| next.tts.setLanguage(v);
            if (t.instructions) |v| next.tts.setInstructions(v);
            if (t.speed) |v| next.tts.speed = v;
            if (t.volume) |v| next.tts.volume = v;
            if (t.segmentation) |seg| {
                if (seg.enabled) |v| next.tts.segmentation.enabled = v;
                if (seg.keywords) |kws| next.tts.segmentation.setKeywords(kws);
            }
        }
        if (patch.web) |wb| {
            if (wb.host) |h| next.web.setHost(h);
            if (wb.port) |v| next.web.port = v;
            if (wb.fallback_ephemeral) |v| next.web.fallback_ephemeral = v;
            if (wb.open_browser) |v| next.web.open_browser = v;
            if (wb.static_dir) |d| next.web.setStaticDir(d);
        }

        next.sanitize();
        self.* = next;
    }

    pub fn fromJsonSlice(gpa: std.mem.Allocator, bytes: []const u8) !AppSettings {
        var out: AppSettings = .default();
        try out.applyJsonPatch(gpa, bytes);
        return out;
    }

    pub fn resolveConfigDirAlloc(gpa: std.mem.Allocator, environ_map: *const std.process.Environ.Map) ![]u8 {
        if (environ_map.get("XDG_CONFIG_HOME")) |xdg| {
            if (xdg.len > 0) {
                const trimmed = std.mem.trimEnd(u8, xdg, "/");
                if (trimmed.len > 0) {
                    return std.fmt.allocPrint(gpa, "{s}/puppet", .{trimmed});
                }
            }
        }
        if (environ_map.get("HOME")) |home| {
            if (home.len > 0) {
                const trimmed = std.mem.trimEnd(u8, home, "/");
                if (trimmed.len > 0) {
                    return std.fmt.allocPrint(gpa, "{s}/.config/puppet", .{trimmed});
                }
            }
        }
        return gpa.dupe(u8, ".config/puppet");
    }

    pub fn resolveConfigPathAlloc(gpa: std.mem.Allocator, environ_map: *const std.process.Environ.Map) ![]u8 {
        const dir = try resolveConfigDirAlloc(gpa, environ_map);
        defer gpa.free(dir);
        return std.fmt.allocPrint(gpa, "{s}/{s}", .{ dir, primary_file_name });
    }
};

pub const ConfigFileRole = enum {
    primary,
    include,
    dropin,
    inactive,
};

pub const ConfigFileInfo = struct {
    rel_path: []u8,
    size: u64,
    active: bool,
    role: ConfigFileRole,

    pub fn deinit(self: *ConfigFileInfo, gpa: std.mem.Allocator) void {
        gpa.free(self.rel_path);
    }
};

pub fn freeConfigFileList(gpa: std.mem.Allocator, items: []ConfigFileInfo) void {
    for (items) |*item| item.deinit(gpa);
    gpa.free(items);
}

pub const LoadedConfigSet = struct {
    settings: AppSettings,
    includes: [][]u8 = &.{},
    loaded_files: [][]u8 = &.{},

    pub fn deinit(self: *LoadedConfigSet, gpa: std.mem.Allocator) void {
        for (self.includes) |item| gpa.free(item);
        if (self.includes.len > 0) gpa.free(self.includes);
        for (self.loaded_files) |item| gpa.free(item);
        if (self.loaded_files.len > 0) gpa.free(self.loaded_files);
        self.* = .{ .settings = .default() };
    }
};

fn containsString(list: []const []const u8, needle: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

fn freeStringList(gpa: std.mem.Allocator, list: *std.ArrayList([]u8)) void {
    for (list.items) |s| gpa.free(s);
    list.deinit(gpa);
}

fn lessThanSlice(_: void, a: []u8, b: []u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn lessThanConfigFileInfo(_: void, a: ConfigFileInfo, b: ConfigFileInfo) bool {
    const a_primary = std.mem.eql(u8, a.rel_path, primary_file_name);
    const b_primary = std.mem.eql(u8, b.rel_path, primary_file_name);
    if (a_primary != b_primary) return a_primary;
    return std.mem.order(u8, a.rel_path, b.rel_path) == .lt;
}

pub fn purgeLegacyJsonConfigs(gpa: std.mem.Allocator, io: std.Io, config_dir: []const u8) void {
    const cwd = std.Io.Dir.cwd();
    const legacy_names = [_][]const u8{ "settings.json", "config.json" };
    for (legacy_names) |name| {
        if (std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, name })) |legacy_path| {
            defer gpa.free(legacy_path);
            cwd.deleteFile(io, legacy_path) catch {};
        } else |_| {}
    }
}

fn hashFileIntoWyhash(
    gpa: std.mem.Allocator,
    io: std.Io,
    hasher: *std.hash.Wyhash,
    config_dir: []const u8,
    rel_path: []const u8,
) void {
    hasher.update(rel_path);
    hasher.update("\x00");
    const full_path = std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, rel_path }) catch return;
    defer gpa.free(full_path);
    if (std.Io.Dir.cwd().readFileAlloc(io, full_path, gpa, .limited(256 * 1024))) |bytes| {
        defer gpa.free(bytes);
        hasher.update(bytes);
    } else |_| {
        hasher.update("<missing>");
    }
    hasher.update("\xff");
}

pub fn computeConfigDirFingerprint(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    loaded: *const LoadedConfigSet,
) u64 {
    var hasher = std.hash.Wyhash.init(0x5055_5050_4554_4346);
    hashFileIntoWyhash(gpa, io, &hasher, config_dir, primary_file_name);
    for (loaded.includes) |inc_rel| {
        hashFileIntoWyhash(gpa, io, &hasher, config_dir, inc_rel);
    }

    if (std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, dropin_dir_name })) |dropin_dir_path| {
        defer gpa.free(dropin_dir_path);
        if (std.Io.Dir.cwd().openDir(io, dropin_dir_path, .{ .iterate = true })) |opened_dir| {
            var dir = opened_dir;
            defer dir.close(io);

            var dropin_files: std.ArrayList([]u8) = .empty;
            defer freeStringList(gpa, &dropin_files);

            var it = dir.iterate();
            while (it.next(io) catch null) |entry| {
                if (entry.kind != .file) continue;
                if (!std.mem.endsWith(u8, entry.name, ".toml")) continue;
                const rel = std.fmt.allocPrint(gpa, "{s}/{s}", .{ dropin_dir_name, entry.name }) catch continue;
                if (validateRelativeTomlPath(rel)) |_| {
                    dropin_files.append(gpa, rel) catch gpa.free(rel);
                } else |_| {
                    gpa.free(rel);
                }
            }
            std.mem.sort([]u8, dropin_files.items, {}, lessThanSlice);
            for (dropin_files.items) |rel| {
                hashFileIntoWyhash(gpa, io, &hasher, config_dir, rel);
            }
        } else |_| {}
    } else |_| {}

    return hasher.final();
}

pub fn loadConfigSetFromDir(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    bootstrap_if_missing: bool,
    diag: ?*toml.Diagnostic,
) !LoadedConfigSet {
    if (diag) |d| d.* = .{};
    const cwd = std.Io.Dir.cwd();
    if (bootstrap_if_missing) {
        try cwd.createDirPath(io, config_dir);
    }
    purgeLegacyJsonConfigs(gpa, io, config_dir);

    var settings: AppSettings = .default();
    var includes: std.ArrayList([]u8) = .empty;
    errdefer freeStringList(gpa, &includes);
    var loaded_files: std.ArrayList([]u8) = .empty;
    errdefer freeStringList(gpa, &loaded_files);

    const primary_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, primary_file_name });
    defer gpa.free(primary_path);

    if (cwd.readFileAlloc(io, primary_path, gpa, .limited(1024 * 1024))) |raw_primary| {
        defer gpa.free(raw_primary);
        try settings.applyTomlSliceWithIncludes(gpa, raw_primary, true, &includes, diag);
        const copy_name = try gpa.dupe(u8, primary_file_name);
        errdefer gpa.free(copy_name);
        try loaded_files.append(gpa, copy_name);
    } else |err| switch (err) {
        error.FileNotFound => {
            if (bootstrap_if_missing) {
                const default_toml = try settings.toTomlWithIncludesAlloc(gpa, &.{});
                defer gpa.free(default_toml);
                try cwd.writeFile(io, .{ .sub_path = primary_path, .data = default_toml });
                const copy_name = try gpa.dupe(u8, primary_file_name);
                errdefer gpa.free(copy_name);
                try loaded_files.append(gpa, copy_name);
            }
        },
        else => return err,
    }

    for (includes.items) |inc_rel| {
        if (containsString(loaded_files.items, inc_rel)) continue;
        const inc_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, inc_rel });
        defer gpa.free(inc_path);

        const raw_inc = cwd.readFileAlloc(io, inc_path, gpa, .limited(1024 * 1024)) catch |err| switch (err) {
            error.FileNotFound => {
                setDiag(diag, 1, "included .toml file does not exist");
                return error.IncludedFileNotFound;
            },
            else => return err,
        };
        defer gpa.free(raw_inc);

        try settings.applyTomlSliceWithIncludes(gpa, raw_inc, false, null, diag);
        const copy_name = try gpa.dupe(u8, inc_rel);
        errdefer gpa.free(copy_name);
        try loaded_files.append(gpa, copy_name);
    }

    const dropin_dir_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, dropin_dir_name });
    defer gpa.free(dropin_dir_path);

    if (cwd.openDir(io, dropin_dir_path, .{ .iterate = true })) |opened_dir| {
        var dir = opened_dir;
        defer dir.close(io);

        var dropin_files: std.ArrayList([]u8) = .empty;
        defer freeStringList(gpa, &dropin_files);

        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.name, ".toml")) continue;
            const rel = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ dropin_dir_name, entry.name });
            if (validateRelativeTomlPath(rel)) |_| {
                try dropin_files.append(gpa, rel);
            } else |_| {
                gpa.free(rel);
            }
        }

        std.mem.sort([]u8, dropin_files.items, {}, lessThanSlice);

        for (dropin_files.items) |rel| {
            if (containsString(loaded_files.items, rel)) continue;
            const full_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, rel });
            defer gpa.free(full_path);

            const raw_dropin = try cwd.readFileAlloc(io, full_path, gpa, .limited(1024 * 1024));
            defer gpa.free(raw_dropin);

            try settings.applyTomlSliceWithIncludes(gpa, raw_dropin, false, null, diag);
            const copy_name = try gpa.dupe(u8, rel);
            errdefer gpa.free(copy_name);
            try loaded_files.append(gpa, copy_name);
        }
    } else |_| {}

    settings.sanitize();
    return .{
        .settings = settings,
        .includes = try includes.toOwnedSlice(gpa),
        .loaded_files = try loaded_files.toOwnedSlice(gpa),
    };
}

pub fn savePrimarySettingsToDir(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    settings: *const AppSettings,
    preserve_includes: bool,
    diag: ?*toml.Diagnostic,
) !LoadedConfigSet {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, config_dir);

    const primary_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, primary_file_name });
    defer gpa.free(primary_path);

    var preserved: std.ArrayList([]u8) = .empty;
    defer freeStringList(gpa, &preserved);

    if (preserve_includes) {
        if (cwd.readFileAlloc(io, primary_path, gpa, .limited(1024 * 1024))) |existing| {
            defer gpa.free(existing);
            var dummy: AppSettings = .default();
            dummy.applyTomlSliceWithIncludes(gpa, existing, true, &preserved, null) catch {};
        } else |_| {}
    }

    const encoded = try settings.toTomlWithIncludesAlloc(gpa, preserved.items);
    defer gpa.free(encoded);
    try cwd.writeFile(io, .{ .sub_path = primary_path, .data = encoded });
    return loadConfigSetFromDir(gpa, io, config_dir, false, diag);
}

pub fn listConfigFilesAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    loaded: *const LoadedConfigSet,
) ![]ConfigFileInfo {
    const cwd = std.Io.Dir.cwd();
    var root_dir = cwd.openDir(io, config_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return try gpa.alloc(ConfigFileInfo, 0),
        else => return err,
    };
    defer root_dir.close(io);

    var items: std.ArrayList(ConfigFileInfo) = .empty;
    errdefer {
        for (items.items) |*item| item.deinit(gpa);
        items.deinit(gpa);
    }

    var walker = try root_dir.walkSelectively(gpa);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        if (entry.kind == .directory) {
            if (std.mem.count(u8, entry.path, "/") < 2) {
                try walker.enter(io, entry);
            }
            continue;
        }
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.path, ".toml")) continue;
        validateRelativeTomlPath(entry.path) catch continue;

        const stat = root_dir.statFile(io, entry.path, .{}) catch continue;
        const active = containsString(loaded.loaded_files, entry.path);
        const role: ConfigFileRole = if (std.mem.eql(u8, entry.path, primary_file_name))
            .primary
        else if (containsString(loaded.includes, entry.path))
            .include
        else if (active and std.mem.startsWith(u8, entry.path, "conf.d/"))
            .dropin
        else
            .inactive;

        const rel_copy = try gpa.dupe(u8, entry.path);
        errdefer gpa.free(rel_copy);
        try items.append(gpa, .{
            .rel_path = rel_copy,
            .size = stat.size,
            .active = active,
            .role = role,
        });
    }

    std.mem.sort(ConfigFileInfo, items.items, {}, lessThanConfigFileInfo);
    return items.toOwnedSlice(gpa);
}

pub fn readConfigFileAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    rel_path: []const u8,
) ![]u8 {
    try validateRelativeTomlPath(rel_path);
    const full_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, rel_path });
    defer gpa.free(full_path);
    return std.Io.Dir.cwd().readFileAlloc(io, full_path, gpa, .limited(1024 * 1024));
}

pub fn writeConfigFileValidated(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    rel_path: []const u8,
    content: []const u8,
    diag: ?*toml.Diagnostic,
) !LoadedConfigSet {
    if (diag) |d| d.* = .{};
    try validateRelativeTomlPath(rel_path);
    const is_primary = std.mem.eql(u8, rel_path, primary_file_name);

    var candidate_includes: std.ArrayList([]u8) = .empty;
    defer freeStringList(gpa, &candidate_includes);

    var probe: AppSettings = .default();
    try probe.applyTomlSliceWithIncludes(
        gpa,
        content,
        is_primary,
        if (is_primary) &candidate_includes else null,
        diag,
    );

    const cwd = std.Io.Dir.cwd();
    for (candidate_includes.items) |inc_rel| {
        const inc_full = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, inc_rel });
        defer gpa.free(inc_full);
        cwd.access(io, inc_full, .{}) catch {
            setDiag(diag, 1, "included .toml file does not exist");
            return error.IncludedFileNotFound;
        };
    }

    const full_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, rel_path });
    defer gpa.free(full_path);

    if (std.fs.path.dirname(full_path)) |parent| {
        try cwd.createDirPath(io, parent);
    } else {
        try cwd.createDirPath(io, config_dir);
    }

    try cwd.writeFile(io, .{ .sub_path = full_path, .data = content });
    return loadConfigSetFromDir(gpa, io, config_dir, false, diag);
}

pub fn deleteConfigFile(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    rel_path: []const u8,
    diag: ?*toml.Diagnostic,
) !LoadedConfigSet {
    if (diag) |d| d.* = .{};
    try validateRelativeTomlPath(rel_path);
    if (std.mem.eql(u8, rel_path, primary_file_name)) {
        setDiag(diag, 1, "cannot delete primary config.toml");
        return error.CannotDeletePrimaryConfig;
    }

    const cwd = std.Io.Dir.cwd();
    const primary_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, primary_file_name });
    defer gpa.free(primary_path);

    if (cwd.readFileAlloc(io, primary_path, gpa, .limited(1024 * 1024))) |raw_primary| {
        defer gpa.free(raw_primary);
        var incs: std.ArrayList([]u8) = .empty;
        defer freeStringList(gpa, &incs);
        var dummy: AppSettings = .default();
        if (dummy.applyTomlSliceWithIncludes(gpa, raw_primary, true, &incs, null)) |_| {
            if (containsString(incs.items, rel_path)) {
                setDiag(diag, 1, "cannot delete a file still referenced by includes in config.toml");
                return error.ConfigFileStillIncluded;
            }
        } else |_| {}
    } else |_| {}

    const full_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ config_dir, rel_path });
    defer gpa.free(full_path);
    try cwd.deleteFile(io, full_path);
    return loadConfigSetFromDir(gpa, io, config_dir, false, diag);
}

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
            s.acp.url_len = path_capacity + 99;
            s.acp.auth_token_len = path_capacity + 42;
            s.web.setHost("");

            s.sanitize();
            const once = s;
            s.sanitize();

            try std.testing.expectEqual(once.model.scale, s.model.scale);
            try std.testing.expect(s.acp.url_len <= path_capacity);
            try std.testing.expect(s.acp.auth_token_len <= path_capacity);
            try std.testing.expect(s.model.scale >= 0.25 and s.model.scale <= 4.0);
            try std.testing.expect(s.window.width >= 160 and s.window.width <= 3840);
            try std.testing.expect(s.window.height >= 160 and s.window.height <= 2160);
            try std.testing.expect(s.performance.active_fps >= 15 and s.performance.active_fps <= 240);
            try std.testing.expect(s.performance.idle_fps >= 1 and s.performance.idle_fps <= s.performance.active_fps);
            try std.testing.expectEqualStrings("127.0.0.1", s.web.host());
        }
    }.property, .{});
}

test "settings toml and json serialization roundtrip cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var s: AppSettings = .default();
            s.model.kind = smith.value(avatar.AvatarModelType);
            s.motion.magic_profile = smith.value(MagicProfile);
            s.acp.enabled = smith.value(bool);
            s.acp.transport = smith.value(AcpTransport);
            s.acp.protocol = smith.value(AcpProtocolPreference);
            s.tts.enabled = smith.value(bool);
            s.tts.protocol = smith.value(TtsProtocol);
            s.tts.speed = 0.5 + @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 200))) / 100.0;
            s.tts.volume = @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 150))) / 100.0;
            s.tts.segmentation.enabled = smith.value(bool);
            if (smith.value(bool)) {
                s.tts.segmentation.setKeywords(&.{ "\\n", "。", "！", "---" });
            } else {
                s.tts.segmentation.setKeywords(&.{});
            }
            s.window.always_on_top = smith.value(bool);
            s.window.click_through = smith.value(bool);
            s.performance.active_fps = smith.valueRangeAtMost(u16, 20, 144);
            s.performance.idle_fps = smith.valueRangeAtMost(u16, 1, 20);
            s.web.port = smith.valueRangeAtMost(u16, 1024, 65000);
            s.web.open_browser = smith.value(bool);

            var path_buf: [32]u8 = undefined;
            var cmd_buf: [32]u8 = undefined;
            var acp_url_buf: [32]u8 = undefined;
            var acp_tok_buf: [24]u8 = undefined;
            var sdl_buf: [24]u8 = undefined;
            var tts_url_buf: [32]u8 = undefined;
            var tts_voice_buf: [20]u8 = undefined;
            s.model.setModelPath(safeWord(smith, &path_buf));
            s.acp.setCommand(safeWord(smith, &cmd_buf));
            s.acp.setUrl(safeWord(smith, &acp_url_buf));
            s.acp.setAuthToken(safeWord(smith, &acp_tok_buf));
            s.window.setSdlPath(safeWord(smith, &sdl_buf));
            s.tts.setUrl(safeWord(smith, &tts_url_buf));
            s.tts.setVoice(safeWord(smith, &tts_voice_buf));
            s.tts.setModel("tts-1");
            s.tts.setLanguage("en-US");
            s.sanitize();

            const toml_bytes = try s.toTomlAlloc(gpa);
            defer gpa.free(toml_bytes);
            var diag: toml.Diagnostic = .{};
            const toml_round = try AppSettings.fromTomlSlice(gpa, toml_bytes, &diag);

            try std.testing.expectEqual(s.model.kind, toml_round.model.kind);
            try std.testing.expectEqual(s.motion.magic_profile, toml_round.motion.magic_profile);
            try std.testing.expectEqual(s.acp.enabled, toml_round.acp.enabled);
            try std.testing.expectEqual(s.acp.transport, toml_round.acp.transport);
            try std.testing.expectEqual(s.acp.protocol, toml_round.acp.protocol);
            try std.testing.expectEqualStrings(s.acp.url(), toml_round.acp.url());
            try std.testing.expectEqualStrings(s.acp.authToken(), toml_round.acp.authToken());
            try std.testing.expectEqual(s.tts.enabled, toml_round.tts.enabled);
            try std.testing.expectEqual(s.tts.protocol, toml_round.tts.protocol);
            try std.testing.expectEqualStrings(s.tts.url(), toml_round.tts.url());
            try std.testing.expectEqualStrings(s.tts.voice(), toml_round.tts.voice());
            try std.testing.expectEqualStrings(s.tts.model(), toml_round.tts.model());
            try std.testing.expectEqualStrings(s.tts.language(), toml_round.tts.language());
            try std.testing.expect(@abs(s.tts.speed - toml_round.tts.speed) < 0.01);
            try std.testing.expect(@abs(s.tts.volume - toml_round.tts.volume) < 0.01);
            try std.testing.expectEqual(s.tts.segmentation.enabled, toml_round.tts.segmentation.enabled);
            try std.testing.expectEqual(s.tts.segmentation.keywordCount(), toml_round.tts.segmentation.keywordCount());
            for (0..s.tts.segmentation.keywordCount()) |idx| {
                try std.testing.expectEqualStrings(s.tts.segmentation.keyword(idx), toml_round.tts.segmentation.keyword(idx));
            }
            try std.testing.expectEqual(s.window.always_on_top, toml_round.window.always_on_top);
            try std.testing.expectEqual(s.window.click_through, toml_round.window.click_through);
            try std.testing.expectEqual(s.performance.active_fps, toml_round.performance.active_fps);
            try std.testing.expectEqual(s.performance.idle_fps, toml_round.performance.idle_fps);
            try std.testing.expectEqual(s.web.port, toml_round.web.port);
            try std.testing.expectEqual(s.web.open_browser, toml_round.web.open_browser);
            try std.testing.expectEqualStrings(s.model.modelPath(), toml_round.model.modelPath());
            try std.testing.expectEqualStrings(s.acp.command(), toml_round.acp.command());
            try std.testing.expectEqualStrings(s.window.sdlPath(), toml_round.window.sdlPath());

            const json = try s.toJsonAlloc(gpa);
            defer gpa.free(json);
            const json_round = try AppSettings.fromJsonSlice(gpa, json);
            try std.testing.expectEqual(s.model.kind, json_round.model.kind);
            try std.testing.expectEqual(s.web.port, json_round.web.port);
            try std.testing.expectEqual(s.tts.protocol, json_round.tts.protocol);
            try std.testing.expectEqualStrings(s.tts.voice(), json_round.tts.voice());
            try std.testing.expectEqual(s.tts.segmentation.enabled, json_round.tts.segmentation.enabled);
            try std.testing.expectEqual(s.tts.segmentation.keywordCount(), json_round.tts.segmentation.keywordCount());
            for (0..s.tts.segmentation.keywordCount()) |idx| {
                try std.testing.expectEqualStrings(s.tts.segmentation.keyword(idx), json_round.tts.segmentation.keyword(idx));
            }
            try std.testing.expectEqualStrings(s.acp.command(), json_round.acp.command());
            try std.testing.expectEqual(s.acp.transport, json_round.acp.transport);
            try std.testing.expectEqualStrings(s.acp.url(), json_round.acp.url());
            try std.testing.expectEqualStrings(s.acp.authToken(), json_round.acp.authToken());
        }
    }.property, .{});
}

test "resolveConfigDirAlloc and resolveConfigPathAlloc follow XDG_CONFIG_HOME then HOME then local fallback" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var map: std.process.Environ.Map = .init(gpa);
            defer map.deinit();

            const branch = smith.valueRangeAtMost(u8, 0, 2);
            if (branch == 0) {
                try map.put("XDG_CONFIG_HOME", "/tmp/xdg/");
                try map.put("HOME", "/tmp/home");
                const p = try AppSettings.resolveConfigPathAlloc(gpa, &map);
                defer gpa.free(p);
                try std.testing.expectEqualStrings("/tmp/xdg/puppet/config.toml", p);
            } else if (branch == 1) {
                try map.put("HOME", "/tmp/home");
                const p = try AppSettings.resolveConfigPathAlloc(gpa, &map);
                defer gpa.free(p);
                try std.testing.expectEqualStrings("/tmp/home/.config/puppet/config.toml", p);
            } else {
                const p = try AppSettings.resolveConfigPathAlloc(gpa, &map);
                defer gpa.free(p);
                try std.testing.expectEqualStrings(".config/puppet/config.toml", p);
            }
        }
    }.property, .{});
}

test "config file set bootstraps config.toml, merges includes and sorted conf.d drop-ins, and validates paths" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            try std.testing.expectError(error.InvalidRelativeTomlPath, validateRelativeTomlPath("../evil.toml"));
            try std.testing.expectError(error.InvalidRelativeTomlPath, validateRelativeTomlPath("/abs.toml"));
            try std.testing.expectError(error.InvalidRelativeTomlPath, validateRelativeTomlPath("notes.txt"));
            try validateRelativeTomlPath("config.toml");
            try validateRelativeTomlPath("conf.d/10-window.toml");

            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();
            const cfg_dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/puppet", .{tmp.sub_path});
            defer gpa.free(cfg_dir);

            try tmp.dir.createDirPath(io, "puppet");
            try tmp.dir.writeFile(io, .{ .sub_path = "puppet/settings.json", .data = "{}" });
            try tmp.dir.writeFile(io, .{ .sub_path = "puppet/config.json", .data = "{}" });

            var diag: toml.Diagnostic = .{};
            var boot = try loadConfigSetFromDir(gpa, io, cfg_dir, true, &diag);
            defer boot.deinit(gpa);
            try std.testing.expectEqual(@as(usize, 1), boot.loaded_files.len);
            try std.testing.expectEqualStrings("config.toml", boot.loaded_files[0]);
            try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "puppet/settings.json", .{}));
            try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "puppet/config.json", .{}));
            const fp0 = computeConfigDirFingerprint(gpa, io, cfg_dir, &boot);

            var after_extra = try writeConfigFileValidated(
                gpa,
                io,
                cfg_dir,
                "extra.toml",
                "[window]\nwidth = 640\nheight = 480\n",
                &diag,
            );
            defer after_extra.deinit(gpa);

            const target_port = smith.valueRangeAtMost(u16, 4200, 5200);
            const primary_doc = try std.fmt.allocPrint(
                gpa,
                "includes = [\"extra.toml\"]\n[window]\nwidth = 500\n[web]\nport = {d}\n",
                .{target_port},
            );
            defer gpa.free(primary_doc);

            var after_primary = try writeConfigFileValidated(gpa, io, cfg_dir, "config.toml", primary_doc, &diag);
            defer after_primary.deinit(gpa);
            try std.testing.expectEqual(@as(u32, 640), after_primary.settings.window.width);
            try std.testing.expectEqual(target_port, after_primary.settings.web.port);

            var after_dropin_a = try writeConfigFileValidated(
                gpa,
                io,
                cfg_dir,
                "conf.d/10-first.toml",
                "[window]\nwidth = 720\n[performance]\nactive_fps = 90\n",
                &diag,
            );
            defer after_dropin_a.deinit(gpa);

            var after_dropin_b = try writeConfigFileValidated(
                gpa,
                io,
                cfg_dir,
                "conf.d/20-second.toml",
                "[window]\nwidth = 800\n",
                &diag,
            );
            defer after_dropin_b.deinit(gpa);

            try std.testing.expectEqual(@as(u32, 800), after_dropin_b.settings.window.width);
            try std.testing.expectEqual(@as(u16, 90), after_dropin_b.settings.performance.active_fps);
            try std.testing.expectEqual(@as(usize, 4), after_dropin_b.loaded_files.len);

            const files = try listConfigFilesAlloc(gpa, io, cfg_dir, &after_dropin_b);
            defer freeConfigFileList(gpa, files);
            try std.testing.expectEqual(@as(usize, 4), files.len);
            try std.testing.expectEqual(ConfigFileRole.primary, files[0].role);

            try std.testing.expectError(
                error.CannotDeletePrimaryConfig,
                deleteConfigFile(gpa, io, cfg_dir, "config.toml", &diag),
            );
            try std.testing.expectError(
                error.ConfigFileStillIncluded,
                deleteConfigFile(gpa, io, cfg_dir, "extra.toml", &diag),
            );

            var after_del = try deleteConfigFile(gpa, io, cfg_dir, "conf.d/20-second.toml", &diag);
            defer after_del.deinit(gpa);
            try std.testing.expectEqual(@as(u32, 720), after_del.settings.window.width);
            const fp1 = computeConfigDirFingerprint(gpa, io, cfg_dir, &after_del);
            try std.testing.expect(fp0 != fp1);
        }
    }.property, .{ .trials = 8 });
}
