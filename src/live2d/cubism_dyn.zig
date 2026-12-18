const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");
const core_dynlib = @import("../core/mod.zig").dynlib;
const DynLib = core_dynlib.DynLib;
const sdk_assets = @import("sdk_assets.zig");

extern "c" fn fflush(stream: ?*anyopaque) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn dlopen(filename: ?[*:0]const u8, flags: c_int) ?*anyopaque;

var libm_preloaded: std.atomic.Value(bool) = .init(false);

fn ensureGlobalLibm() void {
    if (comptime builtin.os.tag != .linux or !builtin.link_libc) return;
    if (libm_preloaded.load(.acquire)) return;
    const rtld_lazy: c_int = 0x00001;
    const rtld_global: c_int = 0x00100;
    _ = dlopen("libm.so.6", rtld_lazy | rtld_global);
    libm_preloaded.store(true, .release);
}

pub const csm_alignof_moc: usize = 64;
pub const csm_alignof_model: usize = 16;

pub const CsmVector2 = extern struct {
    x: f32,
    y: f32,
};

pub const CsmVector4 = extern struct {
    x: f32,
    y: f32,
    z: f32,
    w: f32,
};

pub const CanvasInfo = struct {
    width: f32 = 2.0,
    height: f32 = 2.0,
    origin_x: f32 = 1.0,
    origin_y: f32 = 1.0,
    pixels_per_unit: f32 = 1.0,
};

pub const CsmMoc = opaque {};
pub const CsmModel = opaque {};
pub const CsmVersion = u32;
pub const CsmLogFunction = ?*const fn (message: [*:0]const u8) callconv(.c) void;

pub const constant_flags = struct {
    pub const blend_additive: u8 = 1 << 0;
    pub const blend_multiplicative: u8 = 1 << 1;
    pub const is_double_sided: u8 = 1 << 2;
    pub const is_inverted_mask: u8 = 1 << 3;
};

pub const dynamic_flags = struct {
    pub const is_visible: u8 = 1 << 0;
    pub const visibility_did_change: u8 = 1 << 1;
    pub const opacity_did_change: u8 = 1 << 2;
    pub const draw_order_did_change: u8 = 1 << 3;
    pub const render_order_did_change: u8 = 1 << 4;
    pub const vertex_positions_did_change: u8 = 1 << 5;
};

pub const LoadError = error{
    CubismCoreLibraryNotFound,
    CubismCoreSymbolMissing,
    InvalidMocConsistency,
    MocReviveFailed,
    ModelInitializeFailed,
    ModelBufferTooSmall,
};

pub const LoadStatus = enum {
    loaded,
    library_not_found,
    symbol_missing,
};

pub const LoadDiagnostics = struct {
    status: LoadStatus = .library_not_found,
    missing_symbol: ?[]const u8 = null,
    attempted_count: usize = 0,
    version: CsmVersion = 0,
    loaded_path_buf: [512]u8 = @splat(0),
    loaded_path_len: usize = 0,

    pub fn loadedPath(self: *const LoadDiagnostics) []const u8 {
        const len = @min(self.loaded_path_len, self.loaded_path_buf.len);
        return self.loaded_path_buf[0..len];
    }

    pub fn setLoadedPath(self: *LoadDiagnostics, path: []const u8) void {
        const len = @min(path.len, self.loaded_path_buf.len);
        if (len > 0) {
            @memcpy(self.loaded_path_buf[0..len], path[0..len]);
        }
        self.loaded_path_len = len;
    }
};

pub fn formatCubismVersion(ver: CsmVersion, buf: []u8) []const u8 {
    if (ver == 0) return "unknown";
    const major = (ver >> 24) & 0xFF;
    const minor = (ver >> 16) & 0xFF;
    const patch = ver & 0xFFFF;
    return std.fmt.bufPrint(buf, "{d}.{d}.{d} (0x{X:0>8})", .{ major, minor, patch, ver }) catch "unknown";
}

pub const default_candidates = core_dynlib.sharedLibraryCandidates(
    builtin.os.tag,
    builtin.abi,
    "Live2DCubismCore",
    null,
);

pub const OpenOptions = struct {
    explicit_path: ?[]const u8 = null,
    gpa: ?std.mem.Allocator = null,
    io: ?std.Io = null,
    environ_map: ?*const std.process.Environ.Map = null,
};

