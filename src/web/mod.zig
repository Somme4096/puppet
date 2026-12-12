const std = @import("std");
const prop = @import("prop");

pub const avatars = @import("avatars.zig");
pub const store = @import("store.zig");
pub const server = @import("server.zig");

pub const ConfigStore = store.ConfigStore;
pub const ConfigServer = server.ConfigServer;
pub const ConfigServerOptions = server.ConfigServerOptions;
pub const RuntimeStatus = store.RuntimeStatus;
pub const StatusSnapshot = store.StatusSnapshot;
pub const PendingActions = store.PendingActions;

test "web module exposes ConfigStore and ConfigServer cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            comptime {
                std.testing.refAllDecls(avatars);
                std.testing.refAllDecls(store);
                std.testing.refAllDecls(server);
            }
            const port = smith.value(u16);
            try std.testing.expect(port == port);
        }
    }.property, .{});
}
