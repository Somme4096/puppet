const std = @import("std");
const prop = @import("prop");

pub const DecodeError = error{
    InvalidPngSignature,
    TruncatedChunk,
    MissingIhdr,
    InvalidPngHeader,
    UnsupportedColorType,
    UnsupportedBitDepth,
    UnsupportedInterlace,
    MissingPalette,
    InvalidPaletteLength,
    MissingImageData,
    TruncatedScanlines,
    InvalidFilterType,
    ImageTooLarge,
};

pub const RgbaImage = struct {
    width: u32,
    height: u32,
    pixels: []u8,

    pub fn deinit(self: *RgbaImage, gpa: std.mem.Allocator) void {
        gpa.free(self.pixels);
        self.* = .{ .width = 0, .height = 0, .pixels = &.{} };
    }
};

const png_signature = [8]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };

pub fn decodeRgba(gpa: std.mem.Allocator, bytes: []const u8, premultiply: bool) !RgbaImage {
    if (bytes.len < png_signature.len or !std.mem.eql(u8, bytes[0..png_signature.len], &png_signature)) {
        return DecodeError.InvalidPngSignature;
    }

    var width: u32 = 0;
    var height: u32 = 0;
    var bit_depth: u8 = 0;
    var color_type: u8 = 0;
    var have_ihdr = false;

    var palette: []const u8 = &.{};
    var trns: []const u8 = &.{};
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);

    var pos: usize = png_signature.len;
    while (pos < bytes.len) {
        if (pos + 12 > bytes.len) return DecodeError.TruncatedChunk;
        const len: usize = std.mem.readInt(u32, bytes[pos..][0..4], .big);
        const chunk_type = bytes[pos + 4 .. pos + 8];
        const data_start = pos + 8;
        if (len > bytes.len or data_start + len + 4 > bytes.len) {
            return DecodeError.TruncatedChunk;
        }
        const chunk_data = bytes[data_start .. data_start + len];
        pos = data_start + len + 4;

        if (std.mem.eql(u8, chunk_type, "IHDR")) {
            if (len < 13) return DecodeError.InvalidPngHeader;
            width = std.mem.readInt(u32, chunk_data[0..4], .big);
            height = std.mem.readInt(u32, chunk_data[4..8], .big);
            bit_depth = chunk_data[8];
            color_type = chunk_data[9];
            const compression = chunk_data[10];
            const filter_method = chunk_data[11];
            const interlace = chunk_data[12];
            if (width == 0 or height == 0 or compression != 0 or filter_method != 0) {
                return DecodeError.InvalidPngHeader;
            }
            if (width > 8192 or height > 8192) return DecodeError.ImageTooLarge;
            if (bit_depth != 8 and bit_depth != 16) return DecodeError.UnsupportedBitDepth;
            if (color_type != 0 and color_type != 2 and color_type != 3 and color_type != 4 and color_type != 6) {
                return DecodeError.UnsupportedColorType;
            }
            if (color_type == 3 and bit_depth != 8) return DecodeError.UnsupportedBitDepth;
            if (interlace != 0) return DecodeError.UnsupportedInterlace;
            have_ihdr = true;
        } else if (std.mem.eql(u8, chunk_type, "PLTE")) {
            if (len % 3 != 0) return DecodeError.InvalidPaletteLength;
            palette = chunk_data;
        } else if (std.mem.eql(u8, chunk_type, "tRNS")) {
            trns = chunk_data;
        } else if (std.mem.eql(u8, chunk_type, "IDAT")) {
            try idat.appendSlice(gpa, chunk_data);
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            break;
        }
    }

    if (!have_ihdr) return DecodeError.MissingIhdr;
    if (color_type == 3 and palette.len == 0) return DecodeError.MissingPalette;
    if (idat.items.len == 0) return DecodeError.MissingImageData;

    const channels: usize = switch (color_type) {
        0 => 1,
        2 => 3,
        3 => 1,
        4 => 2,
        6 => 4,
        else => unreachable,
    };
    const sample_bytes: usize = if (bit_depth == 16) 2 else 1;
    const bpp: usize = channels * sample_bytes;
    const w_usize: usize = @intCast(width);
    const h_usize: usize = @intCast(height);
    const stride: usize = w_usize * bpp;
    const expected_raw_len: usize = h_usize * (1 + stride);

    var in_reader = std.Io.Reader.fixed(idat.items);
    const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window);
    var decomp = std.compress.flate.Decompress.init(&in_reader, .zlib, window);
    const raw = try decomp.reader.allocRemaining(gpa, .limited(256 * 1024 * 1024));
    defer gpa.free(raw);

    if (raw.len < expected_raw_len) return DecodeError.TruncatedScanlines;

    const prev_row = try gpa.alloc(u8, stride);
    defer gpa.free(prev_row);
    @memset(prev_row, 0);

    const cur_row = try gpa.alloc(u8, stride);
    defer gpa.free(cur_row);

    const out_pixels = try gpa.alloc(u8, w_usize * h_usize * 4);
    errdefer gpa.free(out_pixels);

    const trns_gray_opt: ?u16 = if (color_type == 0 and trns.len >= 2)
        std.mem.readInt(u16, trns[0..2], .big)
    else
        null;
    const trns_rgb_opt: ?[3]u16 = if (color_type == 2 and trns.len >= 6)
        .{
            std.mem.readInt(u16, trns[0..2], .big),
            std.mem.readInt(u16, trns[2..4], .big),
            std.mem.readInt(u16, trns[4..6], .big),
        }
    else
        null;

    var raw_offset: usize = 0;
    for (0..h_usize) |y| {
        const filter_type = raw[raw_offset];
        raw_offset += 1;
        const scan = raw[raw_offset .. raw_offset + stride];
        raw_offset += stride;

        try unfilterScanline(filter_type, scan, prev_row, cur_row, bpp);

        const dst_row = out_pixels[y * w_usize * 4 .. (y + 1) * w_usize * 4];
        for (0..w_usize) |x| {
            const sp = cur_row[x * bpp .. (x + 1) * bpp];
            var r: u8 = 0;
            var g: u8 = 0;
            var b: u8 = 0;
            var a: u8 = 255;

            switch (color_type) {
                0 => {
                    if (bit_depth == 8) {
                        r = sp[0];
                        g = sp[0];
                        b = sp[0];
                        if (trns_gray_opt) |tg| {
                            if (sp[0] == tg) a = 0;
                        }
                    } else {
                        const g16 = std.mem.readInt(u16, sp[0..2], .big);
                        r = sp[0];
                        g = sp[0];
                        b = sp[0];
                        if (trns_gray_opt) |tg| {
                            if (g16 == tg) a = 0;
                        }
                    }
                },
                2 => {
                    if (bit_depth == 8) {
                        r = sp[0];
                        g = sp[1];
                        b = sp[2];
                        if (trns_rgb_opt) |tc| {
                            if (r == tc[0] and g == tc[1] and b == tc[2]) a = 0;
                        }
                    } else {
                        const r16 = std.mem.readInt(u16, sp[0..2], .big);
                        const g16 = std.mem.readInt(u16, sp[2..4], .big);
                        const b16 = std.mem.readInt(u16, sp[4..6], .big);
                        r = sp[0];
                        g = sp[2];
                        b = sp[4];
                        if (trns_rgb_opt) |tc| {
                            if (r16 == tc[0] and g16 == tc[1] and b16 == tc[2]) a = 0;
                        }
                    }
                },
                3 => {
                    const idx: usize = sp[0];
                    if (idx * 3 + 3 > palette.len) return DecodeError.InvalidPaletteLength;
                    r = palette[idx * 3];
                    g = palette[idx * 3 + 1];
                    b = palette[idx * 3 + 2];
                    a = if (idx < trns.len) trns[idx] else 255;
                },
                4 => {
                    if (bit_depth == 8) {
                        r = sp[0];
                        g = sp[0];
                        b = sp[0];
                        a = sp[1];
                    } else {
                        r = sp[0];
                        g = sp[0];
                        b = sp[0];
                        a = sp[2];
                    }
                },
                6 => {
                    if (bit_depth == 8) {
                        r = sp[0];
                        g = sp[1];
                        b = sp[2];
                        a = sp[3];
                    } else {
                        r = sp[0];
                        g = sp[2];
                        b = sp[4];
                        a = sp[6];
                    }
                },
                else => unreachable,
            }

            if (premultiply) {
                if (a == 0) {
                    r = 0;
                    g = 0;
                    b = 0;
                } else if (a < 255) {
                    r = @intCast((@as(u16, r) * @as(u16, a) + 127) / 255);
                    g = @intCast((@as(u16, g) * @as(u16, a) + 127) / 255);
                    b = @intCast((@as(u16, b) * @as(u16, a) + 127) / 255);
                }
            }

            const dp = dst_row[x * 4 .. x * 4 + 4];
            dp[0] = r;
            dp[1] = g;
            dp[2] = b;
            dp[3] = a;
        }

        @memcpy(prev_row, cur_row);
    }

    return .{
        .width = width,
        .height = height,
        .pixels = out_pixels,
    };
}

