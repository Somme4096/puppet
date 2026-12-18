const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");

pub const DynLib = if (builtin.os.tag == .windows) WindowsDynLib else std.DynLib;

pub const WindowsDynLib = struct {
    const windows = std.os.windows;
    const max_utf16_path = 4096;

    extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) ?windows.HMODULE;
    extern "kernel32" fn FreeLibrary(hLibModule: windows.HMODULE) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn GetProcAddress(hModule: windows.HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?windows.FARPROC;

    pub const Error = error{
        FileNotFound,
        NameTooLong,
    };

    handle: windows.HMODULE,

    pub fn open(path: []const u8) Error!WindowsDynLib {
        var wbuf: [max_utf16_path:0]u16 = undefined;
        const wlen = encodeWidePath(path, &wbuf) catch return error.NameTooLong;
        const mod = LoadLibraryW(wbuf[0..wlen :0].ptr) orelse return error.FileNotFound;
        return .{ .handle = mod };
    }

    pub fn openZ(path_c: [*:0]const u8) Error!WindowsDynLib {
        return open(std.mem.span(path_c));
    }

    pub fn close(self: *WindowsDynLib) void {
        _ = FreeLibrary(self.handle);
        self.* = undefined;
    }

    pub fn lookup(self: *WindowsDynLib, comptime T: type, name: [:0]const u8) ?T {
        const proc = GetProcAddress(self.handle, name.ptr) orelse return null;
        return @ptrCast(@alignCast(proc));
    }
};

fn encodeWidePath(path: []const u8, out: []u16) !usize {
    if (out.len == 0) return error.NameTooLong;
    const needed = std.unicode.calcUtf16LeLen(path) catch return error.NameTooLong;
    if (needed >= out.len) return error.NameTooLong;
    const wlen = try std.unicode.utf8ToUtf16Le(out[0..needed], path);
    out[wlen] = 0;
    return wlen;
}

pub fn sharedLibraryCandidates(
    comptime os_tag: std.Target.Os.Tag,
    comptime abi: std.Target.Abi,
    comptime root_name: []const u8,
    comptime major_version: ?[]const u8,
) []const []const u8 {
    const prefix = comptime os_tag.libPrefix(abi);
    const suffix = comptime os_tag.dynamicLibSuffix();
    const unversioned = prefix ++ root_name ++ suffix;
    if (comptime os_tag.isDarwin()) {
        const framework = root_name ++ ".framework/" ++ root_name;
        if (comptime major_version) |maj| {
            return &.{
                prefix ++ root_name ++ "." ++ maj ++ suffix,
                unversioned,
                framework,
            };
        }
        return &.{
            unversioned,
            framework,
        };
    }
    if (comptime os_tag == .windows or os_tag == .uefi) {
        return &.{unversioned};
    }
    if (comptime major_version) |maj| {
        return &.{
            unversioned ++ "." ++ maj,
            unversioned,
        };
    }
    return &.{unversioned};
}

pub const ResolveOptions = struct {
    explicit_path: ?[]const u8 = null,
    env_override_var: ?[:0]const u8 = null,
    pkg_config_name: ?[]const u8 = null,
    brew_formula: ?[]const u8 = null,
    gpa: ?std.mem.Allocator = null,
    io: ?std.Io = null,
    environ_map: ?*const std.process.Environ.Map = null,
};

fn trimDirPath(os_tag: std.Target.Os.Tag, raw_dir: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, raw_dir, " \t\r\n");
    if (trimmed.len == 0) return "";
    if (os_tag == .windows) {
        var end = trimmed.len;
        while (end > 1 and (trimmed[end - 1] == '\\' or trimmed[end - 1] == '/')) {
            if (end == 3 and trimmed[1] == ':') break;
            end -= 1;
        }
        return trimmed[0..end];
    }
    var end = trimmed.len;
    while (end > 1 and trimmed[end - 1] == '/') : (end -= 1) {}
    return trimmed[0..end];
}

