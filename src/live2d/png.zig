const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");
const DynLib = @import("../core/mod.zig").dynlib.DynLib;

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
        if (self.pixels.len > 0) {
            gpa.free(self.pixels);
        }
        self.* = .{ .width = 0, .height = 0, .pixels = &.{} };
    }
};

const png_signature = [8]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };

const ZStream = extern struct {
    next_in: ?[*]const u8 = null,
    avail_in: c_uint = 0,
    total_in: c_ulong = 0,
    next_out: ?[*]u8 = null,
    avail_out: c_uint = 0,
    total_out: c_ulong = 0,
    msg: ?[*:0]const u8 = null,
    state: ?*anyopaque = null,
    zalloc: ?*anyopaque = null,
    zfree: ?*anyopaque = null,
    opaque_ptr: ?*anyopaque = null,
    data_type: c_int = 0,
    adler: c_ulong = 0,
    reserved: c_ulong = 0,
};

const ZlibApi = struct {
    zlibVersion: *const fn () callconv(.c) [*:0]const u8,
    inflateInit_: *const fn (*ZStream, [*:0]const u8, c_int) callconv(.c) c_int,
    inflate: *const fn (*ZStream, c_int) callconv(.c) c_int,
    inflateEnd: *const fn (*ZStream) callconv(.c) c_int,
};

const z_ok: c_int = 0;
const z_stream_end: c_int = 1;
const z_buf_error: c_int = -5;
const z_no_flush: c_int = 0;

var zlib_state: std.atomic.Value(u8) = .init(0);
var zlib_api: ZlibApi = undefined;

fn getSystemZlib() ?*const ZlibApi {
    if (comptime !builtin.link_libc) return null;
    while (true) {
        const s = zlib_state.load(.acquire);
        if (s == 2) return &zlib_api;
        if (s == 3) return null;
        if (s == 0) {
            if (zlib_state.cmpxchgWeak(0, 1, .acq_rel, .acquire) == null) {
                const candidates: []const []const u8 = switch (builtin.os.tag) {
                    .linux => &.{ "libz.so.1", "libz.so" },
                    .macos => &.{ "libz.1.dylib", "libz.dylib" },
                    else => &.{},
                };
                for (candidates) |cand| {
                    var dyn = DynLib.open(cand) catch continue;
                    const ver = dyn.lookup(*const fn () callconv(.c) [*:0]const u8, "zlibVersion") orelse {
                        dyn.close();
                        continue;
                    };
                    const init_fn = dyn.lookup(*const fn (*ZStream, [*:0]const u8, c_int) callconv(.c) c_int, "inflateInit_") orelse {
                        dyn.close();
                        continue;
                    };
                    const inf_fn = dyn.lookup(*const fn (*ZStream, c_int) callconv(.c) c_int, "inflate") orelse {
                        dyn.close();
                        continue;
                    };
                    const end_fn = dyn.lookup(*const fn (*ZStream) callconv(.c) c_int, "inflateEnd") orelse {
                        dyn.close();
                        continue;
                    };
                    zlib_api = .{
                        .zlibVersion = ver,
                        .inflateInit_ = init_fn,
                        .inflate = inf_fn,
                        .inflateEnd = end_fn,
                    };
                    zlib_state.store(2, .release);
                    return &zlib_api;
                }
                zlib_state.store(3, .release);
                return null;
            }
        }
        std.atomic.spinLoopHint();
    }
}

