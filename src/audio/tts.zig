const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const acp = @import("../acp/mod.zig");
const player = @import("player.zig");
const pcm = @import("pcm.zig");

pub const TtsError = error{
    MissingUrl,
    MissingApiKey,
    MissingVoice,
    EmptyText,
    HttpStatusError,
    InvalidResponseJson,
    MissingAudioContent,
};

pub fn defaultUrl(protocol: core.settings.TtsProtocol) []const u8 {
    return switch (protocol) {
        .openai => "https://api.openai.com/v1",
        .elevenlabs => "https://api.elevenlabs.io",
        .azure => "https://eastus.tts.speech.microsoft.com/cognitiveservices/v1",
        .google => "https://texttospeech.googleapis.com/v1/text:synthesize",
        .voicevox => "http://127.0.0.1:50021",
        .fish_audio => "https://api.fish.audio/v1/tts",
        .cartesia => "https://api.cartesia.ai/tts/bytes",
    };
}

pub fn defaultModel(protocol: core.settings.TtsProtocol) []const u8 {
    return switch (protocol) {
        .openai => "tts-1",
        .elevenlabs => "eleven_multilingual_v2",
        .azure => "",
        .google => "",
        .voicevox => "",
        .fish_audio => "s1",
        .cartesia => "sonic-2",
    };
}

pub fn defaultVoice(protocol: core.settings.TtsProtocol) []const u8 {
    return switch (protocol) {
        .openai => "alloy",
        .elevenlabs => "21m00Tcm4TlvDq8ikWAM",
        .azure => "en-US-JennyNeural",
        .google => "en-US-Neural2-F",
        .voicevox => "1",
        .fish_audio => "",
        .cartesia => "",
    };
}

pub fn defaultLanguage(protocol: core.settings.TtsProtocol) []const u8 {
    return switch (protocol) {
        .azure, .google => "en-US",
        .cartesia => "en",
        else => "",
    };
}

fn nonEmptyOr(val: []const u8, fallback: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, val, " \t\r\n");
    return if (trimmed.len > 0) trimmed else fallback;
}

fn isBareOriginUrl(base: []const u8) bool {
    const scheme_idx = std.mem.indexOf(u8, base, "://") orelse return false;
    const after_scheme = base[scheme_idx + 3 ..];
    if (after_scheme.len == 0) return false;
    return std.mem.indexOfAny(u8, after_scheme, "/?#") == null;
}

pub fn resolveEndpointUrlAlloc(
    gpa: std.mem.Allocator,
    cfg: *const core.settings.TtsSettings,
) ![]u8 {
    const raw_base = nonEmptyOr(cfg.url(), defaultUrl(cfg.protocol));
    const base = std.mem.trimEnd(u8, raw_base, "/");
    if (base.len == 0) return error.MissingUrl;

    return switch (cfg.protocol) {
        .openai => if (std.mem.endsWith(u8, base, "/audio/speech"))
            gpa.dupe(u8, base)
        else if (isBareOriginUrl(base))
            std.fmt.allocPrint(gpa, "{s}/v1/audio/speech", .{base})
        else
            std.fmt.allocPrint(gpa, "{s}/audio/speech", .{base}),
        .elevenlabs => blk: {
            if (std.mem.indexOf(u8, base, "/text-to-speech/") != null) {
                break :blk gpa.dupe(u8, base);
            }
            const voice = nonEmptyOr(cfg.voice(), defaultVoice(.elevenlabs));
            if (voice.len == 0) return error.MissingVoice;
            const enc_voice = try urlEncodeAlloc(gpa, voice);
            defer gpa.free(enc_voice);
            if (std.mem.endsWith(u8, base, "/v1")) {
                break :blk std.fmt.allocPrint(gpa, "{s}/text-to-speech/{s}?output_format=pcm_24000", .{ base, enc_voice });
            }
            break :blk std.fmt.allocPrint(gpa, "{s}/v1/text-to-speech/{s}?output_format=pcm_24000", .{ base, enc_voice });
        },
        .azure => if (isBareOriginUrl(base))
            std.fmt.allocPrint(gpa, "{s}/cognitiveservices/v1", .{base})
        else
            gpa.dupe(u8, base),
        .google => if (isBareOriginUrl(base))
            std.fmt.allocPrint(gpa, "{s}/v1/text:synthesize", .{base})
        else
            gpa.dupe(u8, base),
        .fish_audio => if (isBareOriginUrl(base))
            std.fmt.allocPrint(gpa, "{s}/v1/tts", .{base})
        else
            gpa.dupe(u8, base),
        .cartesia => if (isBareOriginUrl(base))
            std.fmt.allocPrint(gpa, "{s}/tts/bytes", .{base})
        else
            gpa.dupe(u8, base),
        .voicevox => gpa.dupe(u8, base),
    };
}

pub fn urlEncodeAlloc(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    const hex = "0123456789ABCDEF";
    for (raw) |b| {
        const unreserved = std.ascii.isAlphanumeric(b) or b == '-' or b == '_' or b == '.' or b == '~';
        if (unreserved) {
            try w.writeByte(b);
        } else {
            try w.writeByte('%');
            try w.writeByte(hex[b >> 4]);
            try w.writeByte(hex[b & 0x0F]);
        }
    }
    return out.toOwnedSlice();
}

pub fn xmlEscapeAlloc(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    for (raw) |b| {
        switch (b) {
            '&' => try w.writeAll("&amp;"),
            '<' => try w.writeAll("&lt;"),
            '>' => try w.writeAll("&gt;"),
            '"' => try w.writeAll("&quot;"),
            '\'' => try w.writeAll("&apos;"),
            else => try w.writeByte(b),
        }
    }
    return out.toOwnedSlice();
}

pub fn buildOpenAiBodyAlloc(
    gpa: std.mem.Allocator,
    cfg: *const core.settings.TtsSettings,
    text: []const u8,
) ![]u8 {
    const model = nonEmptyOr(cfg.model(), defaultModel(.openai));
    const voice = nonEmptyOr(cfg.voice(), defaultVoice(.openai));
    const instr = std.mem.trim(u8, cfg.instructions(), " \t\r\n");

    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    var jw: std.json.Stringify = .{ .writer = &out.writer };
    try jw.beginObject();
    try jw.objectField("model");
    try jw.write(model);
    try jw.objectField("input");
    try jw.write(text);
    try jw.objectField("voice");
    try jw.write(voice);
    try jw.objectField("response_format");
    try jw.write("wav");
    try jw.objectField("speed");
    try jw.write(core.avatar.clampRange(cfg.speed, 0.25, 4.0));
    if (instr.len > 0) {
        try jw.objectField("instructions");
        try jw.write(instr);
    }
    try jw.endObject();
    return out.toOwnedSlice();
}

pub fn buildElevenLabsBodyAlloc(
    gpa: std.mem.Allocator,
    cfg: *const core.settings.TtsSettings,
    text: []const u8,
) ![]u8 {
    const model = nonEmptyOr(cfg.model(), defaultModel(.elevenlabs));
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    var jw: std.json.Stringify = .{ .writer = &out.writer };
    try jw.beginObject();
    try jw.objectField("text");
    try jw.write(text);
    try jw.objectField("model_id");
    try jw.write(model);
    try jw.endObject();
    return out.toOwnedSlice();
}

