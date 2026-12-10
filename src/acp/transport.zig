const std = @import("std");
const prop = @import("prop");
const jsonrpc = @import("jsonrpc.zig");
const protocol = @import("protocol.zig");
const mapper = @import("mapper.zig");

pub const ClientTransport = struct {
    io: std.Io,
    child: std.process.Child,
    next_id: i64 = 1,
    protocol_version: u16 = protocol.protocol_v2,

    pub fn spawn(io: std.Io, argv: []const []const u8, cwd: ?[]const u8) !ClientTransport {
        const child = try std.process.spawn(io, .{
            .argv = argv,
            .cwd = if (cwd) |dir| .{ .path = dir } else .inherit,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .inherit,
        });
        return .{
            .io = io,
            .child = child,
        };
    }

    pub fn nextRequestId(self: *ClientTransport) i64 {
        const id = self.next_id;
        self.next_id += 1;
        return id;
    }

    pub fn sendNdjsonBytes(self: *ClientTransport, ndjson_bytes: []const u8) !void {
        const stdin_file = self.child.stdin orelse return error.StdinClosed;
        var buf: [4096]u8 = undefined;
        var fw = stdin_file.writerStreaming(self.io, &buf);
        try fw.interface.writeAll(ndjson_bytes);
        try fw.interface.flush();
    }

    pub fn sendFrame(self: *ClientTransport, gpa: std.mem.Allocator, frame: jsonrpc.Frame) !void {
        const bytes = try jsonrpc.serializeNdjsonAlloc(gpa, frame);
        defer gpa.free(bytes);
        try self.sendNdjsonBytes(bytes);
    }

    pub const BuiltRequest = struct {
        id: i64,
        bytes: []u8,
    };

    pub fn buildInitializeNdjsonAlloc(
        self: *ClientTransport,
        gpa: std.mem.Allocator,
        version: u16,
        client_name: []const u8,
        client_version: []const u8,
    ) !BuiltRequest {
        const id = self.nextRequestId();
        self.protocol_version = version;
        const raw = if (version >= protocol.protocol_v2) blk: {
            const FrameV2 = struct {
                jsonrpc: []const u8 = "2.0",
                id: i64,
                method: []const u8 = "initialize",
                params: struct {
                    protocolVersion: u16,
                    info: protocol.Implementation,
                    capabilities: struct {},
                },
            };
            break :blk try std.json.Stringify.valueAlloc(gpa, FrameV2{
                .id = id,
                .params = .{
                    .protocolVersion = version,
                    .info = .{ .name = client_name, .version = client_version },
                    .capabilities = .{},
                },
            }, .{ .whitespace = .minified });
        } else blk: {
            const FrameV1 = struct {
                jsonrpc: []const u8 = "2.0",
                id: i64,
                method: []const u8 = "initialize",
                params: struct {
                    protocolVersion: u16,
                    clientInfo: protocol.Implementation,
                    clientCapabilities: struct {},
                },
            };
            break :blk try std.json.Stringify.valueAlloc(gpa, FrameV1{
                .id = id,
                .params = .{
                    .protocolVersion = version,
                    .clientInfo = .{ .name = client_name, .version = client_version },
                    .clientCapabilities = .{},
                },
            }, .{ .whitespace = .minified });
        };
        defer gpa.free(raw);
        return .{ .id = id, .bytes = try appendNewlineAlloc(gpa, raw) };
    }

    pub fn buildNewSessionNdjsonAlloc(
        self: *ClientTransport,
        gpa: std.mem.Allocator,
        cwd_path: []const u8,
    ) !BuiltRequest {
        const id = self.nextRequestId();
        const NewSessionFrame = struct {
            jsonrpc: []const u8 = "2.0",
            id: i64,
            method: []const u8 = "session/new",
            params: struct {
                cwd: []const u8,
                mcpServers: []const u32 = &.{},
            },
        };
        const raw = try std.json.Stringify.valueAlloc(gpa, NewSessionFrame{
            .id = id,
            .params = .{ .cwd = cwd_path },
        }, .{ .whitespace = .minified });
        defer gpa.free(raw);
        return .{ .id = id, .bytes = try appendNewlineAlloc(gpa, raw) };
    }

    pub fn buildPromptNdjsonAlloc(
        self: *ClientTransport,
        gpa: std.mem.Allocator,
        session_id: []const u8,
        text: []const u8,
    ) !BuiltRequest {
        const id = self.nextRequestId();
        const TextBlock = struct {
            type: []const u8 = "text",
            text: []const u8,
        };
        const PromptFrame = struct {
            jsonrpc: []const u8 = "2.0",
            id: i64,
            method: []const u8 = "session/prompt",
            params: struct {
                sessionId: []const u8,
                prompt: [1]TextBlock,
            },
        };
        const raw = try std.json.Stringify.valueAlloc(gpa, PromptFrame{
            .id = id,
            .params = .{
                .sessionId = session_id,
                .prompt = .{.{ .text = text }},
            },
        }, .{ .whitespace = .minified });
        defer gpa.free(raw);
        return .{ .id = id, .bytes = try appendNewlineAlloc(gpa, raw) };
    }

    pub fn buildCancelSessionNdjsonAlloc(gpa: std.mem.Allocator, session_id: []const u8) ![]u8 {
        const CancelFrame = struct {
            jsonrpc: []const u8 = "2.0",
            method: []const u8 = "session/cancel",
            params: struct {
                sessionId: []const u8,
            },
        };
        const raw = try std.json.Stringify.valueAlloc(gpa, CancelFrame{
            .params = .{ .sessionId = session_id },
        }, .{ .whitespace = .minified });
        defer gpa.free(raw);
        return appendNewlineAlloc(gpa, raw);
    }

    pub fn sendInitialize(
        self: *ClientTransport,
        gpa: std.mem.Allocator,
        version: u16,
        client_name: []const u8,
        client_version: []const u8,
    ) !i64 {
        const built = try self.buildInitializeNdjsonAlloc(gpa, version, client_name, client_version);
        defer gpa.free(built.bytes);
        try self.sendNdjsonBytes(built.bytes);
        return built.id;
    }

    pub fn sendNewSession(self: *ClientTransport, gpa: std.mem.Allocator, cwd_path: []const u8) !i64 {
        const built = try self.buildNewSessionNdjsonAlloc(gpa, cwd_path);
        defer gpa.free(built.bytes);
        try self.sendNdjsonBytes(built.bytes);
        return built.id;
    }

    pub fn sendPrompt(
        self: *ClientTransport,
        gpa: std.mem.Allocator,
        session_id: []const u8,
        text: []const u8,
    ) !i64 {
        const built = try self.buildPromptNdjsonAlloc(gpa, session_id, text);
        defer gpa.free(built.bytes);
        try self.sendNdjsonBytes(built.bytes);
        return built.id;
    }

    pub fn sendCancelSession(self: *ClientTransport, gpa: std.mem.Allocator, session_id: []const u8) !void {
        const bytes = try buildCancelSessionNdjsonAlloc(gpa, session_id);
        defer gpa.free(bytes);
        try self.sendNdjsonBytes(bytes);
    }

    pub fn sendCancelRequest(self: *ClientTransport, gpa: std.mem.Allocator, request_id: jsonrpc.RequestId) !void {
        const bytes = try jsonrpc.serializeCancelRequestAlloc(gpa, request_id);
        defer gpa.free(bytes);
        try self.sendNdjsonBytes(bytes);
    }

    pub fn readAllLines(
        self: *ClientTransport,
        ctx: anytype,
        comptime on_line: fn (@TypeOf(ctx), []const u8) anyerror!void,
    ) !void {
        const stdout_file = self.child.stdout orelse return error.StdoutClosed;
        var buf: [65536]u8 = undefined;
        var fr = stdout_file.readerStreaming(self.io, &buf);
        const reader = &fr.interface;
        while (try reader.takeDelimiter('\n')) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len > 0) {
                try on_line(ctx, line);
            }
        }
    }

    pub fn close(self: *ClientTransport) !std.process.Child.Term {
        if (self.child.stdin) |stdin_file| {
            stdin_file.close(self.io);
            self.child.stdin = null;
        }
        return self.child.wait(self.io);
    }

    pub fn kill(self: *ClientTransport) void {
        if (self.child.stdin) |stdin_file| {
            stdin_file.close(self.io);
            self.child.stdin = null;
        }
        self.child.kill(self.io);
    }
};

