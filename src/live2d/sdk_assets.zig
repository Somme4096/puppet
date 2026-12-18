const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");

pub const sdk_url = "https://cubism.live2d.com/sdk-native/bin/CubismSdkForNative-5-r.4.1.zip";
pub const sdk_archive_name = "CubismSdkForNative-5-r.4.1.zip";
pub const sdk_root = "CubismSdkForNative-5-r.4.1/";
pub const hiyori_prefix = "CubismSdkForNative-5-r.4.1/Samples/Resources/Hiyori/";

pub const default_model_candidates = [_][]const u8{
    "Hiyori/Hiyori.model3.json",
    "hiyori_pro_zh/runtime/hiyori_pro_t11.model3.json",
};

pub const CoreEntryMapping = struct {
    zip_path: []const u8,
    out_name: []const u8,
};

pub const ExtractSummary = struct {
    extracted_count: usize = 0,
    core_extracted: bool = false,
    model_extracted: bool = false,
};

pub const ProvisionResult = struct {
    ok: bool = false,
    bootstrapped: bool = false,
};

const retry_cooldown_ms: i64 = 30_000;
var provision_mutex: std.Io.Mutex = .init;
var last_failed_ms: std.atomic.Value(i64) = .init(0);

pub fn platformCubismLibNameForOs(os_tag: std.Target.Os.Tag) []const u8 {
    return switch (os_tag) {
        .macos => "libLive2DCubismCore.dylib",
        .windows => "Live2DCubismCore.dll",
        else => "libLive2DCubismCore.so",
    };
}

pub fn platformCubismLibName() []const u8 {
    return platformCubismLibNameForOs(builtin.os.tag);
}

pub fn coreZipEntryPath(os_tag: std.Target.Os.Tag, arch: std.Target.Cpu.Arch) ?CoreEntryMapping {
    return switch (os_tag) {
        .linux => switch (arch) {
            .x86_64 => .{
                .zip_path = sdk_root ++ "Core/dll/linux/x86_64/libLive2DCubismCore.so",
                .out_name = "libLive2DCubismCore.so",
            },
            .aarch64 => .{
                .zip_path = sdk_root ++ "Core/dll/experimental/linux/arm64/libLive2DCubismCore.so",
                .out_name = "libLive2DCubismCore.so",
            },
            else => null,
        },
        .macos => switch (arch) {
            .x86_64, .aarch64 => .{
                .zip_path = sdk_root ++ "Core/dll/macos/libLive2DCubismCore.dylib",
                .out_name = "libLive2DCubismCore.dylib",
            },
            else => null,
        },
        .windows => switch (arch) {
            .x86_64 => .{
                .zip_path = sdk_root ++ "Core/dll/windows/x86_64/Live2DCubismCore.dll",
                .out_name = "Live2DCubismCore.dll",
            },
            else => null,
        },
        else => null,
    };
}

pub fn mapArchiveEntryToOutput(
    entry_name: []const u8,
    os_tag: std.Target.Os.Tag,
    arch: std.Target.Cpu.Arch,
) ?[]const u8 {
    if (entry_name.len == 0 or entry_name[entry_name.len - 1] == '/') return null;

    if (coreZipEntryPath(os_tag, arch)) |core_map| {
        if (std.mem.eql(u8, entry_name, core_map.zip_path)) {
            return core_map.out_name;
        }
    }

    if (std.mem.startsWith(u8, entry_name, hiyori_prefix)) {
        const prefix_without_hiyori = sdk_root ++ "Samples/Resources/";
        return entry_name[prefix_without_hiyori.len..];
    }

    return null;
}