const SystemZlibStream = struct {
    api: *const ZlibApi,
    strm: ZStream = .{},
    chunks: []const []const u8 = &.{},
    chunk_idx: usize = 0,
    finished: bool = false,
    initialized: bool = false,

    fn initInPlace(self: *SystemZlibStream, api: *const ZlibApi, chunks: []const []const u8) bool {
        self.* = .{
            .api = api,
            .chunks = chunks,
        };
        const rc = api.inflateInit_(&self.strm, api.zlibVersion(), @intCast(@sizeOf(ZStream)));
        if (rc != z_ok) return false;
        self.initialized = true;
        return true;
    }

    fn deinit(self: *SystemZlibStream) void {
        if (self.initialized) {
            _ = self.api.inflateEnd(&self.strm);
            self.initialized = false;
        }
    }

    fn readExact(self: *SystemZlibStream, dst: []u8) DecodeError!void {
        var filled: usize = 0;
        while (filled < dst.len) {
            if (self.finished) return DecodeError.TruncatedScanlines;
            if (self.strm.avail_in == 0) {
                while (self.chunk_idx < self.chunks.len and self.chunks[self.chunk_idx].len == 0) {
                    self.chunk_idx += 1;
                }
                if (self.chunk_idx < self.chunks.len) {
                    const c = self.chunks[self.chunk_idx];
                    self.chunk_idx += 1;
                    self.strm.next_in = c.ptr;
                    self.strm.avail_in = @intCast(c.len);
                }
            }
            const rem = dst.len - filled;
            const take: usize = @min(rem, @as(usize, std.math.maxInt(c_uint)));
            self.strm.next_out = dst.ptr + filled;
            self.strm.avail_out = @intCast(take);
            const rc = self.api.inflate(&self.strm, z_no_flush);
            const produced = take - @as(usize, self.strm.avail_out);
            filled += produced;
            if (rc == z_stream_end) {
                self.finished = true;
                if (filled < dst.len) return DecodeError.TruncatedScanlines;
                return;
            }
            if (rc == z_buf_error) {
                if (self.strm.avail_in == 0 and self.chunk_idx < self.chunks.len) continue;
                return DecodeError.TruncatedScanlines;
            }
            if (rc != z_ok) {
                return DecodeError.TruncatedScanlines;
            }
            if (produced == 0 and self.strm.avail_in == 0 and self.chunk_idx >= self.chunks.len) {
                return DecodeError.TruncatedScanlines;
            }
        }
    }
};

const FallbackFlateStream = struct {
    gpa: std.mem.Allocator,
    owned_idat: ?[]u8,
    in_reader: std.Io.Reader,
    window: []u8,
    decomp: std.compress.flate.Decompress,

    fn init(gpa: std.mem.Allocator, chunks: []const []const u8) !FallbackFlateStream {
        var owned_idat: ?[]u8 = null;
        errdefer if (owned_idat) |buf| gpa.free(buf);

        const raw_slice: []const u8 = if (chunks.len == 1)
            chunks[0]
        else blk: {
            var total: usize = 0;
            for (chunks) |c| total += c.len;
            const combined = try gpa.alloc(u8, total);
            owned_idat = combined;
            var off: usize = 0;
            for (chunks) |c| {
                @memcpy(combined[off .. off + c.len], c);
                off += c.len;
            }
            break :blk combined;
        };

        const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
        errdefer gpa.free(window);

        return .{
            .gpa = gpa,
            .owned_idat = owned_idat,
            .in_reader = std.Io.Reader.fixed(raw_slice),
            .window = window,
            .decomp = undefined,
        };
    }

    fn start(self: *FallbackFlateStream) void {
        self.decomp = std.compress.flate.Decompress.init(&self.in_reader, .zlib, self.window);
    }

    fn deinit(self: *FallbackFlateStream) void {
        self.gpa.free(self.window);
        if (self.owned_idat) |buf| self.gpa.free(buf);
    }

    fn readExact(self: *FallbackFlateStream, dst: []u8) DecodeError!void {
        self.decomp.reader.readSliceAll(dst) catch return DecodeError.TruncatedScanlines;
    }
};

pub fn computeDownscaleStep(width: u32, height: u32, max_dim: u32) u32 {
    if (max_dim == 0 or width == 0 or height == 0) return 1;
    var step: u32 = 1;
    while (step < 16) {
        const out_w = (width + step - 1) / step;
        const out_h = (height + step - 1) / step;
        if (out_w <= max_dim and out_h <= max_dim) break;
        step *= 2;
    }
    return step;
}