pub const ObserverProxy = struct {
    client_buf: jsonrpc.LineBuffer = .{},
    agent_buf: jsonrpc.LineBuffer = .{},
    avatar_mapper: mapper.AcpAvatarMapper = .{},
    forwarded_client_bytes: usize = 0,
    forwarded_agent_bytes: usize = 0,
    mirrored_events: usize = 0,

    pub fn deinit(self: *ObserverProxy, gpa: std.mem.Allocator) void {
        self.client_buf.deinit(gpa);
        self.agent_buf.deinit(gpa);
    }

    pub fn feedClientChunk(
        self: *ObserverProxy,
        gpa: std.mem.Allocator,
        chunk: []const u8,
        downstream_out: *std.ArrayList(u8),
        events_out: ?*std.ArrayList(mapper.MapperOutput),
    ) !void {
        try downstream_out.appendSlice(gpa, chunk);
        self.forwarded_client_bytes += chunk.len;
        try self.client_buf.pushBytes(gpa, chunk);
        while (try self.client_buf.nextLineAlloc(gpa)) |line| {
            defer gpa.free(line);
            self.mirrorClientLine(gpa, line, events_out) catch {};
        }
    }

    pub fn feedAgentChunk(
        self: *ObserverProxy,
        gpa: std.mem.Allocator,
        chunk: []const u8,
        upstream_out: *std.ArrayList(u8),
        events_out: ?*std.ArrayList(mapper.MapperOutput),
    ) !void {
        try upstream_out.appendSlice(gpa, chunk);
        self.forwarded_agent_bytes += chunk.len;
        try self.agent_buf.pushBytes(gpa, chunk);
        while (try self.agent_buf.nextLineAlloc(gpa)) |line| {
            defer gpa.free(line);
            self.mirrorAgentLine(gpa, line, events_out) catch {};
        }
    }

    pub fn flush(
        self: *ObserverProxy,
        gpa: std.mem.Allocator,
        events_out: ?*std.ArrayList(mapper.MapperOutput),
    ) void {
        if (self.client_buf.flushRemainingAlloc(gpa) catch null) |line| {
            defer gpa.free(line);
            self.mirrorClientLine(gpa, line, events_out) catch {};
        }
        if (self.agent_buf.flushRemainingAlloc(gpa) catch null) |line| {
            defer gpa.free(line);
            self.mirrorAgentLine(gpa, line, events_out) catch {};
        }
    }

    fn mirrorClientLine(
        self: *ObserverProxy,
        gpa: std.mem.Allocator,
        line: []const u8,
        events_out: ?*std.ArrayList(mapper.MapperOutput),
    ) !void {
        var parsed = try jsonrpc.parseFrame(gpa, line);
        defer parsed.deinit();

        switch (parsed.frame) {
            .request => |req| {
                const method = protocol.Method.fromString(req.method);
                const out = self.avatar_mapper.onClientRequest(method);
                self.mirrored_events += 1;
                if (events_out) |ev| try ev.append(gpa, out);
            },
            .notification => |note| {
                const method = protocol.Method.fromString(note.method);
                const out = self.avatar_mapper.onClientRequest(method);
                self.mirrored_events += 1;
                if (events_out) |ev| try ev.append(gpa, out);
            },
            else => {},
        }
    }

    fn mirrorAgentLine(
        self: *ObserverProxy,
        gpa: std.mem.Allocator,
        line: []const u8,
        events_out: ?*std.ArrayList(mapper.MapperOutput),
    ) !void {
        var parsed = try jsonrpc.parseFrame(gpa, line);
        defer parsed.deinit();

        switch (parsed.frame) {
            .notification => |note| {
                const method = protocol.Method.fromString(note.method);
                if (method == .session_update) {
                    if (note.params) |p| {
                        const su = try protocol.UpdateSessionNotification.parse(p);
                        const out = self.avatar_mapper.onSessionUpdate(su.update);
                        self.mirrored_events += 1;
                        if (events_out) |ev| try ev.append(gpa, out);
                    }
                }
            },
            .request => |req| {
                const method = protocol.Method.fromString(req.method);
                const out = self.avatar_mapper.onAgentRequest(method, req.params);
                self.mirrored_events += 1;
                if (events_out) |ev| try ev.append(gpa, out);
            },
            .response => |resp| {
                if (protocol.PromptResponse.parse(resp.result)) |pr| {
                    if (pr.stop_reason != null) {
                        const out = self.avatar_mapper.onPromptResponse(pr);
                        self.mirrored_events += 1;
                        if (events_out) |ev| try ev.append(gpa, out);
                    }
                } else |_| {}
            },
            .error_response => {},
        }
    }
};

