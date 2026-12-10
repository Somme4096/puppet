const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");

pub const sdk_url = "https://cubism.live2d.com/sdk-native/bin/CubismSdkForNative-5-r.4.1.zip";
pub const sdk_root = "CubismSdkForNative-5-r.4.1/";
pub const hiyori_prefix = "CubismSdkForNative-5-r.4.1/Samples/Resources/Hiyori/";
pub const out_dir = "assets/live2d";
pub const cache_dir = "assets/live2d/.cache";
pub const cache_zip = "assets/live2d/.cache/CubismSdkForNative-5-r.4.1.zip";

pub const CoreEntryMapping = struct {
    zip_path: []const u8,
    out_name: []const u8,
};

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
        .macos => .{
            .zip_path = sdk_root ++ "Core/dll/macos/libLive2DCubismCore.dylib",
            .out_name = "libLive2DCubismCore.dylib",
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

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var force = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--force")) {
            force = true;
        }
    }

    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, cache_dir);
    try cwd.createDirPath(io, out_dir ++ "/Hiyori");

    const need_download = force or blk: {
        cwd.access(io, cache_zip, .{}) catch break :blk true;
        break :blk false;
    };

    if (need_download) {
        try printStdout(io, "downloading Live2D Cubism SDK from {s}...\n", .{sdk_url});
        const res = try std.process.run(gpa, io, .{
            .argv = &.{ "curl", "-fsSL", "-o", cache_zip, sdk_url },
        });
        defer {
            gpa.free(res.stdout);
            gpa.free(res.stderr);
        }
        switch (res.term) {
            .exited => |code| if (code != 0) {
                try printStderr(io, "curl failed with exit code {d}: {s}\n", .{ code, res.stderr });
                return error.DownloadFailed;
            },
            else => {
                try printStderr(io, "curl terminated unexpectedly\n", .{});
                return error.DownloadFailed;
            },
        }
    }

    var zip_file = try cwd.openFile(io, cache_zip, .{});
    defer zip_file.close(io);

    var read_buf: [65536]u8 = undefined;
    var zip_reader = zip_file.reader(io, &read_buf);

    var out_root = try cwd.openDir(io, out_dir, .{});
    defer out_root.close(io);

    var it = try std.zip.Iterator.init(&zip_reader);
    var name_buf: [4096]u8 = undefined;
    var write_buf: [65536]u8 = undefined;
    var extracted_count: usize = 0;
    var core_extracted = false;

    while (try it.next()) |entry| {
        const filename = try entry.getFilename(&zip_reader, &name_buf, .{ .allow_backslashes = true });
        const rel_out = mapArchiveEntryToOutput(filename, builtin.os.tag, builtin.cpu.arch) orelse continue;

        if (std.fs.path.dirname(rel_out)) |parent| {
            if (parent.len > 0) {
                try out_root.createDirPath(io, parent);
            }
        }

        var out_file = try out_root.createFile(io, rel_out, .{ .truncate = true });
        defer out_file.close(io);

        var fw = out_file.writer(io, &write_buf);
        try entry.extractTo(&zip_reader, &fw.interface);
        try fw.interface.flush();

        if (!std.mem.startsWith(u8, rel_out, "Hiyori/")) {
            core_extracted = true;
        }
        extracted_count += 1;
    }

    try printStdout(
        io,
        "extracted {d} Live2D files into {s} (core={any}, model={s}/Hiyori/Hiyori.model3.json)\n",
        .{ extracted_count, out_dir, core_extracted, out_dir },
    );
}

fn printStdout(io: std.Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var w: std.Io.File.Writer = .init(.stdout(), io, &buf);
    try w.interface.print(fmt, args);
    try w.interface.flush();
}

fn printStderr(io: std.Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var w: std.Io.File.Writer = .init(.stderr(), io, &buf);
    try w.interface.print(fmt, args);
    try w.interface.flush();
}

test "fetch_live2d maps platform CubismCore binaries and Hiyori resources cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const pick = smith.valueRangeAtMost(u8, 0, 4);
            switch (pick) {
                0 => {
                    const m = coreZipEntryPath(.linux, .x86_64).?;
                    try std.testing.expectEqualStrings("libLive2DCubismCore.so", m.out_name);
                    const mapped = mapArchiveEntryToOutput(m.zip_path, .linux, .x86_64).?;
                    try std.testing.expectEqualStrings("libLive2DCubismCore.so", mapped);
                },
                1 => {
                    const m = coreZipEntryPath(.linux, .aarch64).?;
                    try std.testing.expectEqualStrings("libLive2DCubismCore.so", m.out_name);
                    try std.testing.expect(std.mem.indexOf(u8, m.zip_path, "arm64") != null);
                },
                2 => {
                    const m = coreZipEntryPath(.macos, .aarch64).?;
                    try std.testing.expectEqualStrings("libLive2DCubismCore.dylib", m.out_name);
                },
                3 => {
                    const m = coreZipEntryPath(.windows, .x86_64).?;
                    try std.testing.expectEqualStrings("Live2DCubismCore.dll", m.out_name);
                },
                else => {
                    const model = mapArchiveEntryToOutput(hiyori_prefix ++ "Hiyori.model3.json", .linux, .x86_64).?;
                    try std.testing.expectEqualStrings("Hiyori/Hiyori.model3.json", model);
                    try std.testing.expectEqual(@as(?[]const u8, null), mapArchiveEntryToOutput(hiyori_prefix, .linux, .x86_64));
                    try std.testing.expectEqual(@as(?[]const u8, null), mapArchiveEntryToOutput(sdk_root ++ "Samples/Resources/Haru/Haru.moc3", .linux, .x86_64));
                },
            }
        }
    }.property, .{});
}