pub fn buildAzureSsmlAlloc(
    gpa: std.mem.Allocator,
    cfg: *const core.settings.TtsSettings,
    text: []const u8,
) ![]u8 {
    const lang = nonEmptyOr(cfg.language(), defaultLanguage(.azure));
    const voice = nonEmptyOr(cfg.voice(), defaultVoice(.azure));
    const escaped_text = try xmlEscapeAlloc(gpa, text);
    defer gpa.free(escaped_text);
    const escaped_lang = try xmlEscapeAlloc(gpa, lang);
    defer gpa.free(escaped_lang);
    const escaped_voice = try xmlEscapeAlloc(gpa, voice);
    defer gpa.free(escaped_voice);

    const speed = core.avatar.clampRange(cfg.speed, 0.25, 4.0);
    if (@abs(speed - 1.0) < 0.02) {
        return std.fmt.allocPrint(
            gpa,
            "<speak version='1.0' xml:lang='{s}'><voice name='{s}'>{s}</voice></speak>",
            .{ escaped_lang, escaped_voice, escaped_text },
        );
    }
    const pct: i32 = @intFromFloat(@round((speed - 1.0) * 100.0));
    if (pct >= 0) {
        return std.fmt.allocPrint(
            gpa,
            "<speak version='1.0' xml:lang='{s}'><voice name='{s}'><prosody rate='+{d}%'>{s}</prosody></voice></speak>",
            .{ escaped_lang, escaped_voice, pct, escaped_text },
        );
    }
    return std.fmt.allocPrint(
        gpa,
        "<speak version='1.0' xml:lang='{s}'><voice name='{s}'><prosody rate='{d}%'>{s}</prosody></voice></speak>",
        .{ escaped_lang, escaped_voice, pct, escaped_text },
    );
}

pub fn buildGoogleBodyAlloc(
    gpa: std.mem.Allocator,
    cfg: *const core.settings.TtsSettings,
    text: []const u8,
) ![]u8 {
    const lang = nonEmptyOr(cfg.language(), defaultLanguage(.google));
    const voice = std.mem.trim(u8, cfg.voice(), " \t\r\n");

    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    var jw: std.json.Stringify = .{ .writer = &out.writer };
    try jw.beginObject();
    try jw.objectField("input");
    try jw.beginObject();
    try jw.objectField("text");
    try jw.write(text);
    try jw.endObject();
    try jw.objectField("voice");
    try jw.beginObject();
    try jw.objectField("languageCode");
    try jw.write(lang);
    if (voice.len > 0) {
        try jw.objectField("name");
        try jw.write(voice);
    }
    try jw.endObject();
    try jw.objectField("audioConfig");
    try jw.beginObject();
    try jw.objectField("audioEncoding");
    try jw.write("LINEAR16");
    try jw.objectField("sampleRateHertz");
    try jw.write(@as(u32, 24000));
    try jw.objectField("speakingRate");
    try jw.write(core.avatar.clampRange(cfg.speed, 0.25, 4.0));
    try jw.endObject();
    try jw.endObject();
    return out.toOwnedSlice();
}

pub fn buildFishAudioBodyAlloc(
    gpa: std.mem.Allocator,
    cfg: *const core.settings.TtsSettings,
    text: []const u8,
) ![]u8 {
    const voice = std.mem.trim(u8, cfg.voice(), " \t\r\n");
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    var jw: std.json.Stringify = .{ .writer = &out.writer };
    try jw.beginObject();
    try jw.objectField("text");
    try jw.write(text);
    try jw.objectField("format");
    try jw.write("wav");
    if (voice.len > 0) {
        try jw.objectField("reference_id");
        try jw.write(voice);
    }
    try jw.endObject();
    return out.toOwnedSlice();
}

pub fn buildCartesiaBodyAlloc(
    gpa: std.mem.Allocator,
    cfg: *const core.settings.TtsSettings,
    text: []const u8,
) ![]u8 {
    const model = nonEmptyOr(cfg.model(), defaultModel(.cartesia));
    const voice = std.mem.trim(u8, cfg.voice(), " \t\r\n");
    const lang = nonEmptyOr(cfg.language(), defaultLanguage(.cartesia));
    if (voice.len == 0) return error.MissingVoice;

    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    var jw: std.json.Stringify = .{ .writer = &out.writer };
    try jw.beginObject();
    try jw.objectField("model_id");
    try jw.write(model);
    try jw.objectField("transcript");
    try jw.write(text);
    try jw.objectField("voice");
    try jw.beginObject();
    try jw.objectField("mode");
    try jw.write("id");
    try jw.objectField("id");
    try jw.write(voice);
    try jw.endObject();
    if (lang.len > 0) {
        try jw.objectField("language");
        try jw.write(lang);
    }
    try jw.objectField("output_format");
    try jw.beginObject();
    try jw.objectField("container");
    try jw.write("wav");
    try jw.objectField("encoding");
    try jw.write("pcm_s16le");
    try jw.objectField("sample_rate");
    try jw.write(@as(u32, 24000));
    try jw.endObject();
    try jw.endObject();
    return out.toOwnedSlice();
}

const HttpResponsePayload = struct {
    status: std.http.Status,
    content_type: []u8,
    body: []u8,

    fn deinit(self: *HttpResponsePayload, gpa: std.mem.Allocator) void {
        gpa.free(self.content_type);
        gpa.free(self.body);
    }
};

pub const default_max_response_bytes: usize = 64 * 1024 * 1024;

fn httpPostAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    url: []const u8,
    content_type: ?[]const u8,
    extra_headers: []const std.http.Header,
    body: []const u8,
) !HttpResponsePayload {
    return httpPostLimitedAlloc(gpa, io, url, content_type, extra_headers, body, default_max_response_bytes);
}

fn httpPostLimitedAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    url: []const u8,
    content_type: ?[]const u8,
    extra_headers: []const std.http.Header,
    body: []const u8,
    max_body: usize,
) !HttpResponsePayload {
    const uri = try std.Uri.parse(url);
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();

    var req = try client.request(.POST, uri, .{
        .keep_alive = false,
        .headers = .{
            .content_type = if (content_type) |ct| .{ .override = ct } else .default,
            .accept_encoding = .{ .override = "identity" },
        },
        .extra_headers = extra_headers,
    });
    defer req.deinit();

    req.transfer_encoding = .{ .content_length = body.len };
    var bw = try req.sendBodyUnflushed(&.{});
    if (body.len > 0) {
        try bw.writer.writeAll(body);
    }
    try bw.end();
    if (req.connection) |conn| try conn.flush();

    var response = try req.receiveHead(&.{});
    const status = response.head.status;
    // Copy content_type before response.reader() invalidates the head strings.
    const ct = try gpa.dupe(u8, response.head.content_type orelse "");
    errdefer gpa.free(ct);

    var transfer_buf: [8192]u8 = undefined;
    const body_reader = response.reader(&transfer_buf);
    const resp_body = try body_reader.allocRemaining(gpa, .limited(max_body));
    errdefer gpa.free(resp_body);

    return .{
        .status = status,
        .content_type = ct,
        .body = resp_body,
    };
}