pub fn getEnvVar(environ_map: ?*const std.process.Environ.Map, key: [:0]const u8) ?[]const u8 {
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

fn nonEmptyTrimmed(val: ?[]const u8) ?[]const u8 {
    const raw = val orelse return null;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return null;
    return trimmed;
}

fn tryExistingPathAlloc(gpa: std.mem.Allocator, io: std.Io, parts: []const []const u8) ?[]u8 {
    const joined = std.fs.path.resolve(gpa, parts) catch return null;
    if (std.Io.Dir.cwd().access(io, joined, .{})) |_| {
        return joined;
    } else |_| {
        gpa.free(joined);
        return null;
    }
}

pub fn collectUserLive2dDirsAlloc(
    gpa: std.mem.Allocator,
    os_tag: std.Target.Os.Tag,
    environ_map: ?*const std.process.Environ.Map,
) ![][]u8 {
    var dirs: std.ArrayList([]u8) = .empty;
    errdefer {
        for (dirs.items) |d| gpa.free(d);
        dirs.deinit(gpa);
    }

    const sep = if (os_tag == .windows) "\\" else "/";
    const appendJoined = struct {
        fn call(
            alloc: std.mem.Allocator,
            list: *std.ArrayList([]u8),
            s: []const u8,
            base: []const u8,
            tail: []const []const u8,
        ) !void {
            const clean_base = std.mem.trimEnd(u8, base, "/\\");
            if (clean_base.len == 0) return;
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(alloc);
            try out.appendSlice(alloc, clean_base);
            for (tail) |part| {
                if (part.len == 0) continue;
                try out.appendSlice(alloc, s);
                try out.appendSlice(alloc, part);
            }
            const candidate = try out.toOwnedSlice(alloc);
            for (list.items) |existing| {
                if (std.mem.eql(u8, existing, candidate)) {
                    alloc.free(candidate);
                    return;
                }
            }
            try list.append(alloc, candidate);
        }
    }.call;

    if (nonEmptyTrimmed(getEnvVar(environ_map, "XDG_DATA_HOME"))) |xdg_data| {
        try appendJoined(gpa, &dirs, sep, xdg_data, &.{ "puppet", "live2d" });
    }
    if (os_tag == .windows) {
        if (nonEmptyTrimmed(getEnvVar(environ_map, "LOCALAPPDATA"))) |local_app| {
            try appendJoined(gpa, &dirs, sep, local_app, &.{ "puppet", "live2d" });
        }
        if (nonEmptyTrimmed(getEnvVar(environ_map, "APPDATA"))) |roaming_app| {
            try appendJoined(gpa, &dirs, sep, roaming_app, &.{ "puppet", "live2d" });
        }
        if (nonEmptyTrimmed(getEnvVar(environ_map, "USERPROFILE"))) |profile| {
            try appendJoined(gpa, &dirs, sep, profile, &.{ ".local", "share", "puppet", "live2d" });
        }
    }
    if (nonEmptyTrimmed(getEnvVar(environ_map, "HOME"))) |home| {
        try appendJoined(gpa, &dirs, sep, home, &.{ ".local", "share", "puppet", "live2d" });
    }
    if (nonEmptyTrimmed(getEnvVar(environ_map, "XDG_CONFIG_HOME"))) |xdg_cfg| {
        try appendJoined(gpa, &dirs, sep, xdg_cfg, &.{ "puppet", ".cache", "live2d" });
        try appendJoined(gpa, &dirs, sep, xdg_cfg, &.{ "puppet", "live2d" });
    }
    if (nonEmptyTrimmed(getEnvVar(environ_map, "HOME"))) |home| {
        try appendJoined(gpa, &dirs, sep, home, &.{ ".config", "puppet", ".cache", "live2d" });
        try appendJoined(gpa, &dirs, sep, home, &.{ ".config", "puppet", "live2d" });
    }

    return dirs.toOwnedSlice(gpa);
}

pub fn freeDirList(gpa: std.mem.Allocator, dirs: [][]u8) void {
    for (dirs) |d| gpa.free(d);
    gpa.free(dirs);
}

pub fn resolveWritableDataDirAlloc(
    gpa: std.mem.Allocator,
    environ_map: ?*const std.process.Environ.Map,
) ![]u8 {
    const dirs = try collectUserLive2dDirsAlloc(gpa, builtin.os.tag, environ_map);
    defer freeDirList(gpa, dirs);
    if (dirs.len > 0) {
        return gpa.dupe(u8, dirs[0]);
    }
    return std.fs.path.join(gpa, &.{ "assets", "live2d" });
}

pub fn resolveRelativeAssetAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
    rel_under_live2d: []const u8,
) ?[]u8 {
    if (tryExistingPathAlloc(gpa, io, &.{ "assets", "live2d", rel_under_live2d })) |found| {
        return found;
    }

    if (std.process.executableDirPathAlloc(io, gpa)) |exe_dir| {
        defer gpa.free(exe_dir);
        const rel_prefixes = [_][]const []const u8{
            &.{ exe_dir, "assets", "live2d", rel_under_live2d },
            &.{ exe_dir, "..", "assets", "live2d", rel_under_live2d },
            &.{ exe_dir, "..", "..", "assets", "live2d", rel_under_live2d },
        };
        for (rel_prefixes) |parts| {
            if (tryExistingPathAlloc(gpa, io, parts)) |found| {
                return found;
            }
        }
    } else |_| {}

    if (collectUserLive2dDirsAlloc(gpa, builtin.os.tag, environ_map)) |user_dirs| {
        defer freeDirList(gpa, user_dirs);
        for (user_dirs) |dir| {
            if (tryExistingPathAlloc(gpa, io, &.{ dir, rel_under_live2d })) |found| {
                return found;
            }
        }
    } else |_| {}

    return null;
}

pub fn resolveDefaultCubismLibPathAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
) ?[]u8 {
    return resolveRelativeAssetAlloc(gpa, io, environ_map, platformCubismLibName());
}

pub fn resolveDefaultModelPathAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
) ?[]u8 {
    for (default_model_candidates) |cand| {
        if (resolveRelativeAssetAlloc(gpa, io, environ_map, cand)) |found| {
            return found;
        }
    }
    return null;
}

pub fn extractSdkArchive(
    gpa: std.mem.Allocator,
    io: std.Io,
    zip_path: []const u8,
    out_dir_path: []const u8,
    os_tag: std.Target.Os.Tag,
    arch: std.Target.Cpu.Arch,
) !ExtractSummary {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, out_dir_path);

    var zip_file = try cwd.openFile(io, zip_path, .{});
    defer zip_file.close(io);

    var read_buf: [65536]u8 = undefined;
    var zip_reader = zip_file.reader(io, &read_buf);

    var out_root = try cwd.openDir(io, out_dir_path, .{});
    defer out_root.close(io);

    var it = try std.zip.Iterator.init(&zip_reader);
    var name_buf: [4096]u8 = undefined;
    var write_buf: [65536]u8 = undefined;
    var summary: ExtractSummary = .{};

    while (try it.next()) |entry| {
        const filename = try entry.getFilename(&zip_reader, &name_buf, .{ .allow_backslashes = true });
        const rel_out = mapArchiveEntryToOutput(filename, os_tag, arch) orelse continue;

        if (std.fs.path.dirname(rel_out)) |parent| {
            if (parent.len > 0) {
                try out_root.createDirPath(io, parent);
            }
        }

        const tmp_rel = try std.fmt.allocPrint(gpa, "{s}.part", .{rel_out});
        defer gpa.free(tmp_rel);

        {
            errdefer out_root.deleteFile(io, tmp_rel) catch {};
            var out_file = try out_root.createFile(io, tmp_rel, .{ .truncate = true });
            defer out_file.close(io);

            var fw = out_file.writer(io, &write_buf);
            try entry.extractTo(&zip_reader, &fw.interface);
            try fw.interface.flush();
        }

        std.Io.Dir.rename(out_root, tmp_rel, out_root, rel_out, io) catch {
            out_root.deleteFile(io, rel_out) catch {};
            try std.Io.Dir.rename(out_root, tmp_rel, out_root, rel_out, io);
        };

        if (std.mem.eql(u8, rel_out, "Hiyori/Hiyori.model3.json")) {
            summary.model_extracted = true;
        } else if (!std.mem.startsWith(u8, rel_out, "Hiyori/")) {
            summary.core_extracted = true;
        }
        summary.extracted_count += 1;
    }

    if (summary.extracted_count == 0) {
        return error.EmptySdkExtraction;
    }
    return summary;
}

fn tryExtractExistingCachedZip(
    gpa: std.mem.Allocator,
    io: std.Io,
    zip_path: []const u8,
    out_dir: []const u8,
) bool {
    const cwd = std.Io.Dir.cwd();
    cwd.access(io, zip_path, .{}) catch return false;
    const summary = extractSdkArchive(gpa, io, zip_path, out_dir, builtin.os.tag, builtin.cpu.arch) catch {
        return false;
    };
    return summary.core_extracted or summary.model_extracted;
}

pub fn isBootstrapDisabled(environ_map: ?*const std.process.Environ.Map) bool {
    const val = nonEmptyTrimmed(getEnvVar(environ_map, "PUPPET_DISABLE_SDK_BOOTSTRAP")) orelse return false;
    return std.mem.eql(u8, val, "1") or std.ascii.eqlIgnoreCase(val, "true") or std.ascii.eqlIgnoreCase(val, "yes");
}

