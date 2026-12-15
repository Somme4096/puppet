const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const live2d = @import("../live2d/mod.zig");
const vrm = @import("../vrm/mod.zig");

pub const thumb_width: u32 = 168;
pub const thumb_height: u32 = 216;

pub const AvatarError = error{
    InvalidAvatarId,
    InvalidUploadSlug,
    InvalidUploadRelativePath,
    UnsupportedAvatarUploadFormat,
    InvalidVrmBinary,
    NoAvatarModelInArchive,
    NoLive2dModelJsonInFolder,
    ArchiveTooLarge,
    CannotDeleteBuiltinAvatar,
    AvatarNotFound,
};

pub const AvatarEntry = struct {
    id: []u8,
    name: []u8,
    kind: core.avatar.AvatarModelType,
    model_path: []u8,
    builtin: bool,
    active: bool,

    pub fn deinit(self: *AvatarEntry, gpa: std.mem.Allocator) void {
        gpa.free(self.id);
        gpa.free(self.name);
        gpa.free(self.model_path);
    }
};

pub fn freeAvatarList(gpa: std.mem.Allocator, list: []AvatarEntry) void {
    for (list) |*item| item.deinit(gpa);
    gpa.free(list);
}

pub const ThumbnailPayload = struct {
    bytes: []u8,
    mime: []const u8,

    pub fn deinit(self: *ThumbnailPayload, gpa: std.mem.Allocator) void {
        gpa.free(self.bytes);
    }
};

fn endsWithIgnoreCase(haystack: []const u8, suffix: []const u8) bool {
    if (haystack.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[haystack.len - suffix.len ..], suffix);
}

fn platformCubismLibName() []const u8 {
    return switch (builtin.os.tag) {
        .macos => "libLive2DCubismCore.dylib",
        .windows => "Live2DCubismCore.dll",
        else => "libLive2DCubismCore.so",
    };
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

fn resolveBuiltinLive2dAsset(gpa: std.mem.Allocator, io: std.Io, rel_under_live2d: []const u8) ?[]u8 {
    if (tryExistingPathAlloc(gpa, io, &.{ "assets", "live2d", rel_under_live2d })) |found| {
        return found;
    }
    if (std.process.executableDirPathAlloc(io, gpa)) |exe_dir| {
        defer gpa.free(exe_dir);
        const prefixes = [_][]const []const u8{
            &.{ exe_dir, "assets", "live2d", rel_under_live2d },
            &.{ exe_dir, "..", "assets", "live2d", rel_under_live2d },
            &.{ exe_dir, "..", "..", "assets", "live2d", rel_under_live2d },
        };
        for (prefixes) |parts| {
            if (tryExistingPathAlloc(gpa, io, parts)) |found| return found;
        }
    } else |_| {}
    return null;
}

pub fn resolveBuiltinHiyoriPathAlloc(gpa: std.mem.Allocator, io: std.Io) ?[]u8 {
    const candidates = [_][]const u8{
        "Hiyori/Hiyori.model3.json",
        "hiyori_pro_zh/runtime/hiyori_pro_t11.model3.json",
    };
    for (candidates) |cand| {
        if (resolveBuiltinLive2dAsset(gpa, io, cand)) |found| return found;
    }
    return null;
}

pub fn sanitizeSlugAlloc(gpa: std.mem.Allocator, raw_name: []const u8) ![]u8 {
    const base = std.fs.path.basename(raw_name);
    var stem = base;
    const suffixes = [_][]const u8{ ".model3.json", ".zip", ".vrm", ".glb" };
    for (suffixes) |suf| {
        if (endsWithIgnoreCase(stem, suf) and stem.len > suf.len) {
            stem = stem[0 .. stem.len - suf.len];
            break;
        }
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var prev_dash = true;
    for (stem) |c| {
        if (out.items.len >= 48) break;
        if (std.ascii.isAlphanumeric(c)) {
            try out.append(gpa, std.ascii.toLower(c));
            prev_dash = false;
        } else if (!prev_dash) {
            try out.append(gpa, '-');
            prev_dash = true;
        }
    }
    while (out.items.len > 0 and out.items[out.items.len - 1] == '-') {
        _ = out.pop();
    }
    if (out.items.len == 0) {
        try out.appendSlice(gpa, "avatar");
    }
    return out.toOwnedSlice(gpa);
}

pub fn validateSlug(slug: []const u8) AvatarError!void {
    if (slug.len == 0 or slug.len > 64) return error.InvalidUploadSlug;
    if (slug[0] == '.' or slug[0] == '-') return error.InvalidUploadSlug;
    for (slug) |c| {
        const ok = std.ascii.isAlphanumeric(c) or c == '-' or c == '_';
        if (!ok) return error.InvalidUploadSlug;
    }
}

pub fn validateSafeRelPath(rel_path: []const u8) AvatarError!void {
    if (rel_path.len == 0 or rel_path.len > 220) return error.InvalidUploadRelativePath;
    if (rel_path[0] == '/' or rel_path[rel_path.len - 1] == '/') return error.InvalidUploadRelativePath;
    var depth: usize = 0;
    var it = std.mem.splitScalar(u8, rel_path, '/');
    while (it.next()) |seg| {
        depth += 1;
        if (depth > 6) return error.InvalidUploadRelativePath;
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) {
            return error.InvalidUploadRelativePath;
        }
        for (seg) |c| {
            if (c < 0x20 or c == '\\' or c == ':' or c == 0x7F) {
                return error.InvalidUploadRelativePath;
            }
        }
    }
}

fn prettyDisplayNameAlloc(gpa: std.mem.Allocator, raw_stem: []const u8) ![]u8 {
    var stem = raw_stem;
    const suffixes = [_][]const u8{ ".model3.json", ".vrm", ".glb" };
    for (suffixes) |suf| {
        if (endsWithIgnoreCase(stem, suf) and stem.len > suf.len) {
            stem = stem[0 .. stem.len - suf.len];
            break;
        }
    }
    const out = try gpa.dupe(u8, if (stem.len > 0) stem else "Avatar");
    var cap_next = true;
    for (out) |*ch| {
        if (ch.* == '-' or ch.* == '_') {
            ch.* = ' ';
            cap_next = true;
        } else if (cap_next and std.ascii.isAlphabetic(ch.*)) {
            ch.* = std.ascii.toUpper(ch.*);
            cap_next = false;
        } else {
            cap_next = false;
        }
    }
    return out;
}

fn uniqueSubdirAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    parent_dir: []const u8,
    base_slug: []const u8,
) !struct { slug: []u8, full_dir: []u8 } {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, parent_dir);

    var attempt: usize = 1;
    while (attempt <= 999) : (attempt += 1) {
        const slug = if (attempt == 1)
            try gpa.dupe(u8, base_slug)
        else
            try std.fmt.allocPrint(gpa, "{s}-{d}", .{ base_slug, attempt });
        errdefer gpa.free(slug);

        const full = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ parent_dir, slug });
        if (cwd.access(io, full, .{})) |_| {
            gpa.free(full);
            gpa.free(slug);
            continue;
        } else |_| {
            return .{ .slug = slug, .full_dir = full };
        }
    }
    return error.InvalidUploadSlug;
}