pub fn decodeRgba(gpa: std.mem.Allocator, bytes: []const u8, premultiply: bool) !RgbaImage {
    return decodeRgbaMaxDim(gpa, bytes, premultiply, 0);
}

pub fn decodeRgbaMaxDim(
    gpa: std.mem.Allocator,
    bytes: []const u8,
    premultiply: bool,
    max_dim: u32,
) !RgbaImage {
    return decodeRgbaInternal(gpa, bytes, premultiply, max_dim, true);
}

fn decodeRgbaInternal(
    gpa: std.mem.Allocator,
    bytes: []const u8,
    premultiply: bool,
    max_dim: u32,
    allow_system_zlib: bool,
) !RgbaImage {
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
    var idat_chunks: std.ArrayList([]const u8) = .empty;
    defer idat_chunks.deinit(gpa);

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
            try idat_chunks.append(gpa, chunk_data);
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            break;
        }
    }

    if (!have_ihdr) return DecodeError.MissingIhdr;
    if (color_type == 3 and palette.len == 0) return DecodeError.MissingPalette;
    if (idat_chunks.items.len == 0) return DecodeError.MissingImageData;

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

    const step_u32 = computeDownscaleStep(width, height, max_dim);
    const step: usize = @intCast(step_u32);
    const out_w_u32: u32 = (width + step_u32 - 1) / step_u32;
    const out_h_u32: u32 = (height + step_u32 - 1) / step_u32;
    const out_w: usize = @intCast(out_w_u32);
    const out_h: usize = @intCast(out_h_u32);

    const scan_buf = try gpa.alloc(u8, 1 + stride);
    defer gpa.free(scan_buf);
    const prev_row = try gpa.alloc(u8, stride);
    defer gpa.free(prev_row);
    @memset(prev_row, 0);
    const cur_row = try gpa.alloc(u8, stride);
    defer gpa.free(cur_row);

    const accum_row: []u32 = if (step > 1) try gpa.alloc(u32, out_w * 4) else &.{};
    defer if (step > 1) gpa.free(accum_row);
    if (step > 1) @memset(accum_row, 0);

    const out_pixels = try gpa.alloc(u8, out_w * out_h * 4);
    errdefer gpa.free(out_pixels);

    var sys_stream: SystemZlibStream = .{ .api = undefined };
    const use_sys = if (allow_system_zlib)
        if (getSystemZlib()) |api| sys_stream.initInPlace(api, idat_chunks.items) else false
    else
        false;
    defer sys_stream.deinit();

    var fallback_stream: ?FallbackFlateStream = null;
    if (!use_sys) {
        fallback_stream = try FallbackFlateStream.init(gpa, idat_chunks.items);
        fallback_stream.?.start();
    }
    defer if (fallback_stream) |*f| f.deinit();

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

    var cur_prev = prev_row;
    var cur_out = cur_row;
    var rows_in_band: usize = 0;
    var out_y: usize = 0;

    for (0..h_usize) |y| {
        if (use_sys) {
            try sys_stream.readExact(scan_buf);
        } else {
            try fallback_stream.?.readExact(scan_buf);
        }

        const filter_type = scan_buf[0];
        const scan = scan_buf[1..];
        try unfilterScanline(filter_type, scan, cur_prev, cur_out, bpp);

        if (step == 1) {
            const dst_row = out_pixels[y * out_w * 4 .. (y + 1) * out_w * 4];
            if (color_type == 6 and bit_depth == 8) {
                convertRgba8RowDirect(cur_out, dst_row, w_usize, premultiply);
            } else {
                try convertGenericRowDirect(
                    cur_out,
                    dst_row,
                    w_usize,
                    bpp,
                    color_type,
                    bit_depth,
                    palette,
                    trns,
                    trns_gray_opt,
                    trns_rgb_opt,
                    premultiply,
                );
            }
        } else {
            if (color_type == 6 and bit_depth == 8) {
                accumulateRgba8Row(cur_out, accum_row, w_usize, step, premultiply);
            } else {
                try accumulateGenericRow(
                    cur_out,
                    accum_row,
                    w_usize,
                    bpp,
                    color_type,
                    bit_depth,
                    palette,
                    trns,
                    trns_gray_opt,
                    trns_rgb_opt,
                    step,
                    premultiply,
                );
            }
            rows_in_band += 1;
            if (rows_in_band == step or y + 1 == h_usize) {
                const dst_row = out_pixels[out_y * out_w * 4 .. (out_y + 1) * out_w * 4];
                flushAccumRow(accum_row, dst_row, w_usize, out_w, step, rows_in_band);
                @memset(accum_row, 0);
                rows_in_band = 0;
                out_y += 1;
            }
        }

        const tmp = cur_prev;
        cur_prev = cur_out;
        cur_out = tmp;
    }

    return .{
        .width = out_w_u32,
        .height = out_h_u32,
        .pixels = out_pixels,
    };
}

