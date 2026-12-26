const std = @import("std");
const prop = @import("prop");

pub const WavError = error{
    InvalidHeader,
    TruncatedChunk,
    MissingFmtChunk,
    MissingDataChunk,
    InvalidFmtChunk,
    UnsupportedAudioFormat,
    InvalidPcmLength,
};

pub const WavInfo = struct {
    audio_format: u16,
    channels: u16,
    sample_rate: u32,
    byte_rate: u32,
    block_align: u16,
    bits_per_sample: u16,
    data: []const u8,

    pub fn sampleCount(self: WavInfo) usize {
        const bytes_per_sample = @as(usize, self.bits_per_sample) / 8;
        if (bytes_per_sample == 0) return 0;
        return self.data.len / bytes_per_sample;
    }

    pub fn frameCount(self: WavInfo) usize {
        if (self.block_align == 0) return 0;
        return self.data.len / @as(usize, self.block_align);
    }
};

pub const DecodedAudio = struct {
    sample_rate: u32,
    channels: u16,
    samples: []f32,

    pub fn deinit(self: *DecodedAudio, gpa: std.mem.Allocator) void {
        gpa.free(self.samples);
        self.samples = &.{};
    }
};

pub const RawVisemes = struct {
    a: f32 = 0.0,
    e: f32 = 0.0,
    i: f32 = 0.0,
    o: f32 = 0.0,
    u: f32 = 0.0,
    s: f32 = 0.0,

    pub fn isFinite(self: RawVisemes) bool {
        const vals = [_]f32{ self.a, self.e, self.i, self.o, self.u, self.s };
        for (vals) |v| {
            if (!std.math.isFinite(v)) return false;
        }
        return true;
    }

    pub fn isBounded01(self: RawVisemes) bool {
        const vals = [_]f32{ self.a, self.e, self.i, self.o, self.u, self.s };
        for (vals) |v| {
            if (!std.math.isFinite(v) or v < 0.0 or v > 1.0) return false;
        }
        return true;
    }
};

pub const FrameFeatures = struct {
    rms: f32 = 0.0,
    zcr: f32 = 0.0,
    volume: f32 = 0.0,
    low_energy: f32 = 0.0,
    mid_energy: f32 = 0.0,
    high_energy: f32 = 0.0,
    sibilance_energy: f32 = 0.0,
    raw_visemes: RawVisemes = .{},

    pub fn isFinite(self: FrameFeatures) bool {
        const vals = [_]f32{
            self.rms,
            self.zcr,
            self.volume,
            self.low_energy,
            self.mid_energy,
            self.high_energy,
            self.sibilance_energy,
        };
        for (vals) |v| {
            if (!std.math.isFinite(v)) return false;
        }
        return self.raw_visemes.isFinite();
    }
};

pub fn parseWav(bytes: []const u8) WavError!WavInfo {
    if (bytes.len < 12) return error.InvalidHeader;
    if (!std.mem.eql(u8, bytes[0..4], "RIFF")) return error.InvalidHeader;
    if (!std.mem.eql(u8, bytes[8..12], "WAVE")) return error.InvalidHeader;

    var has_fmt = false;
    var has_data = false;
    var audio_format: u16 = 0;
    var channels: u16 = 0;
    var sample_rate: u32 = 0;
    var byte_rate: u32 = 0;
    var block_align: u16 = 0;
    var bits_per_sample: u16 = 0;
    var data_slice: []const u8 = &.{};

    var offset: usize = 12;
    while (offset + 8 <= bytes.len) {
        const chunk_id = bytes[offset..][0..4];
        const raw_chunk_size = std.mem.readInt(u32, bytes[offset + 4 ..][0..4], .little);
        const chunk_size: usize = @intCast(raw_chunk_size);
        const payload_start = offset + 8;
        const is_streaming_data = has_fmt and
            std.mem.eql(u8, chunk_id, "data") and
            (raw_chunk_size == 0xFFFF_FFFF or raw_chunk_size == 0x7FFF_FFFF or raw_chunk_size == 0x7FFF_F000);
        if (is_streaming_data) {
            data_slice = bytes[payload_start..];
            has_data = true;
            break;
        }
        if (chunk_size > bytes.len - payload_start) return error.TruncatedChunk;
        const payload = bytes[payload_start .. payload_start + chunk_size];

        if (std.mem.eql(u8, chunk_id, "fmt ")) {
            if (payload.len < 16) return error.InvalidFmtChunk;
            audio_format = std.mem.readInt(u16, payload[0..2], .little);
            if (audio_format == 0xFFFE and payload.len >= 40) {
                const sub_fmt = std.mem.readInt(u16, payload[24..26], .little);
                if (sub_fmt == 1 or sub_fmt == 3) {
                    audio_format = sub_fmt;
                }
            }
            channels = std.mem.readInt(u16, payload[2..4], .little);
            sample_rate = std.mem.readInt(u32, payload[4..8], .little);
            byte_rate = std.mem.readInt(u32, payload[8..12], .little);
            block_align = std.mem.readInt(u16, payload[12..14], .little);
            bits_per_sample = std.mem.readInt(u16, payload[14..16], .little);
            if (channels == 0 or sample_rate == 0 or bits_per_sample < 8 or block_align == 0) {
                return error.InvalidFmtChunk;
            }
            if (audio_format != 1 and audio_format != 3) {
                return error.UnsupportedAudioFormat;
            }
            if (audio_format == 1 and bits_per_sample != 16 and bits_per_sample != 8 and bits_per_sample != 24 and bits_per_sample != 32) {
                return error.UnsupportedAudioFormat;
            }
            if (audio_format == 3 and bits_per_sample != 32) {
                return error.UnsupportedAudioFormat;
            }
            has_fmt = true;
        } else if (std.mem.eql(u8, chunk_id, "data")) {
            data_slice = payload;
            has_data = true;
        }

        const pad: usize = chunk_size & 1;
        const after_payload = payload_start + chunk_size;
        if (pad > bytes.len - after_payload) break;
        offset = after_payload + pad;
    }

    if (!has_fmt) return error.MissingFmtChunk;
    if (!has_data) return error.MissingDataChunk;

    return .{
        .audio_format = audio_format,
        .channels = channels,
        .sample_rate = sample_rate,
        .byte_rate = byte_rate,
        .block_align = block_align,
        .bits_per_sample = bits_per_sample,
        .data = data_slice,
    };
}