fn pathsMatch(gpa: std.mem.Allocator, a: []const u8, b: []const u8) bool {
    if (a.len == 0 or b.len == 0) return false;
    if (std.mem.eql(u8, a, b)) return true;
    const ra = std.fs.path.resolve(gpa, &.{a}) catch return false;
    defer gpa.free(ra);
    const rb = std.fs.path.resolve(gpa, &.{b}) catch return false;
    defer gpa.free(rb);
    return std.mem.eql(u8, ra, rb);
}

fn lessThanAvatar(_: void, a: AvatarEntry, b: AvatarEntry) bool {
    if (a.builtin != b.builtin) return a.builtin;
    return std.mem.order(u8, a.id, b.id) == .lt;
}

pub fn listAvatarsAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    active_settings: core.settings.ModelSettings,
) ![]AvatarEntry {
    const cwd = std.Io.Dir.cwd();
    const active_path = active_settings.modelPath();

    var items: std.ArrayList(AvatarEntry) = .empty;
    errdefer {
        for (items.items) |*item| item.deinit(gpa);
        items.deinit(gpa);
    }

    if (resolveBuiltinHiyoriPathAlloc(gpa, io)) |hiyori_path| {
        errdefer gpa.free(hiyori_path);
        const is_active = (active_path.len == 0 and active_settings.kind == .live2d) or
            pathsMatch(gpa, active_path, hiyori_path);
        const id_s = try gpa.dupe(u8, "builtin:hiyori");
        errdefer gpa.free(id_s);
        const name_s = try gpa.dupe(u8, "Hiyori");
        errdefer gpa.free(name_s);
        try items.append(gpa, .{
            .id = id_s,
            .name = name_s,
            .kind = .live2d,
            .model_path = hiyori_path,
            .builtin = true,
            .active = is_active,
        });
    } else {
        const id_s = try gpa.dupe(u8, "builtin:procedural");
        errdefer gpa.free(id_s);
        const name_s = try gpa.dupe(u8, "Default");
        errdefer gpa.free(name_s);
        const path_s = try gpa.dupe(u8, "");
        errdefer gpa.free(path_s);
        try items.append(gpa, .{
            .id = id_s,
            .name = name_s,
            .kind = .live2d,
            .model_path = path_s,
            .builtin = true,
            .active = active_path.len == 0,
        });
    }

    const live2d_root = try std.fmt.allocPrint(gpa, "{s}/live2d", .{config_dir});
    defer gpa.free(live2d_root);
    if (cwd.openDir(io, live2d_root, .{ .iterate = true })) |opened| {
        var dir = opened;
        defer dir.close(io);
        var walker = try dir.walkSelectively(gpa);
        defer walker.deinit();

        while (try walker.next(io)) |entry| {
            if (entry.kind == .directory) {
                if (std.mem.count(u8, entry.path, "/") < 4) {
                    try walker.enter(io, entry);
                }
                continue;
            }
            if (entry.kind != .file) continue;
            if (!endsWithIgnoreCase(entry.path, ".model3.json")) continue;
            validateSafeRelPath(entry.path) catch continue;

            const full_model = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ live2d_root, entry.path });
            errdefer gpa.free(full_model);
            const id_s = try std.fmt.allocPrint(gpa, "live2d:{s}", .{entry.path});
            errdefer gpa.free(id_s);

            const first_slash = std.mem.indexOfScalar(u8, entry.path, '/');
            const label_source = if (first_slash) |idx| entry.path[0..idx] else std.fs.path.basename(entry.path);
            const name_s = try prettyDisplayNameAlloc(gpa, label_source);
            errdefer gpa.free(name_s);

            const is_active = active_settings.kind == .live2d and pathsMatch(gpa, active_path, full_model);
            try items.append(gpa, .{
                .id = id_s,
                .name = name_s,
                .kind = .live2d,
                .model_path = full_model,
                .builtin = false,
                .active = is_active,
            });
        }
    } else |_| {}

    const vrm_root = try std.fmt.allocPrint(gpa, "{s}/vrm", .{config_dir});
    defer gpa.free(vrm_root);
    if (cwd.openDir(io, vrm_root, .{ .iterate = true })) |opened| {
        var dir = opened;
        defer dir.close(io);
        var walker = try dir.walkSelectively(gpa);
        defer walker.deinit();

        while (try walker.next(io)) |entry| {
            if (entry.kind == .directory) {
                if (std.mem.count(u8, entry.path, "/") < 2) {
                    try walker.enter(io, entry);
                }
                continue;
            }
            if (entry.kind != .file) continue;
            if (!endsWithIgnoreCase(entry.path, ".vrm") and !endsWithIgnoreCase(entry.path, ".glb")) continue;
            validateSafeRelPath(entry.path) catch continue;

            const full_vrm = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ vrm_root, entry.path });
            errdefer gpa.free(full_vrm);
            const id_s = try std.fmt.allocPrint(gpa, "vrm:{s}", .{entry.path});
            errdefer gpa.free(id_s);

            const first_slash = std.mem.indexOfScalar(u8, entry.path, '/');
            const label_source = if (first_slash) |idx| entry.path[0..idx] else std.fs.path.basename(entry.path);
            const name_s = try prettyDisplayNameAlloc(gpa, label_source);
            errdefer gpa.free(name_s);

            const is_active = active_settings.kind == .vrm and pathsMatch(gpa, active_path, full_vrm);
            try items.append(gpa, .{
                .id = id_s,
                .name = name_s,
                .kind = .vrm,
                .model_path = full_vrm,
                .builtin = false,
                .active = is_active,
            });
        }
    } else |_| {}

    std.mem.sort(AvatarEntry, items.items, {}, lessThanAvatar);
    return items.toOwnedSlice(gpa);
}

pub fn findAvatarByIdAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    active_settings: core.settings.ModelSettings,
    avatar_id: []const u8,
) !AvatarEntry {
    const list = try listAvatarsAlloc(gpa, io, config_dir, active_settings);
    defer freeAvatarList(gpa, list);

    for (list) |item| {
        if (std.mem.eql(u8, item.id, avatar_id)) {
            const id_c = try gpa.dupe(u8, item.id);
            errdefer gpa.free(id_c);
            const name_c = try gpa.dupe(u8, item.name);
            errdefer gpa.free(name_c);
            const path_c = try gpa.dupe(u8, item.model_path);
            return .{
                .id = id_c,
                .name = name_c,
                .kind = item.kind,
                .model_path = path_c,
                .builtin = item.builtin,
                .active = item.active,
            };
        }
    }
    return error.AvatarNotFound;
}

fn sanitizeArchiveEntryPath(raw: []const u8, out_buf: []u8) ?[]const u8 {
    if (raw.len == 0) return null;
    if (raw[raw.len - 1] == '/' or raw[raw.len - 1] == '\\') return null;

    var len: usize = 0;
    for (raw) |c| {
        if (len >= out_buf.len) return null;
        out_buf[len] = if (c == '\\') '/' else c;
        len += 1;
    }
    const norm = std.mem.trim(u8, out_buf[0..len], "/");
    if (norm.len == 0) return null;
    if (std.mem.startsWith(u8, norm, "__MACOSX/")) return null;
    const base = std.fs.path.basename(norm);
    if (std.mem.eql(u8, base, ".DS_Store") or std.mem.startsWith(u8, base, "._")) return null;

    validateSafeRelPath(norm) catch return null;
    return norm;
}