/// Writes a short HTTP failure description into out, only the response body is inspected, never the request.
fn writeHttpErrorDetail(
    gpa: std.mem.Allocator,
    status: std.http.Status,
    body: []const u8,
    out: []u8,
) usize {
    if (out.len == 0) return 0;
    const prefix = std.fmt.bufPrint(out, "HTTP {d}", .{@backingInt(status)}) catch {
        out[0] = 0;
        return 0;
    };
    var len = prefix.len;
    if (body.len == 0 or body.len > 8192) return len;
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch return len;
    defer parsed.deinit();
    if (parsed.value != .object) return len;

    var msg: ?[]const u8 = null;
    if (parsed.value.object.get("error")) |e| {
        switch (e) {
            .string => |s| msg = s,
            .object => |eo| {
                if (eo.get("message")) |m| {
                    if (m == .string) msg = m.string;
                }
            },
            else => {},
        }
    }
    if (msg == null) {
        if (parsed.value.object.get("message")) |m| {
            if (m == .string) msg = m.string;
        } else if (parsed.value.object.get("detail")) |d| {
            if (d == .string) msg = d.string;
        }
    }
    const clean = if (msg) |m| std.mem.trim(u8, m, " \t\r\n") else "";
    if (clean.len > 0 and len + 2 <= out.len) {
        out[len] = ':';
        out[len + 1] = ' ';
        len += 2;
        const take = @min(clean.len, out.len - len);
        @memcpy(out[len .. len + take], clean[0..take]);
        len += take;
    }
    return len;
}

fn checkHttpStatus(gpa: std.mem.Allocator, resp: *const HttpResponsePayload, detail_buf: []u8) !void {
    if (resp.status == .ok) return;
    _ = writeHttpErrorDetail(gpa, resp.status, resp.body, detail_buf);
    return error.HttpStatusError;
}

fn patchVoicevoxSpeedAlloc(gpa: std.mem.Allocator, query_json: []const u8, speed: f32) ![]u8 {
    if (@abs(speed - 1.0) < 0.02) return gpa.dupe(u8, query_json);
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, query_json, .{}) catch {
        return gpa.dupe(u8, query_json);
    };
    defer parsed.deinit();
    if (parsed.value != .object) return gpa.dupe(u8, query_json);
    try parsed.value.object.put(parsed.arena.allocator(), "speedScale", .{ .float = @floatCast(speed) });
    return std.json.Stringify.valueAlloc(gpa, parsed.value, .{ .whitespace = .minified });
}

pub fn synthesizeAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    cfg: *const core.settings.TtsSettings,
    raw_text: []const u8,
) !pcm.DecodedAudio {
    var scratch: [160]u8 = @splat(0);
    return synthesizeAllocDetailed(gpa, io, cfg, raw_text, &scratch);
}

/// Like synthesizeAlloc, but writes a short failure diagnostic into detail_buf.
pub fn synthesizeAllocDetailed(
    gpa: std.mem.Allocator,
    io: std.Io,
    cfg: *const core.settings.TtsSettings,
    raw_text: []const u8,
    detail_buf: []u8,
) !pcm.DecodedAudio {
    if (detail_buf.len > 0) detail_buf[0] = 0;
    const res = synthesizeInner(gpa, io, cfg, raw_text, detail_buf);
    if (res) |audio| return audio else |err| {
        if (detail_buf.len > 0 and detail_buf[0] == 0) {
            const name = @errorName(err);
            const take = @min(name.len, detail_buf.len);
            @memcpy(detail_buf[0..take], name[0..take]);
        }
        return err;
    }
}