inline fn premulByte(c: u8, a: u8) u8 {
    const t: u32 = @as(u32, c) * @as(u32, a) + 128;
    return @intCast((t + (t >> 8)) >> 8);
}

fn convertRgba8RowDirect(src: []const u8, dst: []u8, width: usize, premultiply: bool) void {
    if (!premultiply) {
        @memcpy(dst[0 .. width * 4], src[0 .. width * 4]);
        return;
    }
    var i: usize = 0;
    const total = width * 4;
    while (i < total) : (i += 4) {
        const a = src[i + 3];
        if (a == 0) {
            dst[i + 0] = 0;
            dst[i + 1] = 0;
            dst[i + 2] = 0;
            dst[i + 3] = 0;
        } else if (a == 255) {
            dst[i + 0] = src[i + 0];
            dst[i + 1] = src[i + 1];
            dst[i + 2] = src[i + 2];
            dst[i + 3] = 255;
        } else {
            dst[i + 0] = premulByte(src[i + 0], a);
            dst[i + 1] = premulByte(src[i + 1], a);
            dst[i + 2] = premulByte(src[i + 2], a);
            dst[i + 3] = a;
        }
    }
}

fn accumulateRgba8Row(src: []const u8, accum: []u32, width: usize, step: usize, premultiply: bool) void {
    if (step == 2) {
        var ox: usize = 0;
        var x: usize = 0;
        while (x + 1 < width) : (x += 2) {
            const p0 = x * 4;
            const p1 = p0 + 4;
            var r0 = src[p0 + 0];
            var g0 = src[p0 + 1];
            var b0 = src[p0 + 2];
            const a0 = src[p0 + 3];
            if (premultiply and a0 < 255) {
                if (a0 == 0) {
                    r0 = 0;
                    g0 = 0;
                    b0 = 0;
                } else {
                    r0 = premulByte(r0, a0);
                    g0 = premulByte(g0, a0);
                    b0 = premulByte(b0, a0);
                }
            }
            var r1 = src[p1 + 0];
            var g1 = src[p1 + 1];
            var b1 = src[p1 + 2];
            const a1 = src[p1 + 3];
            if (premultiply and a1 < 255) {
                if (a1 == 0) {
                    r1 = 0;
                    g1 = 0;
                    b1 = 0;
                } else {
                    r1 = premulByte(r1, a1);
                    g1 = premulByte(g1, a1);
                    b1 = premulByte(b1, a1);
                }
            }
            const ao = ox * 4;
            accum[ao + 0] += @as(u32, r0) + @as(u32, r1);
            accum[ao + 1] += @as(u32, g0) + @as(u32, g1);
            accum[ao + 2] += @as(u32, b0) + @as(u32, b1);
            accum[ao + 3] += @as(u32, a0) + @as(u32, a1);
            ox += 1;
        }
        if (x < width) {
            const p0 = x * 4;
            var r0 = src[p0 + 0];
            var g0 = src[p0 + 1];
            var b0 = src[p0 + 2];
            const a0 = src[p0 + 3];
            if (premultiply and a0 < 255) {
                if (a0 == 0) {
                    r0 = 0;
                    g0 = 0;
                    b0 = 0;
                } else {
                    r0 = premulByte(r0, a0);
                    g0 = premulByte(g0, a0);
                    b0 = premulByte(b0, a0);
                }
            }
            const ao = ox * 4;
            accum[ao + 0] += r0;
            accum[ao + 1] += g0;
            accum[ao + 2] += b0;
            accum[ao + 3] += a0;
        }
        return;
    }

    for (0..width) |x| {
        const p0 = x * 4;
        var r = src[p0 + 0];
        var g = src[p0 + 1];
        var b = src[p0 + 2];
        const a = src[p0 + 3];
        if (premultiply and a < 255) {
            if (a == 0) {
                r = 0;
                g = 0;
                b = 0;
            } else {
                r = premulByte(r, a);
                g = premulByte(g, a);
                b = premulByte(b, a);
            }
        }
        const ao = (x / step) * 4;
        accum[ao + 0] += r;
        accum[ao + 1] += g;
        accum[ao + 2] += b;
        accum[ao + 3] += a;
    }
}