fn unfilterScanline(
    filter_type: u8,
    scan: []const u8,
    prev_row: []const u8,
    cur_row: []u8,
    bpp: usize,
) !void {
    switch (filter_type) {
        0 => @memcpy(cur_row, scan),
        1 => {
            for (0..scan.len) |i| {
                const left: u8 = if (i >= bpp) cur_row[i - bpp] else 0;
                cur_row[i] = scan[i] +% left;
            }
        },
        2 => {
            for (0..scan.len) |i| {
                cur_row[i] = scan[i] +% prev_row[i];
            }
        },
        3 => {
            for (0..scan.len) |i| {
                const left: u16 = if (i >= bpp) cur_row[i - bpp] else 0;
                const up: u16 = prev_row[i];
                cur_row[i] = scan[i] +% @as(u8, @truncate((left + up) / 2));
            }
        },
        4 => {
            for (0..scan.len) |i| {
                const left: u8 = if (i >= bpp) cur_row[i - bpp] else 0;
                const up: u8 = prev_row[i];
                const up_left: u8 = if (i >= bpp) prev_row[i - bpp] else 0;
                cur_row[i] = scan[i] +% paethPredictor(left, up, up_left);
            }
        },
        else => return DecodeError.InvalidFilterType,
    }
}

fn paethPredictor(a_u8: u8, b_u8: u8, c_u8: u8) u8 {
    const a: i32 = a_u8;
    const b: i32 = b_u8;
    const c: i32 = c_u8;
    const p: i32 = a + b - c;
    const pa: u32 = @abs(p - a);
    const pb: u32 = @abs(p - b);
    const pc: u32 = @abs(p - c);
    if (pa <= pb and pa <= pc) return a_u8;
    if (pb <= pc) return b_u8;
    return c_u8;
}