fn joinForOs(
    arena: std.mem.Allocator,
    os_tag: std.Target.Os.Tag,
    parts: []const []const u8,
) ![]u8 {
    const sep: u8 = if (os_tag == .windows) '\\' else '/';
    var out: std.ArrayList(u8) = .empty;
    for (parts) |part| {
        if (part.len == 0) continue;
        if (out.items.len > 0) {
            const prev = out.items[out.items.len - 1];
            const prev_sep = prev == sep or (os_tag == .windows and prev == '/');
            const next_sep = part[0] == sep or (os_tag == .windows and part[0] == '/');
            if (!prev_sep and !next_sep) {
                try out.append(arena, sep);
            } else if (prev_sep and next_sep) {
                try out.appendSlice(arena, part[1..]);
                continue;
            }
        }
        try out.appendSlice(arena, part);
    }
    return out.toOwnedSlice(arena);
}

pub fn appendUniqueDir(
    arena: std.mem.Allocator,
    os_tag: std.Target.Os.Tag,
    dirs: *std.ArrayList([]const u8),
    raw_dir: []const u8,
) !void {
    const clean = trimDirPath(os_tag, raw_dir);
    if (clean.len == 0) return;
    for (dirs.items) |existing| {
        if (std.mem.eql(u8, existing, clean)) return;
    }
    try dirs.append(arena, try arena.dupe(u8, clean));
}

pub fn appendPathListDirs(
    arena: std.mem.Allocator,
    os_tag: std.Target.Os.Tag,
    dirs: *std.ArrayList([]const u8),
    list_val: []const u8,
    delimiter: u8,
) !void {
    var it = std.mem.splitScalar(u8, list_val, delimiter);
    while (it.next()) |entry| {
        try appendUniqueDir(arena, os_tag, dirs, entry);
    }
}

pub fn appendPrefixLibDirs(
    arena: std.mem.Allocator,
    os_tag: std.Target.Os.Tag,
    ptr_bits: u16,
    dirs: *std.ArrayList([]const u8),
    raw_prefix: []const u8,
    brew_formula: ?[]const u8,
) !void {
    const prefix = trimDirPath(os_tag, raw_prefix);
    if (prefix.len == 0) return;
    if (os_tag == .windows) {
        const lib_bin = try joinForOs(arena, os_tag, &.{ prefix, "Library", "bin" });
        try appendUniqueDir(arena, os_tag, dirs, lib_bin);
        const bin_dir = try joinForOs(arena, os_tag, &.{ prefix, "bin" });
        try appendUniqueDir(arena, os_tag, dirs, bin_dir);
        return;
    }
    const lib_dir = try joinForOs(arena, os_tag, &.{ prefix, "lib" });
    try appendUniqueDir(arena, os_tag, dirs, lib_dir);
    if (!os_tag.isDarwin() and ptr_bits == 64) {
        const lib64_dir = try joinForOs(arena, os_tag, &.{ prefix, "lib64" });
        try appendUniqueDir(arena, os_tag, dirs, lib64_dir);
    }
    if (brew_formula) |formula| {
        if (formula.len > 0) {
            const opt_lib = try joinForOs(arena, os_tag, &.{ prefix, "opt", formula, "lib" });
            try appendUniqueDir(arena, os_tag, dirs, opt_lib);
        }
    }
}

pub fn collectDerivedDirsFromPath(
    arena: std.mem.Allocator,
    os_tag: std.Target.Os.Tag,
    ptr_bits: u16,
    dirs: *std.ArrayList([]const u8),
    path_val: []const u8,
    delimiter: u8,
    brew_formula: ?[]const u8,
) !void {
    var it = std.mem.splitScalar(u8, path_val, delimiter);
    while (it.next()) |raw_entry| {
        const entry = trimDirPath(os_tag, raw_entry);
        if (entry.len == 0) continue;
        if (os_tag == .windows) {
            try appendUniqueDir(arena, os_tag, dirs, entry);
            continue;
        }
        const base = std.fs.path.basenamePosix(entry);
        if (!std.mem.eql(u8, base, "bin") and !std.mem.eql(u8, base, "sbin")) continue;
        const prefix = std.fs.path.dirnamePosix(entry) orelse continue;
        try appendPrefixLibDirs(arena, os_tag, ptr_bits, dirs, prefix, brew_formula);
        if (std.fs.path.dirnamePosix(prefix)) |parent| {
            if (std.mem.eql(u8, std.fs.path.basenamePosix(parent), "opt")) {
                if (std.fs.path.dirnamePosix(parent)) |root_prefix| {
                    try appendPrefixLibDirs(arena, os_tag, ptr_bits, dirs, root_prefix, brew_formula);
                }
            }
        }
    }
}