pub fn pcm16ToFloat32Into(pcm_bytes: []const u8, out: []f32) WavError!usize {
    if (pcm_bytes.len % 2 != 0) return error.InvalidPcmLength;
    const count = pcm_bytes.len / 2;
    if (out.len < count) return error.InvalidPcmLength;
    for (0..count) |idx| {
        const raw = std.mem.readInt(i16, pcm_bytes[idx * 2 ..][0..2], .little);
        out[idx] = @as(f32, @floatFromInt(raw)) / 32768.0;
    }
    return count;
}

pub fn pcm16ToFloat32Alloc(gpa: std.mem.Allocator, pcm_bytes: []const u8) ![]f32 {
    if (pcm_bytes.len % 2 != 0) return error.InvalidPcmLength;
    const count = pcm_bytes.len / 2;
    const out = try gpa.alloc(f32, count);
    errdefer gpa.free(out);
    _ = try pcm16ToFloat32Into(pcm_bytes, out);
    return out;
}

pub fn float32ToPcm16Into(samples: []const f32, out: []u8) WavError!usize {
    const needed = samples.len * 2;
    if (out.len < needed) return error.InvalidPcmLength;
    for (samples, 0..) |sample, idx| {
        const s = clampRange(sample, -1.0, 1.0);
        const scaled = if (s < 0.0) s * 32768.0 else s * 32767.0;
        const clamped_val = @max(-32768.0, @min(32767.0, scaled));
        const val_i32: i32 = @intFromFloat(clamped_val);
        const val_i16: i16 = @intCast(val_i32);
        std.mem.writeInt(i16, out[idx * 2 ..][0..2], val_i16, .little);
    }
    return needed;
}

pub fn float32ToPcm16Alloc(gpa: std.mem.Allocator, samples: []const f32) ![]u8 {
    const out = try gpa.alloc(u8, samples.len * 2);
    errdefer gpa.free(out);
    _ = try float32ToPcm16Into(samples, out);
    return out;
}

pub fn encodeWavPcm16Alloc(
    gpa: std.mem.Allocator,
    pcm_bytes: []const u8,
    sample_rate: u32,
    channels: u16,
) ![]u8 {
    if (channels == 0 or sample_rate == 0 or pcm_bytes.len % 2 != 0 or pcm_bytes.len > std.math.maxInt(u32) - 36) {
        return error.InvalidPcmLength;
    }
    const data_size: u32 = @intCast(pcm_bytes.len);
    const block_align: u16 = channels * 2;
    const byte_rate: u32 = sample_rate * @as(u32, block_align);
    const buf = try gpa.alloc(u8, 44 + pcm_bytes.len);

    @memcpy(buf[0..4], "RIFF");
    std.mem.writeInt(u32, buf[4..8], 36 + data_size, .little);
    @memcpy(buf[8..12], "WAVE");
    @memcpy(buf[12..16], "fmt ");
    std.mem.writeInt(u32, buf[16..20], 16, .little);
    std.mem.writeInt(u16, buf[20..22], 1, .little);
    std.mem.writeInt(u16, buf[22..24], channels, .little);
    std.mem.writeInt(u32, buf[24..28], sample_rate, .little);
    std.mem.writeInt(u32, buf[28..32], byte_rate, .little);
    std.mem.writeInt(u16, buf[32..34], block_align, .little);
    std.mem.writeInt(u16, buf[34..36], 16, .little);
    @memcpy(buf[36..40], "data");
    std.mem.writeInt(u32, buf[40..44], data_size, .little);
    @memcpy(buf[44..], pcm_bytes);
    return buf;
}