pub fn uploadSingleOrZip(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    raw_filename: []const u8,
    payload: []const u8,
) !AvatarEntry {
    const cwd = std.Io.Dir.cwd();
    const base_slug = try sanitizeSlugAlloc(gpa, raw_filename);
    defer gpa.free(base_slug);

    if (endsWithIgnoreCase(raw_filename, ".vrm") or endsWithIgnoreCase(raw_filename, ".glb")) {
        if (payload.len < 12 or !std.mem.eql(u8, payload[0..4], "glTF")) {
            return error.InvalidVrmBinary;
        }
        const vrm_parent = try std.fmt.allocPrint(gpa, "{s}/vrm", .{config_dir});
        defer gpa.free(vrm_parent);

        const uniq = try uniqueSubdirAlloc(gpa, io, vrm_parent, base_slug);
        defer gpa.free(uniq.slug);
        defer gpa.free(uniq.full_dir);

        try cwd.createDirPath(io, uniq.full_dir);
        const ext = if (endsWithIgnoreCase(raw_filename, ".glb")) ".glb" else ".vrm";
        const file_path = try std.fmt.allocPrint(gpa, "{s}/{s}{s}", .{ uniq.full_dir, uniq.slug, ext });
        errdefer gpa.free(file_path);

        try cwd.writeFile(io, .{ .sub_path = file_path, .data = payload });

        const id_s = try std.fmt.allocPrint(gpa, "vrm:{s}/{s}{s}", .{ uniq.slug, uniq.slug, ext });
        errdefer gpa.free(id_s);
        const name_s = try prettyDisplayNameAlloc(gpa, uniq.slug);
        return .{
            .id = id_s,
            .name = name_s,
            .kind = .vrm,
            .model_path = file_path,
            .builtin = false,
            .active = true,
        };
    }

    if (endsWithIgnoreCase(raw_filename, ".zip")) {
        const staging_parent = try std.fmt.allocPrint(gpa, "{s}/.staging", .{config_dir});
        defer gpa.free(staging_parent);
        const staging = try uniqueSubdirAlloc(gpa, io, staging_parent, "extract");
        defer gpa.free(staging.slug);
        defer gpa.free(staging.full_dir);

        try cwd.createDirPath(io, staging.full_dir);
        defer cwd.deleteTree(io, staging.full_dir) catch {};

        const zip_path = try std.fmt.allocPrint(gpa, "{s}/upload.zip", .{staging.full_dir});
        defer gpa.free(zip_path);
        try cwd.writeFile(io, .{ .sub_path = zip_path, .data = payload });

        const extracted_root = try std.fmt.allocPrint(gpa, "{s}/files", .{staging.full_dir});
        defer gpa.free(extracted_root);
        try cwd.createDirPath(io, extracted_root);

        {
            var zip_file = try cwd.openFile(io, zip_path, .{});
            defer zip_file.close(io);
            var r_buf: [65536]u8 = undefined;
            var zip_reader = zip_file.reader(io, &r_buf);
            var out_dir = try cwd.openDir(io, extracted_root, .{});
            defer out_dir.close(io);

            var it = try std.zip.Iterator.init(&zip_reader);
            var raw_name_buf: [2048]u8 = undefined;
            var clean_name_buf: [2048]u8 = undefined;
            var w_buf: [65536]u8 = undefined;
            var total_bytes: u64 = 0;
            var file_count: usize = 0;

            while (try it.next()) |entry| {
                if (entry.uncompressed_size > 128 * 1024 * 1024) return error.ArchiveTooLarge;
                total_bytes += entry.uncompressed_size;
                if (total_bytes > 256 * 1024 * 1024 or file_count >= 512) return error.ArchiveTooLarge;

                const raw_entry = try entry.getFilename(&zip_reader, &raw_name_buf, .{ .allow_backslashes = true });
                const rel_out = sanitizeArchiveEntryPath(raw_entry, &clean_name_buf) orelse continue;

                if (std.fs.path.dirname(rel_out)) |parent| {
                    if (parent.len > 0) try out_dir.createDirPath(io, parent);
                }
                var out_file = try out_dir.createFile(io, rel_out, .{ .truncate = true });
                defer out_file.close(io);
                var fw = out_file.writer(io, &w_buf);
                try entry.extractTo(&zip_reader, &fw.interface);
                try fw.interface.flush();
                file_count += 1;
            }
        }

        var found_model3: ?[]u8 = null;
        defer if (found_model3) |m| gpa.free(m);
        var found_vrm: ?[]u8 = null;
        defer if (found_vrm) |v| gpa.free(v);

        {
            var ext_dir = try cwd.openDir(io, extracted_root, .{ .iterate = true });
            defer ext_dir.close(io);
            var walker = try ext_dir.walkSelectively(gpa);
            defer walker.deinit();

            while (try walker.next(io)) |entry| {
                if (entry.kind == .directory) {
                    if (std.mem.count(u8, entry.path, "/") < 5) try walker.enter(io, entry);
                    continue;
                }
                if (entry.kind != .file) continue;
                if (found_model3 == null and endsWithIgnoreCase(entry.path, ".model3.json")) {
                    found_model3 = try gpa.dupe(u8, entry.path);
                } else if (found_vrm == null and (endsWithIgnoreCase(entry.path, ".vrm") or endsWithIgnoreCase(entry.path, ".glb"))) {
                    found_vrm = try gpa.dupe(u8, entry.path);
                }
            }
        }

        if (found_model3) |rel_m3| {
            const live2d_parent = try std.fmt.allocPrint(gpa, "{s}/live2d", .{config_dir});
            defer gpa.free(live2d_parent);
            const uniq = try uniqueSubdirAlloc(gpa, io, live2d_parent, base_slug);
            defer gpa.free(uniq.slug);
            defer gpa.free(uniq.full_dir);

            const move_src = if (std.fs.path.dirname(rel_m3)) |m3_dir|
                try std.fmt.allocPrint(gpa, "{s}/{s}", .{ extracted_root, m3_dir })
            else
                try gpa.dupe(u8, extracted_root);
            defer gpa.free(move_src);

            const m3_base = std.fs.path.basename(rel_m3);
            try std.Io.Dir.rename(cwd, move_src, cwd, uniq.full_dir, io);

            const final_model_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ uniq.full_dir, m3_base });
            errdefer gpa.free(final_model_path);
            const id_s = try std.fmt.allocPrint(gpa, "live2d:{s}/{s}", .{ uniq.slug, m3_base });
            errdefer gpa.free(id_s);
            const name_s = try prettyDisplayNameAlloc(gpa, uniq.slug);
            return .{
                .id = id_s,
                .name = name_s,
                .kind = .live2d,
                .model_path = final_model_path,
                .builtin = false,
                .active = true,
            };
        }

        if (found_vrm) |rel_vrm| {
            const vrm_src = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ extracted_root, rel_vrm });
            defer gpa.free(vrm_src);
            const vrm_bytes = try cwd.readFileAlloc(io, vrm_src, gpa, .limited(128 * 1024 * 1024));
            defer gpa.free(vrm_bytes);
            return uploadSingleOrZip(gpa, io, config_dir, std.fs.path.basename(rel_vrm), vrm_bytes);
        }

        return error.NoAvatarModelInArchive;
    }

    return error.UnsupportedAvatarUploadFormat;
}