pub const Api = struct {
    csmGetVersion: *const fn () callconv(.c) CsmVersion,
    csmGetLatestMocVersion: ?*const fn () callconv(.c) u32 = null,
    csmGetMocVersion: ?*const fn (address: *const anyopaque, size: u32) callconv(.c) u32 = null,
    csmHasMocConsistency: ?*const fn (address: *const anyopaque, size: u32) callconv(.c) c_int = null,
    csmReviveMocInPlace: *const fn (address: *anyopaque, size: u32) callconv(.c) ?*CsmMoc,
    csmGetSizeofModel: *const fn (moc: *const CsmMoc) callconv(.c) u32,
    csmInitializeModelInPlace: *const fn (moc: *const CsmMoc, address: *anyopaque, size: u32) callconv(.c) ?*CsmModel,
    csmUpdateModel: *const fn (model: *CsmModel) callconv(.c) void,
    csmReadCanvasInfo: ?*const fn (
        model: *const CsmModel,
        out_size_in_pixels: *CsmVector2,
        out_origin_in_pixels: *CsmVector2,
        out_pixels_per_unit: *f32,
    ) callconv(.c) void = null,
    csmGetParameterCount: *const fn (model: *const CsmModel) callconv(.c) c_int,
    csmGetParameterIds: *const fn (model: *const CsmModel) callconv(.c) [*]const [*:0]const u8,
    csmGetParameterMinimumValues: *const fn (model: *const CsmModel) callconv(.c) [*]const f32,
    csmGetParameterMaximumValues: *const fn (model: *const CsmModel) callconv(.c) [*]const f32,
    csmGetParameterDefaultValues: *const fn (model: *const CsmModel) callconv(.c) [*]const f32,
    csmGetParameterValues: *const fn (model: *CsmModel) callconv(.c) [*]f32,
    csmGetPartCount: ?*const fn (model: *const CsmModel) callconv(.c) c_int = null,
    csmGetPartIds: ?*const fn (model: *const CsmModel) callconv(.c) [*]const [*:0]const u8 = null,
    csmGetPartOpacities: ?*const fn (model: *CsmModel) callconv(.c) [*]f32 = null,
    csmGetDrawableCount: *const fn (model: *const CsmModel) callconv(.c) c_int,
    csmGetDrawableIds: *const fn (model: *const CsmModel) callconv(.c) [*]const [*:0]const u8,
    csmGetDrawableConstantFlags: ?*const fn (model: *const CsmModel) callconv(.c) [*]const u8 = null,
    csmGetDrawableDynamicFlags: ?*const fn (model: *const CsmModel) callconv(.c) [*]const u8 = null,
    csmGetDrawableTextureIndices: *const fn (model: *const CsmModel) callconv(.c) [*]const c_int,
    csmGetDrawableDrawOrders: *const fn (model: *const CsmModel) callconv(.c) [*]const c_int,
    csmGetDrawableRenderOrders: *const fn (model: *const CsmModel) callconv(.c) [*]const c_int,
    csmGetDrawableOpacities: *const fn (model: *const CsmModel) callconv(.c) [*]const f32,
    csmGetDrawableMaskCounts: ?*const fn (model: *const CsmModel) callconv(.c) [*]const c_int = null,
    csmGetDrawableMasks: ?*const fn (model: *const CsmModel) callconv(.c) [*]const [*]const c_int = null,
    csmGetDrawableVertexCounts: *const fn (model: *const CsmModel) callconv(.c) [*]const c_int,
    csmGetDrawableVertexPositions: *const fn (model: *const CsmModel) callconv(.c) [*]const [*]const CsmVector2,
    csmGetDrawableVertexUvs: *const fn (model: *const CsmModel) callconv(.c) [*]const [*]const CsmVector2,
    csmGetDrawableIndexCounts: *const fn (model: *const CsmModel) callconv(.c) [*]const c_int,
    csmGetDrawableIndices: *const fn (model: *const CsmModel) callconv(.c) [*]const [*]const u16,
    csmGetDrawableMultiplyColors: ?*const fn (model: *const CsmModel) callconv(.c) [*]const CsmVector4 = null,
    csmGetDrawableScreenColors: ?*const fn (model: *const CsmModel) callconv(.c) [*]const CsmVector4 = null,
    csmResetDrawableDynamicFlags: ?*const fn (model: *CsmModel) callconv(.c) void = null,
    csmSetLogFunction: ?*const fn (handler: CsmLogFunction) callconv(.c) void = null,
};

