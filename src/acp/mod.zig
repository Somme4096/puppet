const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");

pub const protocol = @import("protocol.zig");
pub const engine = @import("engine.zig");
pub const remote = @import("remote.zig");

pub const AcpEngine = engine.AcpEngine;
pub const AcpInbox = engine.AcpInbox;
pub const AcpRunner = engine.AcpRunner;
pub const RemoteClient = remote.RemoteClient;
pub const SseParser = remote.SseParser;
pub const Engine = engine.AcpEngine;
pub const Inbox = engine.AcpInbox;
pub const Runner = engine.AcpRunner;
pub const IngestOutput = engine.IngestOutput;

test "consolidated acp module handles v1/v2 streams, unknown variants, and LineBuffer chunking" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var eng: AcpEngine = .{};
            defer eng.deinit(gpa);

            const use_v1 = smith.value(bool);
            const stream = if (use_v1)
                "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":1,\"clientInfo\":{\"name\":\"ed\",\"version\":\"1.0\"}}}\n" ++
                    "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_thought_chunk\",\"content\":{\"type\":\"text\",\"text\":\"hmm\"}}}}\n" ++
                    "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"future_unknown_variant\",\"x\":9}}}\n"
            else
                "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":2,\"info\":{\"name\":\"ed\",\"version\":\"2.0\"}}}\n" ++
                    "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_thought_chunk\",\"content\":{\"type\":\"text\",\"text\":\"hmm\"}}}}\n" ++
                    "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"future_unknown_variant\",\"x\":9}}}\n";

            var lb: protocol.LineBuffer = .{};
            defer lb.deinit(gpa);

            const split: usize = smith.valueRangeAtMost(u16, 1, @intCast(stream.len - 1));
            try lb.pushBytes(gpa, stream[0..split]);
            try lb.pushBytes(gpa, stream[split..]);

            while (try lb.nextLineAlloc(gpa)) |line| {
                defer gpa.free(line);
                _ = try eng.ingestLine(gpa, line);
            }

            try std.testing.expectEqual(@as(u16, if (use_v1) 1 else 2), eng.negotiated_protocol);
            try std.testing.expectEqual(core.avatar.Emotion.think, eng.emotion);
            try std.testing.expectEqual(core.avatar.ActivityState.thinking, eng.activity);
            try std.testing.expectEqual(@as(u64, 3), eng.processed_frames);
        }
    }.property, .{});
}