fn flushAccumRow(
    accum: []const u32,
    dst: []u8,
    src_width: usize,
    out_w: usize,
    step: usize,
    rows_in_band: usize,
) void {
    const full_count: u32 = @intCast(step * rows_in_band);
    const full_cols = src_width / step;
    if (step == 2 and rows_in_band == 2) {
        for (0..full_cols) |ox| {
            const ao = ox * 4;
            dst[ao + 0] = @intCast((accum[ao + 0] + 2) >> 2);
            dst[ao + 1] = @intCast((accum[ao + 1] + 2) >> 2);
            dst[ao + 2] = @intCast((accum[ao + 2] + 2) >> 2);
            dst[ao + 3] = @intCast((accum[ao + 3] + 2) >> 2);
        }
    } else {
        const half = full_count / 2;
        for (0..full_cols) |ox| {
            const ao = ox * 4;
            dst[ao + 0] = @intCast((accum[ao + 0] + half) / full_count);
            dst[ao + 1] = @intCast((accum[ao + 1] + half) / full_count);
            dst[ao + 2] = @intCast((accum[ao + 2] + half) / full_count);
            dst[ao + 3] = @intCast((accum[ao + 3] + half) / full_count);
        }
    }
    if (full_cols < out_w) {
        const rem_cols = src_width - full_cols * step;
        const count: u32 = @intCast(rem_cols * rows_in_band);
        const half = count / 2;
        const ao = full_cols * 4;
        dst[ao + 0] = @intCast((accum[ao + 0] + half) / count);
        dst[ao + 1] = @intCast((accum[ao + 1] + half) / count);
        dst[ao + 2] = @intCast((accum[ao + 2] + half) / count);
        dst[ao + 3] = @intCast((accum[ao + 3] + half) / count);
    }
}

fn decodePixelGeneric(
    sp: []const u8,
    color_type: u8,
    bit_depth: u8,
    palette: []const u8,
    trns: []const u8,
    trns_gray_opt: ?u16,
    trns_rgb_opt: ?[3]u16,
    premultiply: bool,
) DecodeError![4]u8 {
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

    if (premultiply and a < 255) {
        if (a == 0) {
            r = 0;
            g = 0;
            b = 0;
        } else {
            r = premulByte(r, a);
            g = premulByte(g, a);
            b = premulByte(b, a);
        }
    }
    return .{ r, g, b, a };
}