pub fn ensureSdkProvisioned(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
    need_core: bool,
    need_default_model: bool,
) bool {
    return ensureSdkProvisionedDetailed(gpa, io, environ_map, need_core, need_default_model).ok;
}

pub fn ensureSdkProvisionedDetailed(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: ?*const std.process.Environ.Map,
    need_core: bool,
    need_default_model: bool,
) ProvisionResult {
    if (!need_core and !need_default_model) return .{ .ok = true, .bootstrapped = false };
    if (isBootstrapDisabled(environ_map)) return .{ .ok = false, .bootstrapped = false };

    provision_mutex.lockUncancelable(io);
    defer provision_mutex.unlock(io);

    const has_core_now = blk: {
        if (!need_core) break :blk true;
        const p = resolveDefaultCubismLibPathAlloc(gpa, io, environ_map) orelse break :blk false;
        gpa.free(p);
        break :blk true;
    };
    const has_model_now = blk: {
        if (!need_default_model) break :blk true;
        const p = resolveDefaultModelPathAlloc(gpa, io, environ_map) orelse break :blk false;
        gpa.free(p);
        break :blk true;
    };
    if (has_core_now and has_model_now) return .{ .ok = true, .bootstrapped = false };

    if (need_core and !need_default_model and coreZipEntryPath(builtin.os.tag, builtin.cpu.arch) == null) {
        return .{ .ok = false, .bootstrapped = false };
    }

    const out_dir = resolveWritableDataDirAlloc(gpa, environ_map) catch return .{ .ok = false, .bootstrapped = false };
    defer gpa.free(out_dir);

    const cache_dir = std.fs.path.join(gpa, &.{ out_dir, ".cache" }) catch return .{ .ok = false, .bootstrapped = false };
    defer gpa.free(cache_dir);
    const cache_zip = std.fs.path.join(gpa, &.{ cache_dir, sdk_archive_name }) catch return .{ .ok = false, .bootstrapped = false };
    defer gpa.free(cache_zip);

    if (tryExtractExistingCachedZip(gpa, io, cache_zip, out_dir)) {
        return .{ .ok = true, .bootstrapped = true };
    }
    const repo_cache_zip = "assets/live2d/.cache/" ++ sdk_archive_name;
    if (tryExtractExistingCachedZip(gpa, io, repo_cache_zip, out_dir)) {
        return .{ .ok = true, .bootstrapped = true };
    }

    const now_ms: i64 = @intCast(@max(0, std.Io.Clock.awake.now(io).toMilliseconds()));
    const prev_fail = last_failed_ms.load(.acquire);
    if (prev_fail > 0 and (now_ms - prev_fail) < retry_cooldown_ms) {
        return .{ .ok = false, .bootstrapped = false };
    }

    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, cache_dir) catch {
        last_failed_ms.store(now_ms, .release);
        return .{ .ok = false, .bootstrapped = false };
    };

    const part_zip = std.fmt.allocPrint(gpa, "{s}.part", .{cache_zip}) catch return .{ .ok = false, .bootstrapped = false };
    defer gpa.free(part_zip);
    cwd.deleteFile(io, part_zip) catch {};

    const res = std.process.run(gpa, io, .{
        .argv = &.{
            "curl",
            "-fsSL",
            "--connect-timeout",
            "15",
            "--max-time",
            "180",
            "-o",
            part_zip,
            sdk_url,
        },
        .environ_map = environ_map,
        .create_no_window = true,
        .stdout_limit = .limited(16 * 1024),
        .stderr_limit = .limited(32 * 1024),
    }) catch {
        cwd.deleteFile(io, part_zip) catch {};
        last_failed_ms.store(now_ms, .release);
        return .{ .ok = false, .bootstrapped = false };
    };
    defer {
        gpa.free(res.stdout);
        gpa.free(res.stderr);
    }

    const exited_ok = switch (res.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!exited_ok) {
        cwd.deleteFile(io, part_zip) catch {};
        last_failed_ms.store(now_ms, .release);
        return .{ .ok = false, .bootstrapped = false };
    }

    std.Io.Dir.rename(cwd, part_zip, cwd, cache_zip, io) catch {
        cwd.deleteFile(io, cache_zip) catch {};
        std.Io.Dir.rename(cwd, part_zip, cwd, cache_zip, io) catch {
            cwd.deleteFile(io, part_zip) catch {};
            last_failed_ms.store(now_ms, .release);
            return .{ .ok = false, .bootstrapped = false };
        };
    };

    const summary = extractSdkArchive(gpa, io, cache_zip, out_dir, builtin.os.tag, builtin.cpu.arch) catch {
        cwd.deleteFile(io, cache_zip) catch {};
        last_failed_ms.store(now_ms, .release);
        return .{ .ok = false, .bootstrapped = false };
    };

    last_failed_ms.store(0, .release);
    const ok = (summary.core_extracted or !need_core) and (summary.model_extracted or !need_default_model);
    return .{ .ok = ok, .bootstrapped = ok };
}