fn synthesizeInner(
    gpa: std.mem.Allocator,
    io: std.Io,
    cfg: *const core.settings.TtsSettings,
    raw_text: []const u8,
    detail_buf: []u8,
) !pcm.DecodedAudio {
    const text = std.mem.trim(u8, raw_text, " \t\r\n");
    if (text.len == 0) return error.EmptyText;

    const endpoint = try resolveEndpointUrlAlloc(gpa, cfg);
    defer gpa.free(endpoint);
    const api_key = std.mem.trim(u8, cfg.apiKey(), " \t\r\n");

    switch (cfg.protocol) {
        .openai => {
            const body = try buildOpenAiBodyAlloc(gpa, cfg, text);
            defer gpa.free(body);

            var auth_buf: ?[]u8 = null;
            defer if (auth_buf) |b| gpa.free(b);
            var headers_buf: [2]std.http.Header = undefined;
            var h_len: usize = 0;
            if (api_key.len > 0) {
                auth_buf = try std.fmt.allocPrint(gpa, "Bearer {s}", .{api_key});
                headers_buf[h_len] = .{ .name = "Authorization", .value = auth_buf.? };
                h_len += 1;
            }
            var resp = try httpPostAlloc(gpa, io, endpoint, "application/json", headers_buf[0..h_len], body);
            defer resp.deinit(gpa);
            try checkHttpStatus(gpa, &resp, detail_buf);
            const ct = if (resp.content_type.len > 0) resp.content_type else "audio/wav";
            return pcm.decodeAudioBytesAlloc(gpa, io, resp.body, ct);
        },
        .elevenlabs => {
            const body = try buildElevenLabsBodyAlloc(gpa, cfg, text);
            defer gpa.free(body);

            var headers_buf: [2]std.http.Header = undefined;
            var h_len: usize = 0;
            if (api_key.len > 0) {
                headers_buf[h_len] = .{ .name = "xi-api-key", .value = api_key };
                h_len += 1;
            }
            var resp = try httpPostAlloc(gpa, io, endpoint, "application/json", headers_buf[0..h_len], body);
            defer resp.deinit(gpa);
            try checkHttpStatus(gpa, &resp, detail_buf);
            if (resp.body.len >= 12 and std.mem.eql(u8, resp.body[0..4], "RIFF")) {
                return pcm.decodeWavMonoAlloc(gpa, resp.body);
            }
            if (std.mem.indexOf(u8, resp.content_type, "mpeg") != null or
                std.mem.indexOf(u8, resp.content_type, "mp3") != null or
                std.mem.indexOf(u8, resp.content_type, "ogg") != null)
            {
                return pcm.decodeAudioBytesAlloc(gpa, io, resp.body, resp.content_type);
            }
            return pcm.decodePcm16MonoAlloc(gpa, resp.body, 24000, 1, false);
        },
        .azure => {
            const ssml = try buildAzureSsmlAlloc(gpa, cfg, text);
            defer gpa.free(ssml);

            var headers_buf: [3]std.http.Header = undefined;
            var h_len: usize = 0;
            headers_buf[h_len] = .{ .name = "X-Microsoft-OutputFormat", .value = "riff-24khz-16bit-mono-pcm" };
            h_len += 1;
            headers_buf[h_len] = .{ .name = "User-Agent", .value = "puppet" };
            h_len += 1;
            if (api_key.len > 0) {
                headers_buf[h_len] = .{ .name = "Ocp-Apim-Subscription-Key", .value = api_key };
                h_len += 1;
            }
            var resp = try httpPostAlloc(gpa, io, endpoint, "application/ssml+xml", headers_buf[0..h_len], ssml);
            defer resp.deinit(gpa);
            try checkHttpStatus(gpa, &resp, detail_buf);
            return pcm.decodeAudioBytesAlloc(gpa, io, resp.body, "audio/wav");
        },
        .google => {
            const body = try buildGoogleBodyAlloc(gpa, cfg, text);
            defer gpa.free(body);

            var headers_buf: [1]std.http.Header = undefined;
            var h_len: usize = 0;
            if (api_key.len > 0) {
                headers_buf[h_len] = .{ .name = "X-Goog-Api-Key", .value = api_key };
                h_len += 1;
            }
            var resp = try httpPostAlloc(gpa, io, endpoint, "application/json", headers_buf[0..h_len], body);
            defer resp.deinit(gpa);
            try checkHttpStatus(gpa, &resp, detail_buf);

            var parsed = std.json.parseFromSlice(std.json.Value, gpa, resp.body, .{}) catch {
                return error.InvalidResponseJson;
            };
            defer parsed.deinit();
            if (parsed.value != .object) return error.InvalidResponseJson;
            const audio_val = parsed.value.object.get("audioContent") orelse return error.MissingAudioContent;
            if (audio_val != .string or audio_val.string.len == 0) return error.MissingAudioContent;
            return pcm.decodeBase64AudioAlloc(gpa, io, audio_val.string, "audio/pcm;rate=24000;channels=1");
        },
        .voicevox => {
            const speaker = nonEmptyOr(cfg.voice(), defaultVoice(.voicevox));
            const enc_text = try urlEncodeAlloc(gpa, text);
            defer gpa.free(enc_text);
            const enc_speaker = try urlEncodeAlloc(gpa, speaker);
            defer gpa.free(enc_speaker);

            const query_url = try std.fmt.allocPrint(
                gpa,
                "{s}/audio_query?text={s}&speaker={s}",
                .{ endpoint, enc_text, enc_speaker },
            );
            defer gpa.free(query_url);

            var auth_buf: ?[]u8 = null;
            defer if (auth_buf) |b| gpa.free(b);
            var headers_buf: [1]std.http.Header = undefined;
            var h_len: usize = 0;
            if (api_key.len > 0) {
                auth_buf = try std.fmt.allocPrint(gpa, "Bearer {s}", .{api_key});
                headers_buf[h_len] = .{ .name = "Authorization", .value = auth_buf.? };
                h_len += 1;
            }

            var q_resp = try httpPostAlloc(gpa, io, query_url, null, headers_buf[0..h_len], "");
            defer q_resp.deinit(gpa);
            try checkHttpStatus(gpa, &q_resp, detail_buf);

            const patched_query = try patchVoicevoxSpeedAlloc(gpa, q_resp.body, core.avatar.clampRange(cfg.speed, 0.25, 4.0));
            defer gpa.free(patched_query);

            const synth_url = try std.fmt.allocPrint(gpa, "{s}/synthesis?speaker={s}", .{ endpoint, enc_speaker });
            defer gpa.free(synth_url);

            var s_resp = try httpPostAlloc(gpa, io, synth_url, "application/json", headers_buf[0..h_len], patched_query);
            defer s_resp.deinit(gpa);
            try checkHttpStatus(gpa, &s_resp, detail_buf);
            return pcm.decodeAudioBytesAlloc(gpa, io, s_resp.body, "audio/wav");
        },
        .fish_audio => {
            const body = try buildFishAudioBodyAlloc(gpa, cfg, text);
            defer gpa.free(body);

            const model = nonEmptyOr(cfg.model(), defaultModel(.fish_audio));
            var auth_buf: ?[]u8 = null;
            defer if (auth_buf) |b| gpa.free(b);
            var headers_buf: [2]std.http.Header = undefined;
            var h_len: usize = 0;
            if (api_key.len > 0) {
                auth_buf = try std.fmt.allocPrint(gpa, "Bearer {s}", .{api_key});
                headers_buf[h_len] = .{ .name = "Authorization", .value = auth_buf.? };
                h_len += 1;
            }
            if (model.len > 0) {
                headers_buf[h_len] = .{ .name = "model", .value = model };
                h_len += 1;
            }
            var resp = try httpPostAlloc(gpa, io, endpoint, "application/json", headers_buf[0..h_len], body);
            defer resp.deinit(gpa);
            try checkHttpStatus(gpa, &resp, detail_buf);
            const ct = if (resp.content_type.len > 0) resp.content_type else "audio/wav";
            return pcm.decodeAudioBytesAlloc(gpa, io, resp.body, ct);
        },
        .cartesia => {
            const body = try buildCartesiaBodyAlloc(gpa, cfg, text);
            defer gpa.free(body);

            var headers_buf: [2]std.http.Header = undefined;
            var h_len: usize = 0;
            headers_buf[h_len] = .{ .name = "Cartesia-Version", .value = "2024-06-10" };
            h_len += 1;
            if (api_key.len > 0) {
                headers_buf[h_len] = .{ .name = "X-API-Key", .value = api_key };
                h_len += 1;
            }
            var resp = try httpPostAlloc(gpa, io, endpoint, "application/json", headers_buf[0..h_len], body);
            defer resp.deinit(gpa);
            try checkHttpStatus(gpa, &resp, detail_buf);
            return pcm.decodeAudioBytesAlloc(gpa, io, resp.body, "audio/wav");
        },
    }
}