pub fn encodeWavFloat32Alloc(
    gpa: std.mem.Allocator,
    samples: []const f32,
    sample_rate: u32,
    channels: u16,
) ![]u8 {
    const pcm_bytes = try float32ToPcm16Alloc(gpa, samples);
    defer gpa.free(pcm_bytes);
    return encodeWavPcm16Alloc(gpa, pcm_bytes, sample_rate, channels);
}

pub fn decodeWavMonoAlloc(gpa: std.mem.Allocator, wav_bytes: []const u8) !DecodedAudio {
    const info = try parseWav(wav_bytes);
    const ch: usize = @intCast(info.channels);
    const bytes_per_sample: usize = @as(usize, info.bits_per_sample) / 8;
    const stride = @max(@as(usize, info.block_align), ch * bytes_per_sample);
    if (stride == 0 or bytes_per_sample == 0) return error.InvalidFmtChunk;
    const frames = info.data.len / stride;
    const out = try gpa.alloc(f32, frames);
    errdefer gpa.free(out);

    const inv_ch: f32 = 1.0 / @as(f32, @floatFromInt(ch));
    for (0..frames) |f_idx| {
        const base = f_idx * stride;
        var sum: f32 = 0.0;
        for (0..ch) |c_idx| {
            const off = base + c_idx * bytes_per_sample;
            const s: f32 = if (info.audio_format == 1) switch (info.bits_per_sample) {
                8 => (@as(f32, @floatFromInt(info.data[off])) - 128.0) / 128.0,
                16 => @as(f32, @floatFromInt(std.mem.readInt(i16, info.data[off..][0..2], .little))) / 32768.0,
                24 => blk: {
                    const b0: u32 = info.data[off];
                    const b1: u32 = info.data[off + 1];
                    const b2: u32 = info.data[off + 2];
                    const raw_u24: u24 = @intCast(b0 | (b1 << 8) | (b2 << 16));
                    const raw_i24: i24 = @bitCast(raw_u24);
                    break :blk @as(f32, @floatFromInt(raw_i24)) / 8388608.0;
                },
                32 => @as(f32, @floatFromInt(std.mem.readInt(i32, info.data[off..][0..4], .little))) / 2147483648.0,
                else => return error.UnsupportedAudioFormat,
            } else if (info.audio_format == 3 and info.bits_per_sample == 32) blk: {
                const bits = std.mem.readInt(u32, info.data[off..][0..4], .little);
                const val: f32 = @bitCast(bits);
                break :blk if (std.math.isFinite(val)) clampRange(val, -1.0, 1.0) else 0.0;
            } else return error.UnsupportedAudioFormat;
            sum += s;
        }
        out[f_idx] = sum * inv_ch;
    }

    return .{
        .sample_rate = info.sample_rate,
        .channels = 1,
        .samples = out,
    };
}

pub const PcmFormatHint = struct {
    sample_rate: u32 = 24000,
    channels: u16 = 1,
    big_endian: bool = false,
};

pub fn parsePcmMimeParams(mime_type: []const u8) PcmFormatHint {
    var hint: PcmFormatHint = .{};
    var it = std.mem.splitScalar(u8, mime_type, ';');
    if (it.next()) |media| {
        const trimmed_media = std.mem.trim(u8, media, " \t\r\n");
        if (std.ascii.eqlIgnoreCase(trimmed_media, "audio/l16")) {
            hint.big_endian = true;
        }
    }
    while (it.next()) |param| {
        const trimmed = std.mem.trim(u8, param, " \t\r\n");
        const eq = std.mem.indexOfScalar(u8, trimmed, '=') orelse continue;
        const key = std.mem.trim(u8, trimmed[0..eq], " \t");
        const val = std.mem.trim(u8, trimmed[eq + 1 ..], " \t\"'");
        if (std.ascii.eqlIgnoreCase(key, "rate") or std.ascii.eqlIgnoreCase(key, "sample_rate")) {
            if (std.fmt.parseInt(u32, val, 10)) |rate| {
                if (rate >= 8000 and rate <= 192000) hint.sample_rate = rate;
            } else |_| {}
        } else if (std.ascii.eqlIgnoreCase(key, "channels")) {
            if (std.fmt.parseInt(u16, val, 10)) |ch| {
                if (ch >= 1 and ch <= 8) hint.channels = ch;
            } else |_| {}
        } else if (std.ascii.eqlIgnoreCase(key, "endian")) {
            if (std.ascii.eqlIgnoreCase(val, "little") or std.ascii.eqlIgnoreCase(val, "le")) {
                hint.big_endian = false;
            } else if (std.ascii.eqlIgnoreCase(val, "big") or std.ascii.eqlIgnoreCase(val, "be")) {
                hint.big_endian = true;
            }
        }
    }
    return hint;
}