pub fn collectPkgConfigDirs(
    arena: std.mem.Allocator,
    os_tag: std.Target.Os.Tag,
    dirs: *std.ArrayList([]const u8),
    parsed: std.zig.PkgConfig.Parsed,
) !void {
    var i: usize = 0;
    while (i < parsed.libs.len) : (i += 1) {
        const arg = parsed.libs[i];
        if (std.mem.eql(u8, arg, "-L")) {
            if (i + 1 < parsed.libs.len) {
                i += 1;
                try appendUniqueDir(arena, os_tag, dirs, parsed.libs[i]);
            }
        } else if (std.mem.cutPrefix(u8, arg, "-L")) |dir| {
            try appendUniqueDir(arena, os_tag, dirs, dir);
        }
    }
    var j: usize = 0;
    while (j < parsed.cflags.len) : (j += 1) {
        if (std.mem.eql(u8, parsed.cflags[j], "-rpath") and j + 1 < parsed.cflags.len) {
            j += 1;
            try appendUniqueDir(arena, os_tag, dirs, parsed.cflags[j]);
        }
    }
}

pub fn collectLdconfigMatches(
    arena: std.mem.Allocator,
    paths: *std.ArrayList([]const u8),
    stdout: []const u8,
    candidates: []const []const u8,
) !void {
    var line_it = std.mem.tokenizeAny(u8, stdout, "\r\n");
    while (line_it.next()) |line| {
        const arrow_idx = std.mem.indexOf(u8, line, "=>") orelse continue;
        const lhs = std.mem.trim(u8, line[0..arrow_idx], " \t");
        const rhs = std.mem.trim(u8, line[arrow_idx + 2 ..], " \t");
        if (rhs.len == 0) continue;
        for (candidates) |cand| {
            if (std.mem.startsWith(u8, lhs, cand)) {
                const rest = lhs[cand.len..];
                if (rest.len == 0 or rest[0] == ' ' or rest[0] == '\t' or rest[0] == '.') {
                    var seen = false;
                    for (paths.items) |existing| {
                        if (std.mem.eql(u8, existing, rhs)) {
                            seen = true;
                            break;
                        }
                    }
                    if (!seen) {
                        try paths.append(arena, try arena.dupe(u8, rhs));
                    }
                    break;
                }
            }
        }
    }
}

fn getEnvVar(environ_map: ?*const std.process.Environ.Map, key: [:0]const u8) ?[]const u8 {
    if (environ_map) |env| {
        return env.get(key);
    }
    if (comptime builtin.link_libc) {
        if (std.c.getenv(key.ptr)) |raw| {
            return std.mem.span(raw);
        }
    }
    return null;
}

fn buildFallbackEnvironMap(arena: std.mem.Allocator) !std.process.Environ.Map {
    var map = std.process.Environ.Map.init(arena);
    const keys = [_][:0]const u8{
        "PATH",
        "HOME",
        "HOMEBREW_PREFIX",
        "CONDA_PREFIX",
        "PREFIX",
        "LIBRARY_PATH",
        "LD_LIBRARY_PATH",
        "DYLD_LIBRARY_PATH",
        "DYLD_FALLBACK_LIBRARY_PATH",
        "DYLD_FRAMEWORK_PATH",
        "DYLD_FALLBACK_FRAMEWORK_PATH",
        "NIX_CFLAGS_COMPILE",
        "NIX_LDFLAGS",
        "NIX_CFLAGS_LINK",
        "C_INCLUDE_PATH",
        "CPLUS_INCLUDE_PATH",
        "PKG_CONFIG",
        "PKG_CONFIG_PATH",
        "SDKROOT",
        "DEVELOPER_DIR",
    };
    for (keys) |key| {
        if (getEnvVar(null, key)) |val| {
            try map.put(key, val);
        }
    }
    return map;
}

