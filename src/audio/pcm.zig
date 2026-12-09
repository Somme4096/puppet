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
        const chunk_size: usize = @intCast(std.mem.readInt(u32, bytes[offset + 4 ..][0..4], .little));
        const payload_start = offset + 8;
        if (chunk_size > bytes.len - payload_start) return error.TruncatedChunk;
        const payload = bytes[payload_start .. payload_start + chunk_size];

        if (std.mem.eql(u8, chunk_id, "fmt ")) {
            if (payload.len < 16) return error.InvalidFmtChunk;
            audio_format = std.mem.readInt(u16, payload[0..2], .little);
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
    if (info.audio_format != 1 or info.bits_per_sample != 16) {
        if (!(info.audio_format == 3 and info.bits_per_sample == 32)) {
            return error.UnsupportedAudioFormat;
        }
    }
    const ch: usize = @intCast(info.channels);
    const bytes_per_sample: usize = @as(usize, info.bits_per_sample) / 8;
    const stride = @max(@as(usize, info.block_align), ch * bytes_per_sample);
    if (stride == 0) return error.InvalidFmtChunk;
    const frames = info.data.len / stride;
    const out = try gpa.alloc(f32, frames);
    errdefer gpa.free(out);

    const inv_ch: f32 = 1.0 / @as(f32, @floatFromInt(ch));
    for (0..frames) |f_idx| {
        const base = f_idx * stride;
        var sum: f32 = 0.0;
        for (0..ch) |c_idx| {
            const off = base + c_idx * bytes_per_sample;
            const s: f32 = if (info.audio_format == 1) blk: {
                const raw = std.mem.readInt(i16, info.data[off..][0..2], .little);
                break :blk @as(f32, @floatFromInt(raw)) / 32768.0;
            } else blk: {
                const bits = std.mem.readInt(u32, info.data[off..][0..4], .little);
                const val: f32 = @bitCast(bits);
                break :blk if (std.math.isFinite(val)) clampRange(val, -1.0, 1.0) else 0.0;
            };
            sum += s;
        }
        out[f_idx] = sum * inv_ch;
    }

    return .{
        .sample_rate = info.sample_rate,
        .channels = info.channels,
        .samples = out,
    };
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