pub fn decodePcm16MonoAlloc(
    gpa: std.mem.Allocator,
    pcm_bytes: []const u8,
    sample_rate: u32,
    channels: u16,
    big_endian: bool,
) !DecodedAudio {
    if (sample_rate == 0 or channels == 0) return error.InvalidFmtChunk;
    const ch: usize = @intCast(channels);
    const frame_bytes = ch * 2;
    const frames = pcm_bytes.len / frame_bytes;
    const out = try gpa.alloc(f32, frames);
    errdefer gpa.free(out);

    const inv_ch: f32 = 1.0 / @as(f32, @floatFromInt(ch));
    for (0..frames) |f_idx| {
        const base = f_idx * frame_bytes;
        var sum: f32 = 0.0;
        for (0..ch) |c_idx| {
            const off = base + c_idx * 2;
            const raw = std.mem.readInt(i16, pcm_bytes[off..][0..2], if (big_endian) .big else .little);
            sum += @as(f32, @floatFromInt(raw)) / 32768.0;
        }
        out[f_idx] = sum * inv_ch;
    }

    return .{
        .sample_rate = sample_rate,
        .channels = 1,
        .samples = out,
    };
}

fn isRawPcmMime(mime_type: []const u8) bool {
    const semi = std.mem.indexOfScalar(u8, mime_type, ';') orelse mime_type.len;
    const base = std.mem.trim(u8, mime_type[0..semi], " \t\r\n");
    return std.ascii.eqlIgnoreCase(base, "audio/pcm") or
        std.ascii.eqlIgnoreCase(base, "audio/x-pcm") or
        std.ascii.eqlIgnoreCase(base, "audio/l16") or
        std.ascii.eqlIgnoreCase(base, "audio/raw");
}

fn transcodeToWavViaFfmpegAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    bytes: []const u8,
) ![]u8 {
    const argv = [_][]const u8{
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "error",
        "-i",
        "pipe:0",
        "-f",
        "wav",
        "-acodec",
        "pcm_s16le",
        "-ac",
        "1",
        "-ar",
        "24000",
        "pipe:1",
    };
    var child = std.process.spawn(io, .{
        .argv = &argv,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .ignore,
    }) catch return error.UnsupportedAudioFormat;
    errdefer child.kill(io);

    const WriterCtx = struct {
        io: std.Io,
        file: std.Io.File,
        data: []const u8,
        fn run(ctx: *@This()) void {
            defer ctx.file.close(ctx.io);
            var wbuf: [8192]u8 = undefined;
            var fw = ctx.file.writerStreaming(ctx.io, &wbuf);
            fw.interface.writeAll(ctx.data) catch return;
            fw.interface.flush() catch {};
        }
    };

    var writer_ctx: WriterCtx = .{
        .io = io,
        .file = child.stdin orelse return error.UnsupportedAudioFormat,
        .data = bytes,
    };
    child.stdin = null;
    const writer_thread = std.Thread.spawn(.{}, WriterCtx.run, .{&writer_ctx}) catch {
        writer_ctx.file.close(io);
        return error.UnsupportedAudioFormat;
    };
    defer writer_thread.join();

    const stdout_file = child.stdout orelse return error.UnsupportedAudioFormat;
    var rbuf: [8192]u8 = undefined;
    var fr = stdout_file.readerStreaming(io, &rbuf);
    const wav_bytes = fr.interface.allocRemaining(gpa, .limited(32 * 1024 * 1024)) catch {
        return error.UnsupportedAudioFormat;
    };
    errdefer gpa.free(wav_bytes);

    const term = child.wait(io) catch return error.UnsupportedAudioFormat;
    switch (term) {
        .exited => |code| if (code != 0) return error.UnsupportedAudioFormat,
        else => return error.UnsupportedAudioFormat,
    }
    return wav_bytes;
}

pub fn decodeAudioBytesAlloc(
    gpa: std.mem.Allocator,
    io: ?std.Io,
    bytes: []const u8,
    mime_type: []const u8,
) !DecodedAudio {
    if (bytes.len == 0) return error.InvalidHeader;
    if (bytes.len >= 12 and std.mem.eql(u8, bytes[0..4], "RIFF") and std.mem.eql(u8, bytes[8..12], "WAVE")) {
        return decodeWavMonoAlloc(gpa, bytes);
    }
    if (isRawPcmMime(mime_type)) {
        const hint = parsePcmMimeParams(mime_type);
        return decodePcm16MonoAlloc(gpa, bytes, hint.sample_rate, hint.channels, hint.big_endian);
    }
    if (io) |active_io| {
        const wav = try transcodeToWavViaFfmpegAlloc(gpa, active_io, bytes);
        defer gpa.free(wav);
        return decodeWavMonoAlloc(gpa, wav);
    }
    return error.UnsupportedAudioFormat;
}