fn runToolStdoutAlloc(
    arena: std.mem.Allocator,
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
    argv: []const []const u8,
) ?[]u8 {
    const res = std.process.run(arena, io, .{
        .argv = argv,
        .environ_map = environ_map,
        .create_no_window = true,
        .stdout_limit = .limited(256 * 1024),
        .stderr_limit = .limited(32 * 1024),
    }) catch return null;
    return switch (res.term) {
        .exited => |code| if (code == 0 and res.stdout.len > 0) res.stdout else null,
        else => null,
    };
}

fn tryOpenFileOrDir(
    comptime T: type,
    comptime Err: type,
    arena: std.mem.Allocator,
    path: []const u8,
    candidates: []const []const u8,
    comptime openFn: fn ([]const u8) Err!T,
) Err!T {
    if (openFn(path)) |loaded| {
        return loaded;
    } else |err| {
        if (err != error.LibraryNotFound) return err;
    }
    for (candidates) |cand| {
        const joined = joinForOs(arena, builtin.os.tag, &.{ path, cand }) catch continue;
        if (openFn(joined)) |loaded| {
            return loaded;
        } else |err| {
            if (err != error.LibraryNotFound) return err;
        }
    }
    return error.LibraryNotFound;
}

fn tryOpenInDirSlice(
    comptime T: type,
    comptime Err: type,
    arena: std.mem.Allocator,
    dirs: []const []const u8,
    candidates: []const []const u8,
    comptime openFn: fn ([]const u8) Err!T,
) Err!T {
    for (dirs) |dir| {
        for (candidates) |cand| {
            const joined = joinForOs(arena, builtin.os.tag, &.{ dir, cand }) catch continue;
            if (openFn(joined)) |loaded| {
                return loaded;
            } else |err| {
                if (err != error.LibraryNotFound) return err;
            }
        }
    }
    return error.LibraryNotFound;
}