pub const SpeechChunker = struct {
    buf: std.ArrayList(u8) = .empty,
    in_code_fence: bool = false,
    backtick_run: u8 = 0,
    pending_dot_split: bool = false,
    max_chunk_bytes: usize = 240,
    segmentation_enabled: bool = true,
    keywords_buf: [core.settings.max_segmentation_keywords][core.settings.segmentation_keyword_capacity]u8 = core.settings.defaultSegmentationKeywordsBuf(),
    keywords_lens: [core.settings.max_segmentation_keywords]u8 = core.settings.defaultSegmentationKeywordsLens(),
    keywords_count: usize = core.settings.default_segmentation_keywords.len,

    pub fn applyTtsSettings(self: *SpeechChunker, cfg: *const core.settings.TtsSettings) void {
        self.segmentation_enabled = cfg.segmentation.enabled;
        self.keywords_buf = cfg.segmentation.keywords_buf;
        self.keywords_lens = cfg.segmentation.keywords_lens;
        self.keywords_count = cfg.segmentation.keywordCount();
        if (!self.segmentation_enabled) self.pending_dot_split = false;
    }

    pub fn setKeywords(self: *SpeechChunker, items: []const []const u8) void {
        var tmp: core.settings.TtsSegmentationSettings = .{};
        tmp.setKeywords(items);
        self.keywords_buf = tmp.keywords_buf;
        self.keywords_lens = tmp.keywords_lens;
        self.keywords_count = tmp.keywordCount();
        self.pending_dot_split = false;
    }

    fn keywordCount(self: *const SpeechChunker) usize {
        return @min(self.keywords_count, core.settings.max_segmentation_keywords);
    }

    fn keywordAt(self: *const SpeechChunker, idx: usize) []const u8 {
        const len = @min(@as(usize, self.keywords_lens[idx]), core.settings.segmentation_keyword_capacity);
        return self.keywords_buf[idx][0..len];
    }

    pub fn deinit(self: *SpeechChunker, gpa: std.mem.Allocator) void {
        self.buf.deinit(gpa);
    }

    pub fn clear(self: *SpeechChunker) void {
        self.buf.clearRetainingCapacity();
        self.in_code_fence = false;
        self.backtick_run = 0;
        self.pending_dot_split = false;
    }

    pub fn pushDelta(
        self: *SpeechChunker,
        gpa: std.mem.Allocator,
        delta: []const u8,
        out_sentences: *std.ArrayList([]u8),
    ) !void {
        for (delta) |b| {
            if (b == '`') {
                self.backtick_run +|= 1;
                if (self.backtick_run == 3) {
                    self.in_code_fence = !self.in_code_fence;
                    self.backtick_run = 0;
                }
                continue;
            }
            self.backtick_run = 0;
            if (self.in_code_fence) continue;

            if (b == '*' or b == '_' or b == '#') continue;
            if (b == '\r') continue;

            if (self.pending_dot_split) {
                if (std.ascii.isAlphanumeric(b) or b == '.') {
                    self.pending_dot_split = false;
                } else if (b == '"' or b == '\'' or b == ')' or b == ']') {
                    try self.buf.append(gpa, b);
                    continue;
                } else {
                    self.pending_dot_split = false;
                    try self.emitBuffered(gpa, out_sentences);
                }
            }

            try self.buf.append(gpa, b);
            switch (self.classifySplit()) {
                .none => {},
                .defer_dot => self.pending_dot_split = true,
                .split_now => try self.emitBuffered(gpa, out_sentences),
            }
        }
    }

    pub fn flush(
        self: *SpeechChunker,
        gpa: std.mem.Allocator,
        out_sentences: *std.ArrayList([]u8),
    ) !void {
        try self.emitBuffered(gpa, out_sentences);
        self.in_code_fence = false;
        self.backtick_run = 0;
        self.pending_dot_split = false;
    }

    const SplitDecision = enum {
        none,
        defer_dot,
        split_now,
    };

    fn classifySplit(self: *const SpeechChunker) SplitDecision {
        if (!self.segmentation_enabled) return .none;
        const items = self.buf.items;
        if (items.len == 0) return .none;
        if (!endsWithCompleteUtf8(items)) return .none;

        var matched_dot = false;
        const kw_count = self.keywordCount();
        for (0..kw_count) |idx| {
            const kw = self.keywordAt(idx);
            if (kw.len == 0) continue;
            if (std.mem.endsWith(u8, items, kw)) {
                if (std.mem.eql(u8, kw, ".")) {
                    matched_dot = true;
                } else {
                    return .split_now;
                }
            }
        }

        if (matched_dot) {
            if (items.len >= self.max_chunk_bytes + 48) return .split_now;
            return .defer_dot;
        }

        if (items.len >= self.max_chunk_bytes) {
            if (items[items.len - 1] == ' ' or items.len >= self.max_chunk_bytes + 48) {
                return .split_now;
            }
        }
        return .none;
    }

    fn emitBuffered(
        self: *SpeechChunker,
        gpa: std.mem.Allocator,
        out_sentences: *std.ArrayList([]u8),
    ) !void {
        self.pending_dot_split = false;
        const trimmed = std.mem.trim(u8, self.buf.items, " \t\r\n");
        if (hasSpeakableContent(trimmed)) {
            const copy = try gpa.dupe(u8, trimmed);
            errdefer gpa.free(copy);
            try out_sentences.append(gpa, copy);
        }
        self.buf.clearRetainingCapacity();
    }
};

fn endsWithCompleteUtf8(s: []const u8) bool {
    if (s.len == 0) return true;
    const last = s[s.len - 1];
    if (last < 0x80) return true;

    // Walk back at most 3 continuation bytes (10xxxxxx) to find the leading byte.
    var i: usize = s.len;
    var walked: usize = 0;
    while (i > 0 and walked < 4) {
        i -= 1;
        walked += 1;
        const b = s[i];
        if ((b & 0xC0) != 0x80) {
            const expected = std.unicode.utf8ByteSequenceLength(b) catch return true;
            return (s.len - i) >= expected;
        }
    }
    return true;
}

fn isUnspeakableUnicodePunct(cp: u21) bool {
    // Whitespace, control, general punctuation, CJK symbols/punctuation, fullwidth punctuation.
    if (cp <= 0x20 or cp == 0x7F or cp == 0xA0) return true;
    if (cp >= 0x2000 and cp <= 0x206F) return true;
    if (cp >= 0x3000 and cp <= 0x303F) return true;
    if (cp >= 0xFE30 and cp <= 0xFE6F) return true;
    if (cp >= 0xFF01 and cp <= 0xFF0F) return true;
    if (cp >= 0xFF1A and cp <= 0xFF20) return true;
    if (cp >= 0xFF3B and cp <= 0xFF40) return true;
    if (cp >= 0xFF5B and cp <= 0xFF65) return true;
    return false;
}

fn hasSpeakableContent(s: []const u8) bool {
    var i: usize = 0;
    while (i < s.len) {
        const b = s[i];
        if (b < 0x80) {
            if (std.ascii.isAlphanumeric(b)) return true;
            i += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b) catch {
            i += 1;
            continue;
        };
        if (i + seq_len > s.len) break;
        const cp = std.unicode.utf8Decode(s[i .. i + seq_len]) catch {
            i += 1;
            continue;
        };
        if (!isUnspeakableUnicodePunct(cp)) return true;
        i += seq_len;
    }
    return false;
}

const SpeechJob = union(enum) {
    tts_text: struct {
        generation: u64,
        settings: core.settings.TtsSettings,
        text: []u8,
    },
    direct_audio: struct {
        generation: u64,
        mime_type: []u8,
        data_base64: []u8,
    },

    fn deinit(self: *SpeechJob, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .tts_text => |*j| gpa.free(j.text),
            .direct_audio => |*j| {
                gpa.free(j.mime_type);
                gpa.free(j.data_base64);
            },
        }
    }

    fn generation(self: SpeechJob) u64 {
        return switch (self) {
            .tts_text => |j| j.generation,
            .direct_audio => |j| j.generation,
        };
    }
};

pub const SpeechWorkerStatus = struct {
    pending_jobs: usize = 0,
    completed_clips: u64 = 0,
    failed_jobs: u64 = 0,
    last_error: []const u8 = "",
};