pub fn decodeBase64AudioAlloc(
    gpa: std.mem.Allocator,
    io: ?std.Io,
    base64_raw: []const u8,
    mime_type: []const u8,
) !DecodedAudio {
    var payload = std.mem.trim(u8, base64_raw, " \t\r\n");
    var effective_mime = mime_type;
    if (std.mem.startsWith(u8, payload, "data:")) {
        if (std.mem.indexOfScalar(u8, payload, ',')) |comma| {
            const meta = std.mem.trim(u8, payload[5..comma], " \t\r\n");
            const stripped_meta = if (endsWithIgnoreCaseAscii(meta, ";base64"))
                std.mem.trim(u8, meta[0 .. meta.len - ";base64".len], " \t\r\n")
            else
                meta;
            if (stripped_meta.len > 0 and (effective_mime.len == 0 or std.ascii.eqlIgnoreCase(effective_mime, "audio/wav"))) {
                effective_mime = stripped_meta;
            }
            payload = payload[comma + 1 ..];
        }
    }

    var clean: std.ArrayList(u8) = .empty;
    defer clean.deinit(gpa);
    try clean.ensureTotalCapacity(gpa, payload.len + 4);
    for (payload) |ch| {
        if (!std.ascii.isWhitespace(ch)) {
            const norm: u8 = switch (ch) {
                '-' => '+',
                '_' => '/',
                else => ch,
            };
            clean.appendAssumeCapacity(norm);
        }
    }
    if (clean.items.len == 0) return error.InvalidHeader;
    if ((clean.items.len % 4) != 1) {
        while ((clean.items.len % 4) != 0) {
            clean.appendAssumeCapacity('=');
        }
    }

    const decoder = std.base64.standard.Decoder;
    const decoded_len = try decoder.calcSizeForSlice(clean.items);
    const decoded_bytes = try gpa.alloc(u8, decoded_len);
    defer gpa.free(decoded_bytes);
    try decoder.decode(decoded_bytes, clean.items);
    return decodeAudioBytesAlloc(gpa, io, decoded_bytes, effective_mime);
}

fn endsWithIgnoreCaseAscii(haystack: []const u8, suffix: []const u8) bool {
    if (haystack.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[haystack.len - suffix.len ..], suffix);
}

pub fn frameRms(samples: []const f32) f32 {
    if (samples.len == 0) return 0.0;
    var acc: f64 = 0.0;
    for (samples) |raw| {
        const s: f64 = if (std.math.isFinite(raw)) @floatCast(raw) else 0.0;
        acc += s * s;
    }
    const mean = acc / @as(f64, @floatFromInt(samples.len));
    const rms: f32 = @floatCast(@sqrt(mean));
    return if (std.math.isFinite(rms)) rms else 0.0;
}

pub fn zeroCrossingRate(samples: []const f32) f32 {
    if (samples.len < 2) return 0.0;
    var crossings: usize = 0;
    var prev = if (std.math.isFinite(samples[0])) samples[0] else 0.0;
    for (samples[1..]) |raw| {
        const cur = if (std.math.isFinite(raw)) raw else 0.0;
        if ((prev >= 0.0 and cur < 0.0) or (prev < 0.0 and cur >= 0.0)) {
            crossings += 1;
        }
        prev = cur;
    }
    return @as(f32, @floatFromInt(crossings)) / @as(f32, @floatFromInt(samples.len - 1));
}

fn goertzelPower(samples: []const f32, sample_rate: f32, freq_hz: f32) f32 {
    if (samples.len < 4 or sample_rate <= 0.0) return 0.0;
    if (freq_hz <= 0.0 or freq_hz >= sample_rate * 0.45) return 0.0;

    const omega: f64 = 2.0 * std.math.pi * @as(f64, @floatCast(freq_hz)) / @as(f64, @floatCast(sample_rate));
    const coeff: f64 = 2.0 * @cos(omega);
    const n_f64: f64 = @floatFromInt(samples.len);
    const denom: f64 = @floatFromInt(samples.len - 1);

    var s_prev: f64 = 0.0;
    var s_prev2: f64 = 0.0;
    for (samples, 0..) |raw, idx| {
        const x: f64 = if (std.math.isFinite(raw)) @floatCast(raw) else 0.0;
        const win: f64 = 0.5 * (1.0 - @cos(2.0 * std.math.pi * @as(f64, @floatFromInt(idx)) / denom));
        const s = x * win + coeff * s_prev - s_prev2;
        s_prev2 = s_prev;
        s_prev = s;
    }
    const power = s_prev2 * s_prev2 + s_prev * s_prev - coeff * s_prev * s_prev2;
    const norm = @max(0.0, power) / (n_f64 * n_f64);
    return @floatCast(norm);
}

