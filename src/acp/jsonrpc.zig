const std = @import("std");
const prop = @import("prop");

pub const ErrorCode = struct {
    pub const parse_error: i32 = -32700;
    pub const invalid_request: i32 = -32600;
    pub const method_not_found: i32 = -32601;
    pub const invalid_params: i32 = -32602;
    pub const internal_error: i32 = -32603;
    pub const request_cancelled: i32 = -32800;
    pub const auth_required: i32 = -32000;
    pub const resource_not_found: i32 = -32002;
    pub const unsupported_protocol_version: i32 = -32022;
};

pub const RequestId = union(enum) {
    number: i64,
    str: []const u8,
    null_id,

    pub fn eql(a: RequestId, b: RequestId) bool {
        return switch (a) {
            .number => |an| switch (b) {
                .number => |bn| an == bn,
                else => false,
            },
            .str => |as| switch (b) {
                .str => |bs| std.mem.eql(u8, as, bs),
                else => false,
            },
            .null_id => b == .null_id,
        };
    }

    pub fn fromJsonValue(val: std.json.Value) !RequestId {
        return switch (val) {
            .integer => |n| .{ .number = n },
            .string => |s| .{ .str = s },
            .null => .null_id,
            else => error.InvalidRequestId,
        };
    }

    pub fn jsonStringify(self: RequestId, jws: anytype) !void {
        switch (self) {
            .number => |n| try jws.write(n),
            .str => |s| try jws.write(s),
            .null_id => try jws.write(null),
        }
    }
};

pub const RpcError = struct {
    code: i32,
    message: []const u8,
    data: ?std.json.Value = null,

    pub fn jsonStringify(self: RpcError, jws: anytype) !void {
        try jws.beginObject();
        try jws.objectField("code");
        try jws.write(self.code);
        try jws.objectField("message");
        try jws.write(self.message);
        if (self.data) |d| {
            try jws.objectField("data");
            try jws.write(d);
        }
        try jws.endObject();
    }
};

pub const Request = struct {
    id: RequestId,
    method: []const u8,
    params: ?std.json.Value = null,
};

pub const Response = struct {
    id: RequestId,
    result: std.json.Value,
};

pub const ErrorResponse = struct {
    id: RequestId,
    err: RpcError,
};

pub const Notification = struct {
    method: []const u8,
    params: ?std.json.Value = null,
};

pub const Frame = union(enum) {
    request: Request,
    response: Response,
    error_response: ErrorResponse,
    notification: Notification,

    pub fn jsonStringify(self: Frame, jws: anytype) !void {
        try jws.beginObject();
        try jws.objectField("jsonrpc");
        try jws.write("2.0");
        switch (self) {
            .request => |req| {
                try jws.objectField("id");
                try jws.write(req.id);
                try jws.objectField("method");
                try jws.write(req.method);
                if (req.params) |p| {
                    try jws.objectField("params");
                    try jws.write(p);
                }
            },
            .response => |resp| {
                try jws.objectField("id");
                try jws.write(resp.id);
                try jws.objectField("result");
                try jws.write(resp.result);
            },
            .error_response => |er| {
                try jws.objectField("id");
                try jws.write(er.id);
                try jws.objectField("error");
                try jws.write(er.err);
            },
            .notification => |note| {
                try jws.objectField("method");
                try jws.write(note.method);
                if (note.params) |p| {
                    try jws.objectField("params");
                    try jws.write(p);
                }
            },
        }
        try jws.endObject();
    }
};

pub const ParsedFrame = struct {
    frame: Frame,
    parsed: std.json.Parsed(std.json.Value),

    pub fn deinit(self: *ParsedFrame) void {
        self.parsed.deinit();
    }
};