fn convertGenericRowDirect(
    cur_row: []const u8,
    dst_row: []u8,
    width: usize,
    bpp: usize,
    color_type: u8,
    bit_depth: u8,
    palette: []const u8,
    trns: []const u8,
    trns_gray_opt: ?u16,
    trns_rgb_opt: ?[3]u16,
    premultiply: bool,
) DecodeError!void {
    for (0..width) |x| {
        const px = try decodePixelGeneric(
            cur_row[x * bpp .. (x + 1) * bpp],
            color_type,
            bit_depth,
            palette,
            trns,
            trns_gray_opt,
            trns_rgb_opt,
            premultiply,
        );
        const dp = dst_row[x * 4 .. x * 4 + 4];
        dp[0] = px[0];
        dp[1] = px[1];
        dp[2] = px[2];
        dp[3] = px[3];
    }
}

fn accumulateGenericRow(
    cur_row: []const u8,
    accum: []u32,
    width: usize,
    bpp: usize,
    color_type: u8,
    bit_depth: u8,
    palette: []const u8,
    trns: []const u8,
    trns_gray_opt: ?u16,
    trns_rgb_opt: ?[3]u16,
    step: usize,
    premultiply: bool,
) DecodeError!void {
    for (0..width) |x| {
        const px = try decodePixelGeneric(
            cur_row[x * bpp .. (x + 1) * bpp],
            color_type,
            bit_depth,
            palette,
            trns,
            trns_gray_opt,
            trns_rgb_opt,
            premultiply,
        );
        const ao = (x / step) * 4;
        accum[ao + 0] += px[0];
        accum[ao + 1] += px[1];
        accum[ao + 2] += px[2];
        accum[ao + 3] += px[3];
    }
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
            const first = @min(bpp, scan.len);
            @memcpy(cur_row[0..first], scan[0..first]);
            if (bpp == 4) {
                var i: usize = 4;
                while (i < scan.len) : (i += 1) {
                    cur_row[i] = scan[i] +% cur_row[i - 4];
                }
            } else {
                var i: usize = first;
                while (i < scan.len) : (i += 1) {
                    cur_row[i] = scan[i] +% cur_row[i - bpp];
                }
            }
        },
        2 => {
            var i: usize = 0;
            while (i + 16 <= scan.len) : (i += 16) {
                const sv: @Vector(16, u8) = scan[i..][0..16].*;
                const pv: @Vector(16, u8) = prev_row[i..][0..16].*;
                cur_row[i..][0..16].* = sv +% pv;
            }
            while (i < scan.len) : (i += 1) {
                cur_row[i] = scan[i] +% prev_row[i];
            }
        },
        3 => {
            const first = @min(bpp, scan.len);
            for (0..first) |i| {
                cur_row[i] = scan[i] +% (prev_row[i] >> 1);
            }
            if (bpp == 4) {
                var i: usize = 4;
                while (i < scan.len) : (i += 1) {
                    const avg: u8 = @truncate((@as(u16, cur_row[i - 4]) + @as(u16, prev_row[i])) >> 1);
                    cur_row[i] = scan[i] +% avg;
                }
            } else {
                var i: usize = first;
                while (i < scan.len) : (i += 1) {
                    const avg: u8 = @truncate((@as(u16, cur_row[i - bpp]) + @as(u16, prev_row[i])) >> 1);
                    cur_row[i] = scan[i] +% avg;
                }
            }
        },
        4 => {
            const first = @min(bpp, scan.len);
            for (0..first) |i| {
                cur_row[i] = scan[i] +% prev_row[i];
            }
            if (bpp == 4) {
                var i: usize = 4;
                while (i < scan.len) : (i += 1) {
                    cur_row[i] = scan[i] +% paethPredictor(cur_row[i - 4], prev_row[i], prev_row[i - 4]);
                }
            } else {
                var i: usize = first;
                while (i < scan.len) : (i += 1) {
                    cur_row[i] = scan[i] +% paethPredictor(cur_row[i - bpp], prev_row[i], prev_row[i - bpp]);
                }
            }
        },
        else => return DecodeError.InvalidFilterType,
    }
}