pub const SpeechWorker = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    jobs: std.ArrayList(SpeechJob) = .empty,
    ready_clips: std.ArrayList(pcm.DecodedAudio) = .empty,
    generation: u64 = 1,
    stop_requested: bool = false,
    completed_clips: u64 = 0,
    failed_jobs: u64 = 0,
    last_error_buf: [96]u8 = @splat(0),
    last_error_len: usize = 0,
    thread: ?std.Thread = null,
    max_queued_jobs: usize = 64,
    max_ready_clips: usize = 32,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) !*SpeechWorker {
        const self = try gpa.create(SpeechWorker);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .io = io,
        };
        self.thread = try std.Thread.spawn(.{}, workerLoop, .{self});
        return self;
    }

    pub fn deinit(self: *SpeechWorker) void {
        self.mutex.lockUncancelable(self.io);
        self.stop_requested = true;
        self.generation +%= 1;
        self.mutex.unlock(self.io);

        if (self.thread) |th| {
            th.join();
            self.thread = null;
        }

        for (self.jobs.items) |*job| job.deinit(self.gpa);
        self.jobs.deinit(self.gpa);
        for (self.ready_clips.items) |*clip| clip.deinit(self.gpa);
        self.ready_clips.deinit(self.gpa);
        self.gpa.destroy(self);
    }

    pub fn enqueueTts(
        self: *SpeechWorker,
        cfg: core.settings.TtsSettings,
        text: []const u8,
    ) !void {
        const trimmed = std.mem.trim(u8, text, " \t\r\n");
        if (trimmed.len == 0) return;
        const copy = try self.gpa.dupe(u8, trimmed);
        errdefer self.gpa.free(copy);

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.jobs.items.len >= self.max_queued_jobs) {
            var dropped = self.jobs.orderedRemove(0);
            dropped.deinit(self.gpa);
        }
        try self.jobs.append(self.gpa, .{ .tts_text = .{
            .generation = self.generation,
            .settings = cfg,
            .text = copy,
        } });
    }

    pub fn enqueueDirectAudioBase64(
        self: *SpeechWorker,
        mime_type: []const u8,
        data_base64: []const u8,
    ) !void {
        if (data_base64.len == 0) return;
        const mime_copy = try self.gpa.dupe(u8, mime_type);
        errdefer self.gpa.free(mime_copy);
        const data_copy = try self.gpa.dupe(u8, data_base64);
        errdefer self.gpa.free(data_copy);

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.jobs.items.len >= self.max_queued_jobs) {
            var dropped = self.jobs.orderedRemove(0);
            dropped.deinit(self.gpa);
        }
        try self.jobs.append(self.gpa, .{ .direct_audio = .{
            .generation = self.generation,
            .mime_type = mime_copy,
            .data_base64 = data_copy,
        } });
    }

    pub fn cancelAll(self: *SpeechWorker) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.generation +%= 1;
        for (self.jobs.items) |*job| job.deinit(self.gpa);
        self.jobs.clearRetainingCapacity();
        for (self.ready_clips.items) |*clip| clip.deinit(self.gpa);
        self.ready_clips.clearRetainingCapacity();
    }

    pub fn drainReadyClips(
        self: *SpeechWorker,
        out: *std.ArrayList(pcm.DecodedAudio),
    ) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.ready_clips.items.len == 0) return;
        try out.appendSlice(self.gpa, self.ready_clips.items);
        self.ready_clips.clearRetainingCapacity();
    }

    pub fn snapshotStatus(self: *SpeechWorker, err_buf: *[96]u8) SpeechWorkerStatus {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const len = @min(self.last_error_len, err_buf.len);
        if (len > 0) @memcpy(err_buf[0..len], self.last_error_buf[0..len]);
        return .{
            .pending_jobs = self.jobs.items.len,
            .completed_clips = self.completed_clips,
            .failed_jobs = self.failed_jobs,
            .last_error = err_buf[0..len],
        };
    }

    fn setLastErrorUnlocked(self: *SpeechWorker, msg: []const u8) void {
        const len = @min(msg.len, self.last_error_buf.len);
        if (len > 0) @memcpy(self.last_error_buf[0..len], msg[0..len]);
        self.last_error_len = len;
    }

    fn workerLoop(self: *SpeechWorker) void {
        while (true) {
            const next_job: ?SpeechJob = blk: {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                if (self.stop_requested) return;
                if (self.jobs.items.len == 0) break :blk null;
                break :blk self.jobs.orderedRemove(0);
            };

            if (next_job == null) {
                std.Io.sleep(self.io, .fromMilliseconds(8), .awake) catch return;
                continue;
            }

            var job = next_job.?;
            defer job.deinit(self.gpa);
            const job_gen = job.generation();

            var detail: [160]u8 = @splat(0);
            const decoded_res = switch (job) {
                .tts_text => |j| synthesizeAllocDetailed(self.gpa, self.io, &j.settings, j.text, &detail),
                .direct_audio => |j| blk: {
                    const r = pcm.decodeBase64AudioAlloc(self.gpa, self.io, j.data_base64, j.mime_type);
                    if (r) |audio| break :blk audio else |err| {
                        const name = @errorName(err);
                        const take = @min(name.len, detail.len);
                        @memcpy(detail[0..take], name[0..take]);
                        break :blk err;
                    }
                },
            };

            if (decoded_res) |clip_val| {
                var clip = clip_val;
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                if (self.stop_requested or self.generation != job_gen) {
                    clip.deinit(self.gpa);
                    continue;
                }
                if (self.ready_clips.items.len >= self.max_ready_clips) {
                    var dropped = self.ready_clips.orderedRemove(0);
                    dropped.deinit(self.gpa);
                }
                self.ready_clips.append(self.gpa, clip) catch {
                    clip.deinit(self.gpa);
                    continue;
                };
                self.completed_clips +|= 1;
                self.last_error_len = 0;
            } else |_| {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                if (!self.stop_requested and self.generation == job_gen) {
                    self.failed_jobs +|= 1;
                    self.setLastErrorUnlocked(std.mem.sliceTo(&detail, 0));
                }
            }
        }
    }
};

const MockTtsServer = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    listener: std.Io.net.Server,
    port: u16,
    wav_bytes: []u8,
    pcm_bytes: []u8,
    b64_wav: []u8,
    stop_flag: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    fn start(gpa: std.mem.Allocator, io: std.Io) !*MockTtsServer {
        const samples = [_]f32{ 0.0, 0.35, -0.35, 0.25, -0.25, 0.15, -0.15, 0.0 };
        const wav = try pcm.encodeWavFloat32Alloc(gpa, &samples, 24000, 1);
        errdefer gpa.free(wav);
        const raw_pcm = try pcm.float32ToPcm16Alloc(gpa, &samples);
        errdefer gpa.free(raw_pcm);
        const b64 = try gpa.alloc(u8, std.base64.standard.Encoder.calcSize(wav.len));
        errdefer gpa.free(b64);
        _ = std.base64.standard.Encoder.encode(b64, wav);

        const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
        var listener = try addr.listen(io, .{ .reuse_address = true });
        errdefer listener.deinit(io);
        const port = listener.socket.address.getPort();

        const srv = try gpa.create(MockTtsServer);
        errdefer gpa.destroy(srv);
        srv.* = .{
            .gpa = gpa,
            .io = io,
            .listener = listener,
            .port = port,
            .wav_bytes = wav,
            .pcm_bytes = raw_pcm,
            .b64_wav = b64,
        };
        srv.thread = try std.Thread.spawn(.{}, serveLoop, .{srv});
        return srv;
    }

    fn deinit(self: *MockTtsServer) void {
        self.stop_flag.store(true, .seq_cst);
        if (std.Io.net.IpAddress.parse("127.0.0.1", self.port)) |addr| {
            if (addr.connect(self.io, .{ .mode = .stream })) |s| s.close(self.io) else |_| {}
        } else |_| {}
        if (self.thread) |th| th.join();
        self.listener.deinit(self.io);
        self.gpa.free(self.wav_bytes);
        self.gpa.free(self.pcm_bytes);
        self.gpa.free(self.b64_wav);
        self.gpa.destroy(self);
    }

    fn serveLoop(self: *MockTtsServer) void {
        while (!self.stop_flag.load(.seq_cst)) {
            var stream = self.listener.accept(self.io) catch break;
            defer stream.close(self.io);
            if (self.stop_flag.load(.seq_cst)) break;

            var rbuf: [4096]u8 = undefined;
            var wbuf: [4096]u8 = undefined;
            var nr = stream.reader(self.io, &rbuf);
            var nw = stream.writer(self.io, &wbuf);
            var hs = std.http.Server.init(&nr.interface, &nw.interface);
            var req = hs.receiveHead() catch continue;
            var target_buf: [512]u8 = undefined;
            const tlen = @min(req.head.target.len, target_buf.len);
            @memcpy(target_buf[0..tlen], req.head.target[0..tlen]);
            const target = target_buf[0..tlen];

            var body_buf: [2048]u8 = undefined;
            if (req.readerExpectContinue(&body_buf)) |br| {
                const body = br.allocRemaining(self.gpa, .limited(65536)) catch continue;
                self.gpa.free(body);
            } else |_| continue;

            if (std.mem.indexOf(u8, target, "/fail") != null) {
                req.respond("{\"error\":{\"message\":\"voice not found\"}}", .{
                    .status = .internal_server_error,
                    .keep_alive = false,
                    .extra_headers = &.{.{ .name = "Content-Type", .value = "application/json" }},
                }) catch {};
            } else if (std.mem.indexOf(u8, target, "/huge") != null) {
                const big = self.gpa.alloc(u8, 256 * 1024) catch continue;
                defer self.gpa.free(big);
                @memset(big, 0);
                req.respond(big, .{
                    .status = .ok,
                    .keep_alive = false,
                    .extra_headers = &.{.{ .name = "Content-Type", .value = "audio/wav" }},
                }) catch {};
            } else if (std.mem.startsWith(u8, target, "/audio_query")) {
                req.respond("{\"speedScale\":1.0}", .{
                    .status = .ok,
                    .keep_alive = false,
                    .extra_headers = &.{.{ .name = "Content-Type", .value = "application/json" }},
                }) catch {};
            } else if (std.mem.indexOf(u8, target, "text:synthesize") != null) {
                const json_reply = std.fmt.allocPrint(self.gpa, "{{\"audioContent\":\"{s}\"}}", .{self.b64_wav}) catch continue;
                defer self.gpa.free(json_reply);
                req.respond(json_reply, .{
                    .status = .ok,
                    .keep_alive = false,
                    .extra_headers = &.{.{ .name = "Content-Type", .value = "application/json" }},
                }) catch {};
            } else if (std.mem.indexOf(u8, target, "/text-to-speech/") != null) {
                req.respond(self.pcm_bytes, .{
                    .status = .ok,
                    .keep_alive = false,
                    .extra_headers = &.{.{ .name = "Content-Type", .value = "audio/pcm" }},
                }) catch {};
            } else {
                req.respond(self.wav_bytes, .{
                    .status = .ok,
                    .keep_alive = false,
                    .extra_headers = &.{.{ .name = "Content-Type", .value = "audio/wav" }},
                }) catch {};
            }
        }
    }
};