fn appendPngChunk(gpa: std.mem.Allocator, out: *std.ArrayList(u8), chunk_type: [4]u8, data: []const u8) !void {
    var len_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_buf, @intCast(data.len), .big);
    try out.appendSlice(gpa, &len_buf);
    try out.appendSlice(gpa, &chunk_type);
    try out.appendSlice(gpa, data);
    var crc = std.hash.Crc32.init();
    crc.update(&chunk_type);
    crc.update(data);
    var crc_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_buf, crc.final(), .big);
    try out.appendSlice(gpa, &crc_buf);
}

fn encodeStoredTestPng(
    gpa: std.mem.Allocator,
    width: u32,
    height: u32,
    color_type: u8,
    filter_type: u8,
    rgba_src: []const u8,
) ![]u8 {
    const channels: usize = if (color_type == 2) 3 else 4;
    const w_usize: usize = @intCast(width);
    const h_usize: usize = @intCast(height);
    const stride: usize = w_usize * channels;

    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(gpa);

    const prev = try gpa.alloc(u8, stride);
    defer gpa.free(prev);
    @memset(prev, 0);
    const cur = try gpa.alloc(u8, stride);
    defer gpa.free(cur);

    for (0..h_usize) |y| {
        for (0..w_usize) |x| {
            const sp = rgba_src[(y * w_usize + x) * 4 ..];
            cur[x * channels + 0] = sp[0];
            cur[x * channels + 1] = sp[1];
            cur[x * channels + 2] = sp[2];
            if (channels == 4) cur[x * channels + 3] = sp[3];
        }
        try raw.append(gpa, filter_type);
        for (0..stride) |i| {
            const left: u8 = if (i >= channels) cur[i - channels] else 0;
            const up: u8 = prev[i];
            const up_left: u8 = if (i >= channels) prev[i - channels] else 0;
            const pred: u8 = switch (filter_type) {
                0 => 0,
                1 => left,
                2 => up,
                3 => @truncate((@as(u16, left) + @as(u16, up)) / 2),
                else => paethPredictor(left, up, up_left),
            };
            try raw.append(gpa, cur[i] -% pred);
        }
        @memcpy(prev, cur);
    }

    var zlib_buf: std.ArrayList(u8) = .empty;
    defer zlib_buf.deinit(gpa);
    try zlib_buf.appendSlice(gpa, &.{ 0x78, 0x01 });
    var offset: usize = 0;
    while (offset < raw.items.len or offset == 0) {
        const rem = raw.items.len - offset;
        const chunk_len: usize = @min(rem, 65535);
        const is_final: u8 = if (offset + chunk_len >= raw.items.len) 0x01 else 0x00;
        try zlib_buf.append(gpa, is_final);
        const chunk_u16: u16 = @intCast(chunk_len);
        var blk_hdr: [4]u8 = undefined;
        std.mem.writeInt(u16, blk_hdr[0..2], chunk_u16, .little);
        std.mem.writeInt(u16, blk_hdr[2..4], ~chunk_u16, .little);
        try zlib_buf.appendSlice(gpa, &blk_hdr);
        if (chunk_len > 0) {
            try zlib_buf.appendSlice(gpa, raw.items[offset .. offset + chunk_len]);
        }
        offset += chunk_len;
        if (raw.items.len == 0) break;
    }
    var adler: std.hash.Adler32 = .{};
    adler.update(raw.items);
    var adler_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &adler_buf, adler.adler, .big);
    try zlib_buf.appendSlice(gpa, &adler_buf);

    var png_out: std.ArrayList(u8) = .empty;
    errdefer png_out.deinit(gpa);
    try png_out.appendSlice(gpa, &png_signature);

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8;
    ihdr[9] = color_type;
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    try appendPngChunk(gpa, &png_out, .{ 'I', 'H', 'D', 'R' }, &ihdr);
    try appendPngChunk(gpa, &png_out, .{ 'I', 'D', 'A', 'T' }, zlib_buf.items);
    try appendPngChunk(gpa, &png_out, .{ 'I', 'E', 'N', 'D' }, &.{});
    return png_out.toOwnedSlice(gpa);
}

