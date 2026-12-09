const std = @import("std");
const puppet = @import("puppet");
const prop = @import("prop");

pub fn main(init: std.process.Init) !void {
    var stdout_buffer: [256]u8 = undefined;
    var stdout_writer: std.Io.File.Writer = .init(.stdout(), init.io, &stdout_buffer);
    const writer = &stdout_writer.interface;
    try writer.print("puppet {s}\n", .{puppet.version});
    try writer.flush();
}

test "package version remains constant across arbitrary inputs" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const len = smith.valueRangeAtMost(u8, 0, 16);
            var buf: [16]u8 = undefined;
            smith.bytes(buf[0..len]);
            try std.testing.expectEqualStrings("0.0.0", puppet.version);
        }
    }.property, .{});
}