pub fn extractFrameFeatures(samples: []const f32, sample_rate: u32) FrameFeatures {
    if (samples.len == 0 or sample_rate == 0) return .{};

    const rms = frameRms(samples);
    const zcr = zeroCrossingRate(samples);
    const volume = clamp01(rms * 2.5);
    if (rms < 1.0e-5) {
        return .{
            .rms = rms,
            .zcr = zcr,
            .volume = volume,
        };
    }

    const sr_f: f32 = @floatFromInt(sample_rate);
    const freqs = [_]f32{ 330.0, 520.0, 780.0, 1150.0, 1850.0, 2350.0, 2850.0, 4500.0 };
    var powers: [freqs.len]f32 = undefined;
    var total_power: f32 = 0.0;
    for (freqs, 0..) |f_hz, idx| {
        const p = goertzelPower(samples, sr_f, f_hz);
        powers[idx] = p;
        total_power += p;
    }

    if (total_power <= 1.0e-12) {
        return .{
            .rms = rms,
            .zcr = zcr,
            .volume = volume,
        };
    }

    var b: [freqs.len]f32 = undefined;
    for (powers, 0..) |p, idx| {
        b[idx] = p / total_power;
    }

    const low_energy = clamp01(b[0] + b[1]);
    const mid_energy = clamp01(b[2] + b[3] + b[4]);
    const high_energy = clamp01(b[5] + b[6]);
    const sibilance_energy = clamp01(b[7]);

    const raw_a = clamp01(1.9 * b[3] + 0.9 * b[2] - 0.6 * b[1] - 0.6 * high_energy - 0.8 * sibilance_energy);
    const raw_e = clamp01(1.4 * b[1] + 1.4 * b[4] + 0.6 * b[5] - 0.7 * b[0] - 0.8 * sibilance_energy);
    const raw_i = clamp01(1.5 * b[0] + 1.6 * high_energy - 0.8 * (b[2] + b[3]) - 0.6 * sibilance_energy);
    const raw_o = clamp01(1.8 * b[1] + 1.4 * b[2] - 0.9 * high_energy - 0.8 * b[0] - 0.8 * sibilance_energy);
    const raw_u = clamp01(2.0 * b[0] + 1.1 * b[2] - 0.9 * high_energy - 0.7 * b[1] - 0.8 * sibilance_energy);
    const raw_s = clamp01(1.8 * sibilance_energy + 0.9 * zcr - 0.5 * (b[0] + b[1] + b[2] + b[3]));

    return .{
        .rms = rms,
        .zcr = zcr,
        .volume = volume,
        .low_energy = low_energy,
        .mid_energy = mid_energy,
        .high_energy = high_energy,
        .sibilance_energy = sibilance_energy,
        .raw_visemes = .{
            .a = raw_a,
            .e = raw_e,
            .i = raw_i,
            .o = raw_o,
            .u = raw_u,
            .s = raw_s,
        },
    };
}

fn clamp01(value: f32) f32 {
    return clampRange(value, 0.0, 1.0);
}

fn clampRange(value: f32, lo: f32, hi: f32) f32 {
    if (!std.math.isFinite(value)) return lo;
    return @max(lo, @min(hi, value));
}

test "pcm16 and wav roundtrip preserves samples within 16-bit quantization tolerance" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const len: usize = smith.valueRangeAtMost(u16, 1, 64);
            const rate: u32 = switch (smith.valueRangeAtMost(u8, 0, 2)) {
                0 => 16000,
                1 => 24000,
                else => 48000,
            };
            const channels: u16 = smith.valueRangeAtMost(u16, 1, 2);
            const sample_count = len * @as(usize, channels);

            const samples = try gpa.alloc(f32, sample_count);
            defer gpa.free(samples);
            for (samples) |*slot| {
                const raw = smith.valueRangeAtMost(i16, -32768, 32767);
                slot.* = @as(f32, @floatFromInt(raw)) / 32768.0;
            }

            const wav = try encodeWavFloat32Alloc(gpa, samples, rate, channels);
            defer gpa.free(wav);

            const info = try parseWav(wav);
            try std.testing.expectEqual(@as(u16, 1), info.audio_format);
            try std.testing.expectEqual(channels, info.channels);
            try std.testing.expectEqual(rate, info.sample_rate);
            try std.testing.expectEqual(@as(u16, 16), info.bits_per_sample);
            try std.testing.expectEqual(sample_count, info.sampleCount());

            const decoded = try pcm16ToFloat32Alloc(gpa, info.data);
            defer gpa.free(decoded);
            try std.testing.expectEqual(sample_count, decoded.len);

            for (samples, decoded) |orig, got| {
                try std.testing.expect(@abs(orig - got) <= (2.0 / 32768.0));
            }
        }
    }.property, .{});
}