fn silentCubismLog(_: [*:0]const u8) callconv(.c) void {}

fn reviveMocSilently(api: *const Api, address: *anyopaque, size: u32) ?*CsmMoc {
    if (builtin.os.tag == .windows) {
        return api.csmReviveMocInPlace(address, size);
    }
    _ = fflush(null);
    const saved_stdout = std.c.dup(1);
    if (saved_stdout < 0) {
        return api.csmReviveMocInPlace(address, size);
    }
    defer {
        _ = fflush(null);
        _ = std.c.dup2(saved_stdout, 1);
        _ = close(saved_stdout);
    }
    const dev_null = std.c.open("/dev/null", .{ .ACCMODE = .WRONLY }, @as(std.c.mode_t, 0));
    if (dev_null >= 0) {
        _ = std.c.dup2(dev_null, 1);
        _ = close(dev_null);
    }
    return api.csmReviveMocInPlace(address, size);
}

pub const Library = struct {
    dynlib: DynLib,
    api: Api,

    pub fn open(explicit_path: ?[]const u8, diagnostics: ?*LoadDiagnostics) LoadError!Library {
        return openOptions(.{ .explicit_path = explicit_path }, diagnostics);
    }

    pub fn openOptions(options: OpenOptions, diagnostics: ?*LoadDiagnostics) LoadError!Library {
        ensureGlobalLibm();
        var diag: LoadDiagnostics = .{};
        defer if (diagnostics) |out| {
            out.* = diag;
        };

        const backing_alloc = options.gpa orelse std.heap.page_allocator;
        var arena_state = std.heap.ArenaAllocator.init(backing_alloc);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        if (options.explicit_path) |path| {
            if (path.len > 0) {
                const opened = tryOpenFileOrDirCandidates(arena, path, &diag) orelse {
                    diag.status = .library_not_found;
                    return LoadError.CubismCoreLibraryNotFound;
                };
                return finalizeOpenedLibrary(opened, &diag);
            }
        }

        if (sdk_assets.getEnvVar(options.environ_map, "PUPPET_CUBISM_PATH")) |env_path| {
            const trimmed = std.mem.trim(u8, env_path, " \t\r\n");
            if (trimmed.len > 0) {
                if (tryOpenFileOrDirCandidates(arena, trimmed, &diag)) |opened| {
                    return finalizeOpenedLibrary(opened, &diag);
                }
            }
        }

        const local_asset_dir = std.fs.path.join(arena, &.{ "assets", "live2d" }) catch null;
        if (local_asset_dir) |dir| {
            if (tryOpenDirCandidates(arena, dir, &diag)) |opened| {
                return finalizeOpenedLibrary(opened, &diag);
            }
        }

        if (options.io) |io| {
            if (std.process.executableDirPathAlloc(io, arena)) |exe_dir| {
                const rel_dirs = [_][]const []const u8{
                    &.{ exe_dir, "assets", "live2d" },
                    &.{ exe_dir, "..", "assets", "live2d" },
                    &.{ exe_dir, "..", "..", "assets", "live2d" },
                };
                for (rel_dirs) |parts| {
                    if (std.fs.path.resolve(arena, parts)) |resolved_dir| {
                        if (tryOpenDirCandidates(arena, resolved_dir, &diag)) |opened| {
                            return finalizeOpenedLibrary(opened, &diag);
                        }
                    } else |_| {}
                }
            } else |_| {}
        }

        if (sdk_assets.collectUserLive2dDirsAlloc(arena, builtin.os.tag, options.environ_map)) |user_dirs| {
            for (user_dirs) |dir| {
                if (tryOpenDirCandidates(arena, dir, &diag)) |opened| {
                    return finalizeOpenedLibrary(opened, &diag);
                }
            }
        } else |_| {}

        const SysLoaded = struct {
            library: Library,
            path_buf: [512]u8 = @splat(0),
            path_len: usize = 0,
        };
        const SysOpenErr = error{ LibraryNotFound, SymbolMissing };
        const sys_helper = struct {
            fn openCandidate(cand_path: []const u8) SysOpenErr!SysLoaded {
                var dyn = DynLib.open(cand_path) catch return error.LibraryNotFound;
                errdefer dyn.close();
                var local_diag: LoadDiagnostics = .{};
                const api = resolveApi(&dyn, &local_diag) catch return error.SymbolMissing;
                if (api.csmSetLogFunction) |set_log| {
                    set_log(&silentCubismLog);
                }
                var out: SysLoaded = .{
                    .library = .{
                        .dynlib = dyn,
                        .api = api,
                    },
                };
                const plen = @min(cand_path.len, out.path_buf.len);
                if (plen > 0) {
                    @memcpy(out.path_buf[0..plen], cand_path[0..plen]);
                }
                out.path_len = plen;
                return out;
            }
        };

        diag.attempted_count += 1;
        if (core_dynlib.loadSystemLibrary(
            SysLoaded,
            SysOpenErr,
            default_candidates,
            .{
                .gpa = options.gpa,
                .io = options.io,
                .environ_map = options.environ_map,
            },
            sys_helper.openCandidate,
        )) |loaded| {
            diag.status = .loaded;
            diag.version = loaded.library.api.csmGetVersion();
            diag.setLoadedPath(loaded.path_buf[0..loaded.path_len]);
            return loaded.library;
        } else |err| switch (err) {
            error.SymbolMissing => {
                diag.status = .symbol_missing;
                return LoadError.CubismCoreSymbolMissing;
            },
            error.LibraryNotFound => {
                diag.status = .library_not_found;
                return LoadError.CubismCoreLibraryNotFound;
            },
        }
    }

    pub fn close(self: *Library) void {
        self.dynlib.close();
    }

    pub fn version(self: *const Library) CsmVersion {
        return self.api.csmGetVersion();
    }
};