test "SpeechChunker splits sentences, skips fenced code blocks, and handles arbitrary UTF-8 chunks" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var chunker: SpeechChunker = .{};
            defer chunker.deinit(gpa);

            var out: std.ArrayList([]u8) = .empty;
            defer {
                for (out.items) |s| gpa.free(s);
                out.deinit(gpa);
            }

            const sample = "Hello **world**! ```zig\nconst x = 1;\n``` Next sentence here.";
            var pos: usize = 0;
            while (pos < sample.len) {
                const step: usize = smith.valueRangeAtMost(u8, 1, 9);
                const end = @min(sample.len, pos + step);
                try chunker.pushDelta(gpa, sample[pos..end], &out);
                pos = end;
            }
            try chunker.flush(gpa, &out);

            try std.testing.expectEqual(@as(usize, 2), out.items.len);
            try std.testing.expectEqualStrings("Hello world!", out.items[0]);
            try std.testing.expectEqualStrings("Next sentence here.", out.items[1]);

            for (out.items) |s| gpa.free(s);
            out.clearRetainingCapacity();

            // Japanese text with quotes and long space-free run must preserve valid UTF-8 and drop dangling punctuation.
            const jp_sample = "「ご主人さま、わたしの新しいお声はちゃんと届いていますか？」";
            var jpos: usize = 0;
            while (jpos < jp_sample.len) {
                const jstep: usize = smith.valueRangeAtMost(u8, 1, 7);
                const jend = @min(jp_sample.len, jpos + jstep);
                try chunker.pushDelta(gpa, jp_sample[jpos..jend], &out);
                jpos = jend;
            }
            try chunker.flush(gpa, &out);
            try std.testing.expectEqual(@as(usize, 1), out.items.len);
            try std.testing.expect(std.unicode.utf8ValidateSlice(out.items[0]));
            try std.testing.expect(std.mem.indexOf(u8, out.items[0], "ご主人さま") != null);

            for (out.items) |s| gpa.free(s);
            out.clearRetainingCapacity();

            var long_jp: std.ArrayList(u8) = .empty;
            defer long_jp.deinit(gpa);
            for (0..40) |_| {
                try long_jp.appendSlice(gpa, "あいうえお");
            }
            try chunker.pushDelta(gpa, long_jp.items, &out);
            try chunker.flush(gpa, &out);
            try std.testing.expect(out.items.len >= 2);
            for (out.items) |piece| {
                try std.testing.expect(std.unicode.utf8ValidateSlice(piece));
                try std.testing.expect(piece.len > 0);
            }

            // Disabled segmentation buffers the entire turn (including newlines and long runs) until flush.
            for (out.items) |s| gpa.free(s);
            out.clearRetainingCapacity();
            chunker.segmentation_enabled = false;
            try chunker.pushDelta(gpa, "First line.\nSecond line!", &out);
            try std.testing.expectEqual(@as(usize, 0), out.items.len);
            try chunker.flush(gpa, &out);
            try std.testing.expectEqual(@as(usize, 1), out.items.len);
            try std.testing.expectEqualStrings("First line.\nSecond line!", out.items[0]);

            // Custom keywords including \n control splitting explicitly.
            for (out.items) |s| gpa.free(s);
            out.clearRetainingCapacity();
            chunker.segmentation_enabled = true;
            chunker.setKeywords(&.{"\\n"});
            try chunker.pushDelta(gpa, "One. Two!\nThree? Four", &out);
            try chunker.flush(gpa, &out);
            try std.testing.expectEqual(@as(usize, 2), out.items.len);
            try std.testing.expectEqualStrings("One. Two!", out.items[0]);
            try std.testing.expectEqualStrings("Three? Four", out.items[1]);

            // Default dot keyword keeps decimals, versions, IPv4 addresses, filenames, and ellipses intact.
            for (out.items) |s| gpa.free(s);
            out.clearRetainingCapacity();
            var default_cfg: core.settings.TtsSettings = .{};
            chunker.applyTtsSettings(&default_cfg);
            const technical = "Puppet v0.20.53 reads config.toml at 127.0.0.1 for 3.14s... Ready!";
            var tpos: usize = 0;
            while (tpos < technical.len) {
                const tstep: usize = smith.valueRangeAtMost(u8, 1, 6);
                const tend = @min(technical.len, tpos + tstep);
                try chunker.pushDelta(gpa, technical[tpos..tend], &out);
                tpos = tend;
            }
            try chunker.flush(gpa, &out);
            try std.testing.expectEqual(@as(usize, 2), out.items.len);
            try std.testing.expectEqualStrings("Puppet v0.20.53 reads config.toml at 127.0.0.1 for 3.14s...", out.items[0]);
            try std.testing.expectEqualStrings("Ready!", out.items[1]);
        }
    }.property, .{});
}