pub fn parseFrame(gpa: std.mem.Allocator, raw_line: []const u8) !ParsedFrame {
    const line = std.mem.trim(u8, raw_line, " \t\r\n");
    if (line.len == 0) return error.EmptyFrame;

    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, line, .{});
    errdefer parsed.deinit();

    if (parsed.value != .object) return error.InvalidJsonRpcEnvelope;
    const obj = parsed.value.object;

    const ver_val = obj.get("jsonrpc") orelse return error.MissingJsonRpcVersion;
    if (ver_val != .string or !std.mem.eql(u8, ver_val.string, "2.0")) {
        return error.UnsupportedJsonRpcVersion;
    }

    const id_val = obj.get("id");
    const method_val = obj.get("method");
    const result_val = obj.get("result");
    const error_val = obj.get("error");

    if (method_val) |mv| {
        if (mv != .string) return error.InvalidMethod;
        if (result_val != null or error_val != null) return error.InvalidJsonRpcEnvelope;
        const params_val = obj.get("params");
        if (id_val) |iv| {
            const id = try RequestId.fromJsonValue(iv);
            return .{
                .frame = .{ .request = .{
                    .id = id,
                    .method = mv.string,
                    .params = params_val,
                } },
                .parsed = parsed,
            };
        }
        return .{
            .frame = .{ .notification = .{
                .method = mv.string,
                .params = params_val,
            } },
            .parsed = parsed,
        };
    }

    const iv = id_val orelse return error.InvalidJsonRpcEnvelope;
    const id = try RequestId.fromJsonValue(iv);

    if (result_val != null and error_val != null) return error.InvalidJsonRpcEnvelope;

    if (result_val) |rv| {
        return .{
            .frame = .{ .response = .{
                .id = id,
                .result = rv,
            } },
            .parsed = parsed,
        };
    }

    if (error_val) |ev| {
        if (ev != .object) return error.InvalidErrorObject;
        const code_val = ev.object.get("code") orelse return error.InvalidErrorObject;
        if (code_val != .integer) return error.InvalidErrorObject;
        const msg_val = ev.object.get("message") orelse return error.InvalidErrorObject;
        if (msg_val != .string) return error.InvalidErrorObject;
        return .{
            .frame = .{ .error_response = .{
                .id = id,
                .err = .{
                    .code = std.math.cast(i32, code_val.integer) orelse return error.InvalidErrorObject,
                    .message = msg_val.string,
                    .data = ev.object.get("data"),
                },
            } },
            .parsed = parsed,
        };
    }

    return error.InvalidJsonRpcEnvelope;
}

pub fn serializeFrameAlloc(gpa: std.mem.Allocator, frame: Frame) ![]u8 {
    return std.json.Stringify.valueAlloc(gpa, frame, .{ .whitespace = .minified });
}

pub fn serializeNdjsonAlloc(gpa: std.mem.Allocator, frame: Frame) ![]u8 {
    const raw = try serializeFrameAlloc(gpa, frame);
    defer gpa.free(raw);
    const out = try gpa.alloc(u8, raw.len + 1);
    @memcpy(out[0..raw.len], raw);
    out[raw.len] = '\n';
    return out;
}

pub fn serializeCancelRequestAlloc(gpa: std.mem.Allocator, request_id: RequestId) ![]u8 {
    const CancelPayload = struct {
        jsonrpc: []const u8 = "2.0",
        method: []const u8 = "$/cancel_request",
        params: struct {
            requestId: RequestId,
        },
    };
    const payload: CancelPayload = .{
        .params = .{ .requestId = request_id },
    };
    const raw = try std.json.Stringify.valueAlloc(gpa, payload, .{ .whitespace = .minified });
    defer gpa.free(raw);
    const out = try gpa.alloc(u8, raw.len + 1);
    @memcpy(out[0..raw.len], raw);
    out[raw.len] = '\n';
    return out;
}