fn finalizeOpenedLibrary(opened: DynLib, diag: *LoadDiagnostics) LoadError!Library {
    var lib = opened;
    errdefer lib.close();

    const api = resolveApi(&lib, diag) catch |err| {
        diag.status = .symbol_missing;
        diag.loaded_path_len = 0;
        return err;
    };
    if (api.csmSetLogFunction) |set_log| {
        set_log(&silentCubismLog);
    }
    diag.status = .loaded;
    diag.version = api.csmGetVersion();
    return .{
        .dynlib = lib,
        .api = api,
    };
}

fn tryOpenDirCandidates(
    arena: std.mem.Allocator,
    dir: []const u8,
    diag: *LoadDiagnostics,
) ?DynLib {
    for (default_candidates) |cand| {
        const joined = std.fs.path.join(arena, &.{ dir, cand }) catch continue;
        diag.attempted_count += 1;
        if (DynLib.open(joined)) |lib| {
            diag.setLoadedPath(joined);
            return lib;
        } else |_| {}
    }
    return null;
}

fn tryOpenFileOrDirCandidates(
    arena: std.mem.Allocator,
    path: []const u8,
    diag: *LoadDiagnostics,
) ?DynLib {
    diag.attempted_count += 1;
    if (DynLib.open(path)) |lib| {
        diag.setLoadedPath(path);
        return lib;
    } else |_| {}
    return tryOpenDirCandidates(arena, path, diag);
}

fn resolveSymbol(
    lib: *DynLib,
    comptime T: type,
    comptime name: [:0]const u8,
    diag: *LoadDiagnostics,
) LoadError!T {
    return lib.lookup(T, name) orelse {
        diag.missing_symbol = name;
        return LoadError.CubismCoreSymbolMissing;
    };
}