test "parseWav safely accepts padded chunks and rejects malformed or truncated buffers" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var raw_buf: [128]u8 = undefined;
            const raw_len: usize = smith.valueRangeAtMost(u8, 0, @intCast(raw_buf.len));
            smith.bytes(raw_buf[0..raw_len]);
            _ = parseWav(raw_buf[0..raw_len]) catch |err| {
                try std.testing.expect(err == error.InvalidHeader or
                    err == error.TruncatedChunk or
                    err == error.MissingFmtChunk or
                    err == error.MissingDataChunk or
                    err == error.InvalidFmtChunk or
                    err == error.UnsupportedAudioFormat);
            };

            const samples = [_]f32{ 0.0, 0.5, -0.5, 0.25 };
            const canonical = try encodeWavFloat32Alloc(gpa, &samples, 16000, 1);
            defer gpa.free(canonical);

            const junk_chunk = [_]u8{ 'J', 'U', 'N', 'K', 3, 0, 0, 0, 1, 2, 3, 0 };
            const with_junk = try gpa.alloc(u8, canonical.len + junk_chunk.len);
            defer gpa.free(with_junk);
            @memcpy(with_junk[0..12], canonical[0..12]);
            std.mem.writeInt(u32, with_junk[4..8], @intCast(with_junk.len - 8), .little);
            @memcpy(with_junk[12 .. 12 + junk_chunk.len], &junk_chunk);
            @memcpy(with_junk[12 + junk_chunk.len ..], canonical[12..]);

            var mono = try decodeWavMonoAlloc(gpa, with_junk);
            defer mono.deinit(gpa);
            try std.testing.expectEqual(@as(u32, 16000), mono.sample_rate);
            try std.testing.expectEqual(@as(usize, samples.len), mono.samples.len);

            const streaming_wav = try gpa.dupe(u8, canonical);
            defer gpa.free(streaming_wav);
            std.mem.writeInt(u32, streaming_wav[4..8], 0xFFFF_FFFF, .little);
            std.mem.writeInt(u32, streaming_wav[40..44], 0xFFFF_FFFF, .little);
            var streamed_mono = try decodeWavMonoAlloc(gpa, streaming_wav);
            defer streamed_mono.deinit(gpa);
            try std.testing.expectEqual(@as(u32, 16000), streamed_mono.sample_rate);
            try std.testing.expectEqual(@as(usize, samples.len), streamed_mono.samples.len);

            var extensible_wav: [68 + samples.len * 2]u8 = undefined;
            @memcpy(extensible_wav[0..4], "RIFF");
            std.mem.writeInt(u32, extensible_wav[4..8], @intCast(extensible_wav.len - 8), .little);
            @memcpy(extensible_wav[8..12], "WAVE");
            @memcpy(extensible_wav[12..16], "fmt ");
            std.mem.writeInt(u32, extensible_wav[16..20], 40, .little);
            @memset(extensible_wav[20..60], 0);
            std.mem.writeInt(u16, extensible_wav[20..22], 0xFFFE, .little);
            std.mem.writeInt(u16, extensible_wav[22..24], 1, .little);
            std.mem.writeInt(u32, extensible_wav[24..28], 16000, .little);
            std.mem.writeInt(u32, extensible_wav[28..32], 32000, .little);
            std.mem.writeInt(u16, extensible_wav[32..34], 2, .little);
            std.mem.writeInt(u16, extensible_wav[34..36], 16, .little);
            std.mem.writeInt(u16, extensible_wav[36..38], 22, .little);
            std.mem.writeInt(u16, extensible_wav[38..40], 16, .little);
            std.mem.writeInt(u16, extensible_wav[44..46], 1, .little);
            @memcpy(extensible_wav[60..64], "data");
            std.mem.writeInt(u32, extensible_wav[64..68], samples.len * 2, .little);
            @memcpy(extensible_wav[68..], canonical[44..]);
            var ext_mono = try decodeWavMonoAlloc(gpa, &extensible_wav);
            defer ext_mono.deinit(gpa);
            try std.testing.expectEqual(@as(usize, samples.len), ext_mono.samples.len);
        }
    }.property, .{});
}