pub const AcpLineInbox = struct {
    mutex: std.Io.Mutex = .init,
    lines: std.ArrayList([]u8) = .empty,
    max_queued: usize = 256,

    pub fn deinit(self: *AcpLineInbox, gpa: std.mem.Allocator) void {
        for (self.lines.items) |line| {
            gpa.free(line);
        }
        self.lines.deinit(gpa);
    }

    pub fn push(
        self: *AcpLineInbox,
        gpa: std.mem.Allocator,
        io: std.Io,
        raw_line: []const u8,
    ) !void {
        const line = std.mem.trim(u8, raw_line, " \t\r\n");
        if (line.len == 0) return;
        const copy = try gpa.dupe(u8, line);
        errdefer gpa.free(copy);

        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.max_queued > 0 and self.lines.items.len >= self.max_queued) {
            gpa.free(self.lines.orderedRemove(0));
        }
        try self.lines.append(gpa, copy);
    }

    pub fn drain(
        self: *AcpLineInbox,
        gpa: std.mem.Allocator,
        io: std.Io,
        out: *std.ArrayList([]u8),
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.lines.items.len == 0) return;
        try out.appendSlice(gpa, self.lines.items);
        self.lines.clearRetainingCapacity();
    }
};

fn appendNewlineAlloc(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    const out = try gpa.alloc(u8, raw.len + 1);
    @memcpy(out[0..raw.len], raw);
    out[raw.len] = '\n';
    return out;
}