fn resolveApi(lib: *DynLib, diag: *LoadDiagnostics) LoadError!Api {
    return .{
        .csmGetVersion = try resolveSymbol(lib, *const fn () callconv(.c) CsmVersion, "csmGetVersion", diag),
        .csmGetLatestMocVersion = lib.lookup(*const fn () callconv(.c) u32, "csmGetLatestMocVersion"),
        .csmGetMocVersion = lib.lookup(*const fn (*const anyopaque, u32) callconv(.c) u32, "csmGetMocVersion"),
        .csmHasMocConsistency = lib.lookup(*const fn (*const anyopaque, u32) callconv(.c) c_int, "csmHasMocConsistency"),
        .csmReviveMocInPlace = try resolveSymbol(lib, *const fn (*anyopaque, u32) callconv(.c) ?*CsmMoc, "csmReviveMocInPlace", diag),
        .csmGetSizeofModel = try resolveSymbol(lib, *const fn (*const CsmMoc) callconv(.c) u32, "csmGetSizeofModel", diag),
        .csmInitializeModelInPlace = try resolveSymbol(lib, *const fn (*const CsmMoc, *anyopaque, u32) callconv(.c) ?*CsmModel, "csmInitializeModelInPlace", diag),
        .csmUpdateModel = try resolveSymbol(lib, *const fn (*CsmModel) callconv(.c) void, "csmUpdateModel", diag),
        .csmReadCanvasInfo = lib.lookup(
            *const fn (*const CsmModel, *CsmVector2, *CsmVector2, *f32) callconv(.c) void,
            "csmReadCanvasInfo",
        ),
        .csmGetParameterCount = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) c_int, "csmGetParameterCount", diag),
        .csmGetParameterIds = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const [*:0]const u8, "csmGetParameterIds", diag),
        .csmGetParameterMinimumValues = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const f32, "csmGetParameterMinimumValues", diag),
        .csmGetParameterMaximumValues = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const f32, "csmGetParameterMaximumValues", diag),
        .csmGetParameterDefaultValues = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const f32, "csmGetParameterDefaultValues", diag),
        .csmGetParameterValues = try resolveSymbol(lib, *const fn (*CsmModel) callconv(.c) [*]f32, "csmGetParameterValues", diag),
        .csmGetPartCount = lib.lookup(*const fn (*const CsmModel) callconv(.c) c_int, "csmGetPartCount"),
        .csmGetPartIds = lib.lookup(*const fn (*const CsmModel) callconv(.c) [*]const [*:0]const u8, "csmGetPartIds"),
        .csmGetPartOpacities = lib.lookup(*const fn (*CsmModel) callconv(.c) [*]f32, "csmGetPartOpacities"),
        .csmGetDrawableCount = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) c_int, "csmGetDrawableCount", diag),
        .csmGetDrawableIds = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const [*:0]const u8, "csmGetDrawableIds", diag),
        .csmGetDrawableConstantFlags = lib.lookup(*const fn (*const CsmModel) callconv(.c) [*]const u8, "csmGetDrawableConstantFlags"),
        .csmGetDrawableDynamicFlags = lib.lookup(*const fn (*const CsmModel) callconv(.c) [*]const u8, "csmGetDrawableDynamicFlags"),
        .csmGetDrawableTextureIndices = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const c_int, "csmGetDrawableTextureIndices", diag),
        .csmGetDrawableDrawOrders = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const c_int, "csmGetDrawableDrawOrders", diag),
        .csmGetDrawableRenderOrders = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const c_int, "csmGetDrawableRenderOrders", diag),
        .csmGetDrawableOpacities = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const f32, "csmGetDrawableOpacities", diag),
        .csmGetDrawableMaskCounts = lib.lookup(*const fn (*const CsmModel) callconv(.c) [*]const c_int, "csmGetDrawableMaskCounts"),
        .csmGetDrawableMasks = lib.lookup(*const fn (*const CsmModel) callconv(.c) [*]const [*]const c_int, "csmGetDrawableMasks"),
        .csmGetDrawableVertexCounts = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const c_int, "csmGetDrawableVertexCounts", diag),
        .csmGetDrawableVertexPositions = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const [*]const CsmVector2, "csmGetDrawableVertexPositions", diag),
        .csmGetDrawableVertexUvs = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const [*]const CsmVector2, "csmGetDrawableVertexUvs", diag),
        .csmGetDrawableIndexCounts = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const c_int, "csmGetDrawableIndexCounts", diag),
        .csmGetDrawableIndices = try resolveSymbol(lib, *const fn (*const CsmModel) callconv(.c) [*]const [*]const u16, "csmGetDrawableIndices", diag),
        .csmGetDrawableMultiplyColors = lib.lookup(*const fn (*const CsmModel) callconv(.c) [*]const CsmVector4, "csmGetDrawableMultiplyColors"),
        .csmGetDrawableScreenColors = lib.lookup(*const fn (*const CsmModel) callconv(.c) [*]const CsmVector4, "csmGetDrawableScreenColors"),
        .csmResetDrawableDynamicFlags = lib.lookup(*const fn (*CsmModel) callconv(.c) void, "csmResetDrawableDynamicFlags"),
        .csmSetLogFunction = lib.lookup(*const fn (CsmLogFunction) callconv(.c) void, "csmSetLogFunction"),
    };
}