inline fn paethPredictor(a_u8: u8, b_u8: u8, c_u8: u8) u8 {
    const a: i32 = a_u8;
    const b: i32 = b_u8;
    const c: i32 = c_u8;
    const pa: u32 = @abs(b - c);
    const pb: u32 = @abs(a - c);
    const pc: u32 = @abs(a + b - 2 * c);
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
    return encodeStoredTestPngSplit(gpa, width, height, color_type, filter_type, rgba_src, 0);
}

fn encodeStoredTestPngSplit(
    gpa: std.mem.Allocator,
    width: u32,
    height: u32,
    color_type: u8,
    filter_type: u8,
    rgba_src: []const u8,
    idat_split_bytes: usize,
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
    if (idat_split_bytes > 0 and idat_split_bytes < zlib_buf.items.len) {
        var zoff: usize = 0;
        while (zoff < zlib_buf.items.len) {
            const take = @min(idat_split_bytes, zlib_buf.items.len - zoff);
            try appendPngChunk(gpa, &png_out, .{ 'I', 'D', 'A', 'T' }, zlib_buf.items[zoff .. zoff + take]);
            zoff += take;
        }
    } else {
        try appendPngChunk(gpa, &png_out, .{ 'I', 'D', 'A', 'T' }, zlib_buf.items);
    }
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

test "png decodeRgbaMaxDim streams multi-IDAT images and box-downsamples identically across zlib and fallback paths" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const w: u32 = smith.valueRangeAtMost(u32, 3, 10);
            const h: u32 = smith.valueRangeAtMost(u32, 3, 10);
            const max_dim: u32 = smith.valueRangeAtMost(u32, 2, 5);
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

            const encoded = try encodeStoredTestPngSplit(gpa, w, h, color_type, filter_type, src, 13);
            defer gpa.free(encoded);

            var fast = try decodeRgbaInternal(gpa, encoded, premultiply, max_dim, true);
            defer fast.deinit(gpa);
            var fallback = try decodeRgbaInternal(gpa, encoded, premultiply, max_dim, false);
            defer fallback.deinit(gpa);

            const step = computeDownscaleStep(w, h, max_dim);
            const exp_w = (w + step - 1) / step;
            const exp_h = (h + step - 1) / step;
            try std.testing.expectEqual(exp_w, fast.width);
            try std.testing.expectEqual(exp_h, fast.height);
            try std.testing.expect(fast.width <= max_dim and fast.height <= max_dim);
            try std.testing.expectEqual(fast.width, fallback.width);
            try std.testing.expectEqual(fast.height, fallback.height);
            try std.testing.expectEqualSlices(u8, fast.pixels, fallback.pixels);

            var full = try decodeRgba(gpa, encoded, premultiply);
            defer full.deinit(gpa);
            for (0..@as(usize, exp_h)) |oy| {
                for (0..@as(usize, exp_w)) |ox| {
                    var sums = [4]u32{ 0, 0, 0, 0 };
                    var count: u32 = 0;
                    const y0 = oy * step;
                    const y1 = @min(@as(usize, h), y0 + step);
                    const x0 = ox * step;
                    const x1 = @min(@as(usize, w), x0 + step);
                    for (y0..y1) |sy| {
                        for (x0..x1) |sx| {
                            const si = (sy * @as(usize, w) + sx) * 4;
                            for (0..4) |c| sums[c] += full.pixels[si + c];
                            count += 1;
                        }
                    }
                    const di = (oy * @as(usize, exp_w) + ox) * 4;
                    for (0..4) |c| {
                        const expected: u8 = @intCast((sums[c] + count / 2) / count);
                        try std.testing.expectEqual(expected, fast.pixels[di + c]);
                    }
                }
            }

            try std.testing.expectEqual(@as(u32, 2), computeDownscaleStep(4096, 4096, 2048));
            try std.testing.expectEqual(@as(u32, 1), computeDownscaleStep(2048, 2048, 2048));
        }
    }.property, .{});
}