pub fn writeFolderFile(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    slug: []const u8,
    rel_path: []const u8,
    payload: []const u8,
) !void {
    try validateSlug(slug);
    try validateSafeRelPath(rel_path);

    const cwd = std.Io.Dir.cwd();
    const full_path = try std.fmt.allocPrint(gpa, "{s}/live2d/{s}/{s}", .{ config_dir, slug, rel_path });
    defer gpa.free(full_path);

    if (std.fs.path.dirname(full_path)) |parent| {
        try cwd.createDirPath(io, parent);
    }
    try cwd.writeFile(io, .{ .sub_path = full_path, .data = payload });
}

pub fn finalizeFolderUpload(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    slug: []const u8,
) !AvatarEntry {
    try validateSlug(slug);
    const cwd = std.Io.Dir.cwd();
    const folder_path = try std.fmt.allocPrint(gpa, "{s}/live2d/{s}", .{ config_dir, slug });
    defer gpa.free(folder_path);

    var found_m3: ?[]u8 = null;
    errdefer if (found_m3) |m| gpa.free(m);

    {
        var dir = cwd.openDir(io, folder_path, .{ .iterate = true }) catch return error.AvatarNotFound;
        defer dir.close(io);
        var walker = try dir.walkSelectively(gpa);
        defer walker.deinit();

        while (try walker.next(io)) |entry| {
            if (entry.kind == .directory) {
                if (std.mem.count(u8, entry.path, "/") < 4) try walker.enter(io, entry);
                continue;
            }
            if (entry.kind == .file and endsWithIgnoreCase(entry.path, ".model3.json")) {
                found_m3 = try gpa.dupe(u8, entry.path);
                break;
            }
        }
    }

    const rel_m3 = found_m3 orelse {
        cwd.deleteTree(io, folder_path) catch {};
        return error.NoLive2dModelJsonInFolder;
    };
    defer gpa.free(rel_m3);

    const full_model = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ folder_path, rel_m3 });
    errdefer gpa.free(full_model);
    const id_s = try std.fmt.allocPrint(gpa, "live2d:{s}/{s}", .{ slug, rel_m3 });
    errdefer gpa.free(id_s);
    const name_s = try prettyDisplayNameAlloc(gpa, slug);
    return .{
        .id = id_s,
        .name = name_s,
        .kind = .live2d,
        .model_path = full_model,
        .builtin = false,
        .active = true,
    };
}

fn removeCachedThumb(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    avatar_id: []const u8,
) void {
    const cwd = std.Io.Dir.cwd();
    const hash = std.hash.Wyhash.hash(0x5448_554D_4200_0001, avatar_id);
    if (std.fmt.allocPrint(gpa, "{s}/.cache/thumbs/{x:0>16}.png", .{ config_dir, hash })) |png_p| {
        defer gpa.free(png_p);
        cwd.deleteFile(io, png_p) catch {};
    } else |_| {}
    if (std.fmt.allocPrint(gpa, "{s}/.cache/thumbs/{x:0>16}.jpg", .{ config_dir, hash })) |jpg_p| {
        defer gpa.free(jpg_p);
        cwd.deleteFile(io, jpg_p) catch {};
    } else |_| {}
}

pub fn deleteAvatarById(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    avatar_id: []const u8,
) !void {
    if (std.mem.startsWith(u8, avatar_id, "builtin:")) {
        return error.CannotDeleteBuiltinAvatar;
    }
    const cwd = std.Io.Dir.cwd();
    if (std.mem.startsWith(u8, avatar_id, "live2d:")) {
        const rel = avatar_id["live2d:".len..];
        try validateSafeRelPath(rel);
        const first_slash = std.mem.indexOfScalar(u8, rel, '/') orelse return error.InvalidAvatarId;
        const slug = rel[0..first_slash];
        try validateSlug(slug);
        const target_dir = try std.fmt.allocPrint(gpa, "{s}/live2d/{s}", .{ config_dir, slug });
        defer gpa.free(target_dir);
        cwd.access(io, target_dir, .{}) catch return error.AvatarNotFound;
        try cwd.deleteTree(io, target_dir);
        removeCachedThumb(gpa, io, config_dir, avatar_id);
        return;
    }
    if (std.mem.startsWith(u8, avatar_id, "vrm:")) {
        const rel = avatar_id["vrm:".len..];
        try validateSafeRelPath(rel);
        if (std.mem.indexOfScalar(u8, rel, '/')) |slash| {
            const slug = rel[0..slash];
            try validateSlug(slug);
            const target_dir = try std.fmt.allocPrint(gpa, "{s}/vrm/{s}", .{ config_dir, slug });
            defer gpa.free(target_dir);
            cwd.access(io, target_dir, .{}) catch return error.AvatarNotFound;
            try cwd.deleteTree(io, target_dir);
        } else {
            const target_file = try std.fmt.allocPrint(gpa, "{s}/vrm/{s}", .{ config_dir, rel });
            defer gpa.free(target_file);
            try cwd.deleteFile(io, target_file);
        }
        removeCachedThumb(gpa, io, config_dir, avatar_id);
        return;
    }
    return error.InvalidAvatarId;
}

fn edgeFn(ax: f32, ay: f32, bx: f32, by: f32, px: f32, py: f32) f32 {
    return (px - ax) * (by - ay) - (py - ay) * (bx - ax);
}

fn sampleTexPremul(img: live2d.png.RgbaImage, u: f32, v: f32) [4]f32 {
    if (img.width == 0 or img.height == 0 or img.pixels.len < @as(usize, img.width) * @as(usize, img.height) * 4) {
        return .{ 0.0, 0.0, 0.0, 0.0 };
    }
    const cu = core.avatar.clamp01(u);
    const cv = core.avatar.clamp01(v);
    const fx = cu * @as(f32, @floatFromInt(img.width - 1));
    const fy = cv * @as(f32, @floatFromInt(img.height - 1));
    const x0: u32 = @intFromFloat(@floor(fx));
    const y0: u32 = @intFromFloat(@floor(fy));
    const x1: u32 = @min(img.width - 1, x0 + 1);
    const y1: u32 = @min(img.height - 1, y0 + 1);
    const tx = fx - @as(f32, @floatFromInt(x0));
    const ty = fy - @as(f32, @floatFromInt(y0));

    const fetch = struct {
        fn at(im: live2d.png.RgbaImage, x: u32, y: u32) [4]f32 {
            const idx = (@as(usize, y) * @as(usize, im.width) + @as(usize, x)) * 4;
            return .{
                @as(f32, @floatFromInt(im.pixels[idx + 0])) / 255.0,
                @as(f32, @floatFromInt(im.pixels[idx + 1])) / 255.0,
                @as(f32, @floatFromInt(im.pixels[idx + 2])) / 255.0,
                @as(f32, @floatFromInt(im.pixels[idx + 3])) / 255.0,
            };
        }
    }.at;

    const c00 = fetch(img, x0, y0);
    const c10 = fetch(img, x1, y0);
    const c01 = fetch(img, x0, y1);
    const c11 = fetch(img, x1, y1);

    var out: [4]f32 = undefined;
    for (0..4) |k| {
        const top = c00[k] * (1.0 - tx) + c10[k] * tx;
        const bot = c01[k] * (1.0 - tx) + c11[k] * tx;
        out[k] = top * (1.0 - ty) + bot * ty;
    }
    return out;
}