test "extractFrameFeatures produces finite bounded features and separates synthetic vowel spectra" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const sr: u32 = 16000;
            const n: usize = 512;
            var buf: [n]f32 = undefined;

            const kind = smith.valueRangeAtMost(u8, 0, 6);
            const f1: f32 = switch (kind) {
                0 => 780.0,
                1 => 520.0,
                2 => 330.0,
                3 => 520.0,
                4 => 330.0,
                5 => 4500.0,
                else => 0.0,
            };
            const f2: f32 = switch (kind) {
                0 => 1150.0,
                1 => 1850.0,
                2 => 2850.0,
                3 => 780.0,
                4 => 780.0,
                5 => 4500.0,
                else => 0.0,
            };

            const amp_scale = 0.25 + 0.5 * @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;
            for (&buf, 0..) |*slot, idx| {
                if (kind == 6) {
                    slot.* = 0.0;
                } else {
                    const t = @as(f32, @floatFromInt(idx)) / @as(f32, @floatFromInt(sr));
                    slot.* = amp_scale * 0.45 * (@sin(2.0 * std.math.pi * f1 * t) + @sin(2.0 * std.math.pi * f2 * t));
                }
            }

            const feats = extractFrameFeatures(&buf, sr);
            try std.testing.expect(feats.isFinite());
            try std.testing.expect(feats.raw_visemes.isBounded01());
            try std.testing.expect(feats.zcr >= 0.0 and feats.zcr <= 1.0);
            try std.testing.expect(feats.volume >= 0.0 and feats.volume <= 1.0);

            switch (kind) {
                0 => try std.testing.expect(feats.raw_visemes.a > feats.raw_visemes.i and feats.raw_visemes.a > feats.raw_visemes.s),
                1 => try std.testing.expect(feats.raw_visemes.e > feats.raw_visemes.a and feats.raw_visemes.e > feats.raw_visemes.s),
                2 => try std.testing.expect(feats.raw_visemes.i > feats.raw_visemes.a and feats.raw_visemes.i > feats.raw_visemes.o),
                3 => try std.testing.expect(feats.raw_visemes.o > feats.raw_visemes.i and feats.raw_visemes.o > feats.raw_visemes.s),
                4 => try std.testing.expect(feats.raw_visemes.u > feats.raw_visemes.o and feats.raw_visemes.u > feats.raw_visemes.e),
                5 => try std.testing.expect(feats.raw_visemes.s > feats.raw_visemes.a and feats.raw_visemes.s > feats.raw_visemes.o),
                else => try std.testing.expectEqual(@as(f32, 0.0), feats.volume),
            }
        }
    }.property, .{});
}

test "decodeBase64AudioAlloc and raw PCM mime decoding preserve samples cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const len: usize = smith.valueRangeAtMost(u8, 4, 48);
            const samples = try gpa.alloc(f32, len);
            defer gpa.free(samples);
            for (samples) |*slot| {
                slot.* = @as(f32, @floatFromInt(smith.valueRangeAtMost(i16, -24000, 24000))) / 32768.0;
            }

            const wav = try encodeWavFloat32Alloc(gpa, samples, 24000, 1);
            defer gpa.free(wav);

            const enc_len = std.base64.standard.Encoder.calcSize(wav.len);
            const b64 = try gpa.alloc(u8, enc_len);
            defer gpa.free(b64);
            _ = std.base64.standard.Encoder.encode(b64, wav);

            const maybe_uri = if (smith.value(bool))
                try std.fmt.allocPrint(gpa, "data:audio/wav;base64,{s}\n", .{b64})
            else
                try gpa.dupe(u8, b64);
            defer gpa.free(maybe_uri);

            var decoded = try decodeBase64AudioAlloc(gpa, null, maybe_uri, "audio/wav");
            defer decoded.deinit(gpa);
            try std.testing.expectEqual(@as(u32, 24000), decoded.sample_rate);
            try std.testing.expectEqual(len, decoded.samples.len);

            const raw_pcm = try float32ToPcm16Alloc(gpa, samples);
            defer gpa.free(raw_pcm);
            var pcm_dec = try decodeAudioBytesAlloc(gpa, null, raw_pcm, "audio/pcm;rate=16000;channels=1");
            defer pcm_dec.deinit(gpa);
            try std.testing.expectEqual(@as(u32, 16000), pcm_dec.sample_rate);

            const urlsafe_len = std.base64.url_safe_no_pad.Encoder.calcSize(raw_pcm.len);
            const urlsafe_b64 = try gpa.alloc(u8, urlsafe_len);
            defer gpa.free(urlsafe_b64);
            _ = std.base64.url_safe_no_pad.Encoder.encode(urlsafe_b64, raw_pcm);
            const pcm_data_uri = try std.fmt.allocPrint(gpa, "data:audio/pcm;rate=16000;base64,{s}", .{urlsafe_b64});
            defer gpa.free(pcm_data_uri);
            var uri_pcm_dec = try decodeBase64AudioAlloc(gpa, null, pcm_data_uri, "audio/wav");
            defer uri_pcm_dec.deinit(gpa);
            try std.testing.expectEqual(@as(u32, 16000), uri_pcm_dec.sample_rate);
            try std.testing.expectEqual(len, uri_pcm_dec.samples.len);
            try std.testing.expectEqual(len, pcm_dec.samples.len);
        }
    }.property, .{});
}