test "observer proxy preserves exact bytes while mirroring session updates and client requests" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var proxy: ObserverProxy = .{};
            defer proxy.deinit(gpa);

            const client_stream =
                "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":2}}\r\n" ++
                "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/prompt\",\"params\":{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"text\",\"text\":\"hi\"}]}}\n";
            const agent_stream =
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"messageId\":\"m1\",\"content\":{\"type\":\"text\",\"text\":\"yo\"}}}}\n" ++
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"_vendor_ext\",\"x\":1}}}\r\n";

            var downstream: std.ArrayList(u8) = .empty;
            defer downstream.deinit(gpa);
            var upstream: std.ArrayList(u8) = .empty;
            defer upstream.deinit(gpa);
            var events: std.ArrayList(mapper.MapperOutput) = .empty;
            defer events.deinit(gpa);

            const c_split: usize = smith.valueRangeAtMost(u16, 1, @intCast(client_stream.len));
            try proxy.feedClientChunk(gpa, client_stream[0..c_split], &downstream, &events);
            try proxy.feedClientChunk(gpa, client_stream[c_split..], &downstream, &events);

            const a_split: usize = smith.valueRangeAtMost(u16, 1, @intCast(agent_stream.len));
            try proxy.feedAgentChunk(gpa, agent_stream[0..a_split], &upstream, &events);
            try proxy.feedAgentChunk(gpa, agent_stream[a_split..], &upstream, &events);
            proxy.flush(gpa, &events);

            try std.testing.expectEqualStrings(client_stream, downstream.items);
            try std.testing.expectEqualStrings(agent_stream, upstream.items);
            try std.testing.expectEqual(@as(usize, 4), proxy.mirrored_events);
        }
    }.property, .{});
}

test "client transport builds valid v1 and v2 NDJSON requests" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var transport: ClientTransport = .{
                .io = std.testing.io,
                .child = undefined,
            };
            const ver: u16 = if (smith.value(bool)) protocol.protocol_v1 else protocol.protocol_v2;
            const init_req = try transport.buildInitializeNdjsonAlloc(gpa, ver, "puppet", "0.1.0");
            defer gpa.free(init_req.bytes);
            var pf1 = try jsonrpc.parseFrame(gpa, init_req.bytes);
            defer pf1.deinit();
            try std.testing.expectEqualStrings("initialize", pf1.frame.request.method);

            const sess_req = try transport.buildNewSessionNdjsonAlloc(gpa, "/tmp");
            defer gpa.free(sess_req.bytes);
            var pf2 = try jsonrpc.parseFrame(gpa, sess_req.bytes);
            defer pf2.deinit();
            try std.testing.expectEqualStrings("session/new", pf2.frame.request.method);

            const prompt_req = try transport.buildPromptNdjsonAlloc(gpa, "s1", "hello");
            defer gpa.free(prompt_req.bytes);
            var pf3 = try jsonrpc.parseFrame(gpa, prompt_req.bytes);
            defer pf3.deinit();
            try std.testing.expectEqualStrings("session/prompt", pf3.frame.request.method);
            try std.testing.expect(std.meta.hasFn(ClientTransport, "spawn"));
        }
    }.property, .{});
}

test "AcpLineInbox enforces capacity bound, skips empty lines, and drains in FIFO order" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;
            const cap: u8 = smith.valueRangeAtMost(u8, 1, 8);
            var inbox: AcpLineInbox = .{ .max_queued = cap };
            defer inbox.deinit(gpa);

            try inbox.push(gpa, io, "   \r\n");
            const count: u8 = smith.valueRangeAtMost(u8, 1, 16);
            var buf: [32]u8 = undefined;
            for (0..count) |idx| {
                const msg = try std.fmt.bufPrint(&buf, "  line-{d}\n", .{idx});
                try inbox.push(gpa, io, msg);
            }

            var drained: std.ArrayList([]u8) = .empty;
            defer {
                for (drained.items) |l| gpa.free(l);
                drained.deinit(gpa);
            }
            try inbox.drain(gpa, io, &drained);

            const expected_len = @min(count, cap);
            try std.testing.expectEqual(@as(usize, expected_len), drained.items.len);
            const first_idx = count - expected_len;
            const exp_first = try std.fmt.bufPrint(&buf, "line-{d}", .{first_idx});
            try std.testing.expectEqualStrings(exp_first, drained.items[0]);
        }
    }.property, .{});
}