pub const CubismModel = struct {
    api: *const Api,
    moc_buf: []align(csm_alignof_moc) u8,
    model_buf: []align(csm_alignof_model) u8,
    moc: *CsmMoc,
    model: *CsmModel,

    pub fn initFromMocBytes(gpa: std.mem.Allocator, api: *const Api, moc_bytes: []const u8) !CubismModel {
        if (moc_bytes.len == 0 or moc_bytes.len > std.math.maxInt(u32)) {
            return LoadError.InvalidMocConsistency;
        }
        const moc_align: std.mem.Alignment = comptime .fromByteUnits(csm_alignof_moc);
        const moc_buf = try gpa.alignedAlloc(u8, moc_align, moc_bytes.len);
        errdefer gpa.free(moc_buf);
        @memcpy(moc_buf, moc_bytes);

        const size_u32: u32 = @intCast(moc_buf.len);
        if (api.csmHasMocConsistency) |check_fn| {
            if (check_fn(moc_buf.ptr, size_u32) == 0) {
                return LoadError.InvalidMocConsistency;
            }
        }

        const moc = reviveMocSilently(api, moc_buf.ptr, size_u32) orelse {
            return LoadError.MocReviveFailed;
        };

        const model_size = api.csmGetSizeofModel(moc);
        if (model_size == 0) return LoadError.ModelBufferTooSmall;

        const model_align: std.mem.Alignment = comptime .fromByteUnits(csm_alignof_model);
        const model_buf = try gpa.alignedAlloc(u8, model_align, model_size);
        errdefer gpa.free(model_buf);

        const model = api.csmInitializeModelInPlace(moc, model_buf.ptr, model_size) orelse {
            return LoadError.ModelInitializeFailed;
        };

        return .{
            .api = api,
            .moc_buf = moc_buf,
            .model_buf = model_buf,
            .moc = moc,
            .model = model,
        };
    }

    pub fn deinit(self: *CubismModel, gpa: std.mem.Allocator) void {
        gpa.free(self.model_buf);
        gpa.free(self.moc_buf);
    }

    pub fn update(self: *CubismModel) void {
        self.api.csmUpdateModel(self.model);
        if (self.api.csmResetDrawableDynamicFlags) |reset_fn| {
            reset_fn(self.model);
        }
    }

    pub fn parameterCount(self: *const CubismModel) usize {
        const c = self.api.csmGetParameterCount(self.model);
        return if (c > 0) @intCast(c) else 0;
    }

    pub fn findParameterIndex(self: *const CubismModel, id: []const u8) ?usize {
        const count = self.parameterCount();
        const ids = self.api.csmGetParameterIds(self.model);
        for (0..count) |i| {
            const c_str = std.mem.span(ids[i]);
            if (std.mem.eql(u8, c_str, id)) return i;
        }
        return null;
    }

    pub fn getParameterDefaultById(self: *const CubismModel, id: []const u8) f32 {
        const idx = self.findParameterIndex(id) orelse return 0.0;
        return self.api.csmGetParameterDefaultValues(self.model)[idx];
    }

    pub fn getParameterById(self: *const CubismModel, id: []const u8) f32 {
        const idx = self.findParameterIndex(id) orelse return 0.0;
        return self.api.csmGetParameterValues(@constCast(self.model))[idx];
    }

    pub fn setParameterById(self: *CubismModel, id: []const u8, value: f32) void {
        const idx = self.findParameterIndex(id) orelse return;
        const min_v = self.api.csmGetParameterMinimumValues(self.model)[idx];
        const max_v = self.api.csmGetParameterMaximumValues(self.model)[idx];
        const safe = if (std.math.isFinite(value)) @max(min_v, @min(max_v, value)) else self.api.csmGetParameterDefaultValues(self.model)[idx];
        self.api.csmGetParameterValues(self.model)[idx] = safe;
    }

    pub fn drawableCount(self: *const CubismModel) usize {
        const c = self.api.csmGetDrawableCount(self.model);
        return if (c > 0) @intCast(c) else 0;
    }

    pub fn drawableIsVisible(self: *const CubismModel, idx: usize) bool {
        if (self.api.csmGetDrawableDynamicFlags) |flags_fn| {
            return (flags_fn(self.model)[idx] & dynamic_flags.is_visible) != 0;
        }
        return true;
    }

    pub fn drawableConstantFlags(self: *const CubismModel, idx: usize) u8 {
        if (self.api.csmGetDrawableConstantFlags) |flags_fn| {
            return flags_fn(self.model)[idx];
        }
        return 0;
    }

    pub fn drawableTextureIndex(self: *const CubismModel, idx: usize) u32 {
        const ti = self.api.csmGetDrawableTextureIndices(self.model)[idx];
        return if (ti >= 0) @intCast(ti) else 0;
    }

    pub fn drawableRenderOrder(self: *const CubismModel, idx: usize) i32 {
        return @intCast(self.api.csmGetDrawableRenderOrders(self.model)[idx]);
    }

    pub fn drawableOpacity(self: *const CubismModel, idx: usize) f32 {
        return self.api.csmGetDrawableOpacities(self.model)[idx];
    }

    pub fn drawablePositions(self: *const CubismModel, idx: usize) []const CsmVector2 {
        const n = self.api.csmGetDrawableVertexCounts(self.model)[idx];
        if (n <= 0) return &.{};
        return self.api.csmGetDrawableVertexPositions(self.model)[idx][0..@intCast(n)];
    }

    pub fn drawableUvs(self: *const CubismModel, idx: usize) []const CsmVector2 {
        const n = self.api.csmGetDrawableVertexCounts(self.model)[idx];
        if (n <= 0) return &.{};
        return self.api.csmGetDrawableVertexUvs(self.model)[idx][0..@intCast(n)];
    }

    pub fn drawableIndices(self: *const CubismModel, idx: usize) []const u16 {
        const n = self.api.csmGetDrawableIndexCounts(self.model)[idx];
        if (n <= 0) return &.{};
        return self.api.csmGetDrawableIndices(self.model)[idx][0..@intCast(n)];
    }

    pub fn readCanvasInfo(self: *const CubismModel) CanvasInfo {
        const read_fn = self.api.csmReadCanvasInfo orelse return .{};
        var size: CsmVector2 = .{ .x = 0.0, .y = 0.0 };
        var origin: CsmVector2 = .{ .x = 0.0, .y = 0.0 };
        var ppu: f32 = 0.0;
        read_fn(self.model, &size, &origin, &ppu);
        if (!std.math.isFinite(ppu) or ppu <= 0.0) return .{};
        if (!std.math.isFinite(size.x) or !std.math.isFinite(size.y) or size.x <= 0.0 or size.y <= 0.0) return .{};
        return .{
            .width = size.x / ppu,
            .height = size.y / ppu,
            .origin_x = origin.x / ppu,
            .origin_y = origin.y / ppu,
            .pixels_per_unit = ppu,
        };
    }

    pub fn resetParametersToDefault(self: *CubismModel) void {
        const count = self.parameterCount();
        const defaults = self.api.csmGetParameterDefaultValues(self.model);
        const values = self.api.csmGetParameterValues(self.model);
        for (0..count) |i| {
            values[i] = defaults[i];
        }
    }

    pub fn parameterValuesSlice(self: *CubismModel) []f32 {
        const count = self.parameterCount();
        if (count == 0) return &.{};
        return self.api.csmGetParameterValues(self.model)[0..count];
    }

    pub fn parameterMinSlice(self: *const CubismModel) []const f32 {
        const count = self.parameterCount();
        if (count == 0) return &.{};
        return self.api.csmGetParameterMinimumValues(self.model)[0..count];
    }

    pub fn parameterMaxSlice(self: *const CubismModel) []const f32 {
        const count = self.parameterCount();
        if (count == 0) return &.{};
        return self.api.csmGetParameterMaximumValues(self.model)[0..count];
    }

    pub fn parameterDefaultSlice(self: *const CubismModel) []const f32 {
        const count = self.parameterCount();
        if (count == 0) return &.{};
        return self.api.csmGetParameterDefaultValues(self.model)[0..count];
    }

    pub fn partCount(self: *const CubismModel) usize {
        const count_fn = self.api.csmGetPartCount orelse return 0;
        const c = count_fn(self.model);
        return if (c > 0) @intCast(c) else 0;
    }

    pub fn findPartIndex(self: *const CubismModel, id: []const u8) ?usize {
        const ids_fn = self.api.csmGetPartIds orelse return null;
        const count = self.partCount();
        const ids = ids_fn(self.model);
        for (0..count) |i| {
            const c_str = std.mem.span(ids[i]);
            if (std.mem.eql(u8, c_str, id)) return i;
        }
        return null;
    }

    pub fn getPartOpacityById(self: *const CubismModel, id: []const u8) f32 {
        const op_fn = self.api.csmGetPartOpacities orelse return 0.0;
        const idx = self.findPartIndex(id) orelse return 0.0;
        return op_fn(@constCast(self.model))[idx];
    }

    pub fn setPartOpacityById(self: *CubismModel, id: []const u8, opacity: f32) void {
        const op_fn = self.api.csmGetPartOpacities orelse return;
        const idx = self.findPartIndex(id) orelse return;
        const clamped = if (std.math.isFinite(opacity)) @max(@as(f32, 0.0), @min(@as(f32, 1.0), opacity)) else 0.0;
        op_fn(self.model)[idx] = clamped;
    }

    pub fn drawableMasks(self: *const CubismModel, idx: usize) []const c_int {
        const counts_fn = self.api.csmGetDrawableMaskCounts orelse return &.{};
        const masks_fn = self.api.csmGetDrawableMasks orelse return &.{};
        const n = counts_fn(self.model)[idx];
        if (n <= 0) return &.{};
        return masks_fn(self.model)[idx][0..@intCast(n)];
    }

    pub fn drawableMultiplyColor(self: *const CubismModel, idx: usize) CsmVector4 {
        const color_fn = self.api.csmGetDrawableMultiplyColors orelse {
            return .{ .x = 1.0, .y = 1.0, .z = 1.0, .w = 1.0 };
        };
        const c = color_fn(self.model)[idx];
        if (!std.math.isFinite(c.x) or !std.math.isFinite(c.y) or !std.math.isFinite(c.z) or !std.math.isFinite(c.w)) {
            return .{ .x = 1.0, .y = 1.0, .z = 1.0, .w = 1.0 };
        }
        return c;
    }

    pub fn drawableScreenColor(self: *const CubismModel, idx: usize) CsmVector4 {
        const color_fn = self.api.csmGetDrawableScreenColors orelse {
            return .{ .x = 0.0, .y = 0.0, .z = 0.0, .w = 0.0 };
        };
        const c = color_fn(self.model)[idx];
        if (!std.math.isFinite(c.x) or !std.math.isFinite(c.y) or !std.math.isFinite(c.z) or !std.math.isFinite(c.w)) {
            return .{ .x = 0.0, .y = 0.0, .z = 0.0, .w = 0.0 };
        }
        return c;
    }
};

test "missing proprietary CubismCore library returns structured LoadError without crashing" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var diag: LoadDiagnostics = .{};
            const use_explicit = smith.value(bool);
            const path: ?[]const u8 = if (use_explicit) "/nonexistent/path/libLive2DCubismCore.so" else null;
            if (Library.open(path, &diag)) |lib_val| {
                var lib = lib_val;
                defer lib.close();
                try std.testing.expectEqual(LoadStatus.loaded, diag.status);
                try std.testing.expect(lib.version() > 0);
            } else |err| {
                try std.testing.expectEqual(LoadError.CubismCoreLibraryNotFound, err);
                try std.testing.expectEqual(LoadStatus.library_not_found, diag.status);
                try std.testing.expect(diag.attempted_count >= 1);
            }
            try std.testing.expectEqual(@as(usize, 8), @sizeOf(CsmVector2));
            try std.testing.expectEqual(@as(usize, 16), @sizeOf(CsmVector4));
        }
    }.property, .{});
}