fn writeStoredZipFile(gpa: std.mem.Allocator, entries: []const struct { name: []const u8, data: []const u8 }) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    const CentralRec = struct {
        name: []const u8,
        crc: u32,
        size: u32,
        local_offset: u32,
    };
    var central: std.ArrayList(CentralRec) = .empty;
    defer central.deinit(gpa);

    var num2: [2]u8 = undefined;
    var num4: [4]u8 = undefined;

    for (entries) |e| {
        const local_off: u32 = @intCast(out.items.len);
        const crc = std.hash.Crc32.hash(e.data);
        const sz: u32 = @intCast(e.data.len);
        const nlen: u16 = @intCast(e.name.len);

        std.mem.writeInt(u32, &num4, 0x04034b50, .little);
        try out.appendSlice(gpa, &num4);
        std.mem.writeInt(u16, &num2, 20, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u32, &num4, crc, .little);
        try out.appendSlice(gpa, &num4);
        std.mem.writeInt(u32, &num4, sz, .little);
        try out.appendSlice(gpa, &num4);
        std.mem.writeInt(u32, &num4, sz, .little);
        try out.appendSlice(gpa, &num4);
        std.mem.writeInt(u16, &num2, nlen, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        try out.appendSlice(gpa, e.name);
        try out.appendSlice(gpa, e.data);

        try central.append(gpa, .{
            .name = e.name,
            .crc = crc,
            .size = sz,
            .local_offset = local_off,
        });
    }

    const cd_offset: u32 = @intCast(out.items.len);
    for (central.items) |c| {
        const nlen: u16 = @intCast(c.name.len);
        std.mem.writeInt(u32, &num4, 0x02014b50, .little);
        try out.appendSlice(gpa, &num4);
        std.mem.writeInt(u16, &num2, 20, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 20, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u32, &num4, c.crc, .little);
        try out.appendSlice(gpa, &num4);
        std.mem.writeInt(u32, &num4, c.size, .little);
        try out.appendSlice(gpa, &num4);
        std.mem.writeInt(u32, &num4, c.size, .little);
        try out.appendSlice(gpa, &num4);
        std.mem.writeInt(u16, &num2, nlen, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u16, &num2, 0, .little);
        try out.appendSlice(gpa, &num2);
        std.mem.writeInt(u32, &num4, 0, .little);
        try out.appendSlice(gpa, &num4);
        std.mem.writeInt(u32, &num4, c.local_offset, .little);
        try out.appendSlice(gpa, &num4);
        try out.appendSlice(gpa, c.name);
    }
    const cd_size: u32 = @intCast(out.items.len - cd_offset);

    std.mem.writeInt(u32, &num4, 0x06054b50, .little);
    try out.appendSlice(gpa, &num4);
    std.mem.writeInt(u16, &num2, 0, .little);
    try out.appendSlice(gpa, &num2);
    std.mem.writeInt(u16, &num2, 0, .little);
    try out.appendSlice(gpa, &num2);
    std.mem.writeInt(u16, &num2, @intCast(central.items.len), .little);
    try out.appendSlice(gpa, &num2);
    std.mem.writeInt(u16, &num2, @intCast(central.items.len), .little);
    try out.appendSlice(gpa, &num2);
    std.mem.writeInt(u32, &num4, cd_size, .little);
    try out.appendSlice(gpa, &num4);
    std.mem.writeInt(u32, &num4, cd_offset, .little);
    try out.appendSlice(gpa, &num4);
    std.mem.writeInt(u16, &num2, 0, .little);
    try out.appendSlice(gpa, &num2);

    return out.toOwnedSlice(gpa);
}