pub fn loadSystemLibrary(
    comptime T: type,
    comptime Err: type,
    candidates: []const []const u8,
    options: ResolveOptions,
    comptime openFn: fn ([]const u8) Err!T,
) Err!T {
    const backing_alloc = options.gpa orelse std.heap.page_allocator;
    var arena_state = std.heap.ArenaAllocator.init(backing_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    if (options.explicit_path) |explicit| {
        if (explicit.len > 0) {
            return tryOpenFileOrDir(T, Err, arena, explicit, candidates, openFn);
        }
    }

    if (options.env_override_var) |env_key| {
        if (getEnvVar(options.environ_map, env_key)) |env_path| {
            if (env_path.len > 0) {
                if (tryOpenFileOrDir(T, Err, arena, env_path, candidates, openFn)) |loaded| {
                    return loaded;
                } else |err| {
                    if (err != error.LibraryNotFound) return err;
                }
            }
        }
    }

    for (candidates) |cand| {
        if (openFn(cand)) |loaded| {
            return loaded;
        } else |err| {
            if (err != error.LibraryNotFound) return err;
        }
    }

    var probed_dirs: std.ArrayList([]const u8) = .empty;
    var cursor: usize = 0;
    const os_tag = builtin.os.tag;
    const ptr_bits: u16 = @bitSizeOf(usize);

    if (options.io) |io| {
        if (std.process.executableDirPathAlloc(io, arena)) |exe_dir| {
            appendUniqueDir(arena, os_tag, &probed_dirs, exe_dir) catch {};
            if (std.fs.path.resolve(arena, &.{ exe_dir, "..", "lib" })) |rel_lib| {
                appendUniqueDir(arena, os_tag, &probed_dirs, rel_lib) catch {};
            } else |_| {}
            if (comptime os_tag.isDarwin()) {
                if (std.fs.path.resolve(arena, &.{ exe_dir, "..", "Frameworks" })) |rel_fw| {
                    appendUniqueDir(arena, os_tag, &probed_dirs, rel_fw) catch {};
                } else |_| {}
            }
            if (tryOpenInDirSlice(T, Err, arena, probed_dirs.items[cursor..], candidates, openFn)) |loaded| {
                return loaded;
            } else |err| {
                if (err != error.LibraryNotFound) return err;
            }
            cursor = probed_dirs.items.len;
        } else |_| {}
    }

    if (comptime os_tag.isDarwin()) {
        const darwin_vars = [_][:0]const u8{
            "DYLD_LIBRARY_PATH",
            "DYLD_FALLBACK_LIBRARY_PATH",
            "DYLD_FRAMEWORK_PATH",
            "DYLD_FALLBACK_FRAMEWORK_PATH",
        };
        for (darwin_vars) |key| {
            if (getEnvVar(options.environ_map, key)) |val| {
                appendPathListDirs(arena, os_tag, &probed_dirs, val, std.fs.path.delimiter) catch {};
            }
        }
    } else if (comptime os_tag != .windows) {
        if (getEnvVar(options.environ_map, "LD_LIBRARY_PATH")) |val| {
            appendPathListDirs(arena, os_tag, &probed_dirs, val, std.fs.path.delimiter) catch {};
        }
    }
    if (getEnvVar(options.environ_map, "LIBRARY_PATH")) |val| {
        appendPathListDirs(arena, os_tag, &probed_dirs, val, std.fs.path.delimiter) catch {};
    }

    const prefix_vars = [_][:0]const u8{
        "HOMEBREW_PREFIX",
        "CONDA_PREFIX",
        "PREFIX",
    };
    for (prefix_vars) |key| {
        if (getEnvVar(options.environ_map, key)) |val| {
            appendPrefixLibDirs(arena, os_tag, ptr_bits, &probed_dirs, val, options.brew_formula) catch {};
        }
    }

    if (getEnvVar(options.environ_map, "PATH")) |path_val| {
        collectDerivedDirsFromPath(
            arena,
            os_tag,
            ptr_bits,
            &probed_dirs,
            path_val,
            std.fs.path.delimiter,
            options.brew_formula,
        ) catch {};
    }

    if (tryOpenInDirSlice(T, Err, arena, probed_dirs.items[cursor..], candidates, openFn)) |loaded| {
        return loaded;
    } else |err| {
        if (err != error.LibraryNotFound) return err;
    }
    cursor = probed_dirs.items.len;

    const io = options.io orelse return error.LibraryNotFound;
    var fallback_env: ?std.process.Environ.Map = null;
    const env_map: *const std.process.Environ.Map = if (options.environ_map) |provided|
        provided
    else blk: {
        fallback_env = buildFallbackEnvironMap(arena) catch return error.LibraryNotFound;
        break :blk &fallback_env.?;
    };

    if (std.zig.system.NativePaths.detect(arena, io, &builtin.target, env_map)) |native_paths| {
        for (native_paths.lib_dirs.items) |d| {
            appendUniqueDir(arena, os_tag, &probed_dirs, d) catch {};
        }
        for (native_paths.rpaths.items) |d| {
            appendUniqueDir(arena, os_tag, &probed_dirs, d) catch {};
        }
        if (comptime os_tag.isDarwin()) {
            for (native_paths.framework_dirs.items) |d| {
                appendUniqueDir(arena, os_tag, &probed_dirs, d) catch {};
            }
        }
        if (tryOpenInDirSlice(T, Err, arena, probed_dirs.items[cursor..], candidates, openFn)) |loaded| {
            return loaded;
        } else |err| {
            if (err != error.LibraryNotFound) return err;
        }
        cursor = probed_dirs.items.len;
    } else |_| {}

    if (options.pkg_config_name) |pkg_name| {
        if (pkg_name.len > 0) {
            const pc_exe = std.zig.PkgConfig.exe(env_map);
            if (runToolStdoutAlloc(arena, io, env_map, &.{ pc_exe, "--libs", pkg_name })) |stdout| {
                if (std.zig.PkgConfig.parse(arena, stdout)) |parsed| {
                    collectPkgConfigDirs(arena, os_tag, &probed_dirs, parsed) catch {};
                    if (tryOpenInDirSlice(T, Err, arena, probed_dirs.items[cursor..], candidates, openFn)) |loaded| {
                        return loaded;
                    } else |err| {
                        if (err != error.LibraryNotFound) return err;
                    }
                    cursor = probed_dirs.items.len;
                } else |_| {}
            }
        }
    }

    if (comptime os_tag != .windows) {
        if (options.brew_formula) |formula| {
            if (formula.len > 0) {
                if (runToolStdoutAlloc(arena, io, env_map, &.{ "brew", "--prefix", formula })) |out| {
                    appendPrefixLibDirs(arena, os_tag, ptr_bits, &probed_dirs, out, null) catch {};
                }
            }
            if (runToolStdoutAlloc(arena, io, env_map, &.{ "brew", "--prefix" })) |out| {
                appendPrefixLibDirs(arena, os_tag, ptr_bits, &probed_dirs, out, formula) catch {};
            }
            if (tryOpenInDirSlice(T, Err, arena, probed_dirs.items[cursor..], candidates, openFn)) |loaded| {
                return loaded;
            } else |err| {
                if (err != error.LibraryNotFound) return err;
            }
            cursor = probed_dirs.items.len;
        }

        if (comptime !os_tag.isDarwin()) {
            if (runToolStdoutAlloc(arena, io, env_map, &.{ "ldconfig", "-p" })) |out| {
                var ld_paths: std.ArrayList([]const u8) = .empty;
                collectLdconfigMatches(arena, &ld_paths, out, candidates) catch {};
                for (ld_paths.items) |ld_path| {
                    if (openFn(ld_path)) |loaded| {
                        return loaded;
                    } else |err| {
                        if (err != error.LibraryNotFound) return err;
                    }
                }
            }
        }
    }

    return error.LibraryNotFound;
}

test "encodeWidePath zero-terminates valid UTF-8 paths and rejects oversized paths" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var buf: [32]u16 = undefined;
            const len = smith.valueRangeAtMost(u8, 1, 16);
            var ascii: [16]u8 = undefined;
            for (ascii[0..len]) |*slot| {
                slot.* = smith.valueRangeAtMost(u8, 'a', 'z');
            }
            const written = try encodeWidePath(ascii[0..len], &buf);
            try std.testing.expectEqual(@as(usize, len), written);
            try std.testing.expectEqual(@as(u16, 0), buf[written]);

            var small_buf: [4]u16 = undefined;
            var long_ascii: [8]u8 = @splat('x');
            try std.testing.expectError(error.NameTooLong, encodeWidePath(&long_ascii, &small_buf));
        }
    }.property, .{});
}