pub const LineBuffer = struct {
    buf: std.ArrayList(u8) = .empty,
    max_line_bytes: usize = 4 * 1024 * 1024,

    pub fn deinit(self: *LineBuffer, gpa: std.mem.Allocator) void {
        self.buf.deinit(gpa);
    }

    pub fn clear(self: *LineBuffer) void {
        self.buf.clearRetainingCapacity();
    }

    pub fn pendingBytes(self: *const LineBuffer) usize {
        return self.buf.items.len;
    }

    pub fn pushBytes(self: *LineBuffer, gpa: std.mem.Allocator, chunk: []const u8) !void {
        if (self.buf.items.len + chunk.len > self.max_line_bytes) {
            return error.LineTooLong;
        }
        try self.buf.appendSlice(gpa, chunk);
    }

    pub fn nextLineAlloc(self: *LineBuffer, gpa: std.mem.Allocator) !?[]u8 {
        const nl_idx = std.mem.indexOfScalar(u8, self.buf.items, '\n') orelse return null;
        const line_end = if (nl_idx > 0 and self.buf.items[nl_idx - 1] == '\r') nl_idx - 1 else nl_idx;
        const out = try gpa.dupe(u8, self.buf.items[0..line_end]);
        self.consumePrefix(nl_idx + 1);
        return out;
    }

    pub fn nextRawFrameAlloc(self: *LineBuffer, gpa: std.mem.Allocator) !?[]u8 {
        const nl_idx = std.mem.indexOfScalar(u8, self.buf.items, '\n') orelse return null;
        const frame_len = nl_idx + 1;
        const out = try gpa.dupe(u8, self.buf.items[0..frame_len]);
        self.consumePrefix(frame_len);
        return out;
    }

    pub fn flushRemainingAlloc(self: *LineBuffer, gpa: std.mem.Allocator) !?[]u8 {
        if (self.buf.items.len == 0) return null;
        const out = try gpa.dupe(u8, self.buf.items);
        self.buf.clearRetainingCapacity();
        return out;
    }

    fn consumePrefix(self: *LineBuffer, count: usize) void {
        const remaining = self.buf.items.len - count;
        for (0..remaining) |idx| {
            self.buf.items[idx] = self.buf.items[count + idx];
        }
        self.buf.shrinkRetainingCapacity(remaining);
    }
};

fn safeAsciiWord(smith: *std.testing.Smith, buf: []u8) []const u8 {
    const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789_/-";
    const len: usize = smith.valueRangeAtMost(u8, 1, @intCast(buf.len));
    for (buf[0..len]) |*slot| {
        slot.* = alphabet[smith.valueRangeAtMost(u8, 0, @intCast(alphabet.len - 1))];
    }
    return buf[0..len];
}

test "jsonrpc roundtrips request, response, error, notification, and cancel_request" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var method_buf: [20]u8 = undefined;
            const method = safeAsciiWord(smith, &method_buf);
            const id_num = smith.valueRangeAtMost(i64, 1, 10000);
            const id: RequestId = if (smith.value(bool)) .{ .number = id_num } else .{ .str = "req-1" };

            const kind = smith.valueRangeAtMost(u8, 0, 4);
            const line = switch (kind) {
                0 => try serializeNdjsonAlloc(gpa, .{ .request = .{ .id = id, .method = method } }),
                1 => try serializeNdjsonAlloc(gpa, .{ .response = .{ .id = id, .result = .{ .bool = true } } }),
                2 => try serializeNdjsonAlloc(gpa, .{ .error_response = .{ .id = id, .err = .{ .code = ErrorCode.request_cancelled, .message = method } } }),
                3 => try serializeNdjsonAlloc(gpa, .{ .notification = .{ .method = method } }),
                else => try serializeCancelRequestAlloc(gpa, id),
            };
            defer gpa.free(line);

            var lb: LineBuffer = .{};
            defer lb.deinit(gpa);
            const split: usize = smith.valueRangeAtMost(u8, 1, @intCast(line.len));
            try lb.pushBytes(gpa, line[0..split]);
            try lb.pushBytes(gpa, line[split..]);
            const extracted = (try lb.nextLineAlloc(gpa)).?;
            defer gpa.free(extracted);
            try std.testing.expect(try lb.nextLineAlloc(gpa) == null);

            var parsed = try parseFrame(gpa, extracted);
            defer parsed.deinit();

            switch (kind) {
                0 => {
                    try std.testing.expect(parsed.frame == .request);
                    try std.testing.expect(RequestId.eql(id, parsed.frame.request.id));
                    try std.testing.expectEqualStrings(method, parsed.frame.request.method);
                },
                1 => {
                    try std.testing.expect(parsed.frame == .response);
                    try std.testing.expect(RequestId.eql(id, parsed.frame.response.id));
                },
                2 => {
                    try std.testing.expect(parsed.frame == .error_response);
                    try std.testing.expectEqual(ErrorCode.request_cancelled, parsed.frame.error_response.err.code);
                },
                3 => {
                    try std.testing.expect(parsed.frame == .notification);
                    try std.testing.expectEqualStrings(method, parsed.frame.notification.method);
                },
                else => {
                    try std.testing.expect(parsed.frame == .notification);
                    try std.testing.expectEqualStrings("$/cancel_request", parsed.frame.notification.method);
                },
            }
        }
    }.property, .{});
}