test "sdk_assets resolves user Live2D directories across OSes and extracts CubismCore and Hiyori atomically" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var seg_buf: [10]u8 = undefined;
            const seg_len = smith.valueRangeAtMost(u8, 3, 10);
            for (seg_buf[0..seg_len]) |*slot| {
                slot.* = smith.valueRangeAtMost(u8, 'a', 'z');
            }
            const seg = seg_buf[0..seg_len];

            var env = std.process.Environ.Map.init(gpa);
            defer env.deinit();
            const fake_xdg = try std.fmt.allocPrint(gpa, "/tmp/{s}/xdg-data", .{seg});
            defer gpa.free(fake_xdg);
            const fake_home = try std.fmt.allocPrint(gpa, "/tmp/{s}/home", .{seg});
            defer gpa.free(fake_home);
            const fake_local = try std.fmt.allocPrint(gpa, "C:\\Users\\{s}\\AppData\\Local", .{seg});
            defer gpa.free(fake_local);

            try env.put("XDG_DATA_HOME", fake_xdg);
            try env.put("HOME", fake_home);
            try env.put("LOCALAPPDATA", fake_local);

            const posix_dirs = try collectUserLive2dDirsAlloc(gpa, .macos, &env);
            defer freeDirList(gpa, posix_dirs);
            try std.testing.expect(posix_dirs.len >= 3);
            const exp_xdg = try std.fmt.allocPrint(gpa, "{s}/puppet/live2d", .{fake_xdg});
            defer gpa.free(exp_xdg);
            try std.testing.expectEqualStrings(exp_xdg, posix_dirs[0]);

            var win_env = std.process.Environ.Map.init(gpa);
            defer win_env.deinit();
            try win_env.put("LOCALAPPDATA", fake_local);
            const win_dirs = try collectUserLive2dDirsAlloc(gpa, .windows, &win_env);
            defer freeDirList(gpa, win_dirs);
            try std.testing.expect(win_dirs.len >= 1);
            const exp_win = try std.fmt.allocPrint(gpa, "{s}\\puppet\\live2d", .{fake_local});
            defer gpa.free(exp_win);
            try std.testing.expectEqualStrings(exp_win, win_dirs[0]);

            const target_cases = [_]struct { os: std.Target.Os.Tag, arch: std.Target.Cpu.Arch }{
                .{ .os = .linux, .arch = .x86_64 },
                .{ .os = .linux, .arch = .aarch64 },
                .{ .os = .macos, .arch = .aarch64 },
                .{ .os = .macos, .arch = .x86_64 },
                .{ .os = .windows, .arch = .x86_64 },
            };
            const pick = target_cases[smith.valueRangeAtMost(u8, 0, target_cases.len - 1)];
            const core_map = coreZipEntryPath(pick.os, pick.arch).?;
            try std.testing.expectEqualStrings(platformCubismLibNameForOs(pick.os), core_map.out_name);

            const zip_bytes = try writeStoredZipFile(gpa, &.{
                .{ .name = core_map.zip_path, .data = "CORE_BIN" },
                .{ .name = hiyori_prefix ++ "Hiyori.model3.json", .data = "{\"Version\":3}" },
                .{ .name = sdk_root ++ "Samples/Resources/Haru/Haru.moc3", .data = "IGNORED" },
            });
            defer gpa.free(zip_bytes);

            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();
            try tmp.dir.writeFile(io, .{ .sub_path = "sdk.zip", .data = zip_bytes });

            const zip_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/sdk.zip", .{tmp.sub_path});
            defer gpa.free(zip_path);
            const out_dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/live2d", .{tmp.sub_path});
            defer gpa.free(out_dir);

            const summary = try extractSdkArchive(gpa, io, zip_path, out_dir, pick.os, pick.arch);
            try std.testing.expectEqual(@as(usize, 2), summary.extracted_count);
            try std.testing.expect(summary.core_extracted);
            try std.testing.expect(summary.model_extracted);

            const extracted_core_rel = try std.fmt.allocPrint(gpa, "live2d/{s}", .{core_map.out_name});
            defer gpa.free(extracted_core_rel);
            const core_data = try tmp.dir.readFileAlloc(io, extracted_core_rel, gpa, .limited(64));
            defer gpa.free(core_data);
            try std.testing.expectEqualStrings("CORE_BIN", core_data);

            const model_data = try tmp.dir.readFileAlloc(io, "live2d/Hiyori/Hiyori.model3.json", gpa, .limited(64));
            defer gpa.free(model_data);
            try std.testing.expectEqualStrings("{\"Version\":3}", model_data);
        }
    }.property, .{ .trials = 6 });
}