pub fn encodeRgbaPngAlloc(
    gpa: std.mem.Allocator,
    width: u32,
    height: u32,
    rgba_src: []const u8,
) ![]u8 {
    return encodeStoredTestPng(gpa, width, height, 6, 0, rgba_src);
}

test "png decodeRgba decodes all five scanline filters, RGB/RGBA, and optional premultiplication" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const w: u32 = smith.valueRangeAtMost(u32, 1, 8);
            const h: u32 = smith.valueRangeAtMost(u32, 1, 8);
            const filter_type: u8 = smith.valueRangeAtMost(u8, 0, 4);
            const color_type: u8 = if (smith.value(bool)) 6 else 2;
            const premultiply = smith.value(bool);

            const n_px: usize = @intCast(w * h);
            const src = try gpa.alloc(u8, n_px * 4);
            defer gpa.free(src);
            for (0..n_px) |i| {
                src[i * 4 + 0] = smith.value(u8);
                src[i * 4 + 1] = smith.value(u8);
                src[i * 4 + 2] = smith.value(u8);
                src[i * 4 + 3] = if (color_type == 6) smith.value(u8) else 255;
            }

            const encoded = try encodeStoredTestPng(gpa, w, h, color_type, filter_type, src);
            defer gpa.free(encoded);

            var img = try decodeRgba(gpa, encoded, premultiply);
            defer img.deinit(gpa);

            try std.testing.expectEqual(w, img.width);
            try std.testing.expectEqual(h, img.height);
            try std.testing.expectEqual(n_px * 4, img.pixels.len);

            for (0..n_px) |i| {
                const a = src[i * 4 + 3];
                const exp_r: u8 = if (!premultiply) src[i * 4 + 0] else @intCast((@as(u16, src[i * 4 + 0]) * a + 127) / 255);
                const exp_g: u8 = if (!premultiply) src[i * 4 + 1] else @intCast((@as(u16, src[i * 4 + 1]) * a + 127) / 255);
                const exp_b: u8 = if (!premultiply) src[i * 4 + 2] else @intCast((@as(u16, src[i * 4 + 2]) * a + 127) / 255);
                try std.testing.expectEqual(exp_r, img.pixels[i * 4 + 0]);
                try std.testing.expectEqual(exp_g, img.pixels[i * 4 + 1]);
                try std.testing.expectEqual(exp_b, img.pixels[i * 4 + 2]);
                try std.testing.expectEqual(a, img.pixels[i * 4 + 3]);
            }

            try std.testing.expectError(DecodeError.InvalidPngSignature, decodeRgba(gpa, "not a png", premultiply));
        }
    }.property, .{});
}