test "TTS protocol builders and live HTTP synthesis work across all supported protocols" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var srv = try MockTtsServer.start(gpa, io);
            defer srv.deinit();

            const proto = smith.value(core.settings.TtsProtocol);
            var cfg: core.settings.TtsSettings = .{
                .enabled = true,
                .protocol = proto,
                .speed = 1.15,
            };
            cfg.setApiKey("test-key");
            cfg.setModel(defaultModel(proto));
            cfg.setVoice(if (proto == .cartesia) "voice-123" else defaultVoice(proto));
            cfg.setLanguage("en-US");

            const base_url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}", .{srv.port});
            defer gpa.free(base_url);
            cfg.setUrl(base_url);

            var audio = try synthesizeAlloc(gpa, io, &cfg, "Hello <world> & friends!");
            defer audio.deinit(gpa);
            try std.testing.expectEqual(@as(u32, 24000), audio.sample_rate);
            try std.testing.expectEqual(@as(usize, 8), audio.samples.len);

            var worker = try SpeechWorker.init(gpa, io);
            defer worker.deinit();
            try worker.enqueueDirectAudioBase64("audio/wav", srv.b64_wav);

            var clips: std.ArrayList(pcm.DecodedAudio) = .empty;
            defer {
                for (clips.items) |*c| c.deinit(gpa);
                clips.deinit(gpa);
            }
            var waited: usize = 0;
            while (clips.items.len == 0 and waited < 100) : (waited += 1) {
                try worker.drainReadyClips(&clips);
                if (clips.items.len == 0) {
                    std.Io.sleep(io, .fromMilliseconds(5), .awake) catch break;
                }
            }
            try std.testing.expectEqual(@as(usize, 1), clips.items.len);
            try std.testing.expectEqual(@as(usize, 8), clips.items[0].samples.len);
        }
    }.property, .{ .trials = 7 });
}

test "TTS HTTP layer surfaces server error JSON and caps oversized responses without crashing" {
    try prop.check({}, struct {
        fn property(_: void, _: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var srv = try MockTtsServer.start(gpa, io);
            defer srv.deinit();

            const fail_url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}/fail", .{srv.port});
            defer gpa.free(fail_url);
            const huge_url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}/huge", .{srv.port});
            defer gpa.free(huge_url);

            var resp = try httpPostLimitedAlloc(gpa, io, fail_url, "application/json", &.{}, "{}", 4096);
            defer resp.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.internal_server_error, resp.status);
            var detail: [160]u8 = @splat(0);
            const dlen = writeHttpErrorDetail(gpa, resp.status, resp.body, &detail);
            try std.testing.expectEqualStrings("HTTP 500: voice not found", detail[0..dlen]);

            var cfg: core.settings.TtsSettings = .{ .enabled = true, .protocol = .openai };
            cfg.setUrl(fail_url);
            cfg.setModel("irodori-tts");
            cfg.setVoice("sophia");
            var detail2: [160]u8 = @splat(0);
            const res = synthesizeAllocDetailed(gpa, io, &cfg, "hello there", &detail2);
            try std.testing.expectError(error.HttpStatusError, res);
            try std.testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&detail2, 0), "HTTP 500") != null);
            try std.testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&detail2, 0), "voice not found") != null);

            const huge = httpPostLimitedAlloc(gpa, io, huge_url, null, &.{}, "", 4096);
            try std.testing.expectError(error.StreamTooLong, huge);

            var worker = try SpeechWorker.init(gpa, io);
            defer worker.deinit();
            try worker.enqueueTts(cfg, "this will fail");
            var err_buf: [96]u8 = @splat(0);
            var waited: usize = 0;
            var status = worker.snapshotStatus(&err_buf);
            while (status.failed_jobs == 0 and waited < 400) : (waited += 1) {
                std.Io.sleep(io, .fromMilliseconds(5), .awake) catch break;
                status = worker.snapshotStatus(&err_buf);
            }
            try std.testing.expectEqual(@as(u64, 1), status.failed_jobs);
            try std.testing.expect(std.mem.indexOf(u8, status.last_error, "HTTP 500") != null);
        }
    }.property, .{ .trials = 2 });
}

test "ACP initialize v1/v2 then agent_message_chunk flows through chunker into TTS worker and playback" {
    try prop.check({}, struct {
        fn property(_: void, _: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var srv = try MockTtsServer.start(gpa, io);
            defer srv.deinit();

            var engine: acp.AcpEngine = .{};
            defer engine.deinit(gpa);

            const init_v1 = try engine.ingestLine(gpa,
                \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientInfo":{"name":"dusha","version":"1.0"}}}
            );
            _ = init_v1;
            try std.testing.expectEqual(@as(u16, 1), engine.negotiated_protocol);
            _ = try engine.ingestLine(gpa,
                \\{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":2,"info":{"name":"dusha","version":"2.0"}}}
            );
            try std.testing.expectEqual(@as(u16, 2), engine.negotiated_protocol);

            var cfg: core.settings.TtsSettings = .{ .enabled = true, .protocol = .openai };
            const base_url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}", .{srv.port});
            defer gpa.free(base_url);
            cfg.setUrl(base_url);
            cfg.setModel("irodori-tts");
            cfg.setVoice("sophia");

            const out = try engine.ingestLine(gpa,
                \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello world. This tests the pipeline."}}}}
            );
            try std.testing.expect(out.speech_delta.len > 0);
            try std.testing.expectEqual(core.avatar.ActivityState.talking, out.activity);

            var chunker: SpeechChunker = .{};
            defer chunker.deinit(gpa);
            var sentences: std.ArrayList([]u8) = .empty;
            defer {
                for (sentences.items) |s| gpa.free(s);
                sentences.deinit(gpa);
            }
            try chunker.pushDelta(gpa, out.speech_delta, &sentences);
            try chunker.flush(gpa, &sentences);
            try std.testing.expectEqual(@as(usize, 2), sentences.items.len);

            var worker = try SpeechWorker.init(gpa, io);
            defer worker.deinit();
            for (sentences.items) |s| {
                try worker.enqueueTts(cfg, s);
            }

            var clips: std.ArrayList(pcm.DecodedAudio) = .empty;
            defer {
                for (clips.items) |*c| c.deinit(gpa);
                clips.deinit(gpa);
            }
            var waited: usize = 0;
            while (clips.items.len < 2 and waited < 400) : (waited += 1) {
                try worker.drainReadyClips(&clips);
                if (clips.items.len < 2) std.Io.sleep(io, .fromMilliseconds(5), .awake) catch break;
            }
            try std.testing.expectEqual(@as(usize, 2), clips.items.len);

            var timeline: player.PlaybackTimeline = .fromMotionSettings(.{});
            defer timeline.deinit(gpa);
            for (clips.items) |clip| {
                try timeline.enqueueClip(gpa, clip);
            }
            clips.clearRetainingCapacity();

            const started = timeline.takeNewlyStartedClip() orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(@as(u32, 24000), started.sample_rate);
            try std.testing.expectEqual(@as(usize, 8), started.samples.len);
            for (0..200) |_| {
                _ = timeline.step(gpa, 0.05);
                if (timeline.queuedCount() == 0) break;
            }
            try std.testing.expectEqual(@as(usize, 0), timeline.queuedCount());

            var err_buf: [96]u8 = @splat(0);
            const status = worker.snapshotStatus(&err_buf);
            try std.testing.expectEqual(@as(u64, 2), status.completed_clips);
            try std.testing.expectEqual(@as(u64, 0), status.failed_jobs);

            try worker.enqueueTts(cfg, "cancel me");
            worker.cancelAll();
            var err_buf2: [96]u8 = @splat(0);
            const after_cancel = worker.snapshotStatus(&err_buf2);
            try std.testing.expectEqual(@as(usize, 0), after_cancel.pending_jobs);
        }
    }.property, .{ .trials = 2 });
}