test "sharedLibraryCandidates and dynamic search directory helpers resolve OS conventions without hardcoded paths" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const mac_cands = sharedLibraryCandidates(.macos, .none, "SDL3", "0");
            try std.testing.expectEqual(@as(usize, 3), mac_cands.len);
            try std.testing.expectEqualStrings("libSDL3.0.dylib", mac_cands[0]);
            try std.testing.expectEqualStrings("libSDL3.dylib", mac_cands[1]);
            try std.testing.expectEqualStrings("SDL3.framework/SDL3", mac_cands[2]);

            const linux_cands = sharedLibraryCandidates(.linux, .gnu, "SDL3", "0");
            try std.testing.expectEqual(@as(usize, 2), linux_cands.len);
            try std.testing.expectEqualStrings("libSDL3.so.0", linux_cands[0]);
            try std.testing.expectEqualStrings("libSDL3.so", linux_cands[1]);

            const win_cands = sharedLibraryCandidates(.windows, .gnu, "SDL3", "0");
            try std.testing.expectEqual(@as(usize, 1), win_cands.len);
            try std.testing.expectEqualStrings("SDL3.dll", win_cands[0]);

            var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena_state.deinit();
            const arena = arena_state.allocator();

            var seg1: [8]u8 = undefined;
            var seg2: [8]u8 = undefined;
            const len1 = smith.valueRangeAtMost(u8, 2, 8);
            const len2 = smith.valueRangeAtMost(u8, 2, 8);
            for (seg1[0..len1]) |*c| c.* = smith.valueRangeAtMost(u8, 'a', 'z');
            for (seg2[0..len2]) |*c| c.* = smith.valueRangeAtMost(u8, 'a', 'z');
            const root_seg = seg1[0..len1];
            const sub_seg = seg2[0..len2];

            const posix_path = try std.fmt.allocPrint(
                arena,
                "/{s}/{s}/bin:/{s}/opt/{s}/bin:/{s}/{s}/bin/",
                .{ root_seg, sub_seg, root_seg, sub_seg, root_seg, sub_seg },
            );
            var mac_dirs: std.ArrayList([]const u8) = .empty;
            try collectDerivedDirsFromPath(arena, .macos, 64, &mac_dirs, posix_path, ':', "sdl3");
            const expected_mac_lib = try std.fmt.allocPrint(arena, "/{s}/{s}/lib", .{ root_seg, sub_seg });
            const expected_mac_opt = try std.fmt.allocPrint(arena, "/{s}/{s}/opt/sdl3/lib", .{ root_seg, sub_seg });
            const expected_root_lib = try std.fmt.allocPrint(arena, "/{s}/lib", .{root_seg});
            var found_mac_lib: usize = 0;
            var found_mac_opt = false;
            var found_root_lib = false;
            for (mac_dirs.items) |d| {
                if (std.mem.eql(u8, d, expected_mac_lib)) found_mac_lib += 1;
                if (std.mem.eql(u8, d, expected_mac_opt)) found_mac_opt = true;
                if (std.mem.eql(u8, d, expected_root_lib)) found_root_lib = true;
            }
            try std.testing.expectEqual(@as(usize, 1), found_mac_lib);
            try std.testing.expect(found_mac_opt);
            try std.testing.expect(found_root_lib);

            var linux_dirs: std.ArrayList([]const u8) = .empty;
            try collectDerivedDirsFromPath(arena, .linux, 64, &linux_dirs, posix_path, ':', "sdl3");
            const expected_linux_lib64 = try std.fmt.allocPrint(arena, "/{s}/{s}/lib64", .{ root_seg, sub_seg });
            var found_lib64 = false;
            for (linux_dirs.items) |d| {
                if (std.mem.eql(u8, d, expected_linux_lib64)) found_lib64 = true;
            }
            try std.testing.expect(found_lib64);

            const pc_out = try std.fmt.allocPrint(
                arena,
                "-L/{s}/{s}/lib -Wl,-rpath,/{s}/rpath -lSDL3\n",
                .{ root_seg, sub_seg, root_seg },
            );
            const parsed = try std.zig.PkgConfig.parse(arena, pc_out);
            var pc_dirs: std.ArrayList([]const u8) = .empty;
            try collectPkgConfigDirs(arena, .linux, &pc_dirs, parsed);
            try std.testing.expectEqual(@as(usize, 2), pc_dirs.items.len);
            try std.testing.expectEqualStrings(expected_mac_lib, pc_dirs.items[0]);

            const ld_out = try std.fmt.allocPrint(
                arena,
                "\tlibSDL3.so.0 (libc6,x86-64) => /{s}/{s}/lib/libSDL3.so.0\n\tlibz.so.1 (libc6) => /{s}/lib/libz.so.1\n",
                .{ root_seg, sub_seg, root_seg },
            );
            var ld_matches: std.ArrayList([]const u8) = .empty;
            try collectLdconfigMatches(arena, &ld_matches, ld_out, linux_cands);
            try std.testing.expectEqual(@as(usize, 1), ld_matches.items.len);
            const expected_ld = try std.fmt.allocPrint(arena, "/{s}/{s}/lib/libSDL3.so.0", .{ root_seg, sub_seg });
            try std.testing.expectEqualStrings(expected_ld, ld_matches.items[0]);
        }
    }.property, .{});
}
