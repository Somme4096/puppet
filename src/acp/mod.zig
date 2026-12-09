const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const jsonrpc = @import("jsonrpc.zig");
pub const protocol = @import("protocol.zig");
pub const mapper = @import("mapper.zig");
pub const transport = @import("transport.zig");

test "acp module end-to-end v1/v2 parsing, forward compatibility, mapping, and proxy preservation" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var proxy: transport.ObserverProxy = .{};
            defer proxy.deinit(gpa);

            const use_v1 = smith.value(bool);
            const init_line = if (use_v1)
                "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":1,\"clientInfo\":{\"name\":\"ed\",\"version\":\"1.0\"}}}\n"
            else
                "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":2,\"info\":{\"name\":\"ed\",\"version\":\"2.0\"}}}\n";

            const update_line =
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_thought_chunk\",\"messageId\":\"m0\",\"content\":{\"type\":\"text\",\"text\":\"hmm\"}}}}\n" ++
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"future_unknown_variant\",\"x\":9}}}\n";

            var c_out: std.ArrayList(u8) = .empty;
            defer c_out.deinit(gpa);
            var a_out: std.ArrayList(u8) = .empty;
            defer a_out.deinit(gpa);
            var evs: std.ArrayList(mapper.MapperOutput) = .empty;
            defer evs.deinit(gpa);

            try proxy.feedClientChunk(gpa, init_line, &c_out, &evs);
            try proxy.feedAgentChunk(gpa, update_line, &a_out, &evs);
            proxy.flush(gpa, &evs);

            try std.testing.expectEqualStrings(init_line, c_out.items);
            try std.testing.expectEqualStrings(update_line, a_out.items);
            try std.testing.expectEqual(core.avatar.Emotion.think, proxy.avatar_mapper.emotion);
            try std.testing.expectEqual(core.avatar.ActivityState.thinking, proxy.avatar_mapper.activity);
        }
    }.property, .{});
}