const PortraitMapping = struct {
    scale: f32,
    cx_model: f32,
    top_model_y: f32,
    out_w: f32,

    fn toScreen(self: PortraitMapping, px: f32, py: f32) [2]f32 {
        return .{
            self.out_w * 0.5 + (px - self.cx_model) * self.scale,
            10.0 + (self.top_model_y - py) * self.scale,
        };
    }
};

fn rasterizeDrawableAlphaMask(
    drawable: live2d.DrawableMesh,
    textures: []const live2d.png.RgbaImage,
    map: PortraitMapping,
    mask_buf: []f32,
    w: u32,
    h: u32,
) void {
    if (drawable.texture_index >= textures.len) return;
    const tex = textures[drawable.texture_index];
    const vert_count = @min(drawable.positions.len, drawable.uvs.len);
    if (vert_count == 0 or drawable.indices.len < 3) return;

    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const tri_len = (drawable.indices.len / 3) * 3;
    var ti: usize = 0;
    while (ti + 2 < tri_len) : (ti += 3) {
        const idx0 = drawable.indices[ti];
        const idx1 = drawable.indices[ti + 1];
        const idx2 = drawable.indices[ti + 2];
        if (idx0 >= vert_count or idx1 >= vert_count or idx2 >= vert_count) continue;

        const p0 = map.toScreen(drawable.positions[idx0].x, drawable.positions[idx0].y);
        const p1 = map.toScreen(drawable.positions[idx1].x, drawable.positions[idx1].y);
        const p2 = map.toScreen(drawable.positions[idx2].x, drawable.positions[idx2].y);

        const area = edgeFn(p0[0], p0[1], p1[0], p1[1], p2[0], p2[1]);
        if (@abs(area) < 1e-5) continue;
        const inv_area = 1.0 / area;

        const min_x: u32 = @intFromFloat(@max(0.0, @floor(@min(p0[0], @min(p1[0], p2[0])))));
        const max_x: u32 = @intFromFloat(@min(wf - 1.0, @ceil(@max(p0[0], @max(p1[0], p2[0])))));
        const min_y: u32 = @intFromFloat(@max(0.0, @floor(@min(p0[1], @min(p1[1], p2[1])))));
        const max_y: u32 = @intFromFloat(@min(hf - 1.0, @ceil(@max(p0[1], @max(p1[1], p2[1])))));
        if (min_x > max_x or min_y > max_y) continue;

        const uv0 = drawable.uvs[idx0];
        const uv1 = drawable.uvs[idx1];
        const uv2 = drawable.uvs[idx2];

        var py: u32 = min_y;
        while (py <= max_y) : (py += 1) {
            var px: u32 = min_x;
            while (px <= max_x) : (px += 1) {
                const sx = @as(f32, @floatFromInt(px)) + 0.5;
                const sy = @as(f32, @floatFromInt(py)) + 0.5;
                const w0 = edgeFn(p1[0], p1[1], p2[0], p2[1], sx, sy) * inv_area;
                const w1 = edgeFn(p2[0], p2[1], p0[0], p0[1], sx, sy) * inv_area;
                const w2 = 1.0 - w0 - w1;
                if (w0 < 0.0 or w1 < 0.0 or w2 < 0.0) continue;

                const u = uv0.x * w0 + uv1.x * w1 + uv2.x * w2;
                const v = 1.0 - (uv0.y * w0 + uv1.y * w1 + uv2.y * w2);
                const sample = sampleTexPremul(tex, u, v);
                const idx = @as(usize, py) * @as(usize, w) + @as(usize, px);
                mask_buf[idx] = core.avatar.clamp01(mask_buf[idx] + sample[3] * (1.0 - mask_buf[idx]));
            }
        }
    }
}

