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
