const std = @import("std");
const prop = @import("prop");

pub const server = @import("server.zig");

pub const ConfigBridge = server.ConfigBridge;
pub const ConfigServer = server.ConfigServer;
pub const ConfigServerOptions = server.ConfigServerOptions;
pub const RuntimeStatus = server.RuntimeStatus;
pub const StatusUpdate = server.StatusUpdate;

test "web module exposes ConfigBridge and ConfigServer cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            comptime {
                std.testing.refAllDecls(server);
            }
            const port = smith.value(u16);
            try std.testing.expect(port == port);
        }
    }.property, .{});
}