fn renderLive2dPortraitRgba(
    gpa: std.mem.Allocator,
    io: std.Io,
    model_path: []const u8,
    rgba_out: []u8,
    w: u32,
    h: u32,
) bool {
    var av = live2d.Live2dAvatar.init(gpa, 0x5052_4556_4945_5701);
    defer av.deinit();
    av.max_texture_dim = 512;

    if (resolveBuiltinLive2dAsset(gpa, io, platformCubismLibName())) |lib_path| {
        defer gpa.free(lib_path);
        _ = av.tryLoadCubismCore(lib_path);
    }
    if (av.cubism_lib == null) {
        _ = av.tryLoadCubismCore(null);
    }
    if (av.cubism_lib == null) return false;

    av.loadModelFromFile(io, model_path) catch return false;
    _ = av.step(.{ .dt = 0.016, .emotion = .neutral }) catch return false;

    const scene = av.renderScene();
    if (!scene.using_cubism_core or scene.drawables.len == 0 or scene.textures.len == 0) return false;

    var min_x: f32 = 1e9;
    var max_x: f32 = -1e9;
    var min_y: f32 = 1e9;
    var max_y: f32 = -1e9;
    for (scene.drawables) |d| {
        if (d.opacity <= 0.01) continue;
        for (d.positions) |pt| {
            if (!std.math.isFinite(pt.x) or !std.math.isFinite(pt.y)) continue;
            min_x = @min(min_x, pt.x);
            max_x = @max(max_x, pt.x);
            min_y = @min(min_y, pt.y);
            max_y = @max(max_y, pt.y);
        }
    }
    if (!(max_x > min_x and max_y > min_y)) return false;

    const full_h = max_y - min_y;
    const crop_h = @max(0.25, full_h * 0.56);
    const crop_w = @max(0.25, (max_x - min_x) * 0.88);
    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const scale = @min((wf - 14.0) / crop_w, (hf - 12.0) / crop_h);
    const map: PortraitMapping = .{
        .scale = scale,
        .cx_model = (min_x + max_x) * 0.5,
        .top_model_y = max_y,
        .out_w = wf,
    };

    const px_count = @as(usize, w) * @as(usize, h);
    const accum = gpa.alloc([4]f32, px_count) catch return false;
    defer gpa.free(accum);
    for (accum) |*slot| slot.* = .{ 0.0, 0.0, 0.0, 0.0 };

    const mask_buf = gpa.alloc(f32, px_count) catch return false;
    defer gpa.free(mask_buf);

    for (scene.drawables) |drawable| {
        const op = core.avatar.clamp01(drawable.opacity);
        if (op <= 0.004) continue;
        if (drawable.texture_index >= scene.textures.len) continue;
        const tex = scene.textures[drawable.texture_index];
        const vert_count = @min(drawable.positions.len, drawable.uvs.len);
        if (vert_count == 0 or drawable.indices.len < 3) continue;

        const has_mask = drawable.masks.len > 0;
        if (has_mask) {
            @memset(mask_buf, 0.0);
            for (drawable.masks) |raw_mid| {
                if (raw_mid < 0) continue;
                const mid: usize = @intCast(raw_mid);
                if (mid < scene.all_drawables.len) {
                    rasterizeDrawableAlphaMask(scene.all_drawables[mid], scene.textures, map, mask_buf, w, h);
                }
            }
        }

        const mr = core.avatar.clamp01(drawable.multiply_color[0]);
        const mg = core.avatar.clamp01(drawable.multiply_color[1]);
        const mb = core.avatar.clamp01(drawable.multiply_color[2]);

        const tri_len = (drawable.indices.len / 3) * 3;
        var ti: usize = 0;
        while (ti + 2 < tri_len) : (ti += 3) {
            const idx0 = drawable.indices[ti];
            const idx1 = drawable.indices[ti + 1];
            const idx2 = drawable.indices[ti + 2];
            if (idx0 >= vert_count or idx1 >= vert_count or idx2 >= vert_count) continue;

            const p0 = map.toScreen(drawable.positions[idx0].x, drawable.positions[idx0].y);
            const p1 = map.toScreen(drawable.positions[idx1].x, drawable.positions[idx1].y);
            const p2 = map.toScreen(drawable.positions[idx2].x, drawable.positions[idx2].y);

            const area = edgeFn(p0[0], p0[1], p1[0], p1[1], p2[0], p2[1]);
            if (@abs(area) < 1e-5) continue;
            const inv_area = 1.0 / area;

            const sx_min: u32 = @intFromFloat(@max(0.0, @floor(@min(p0[0], @min(p1[0], p2[0])))));
            const sx_max: u32 = @intFromFloat(@min(wf - 1.0, @ceil(@max(p0[0], @max(p1[0], p2[0])))));
            const sy_min: u32 = @intFromFloat(@max(0.0, @floor(@min(p0[1], @min(p1[1], p2[1])))));
            const sy_max: u32 = @intFromFloat(@min(hf - 1.0, @ceil(@max(p0[1], @max(p1[1], p2[1])))));
            if (sx_min > sx_max or sy_min > sy_max) continue;

            const uv0 = drawable.uvs[idx0];
            const uv1 = drawable.uvs[idx1];
            const uv2 = drawable.uvs[idx2];

            var py: u32 = sy_min;
            while (py <= sy_max) : (py += 1) {
                var px: u32 = sx_min;
                while (px <= sx_max) : (px += 1) {
                    const sx = @as(f32, @floatFromInt(px)) + 0.5;
                    const sy = @as(f32, @floatFromInt(py)) + 0.5;
                    const w0 = edgeFn(p1[0], p1[1], p2[0], p2[1], sx, sy) * inv_area;
                    const w1 = edgeFn(p2[0], p2[1], p0[0], p0[1], sx, sy) * inv_area;
                    const w2 = 1.0 - w0 - w1;
                    if (w0 < 0.0 or w1 < 0.0 or w2 < 0.0) continue;

                    const pix_idx = @as(usize, py) * @as(usize, w) + @as(usize, px);
                    var mask_a: f32 = 1.0;
                    if (has_mask) {
                        mask_a = if (drawable.is_inverted_mask) (1.0 - mask_buf[pix_idx]) else mask_buf[pix_idx];
                        if (mask_a <= 0.004) continue;
                    }

                    const u = uv0.x * w0 + uv1.x * w1 + uv2.x * w2;
                    const v = 1.0 - (uv0.y * w0 + uv1.y * w1 + uv2.y * w2);
                    const sample = sampleTexPremul(tex, u, v);
                    const eff = op * mask_a;
                    const sr = sample[0] * mr * eff;
                    const sg = sample[1] * mg * eff;
                    const sb = sample[2] * mb * eff;
                    const sa = sample[3] * eff;
                    if (sa <= 0.002) continue;

                    const dst = accum[pix_idx];
                    switch (drawable.blend_mode) {
                        .additive => {
                            accum[pix_idx] = .{
                                core.avatar.clamp01(dst[0] + sr),
                                core.avatar.clamp01(dst[1] + sg),
                                core.avatar.clamp01(dst[2] + sb),
                                dst[3],
                            };
                        },
                        .multiplicative => {
                            accum[pix_idx] = .{
                                dst[0] * ((1.0 - sa) + sr),
                                dst[1] * ((1.0 - sa) + sg),
                                dst[2] * ((1.0 - sa) + sb),
                                dst[3],
                            };
                        },
                        .normal => {
                            const inv = 1.0 - sa;
                            accum[pix_idx] = .{
                                sr + dst[0] * inv,
                                sg + dst[1] * inv,
                                sb + dst[2] * inv,
                                sa + dst[3] * inv,
                            };
                        },
                    }
                }
            }
        }
    }

    for (accum, 0..) |p, idx| {
        const a = core.avatar.clamp01(p[3]);
        if (a <= 0.003) {
            @memset(rgba_out[idx * 4 .. idx * 4 + 4], 0);
        } else {
            rgba_out[idx * 4 + 0] = @intFromFloat(core.avatar.clamp01(p[0] / a) * 255.0);
            rgba_out[idx * 4 + 1] = @intFromFloat(core.avatar.clamp01(p[1] / a) * 255.0);
            rgba_out[idx * 4 + 2] = @intFromFloat(core.avatar.clamp01(p[2] / a) * 255.0);
            rgba_out[idx * 4 + 3] = @intFromFloat(a * 255.0);
        }
    }
    return true;
}

fn tryExtractEmbeddedVrmThumbAlloc(gpa: std.mem.Allocator, glb_bytes: []const u8) ?ThumbnailPayload {
    if (glb_bytes.len < 28 or !std.mem.eql(u8, glb_bytes[0..4], "glTF")) return null;
    const json_len: usize = std.mem.readInt(u32, glb_bytes[12..16], .little);
    const json_type = std.mem.readInt(u32, glb_bytes[16..20], .little);
    if (json_type != 0x4E4F534A or 20 + json_len > glb_bytes.len) return null;
    const json_slice = glb_bytes[20 .. 20 + json_len];

    const bin_hdr_off = 20 + json_len;
    if (bin_hdr_off + 8 > glb_bytes.len) return null;
    const bin_len: usize = std.mem.readInt(u32, glb_bytes[bin_hdr_off..][0..4], .little);
    const bin_start = bin_hdr_off + 8;
    if (bin_start + bin_len > glb_bytes.len) return null;
    const bin_slice = glb_bytes[bin_start .. bin_start + bin_len];

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, json_slice, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const root = parsed.value.object;

    const exts = root.get("extensions") orelse return null;
    if (exts != .object) return null;

    var image_idx: ?usize = null;
    if (exts.object.get("VRMC_vrm")) |vrm1| {
        if (vrm1 == .object) {
            if (vrm1.object.get("meta")) |meta| {
                if (meta == .object) {
                    if (meta.object.get("thumbnailImage")) |ti| {
                        if (ti == .integer and ti.integer >= 0) image_idx = @intCast(ti.integer);
                    }
                }
            }
        }
    }
    if (image_idx == null) {
        if (exts.object.get("VRM")) |vrm0| {
            if (vrm0 == .object) {
                if (vrm0.object.get("meta")) |meta| {
                    if (meta == .object) {
                        if (meta.object.get("texture")) |tex_i| {
                            if (tex_i == .integer and tex_i.integer >= 0) {
                                const ti: usize = @intCast(tex_i.integer);
                                if (root.get("textures")) |tex_arr| {
                                    if (tex_arr == .array and ti < tex_arr.array.items.len) {
                                        const t_obj = tex_arr.array.items[ti];
                                        if (t_obj == .object) {
                                            if (t_obj.object.get("source")) |src_i| {
                                                if (src_i == .integer and src_i.integer >= 0) {
                                                    image_idx = @intCast(src_i.integer);
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    const img_i = image_idx orelse return null;
    const images_val = root.get("images") orelse return null;
    if (images_val != .array or img_i >= images_val.array.items.len) return null;
    const img_obj = images_val.array.items[img_i];
    if (img_obj != .object) return null;

    const bv_val = img_obj.object.get("bufferView") orelse return null;
    if (bv_val != .integer or bv_val.integer < 0) return null;
    const bv_i: usize = @intCast(bv_val.integer);

    const bvs_val = root.get("bufferViews") orelse return null;
    if (bvs_val != .array or bv_i >= bvs_val.array.items.len) return null;
    const bv_obj = bvs_val.array.items[bv_i];
    if (bv_obj != .object) return null;

    const byte_off: usize = if (bv_obj.object.get("byteOffset")) |bo|
        if (bo == .integer and bo.integer >= 0) @intCast(bo.integer) else 0
    else
        0;
    const byte_len_val = bv_obj.object.get("byteLength") orelse return null;
    if (byte_len_val != .integer or byte_len_val.integer <= 0) return null;
    const byte_len: usize = @intCast(byte_len_val.integer);
    if (byte_off + byte_len > bin_slice.len) return null;

    const img_bytes = bin_slice[byte_off .. byte_off + byte_len];
    const is_png = img_bytes.len >= 8 and std.mem.eql(u8, img_bytes[0..4], "\x89PNG");
    const is_jpg = img_bytes.len >= 4 and img_bytes[0] == 0xFF and img_bytes[1] == 0xD8;
    if (!is_png and !is_jpg) return null;

    const copy = gpa.dupe(u8, img_bytes) catch return null;
    return .{
        .bytes = copy,
        .mime = if (is_png) "image/png" else "image/jpeg",
    };
}

fn renderVrmPortraitRgba(
    gpa: std.mem.Allocator,
    glb_bytes: []const u8,
    rgba_out: []u8,
    w: u32,
    h: u32,
) bool {
    var av = vrm.backend.VrmAvatar.init(gpa, null) catch return false;
    defer av.deinit();
    av.loadGlb(glb_bytes) catch return false;
    av.camera.distance = 1.35;
    av.camera.target = .{ 0.0, 1.36, 0.0 };
    _ = av.step(.{ .dt = 0.016 }) catch return false;

    const wf: f32 = @floatFromInt(w);
    const hf: f32 = @floatFromInt(h);
    const tris = av.projectTriangles(wf, hf) catch return false;

    @memset(rgba_out, 0);
    for (tris) |tri| {
        const area = edgeFn(tri.p0[0], tri.p0[1], tri.p1[0], tri.p1[1], tri.p2[0], tri.p2[1]);
        if (@abs(area) < 1e-4) continue;
        const inv_area = 1.0 / area;

        const min_x: u32 = @intFromFloat(@max(0.0, @floor(@min(tri.p0[0], @min(tri.p1[0], tri.p2[0])))));
        const max_x: u32 = @intFromFloat(@min(wf - 1.0, @ceil(@max(tri.p0[0], @max(tri.p1[0], tri.p2[0])))));
        const min_y: u32 = @intFromFloat(@max(0.0, @floor(@min(tri.p0[1], @min(tri.p1[1], tri.p2[1])))));
        const max_y: u32 = @intFromFloat(@min(hf - 1.0, @ceil(@max(tri.p0[1], @max(tri.p1[1], tri.p2[1])))));
        if (min_x > max_x or min_y > max_y) continue;

        var py: u32 = min_y;
        while (py <= max_y) : (py += 1) {
            var px: u32 = min_x;
            while (px <= max_x) : (px += 1) {
                const sx = @as(f32, @floatFromInt(px)) + 0.5;
                const sy = @as(f32, @floatFromInt(py)) + 0.5;
                const w0 = edgeFn(tri.p1[0], tri.p1[1], tri.p2[0], tri.p2[1], sx, sy) * inv_area;
                const w1 = edgeFn(tri.p2[0], tri.p2[1], tri.p0[0], tri.p0[1], sx, sy) * inv_area;
                const w2 = 1.0 - w0 - w1;
                if (w0 < 0.0 or w1 < 0.0 or w2 < 0.0) continue;

                const off = (@as(usize, py) * @as(usize, w) + @as(usize, px)) * 4;
                rgba_out[off + 0] = tri.color[0];
                rgba_out[off + 1] = tri.color[1];
                rgba_out[off + 2] = tri.color[2];
                rgba_out[off + 3] = tri.color[3];
            }
        }
    }
    return true;
}

fn fillMonochromeSilhouetteRgba(rgba_out: []u8, w: u32, h: u32) void {
    @memset(rgba_out, 0);
    const cx = @as(f32, @floatFromInt(w)) * 0.5;
    const head_cy = @as(f32, @floatFromInt(h)) * 0.36;
    const head_r = @as(f32, @floatFromInt(w)) * 0.19;
    const body_cy = @as(f32, @floatFromInt(h)) * 0.88;
    const body_rx = @as(f32, @floatFromInt(w)) * 0.34;
    const body_ry = @as(f32, @floatFromInt(h)) * 0.36;

    for (0..h) |y| {
        for (0..w) |x| {
            const fx = @as(f32, @floatFromInt(x)) + 0.5;
            const fy = @as(f32, @floatFromInt(y)) + 0.5;
            const dh = std.math.hypot(fx - cx, fy - head_cy);
            const db = std.math.hypot((fx - cx) / body_rx, (fy - body_cy) / body_ry);
            if (dh <= head_r or db <= 1.0) {
                const off = (y * @as(usize, w) + x) * 4;
                rgba_out[off + 0] = 132;
                rgba_out[off + 1] = 132;
                rgba_out[off + 2] = 138;
                rgba_out[off + 3] = 210;
            }
        }
    }
}

pub fn getOrRenderThumbnailAlloc(
    gpa: std.mem.Allocator,
    io: std.Io,
    config_dir: []const u8,
    entry: AvatarEntry,
) !ThumbnailPayload {
    const cwd = std.Io.Dir.cwd();
    const cache_dir = try std.fmt.allocPrint(gpa, "{s}/.cache/thumbs", .{config_dir});
    defer gpa.free(cache_dir);
    cwd.createDirPath(io, cache_dir) catch {};

    const hash = std.hash.Wyhash.hash(0x5448_554D_4200_0001, entry.id);
    const cached_png = try std.fmt.allocPrint(gpa, "{s}/{x:0>16}.png", .{ cache_dir, hash });
    defer gpa.free(cached_png);
    const cached_jpg = try std.fmt.allocPrint(gpa, "{s}/{x:0>16}.jpg", .{ cache_dir, hash });
    defer gpa.free(cached_jpg);

    if (cwd.readFileAlloc(io, cached_png, gpa, .limited(8 * 1024 * 1024))) |bytes| {
        return .{ .bytes = bytes, .mime = "image/png" };
    } else |_| {}
    if (cwd.readFileAlloc(io, cached_jpg, gpa, .limited(8 * 1024 * 1024))) |bytes| {
        return .{ .bytes = bytes, .mime = "image/jpeg" };
    } else |_| {}

    if (entry.kind == .vrm and entry.model_path.len > 0) {
        if (cwd.readFileAlloc(io, entry.model_path, gpa, .limited(128 * 1024 * 1024))) |glb_bytes| {
            defer gpa.free(glb_bytes);
            if (tryExtractEmbeddedVrmThumbAlloc(gpa, glb_bytes)) |embedded| {
                const cache_target = if (std.mem.eql(u8, embedded.mime, "image/jpeg")) cached_jpg else cached_png;
                cwd.writeFile(io, .{ .sub_path = cache_target, .data = embedded.bytes }) catch {};
                return embedded;
            }
            const rgba = try gpa.alloc(u8, @as(usize, thumb_width) * @as(usize, thumb_height) * 4);
            defer gpa.free(rgba);
            if (!renderVrmPortraitRgba(gpa, glb_bytes, rgba, thumb_width, thumb_height)) {
                fillMonochromeSilhouetteRgba(rgba, thumb_width, thumb_height);
            }
            const png_bytes = try live2d.png.encodeRgbaPngAlloc(gpa, thumb_width, thumb_height, rgba);
            cwd.writeFile(io, .{ .sub_path = cached_png, .data = png_bytes }) catch {};
            return .{ .bytes = png_bytes, .mime = "image/png" };
        } else |_| {}
    }

    if (entry.kind == .live2d and entry.model_path.len > 0) {
        if (std.fs.path.dirname(entry.model_path)) |dir_p| {
            const custom_previews = [_][]const u8{ "preview.png", "thumb.png", "icon.png" };
            for (custom_previews) |cand| {
                const p = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ dir_p, cand });
                defer gpa.free(p);
                if (cwd.readFileAlloc(io, p, gpa, .limited(8 * 1024 * 1024))) |bytes| {
                    return .{ .bytes = bytes, .mime = "image/png" };
                } else |_| {}
            }
        }
    }

    const rgba = try gpa.alloc(u8, @as(usize, thumb_width) * @as(usize, thumb_height) * 4);
    defer gpa.free(rgba);

    const rendered = if (entry.kind == .live2d and entry.model_path.len > 0)
        renderLive2dPortraitRgba(gpa, io, entry.model_path, rgba, thumb_width, thumb_height)
    else
        false;
    if (!rendered) {
        fillMonochromeSilhouetteRgba(rgba, thumb_width, thumb_height);
    }

    const png_bytes = try live2d.png.encodeRgbaPngAlloc(gpa, thumb_width, thumb_height, rgba);
    if (rendered) {
        cwd.writeFile(io, .{ .sub_path = cached_png, .data = png_bytes }) catch {};
    }
    return .{ .bytes = png_bytes, .mime = "image/png" };
}

test "avatars library uploads VRM and Live2D folders into config_dir, lists active entries, renders PNG thumbs, and deletes cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            const slug = try sanitizeSlugAlloc(gpa, "My Custom Skin!.model3.json");
            defer gpa.free(slug);
            try std.testing.expectEqualStrings("my-custom-skin", slug);

            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();
            const cfg_dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/puppet", .{tmp.sub_path});
            defer gpa.free(cfg_dir);

            const json_chunk = "{\"asset\":{\"version\":\"2.0\"}} ";
            var glb: std.ArrayList(u8) = .empty;
            defer glb.deinit(gpa);
            try glb.appendSlice(gpa, "glTF");
            var hdr_nums: [4]u8 = undefined;
            std.mem.writeInt(u32, &hdr_nums, 2, .little);
            try glb.appendSlice(gpa, &hdr_nums);
            const total_len: u32 = @intCast(12 + 8 + json_chunk.len);
            std.mem.writeInt(u32, &hdr_nums, total_len, .little);
            try glb.appendSlice(gpa, &hdr_nums);
            std.mem.writeInt(u32, &hdr_nums, @intCast(json_chunk.len), .little);
            try glb.appendSlice(gpa, &hdr_nums);
            std.mem.writeInt(u32, &hdr_nums, 0x4E4F534A, .little);
            try glb.appendSlice(gpa, &hdr_nums);
            try glb.appendSlice(gpa, json_chunk);

            const pick_name = if (smith.value(bool)) "KirieAvatar.vrm" else "SampleRig.glb";
            var uploaded_vrm = try uploadSingleOrZip(gpa, io, cfg_dir, pick_name, glb.items);
            defer uploaded_vrm.deinit(gpa);
            try std.testing.expectEqual(core.avatar.AvatarModelType.vrm, uploaded_vrm.kind);

            try writeFolderFile(
                gpa,
                io,
                cfg_dir,
                "custom-l2d",
                "Custom.model3.json",
                "{\"Version\":3,\"FileReferences\":{\"Moc\":\"Custom.moc3\",\"Textures\":[]}}",
            );
            var uploaded_l2d = try finalizeFolderUpload(gpa, io, cfg_dir, "custom-l2d");
            defer uploaded_l2d.deinit(gpa);
            try std.testing.expectEqual(core.avatar.AvatarModelType.live2d, uploaded_l2d.kind);

            var m_cfg: core.settings.ModelSettings = .{ .kind = .vrm };
            m_cfg.setModelPath(uploaded_vrm.model_path);
            const list = try listAvatarsAlloc(gpa, io, cfg_dir, m_cfg);
            defer freeAvatarList(gpa, list);
            try std.testing.expect(list.len >= 3);

            var thumb = try getOrRenderThumbnailAlloc(gpa, io, cfg_dir, uploaded_vrm);
            defer thumb.deinit(gpa);
            try std.testing.expect(thumb.bytes.len > 32);
            try std.testing.expectEqualStrings("image/png", thumb.mime);

            try std.testing.expectError(
                error.CannotDeleteBuiltinAvatar,
                deleteAvatarById(gpa, io, cfg_dir, "builtin:hiyori"),
            );
            try deleteAvatarById(gpa, io, cfg_dir, uploaded_vrm.id);
            try deleteAvatarById(gpa, io, cfg_dir, uploaded_l2d.id);
        }
    }.property, .{ .trials = 4 });
}
