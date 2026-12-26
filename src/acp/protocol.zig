const std = @import("std");
const prop = @import("prop");

pub const protocol_v1: u16 = 1;
pub const protocol_v2: u16 = 2;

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

pub const CompanionEventKind = enum {
    input,
    start,
    tool,
    chunk,
    done,
    err,
    other,

    pub fn fromString(raw: []const u8) CompanionEventKind {
        if (std.mem.eql(u8, raw, "input")) return .input;
        if (std.mem.eql(u8, raw, "start")) return .start;
        if (std.mem.eql(u8, raw, "tool")) return .tool;
        if (std.mem.eql(u8, raw, "chunk")) return .chunk;
        if (std.mem.eql(u8, raw, "done")) return .done;
        if (std.mem.eql(u8, raw, "error")) return .err;
        return .other;
    }
};

pub const CompanionEvent = struct {
    kind: CompanionEventKind,
    seq: ?u64 = null,
    text: ?[]const u8 = null,
    stop_reason: ?StopReason = null,
    tool_status: ?ToolCallStatus = null,
    message: ?[]const u8 = null,
};

pub const ParsedCompanionEvent = struct {
    event: CompanionEvent,
    parsed: std.json.Parsed(std.json.Value),

    pub fn deinit(self: *ParsedCompanionEvent) void {
        self.parsed.deinit();
    }
};

pub fn parseCompanionEvent(gpa: std.mem.Allocator, raw_line: []const u8) !ParsedCompanionEvent {
    const line = std.mem.trim(u8, raw_line, " \t\r\n");
    if (line.len == 0) return error.EmptyFrame;

    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, line, .{});
    errdefer parsed.deinit();

    if (parsed.value != .object) return error.InvalidCompanionEvent;
    const obj = parsed.value.object;
    const ev_name = getRequiredString(obj, "event") orelse return error.MissingEventField;

    const seq: ?u64 = if (obj.get("seq")) |sv| switch (sv) {
        .integer => |n| if (n >= 0) @intCast(n) else null,
        else => null,
    } else null;

    const stop_reason: ?StopReason = if (getOptionalString(obj, "stop_reason") orelse getOptionalString(obj, "stopReason")) |sr|
        if (sr.len > 0) StopReason.fromString(sr) else null
    else
        null;

    const tool_status: ?ToolCallStatus = if (getOptionalString(obj, "status")) |st|
        if (st.len > 0) ToolCallStatus.fromString(st) else null
    else
        null;

    return .{
        .event = .{
            .kind = CompanionEventKind.fromString(ev_name),
            .seq = seq,
            .text = getOptionalString(obj, "text"),
            .stop_reason = stop_reason,
            .tool_status = tool_status,
            .message = getOptionalString(obj, "message"),
        },
        .parsed = parsed,
    };
}

pub fn serializeFrameAlloc(gpa: std.mem.Allocator, frame: Frame) ![]u8 {
    return std.json.Stringify.valueAlloc(gpa, frame, .{ .whitespace = .minified });
}

pub fn serializeNdjsonAlloc(gpa: std.mem.Allocator, frame: Frame) ![]u8 {
    const raw = try serializeFrameAlloc(gpa, frame);
    defer gpa.free(raw);
    return appendNewlineAlloc(gpa, raw);
}

fn appendUnpackedJsonValue(
    gpa: std.mem.Allocator,
    val: std.json.Value,
    raw_fallback: ?[]const u8,
    out_frames: *std.ArrayList([]u8),
) !usize {
    switch (val) {
        .object => {
            const copy = if (raw_fallback) |raw|
                try gpa.dupe(u8, raw)
            else
                try std.json.Stringify.valueAlloc(gpa, val, .{ .whitespace = .minified });
            errdefer gpa.free(copy);
            try out_frames.append(gpa, copy);
            return 1;
        },
        .array => |arr| {
            if (arr.items.len == 0) return error.InvalidJsonRpcEnvelope;
            var added: usize = 0;
            for (arr.items) |item| {
                if (item != .object) return error.InvalidJsonRpcEnvelope;
                const s = try std.json.Stringify.valueAlloc(gpa, item, .{ .whitespace = .minified });
                errdefer gpa.free(s);
                try out_frames.append(gpa, s);
                added += 1;
            }
            return added;
        },
        else => return error.InvalidJsonRpcEnvelope,
    }
}

pub fn unpackPayloadFramesAlloc(
    gpa: std.mem.Allocator,
    raw_payload: []const u8,
    out_frames: *std.ArrayList([]u8),
) !usize {
    const trimmed = std.mem.trim(u8, raw_payload, " \t\r\n");
    if (trimmed.len == 0) return 0;

    const base_len = out_frames.items.len;
    errdefer {
        for (out_frames.items[base_len..]) |f| gpa.free(f);
        out_frames.shrinkRetainingCapacity(base_len);
    }

    if (std.json.parseFromSlice(std.json.Value, gpa, trimmed, .{})) |parsed_whole| {
        defer parsed_whole.deinit();
        return try appendUnpackedJsonValue(gpa, parsed_whole.value, trimmed, out_frames);
    } else |whole_err| {
        if (std.mem.indexOfScalar(u8, trimmed, '\n') == null) {
            if (trimmed[0] == '[' or trimmed[0] == '{') return whole_err;
        }
    }

    var count: usize = 0;
    var it = std.mem.splitScalar(u8, trimmed, '\n');
    while (it.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;
        if (line[0] == '[') {
            var parsed_arr = try std.json.parseFromSlice(std.json.Value, gpa, line, .{});
            defer parsed_arr.deinit();
            count += try appendUnpackedJsonValue(gpa, parsed_arr.value, null, out_frames);
        } else {
            const copy = try gpa.dupe(u8, line);
            errdefer gpa.free(copy);
            try out_frames.append(gpa, copy);
            count += 1;
        }
    }
    return count;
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
        const remaining = self.buf.items.len - (nl_idx + 1);
        for (0..remaining) |idx| {
            self.buf.items[idx] = self.buf.items[nl_idx + 1 + idx];
        }
        self.buf.shrinkRetainingCapacity(remaining);
        return out;
    }

    pub fn flushRemainingAlloc(self: *LineBuffer, gpa: std.mem.Allocator) !?[]u8 {
        if (self.buf.items.len == 0) return null;
        const out = try gpa.dupe(u8, self.buf.items);
        self.buf.clearRetainingCapacity();
        return out;
    }
};

pub const Method = enum {
    initialize,
    proxy_initialize,
    session_new,
    session_load,
    session_resume,
    session_close,
    session_prompt,
    session_cancel,
    session_update,
    session_request_permission,
    elicitation_create,
    cancel_request,
    ext,

    pub fn fromString(name: []const u8) Method {
        const map = .{
            .{ "initialize", Method.initialize },
            .{ "proxy/initialize", Method.proxy_initialize },
            .{ "session/new", Method.session_new },
            .{ "session/load", Method.session_load },
            .{ "session/resume", Method.session_resume },
            .{ "session/close", Method.session_close },
            .{ "session/prompt", Method.session_prompt },
            .{ "session/cancel", Method.session_cancel },
            .{ "session/update", Method.session_update },
            .{ "session/request_permission", Method.session_request_permission },
            .{ "elicitation/create", Method.elicitation_create },
            .{ "$/cancel_request", Method.cancel_request },
        };
        inline for (map) |entry| {
            if (std.mem.eql(u8, name, entry[0])) return entry[1];
        }
        return .ext;
    }

    pub fn toWireName(self: Method) ?[]const u8 {
        return switch (self) {
            .initialize => "initialize",
            .proxy_initialize => "proxy/initialize",
            .session_new => "session/new",
            .session_load => "session/load",
            .session_resume => "session/resume",
            .session_close => "session/close",
            .session_prompt => "session/prompt",
            .session_cancel => "session/cancel",
            .session_update => "session/update",
            .session_request_permission => "session/request_permission",
            .elicitation_create => "elicitation/create",
            .cancel_request => "$/cancel_request",
            .ext => null,
        };
    }
};

pub fn negotiateProtocolVersion(requested: u16, supported: []const u16) ?u16 {
    var best: ?u16 = null;
    for (supported) |ver| {
        if (ver <= requested) {
            if (best == null or ver > best.?) {
                best = ver;
            }
        }
    }
    return best;
}

pub const Implementation = struct {
    name: []const u8,
    title: ?[]const u8 = null,
    version: []const u8,

    pub fn fromJsonValue(val: std.json.Value) !Implementation {
        if (val != .object) return error.InvalidImplementation;
        const name = getRequiredString(val.object, "name") orelse return error.MissingImplementationName;
        const version = getRequiredString(val.object, "version") orelse return error.MissingImplementationVersion;
        return .{
            .name = name,
            .title = getOptionalString(val.object, "title"),
            .version = version,
        };
    }
};

pub const InitializeRequest = struct {
    protocol_version: u16,
    info: ?Implementation = null,

    pub fn parse(val: std.json.Value) !InitializeRequest {
        if (val != .object) return error.InvalidInitializeRequest;
        const obj = val.object;
        const pv_val = obj.get("protocolVersion") orelse return error.MissingProtocolVersion;
        if (pv_val != .integer) return error.InvalidProtocolVersion;
        const pv = std.math.cast(u16, pv_val.integer) orelse return error.InvalidProtocolVersion;

        const info_val = obj.get("info") orelse obj.get("clientInfo");
        const info = if (info_val) |iv| switch (iv) {
            .null => null,
            else => try Implementation.fromJsonValue(iv),
        } else null;

        return .{
            .protocol_version = pv,
            .info = info,
        };
    }
};

pub const InitializeResponse = struct {
    protocol_version: u16,
    info: ?Implementation = null,

    pub fn parse(val: std.json.Value) !InitializeResponse {
        if (val != .object) return error.InvalidInitializeResponse;
        const obj = val.object;
        const pv_val = obj.get("protocolVersion") orelse return error.MissingProtocolVersion;
        if (pv_val != .integer) return error.InvalidProtocolVersion;
        const pv = std.math.cast(u16, pv_val.integer) orelse return error.InvalidProtocolVersion;

        const info_val = obj.get("info") orelse obj.get("agentInfo");
        const info = if (info_val) |iv| switch (iv) {
            .null => null,
            else => try Implementation.fromJsonValue(iv),
        } else null;

        return .{
            .protocol_version = pv,
            .info = info,
        };
    }
};

pub const AudioContent = struct {
    mime_type: []const u8,
    data: []const u8,
};

pub const AgentMessageContent = struct {
    message_id: ?[]const u8 = null,
    is_upsert: bool = false,
    text: ?[]const u8 = null,
    audio: ?AudioContent = null,
};

pub const ContentBlock = union(enum) {
    text: []const u8,
    audio: AudioContent,
    non_text: []const u8,

    pub fn parse(val: std.json.Value) !ContentBlock {
        if (val != .object) return error.InvalidContentBlock;
        const obj = val.object;
        const kind = getRequiredString(obj, "type") orelse return error.MissingContentType;
        if (std.mem.eql(u8, kind, "text")) {
            return .{ .text = getRequiredString(obj, "text") orelse return error.MissingTextField };
        }
        if (std.mem.eql(u8, kind, "audio")) {
            if (parseAudioContent(obj)) |audio_blk| {
                return .{ .audio = audio_blk };
            }
        }
        return .{ .non_text = kind };
    }

    pub fn textSlice(self: ContentBlock) ?[]const u8 {
        return switch (self) {
            .text => |t| t,
            .audio, .non_text => null,
        };
    }

    pub fn audioContent(self: ContentBlock) ?AudioContent {
        return switch (self) {
            .audio => |a| a,
            .text, .non_text => null,
        };
    }
};

pub const ToolKind = enum {
    read,
    edit,
    delete,
    move,
    search,
    execute,
    think,
    fetch,
    switch_mode,
    other,
    unknown,

    pub fn fromString(raw: []const u8) ToolKind {
        return std.meta.stringToEnum(ToolKind, raw) orelse .unknown;
    }

    pub fn isReadOnly(self: ToolKind) bool {
        return switch (self) {
            .read, .search, .think => true,
            else => false,
        };
    }
};

pub const ToolCallStatus = enum {
    pending,
    in_progress,
    paused,
    completed,
    failed,
    cancelled,
    other,

    pub fn fromString(raw: []const u8) ToolCallStatus {
        return std.meta.stringToEnum(ToolCallStatus, raw) orelse .other;
    }
};

pub const StopReason = enum {
    end_turn,
    max_tokens,
    max_turn_requests,
    refusal,
    cancelled,
    error_reason,
    other,

    pub fn fromString(raw: []const u8) StopReason {
        if (std.mem.eql(u8, raw, "end_turn")) return .end_turn;
        if (std.mem.eql(u8, raw, "max_tokens")) return .max_tokens;
        if (std.mem.eql(u8, raw, "max_turn_requests")) return .max_turn_requests;
        if (std.mem.eql(u8, raw, "refusal")) return .refusal;
        if (std.mem.eql(u8, raw, "cancelled")) return .cancelled;
        if (std.mem.eql(u8, raw, "error")) return .error_reason;
        return .other;
    }
};

pub const ForegroundState = enum {
    running,
    idle,
    requires_action,
    unknown,
    other,

    pub fn fromString(raw: []const u8) ForegroundState {
        if (std.mem.eql(u8, raw, "running")) return .running;
        if (std.mem.eql(u8, raw, "idle")) return .idle;
        if (std.mem.eql(u8, raw, "requires_action")) return .requires_action;
        if (std.mem.eql(u8, raw, "unknown")) return .unknown;
        return .other;
    }
};

pub const NoticeSeverity = enum {
    info,
    warning,
    error_severity,
    other,

    pub fn fromString(raw: []const u8) NoticeSeverity {
        if (std.mem.eql(u8, raw, "info")) return .info;
        if (std.mem.eql(u8, raw, "warning")) return .warning;
        if (std.mem.eql(u8, raw, "error")) return .error_severity;
        return .other;
    }
};

pub const CompactionStatus = enum {
    in_progress,
    completed,
    failed,
    cancelled,
    other,

    pub fn fromString(raw: []const u8) CompactionStatus {
        return std.meta.stringToEnum(CompactionStatus, raw) orelse .other;
    }
};

pub const StateUpdatePayload = struct {
    state: ForegroundState,
    stop_reason: ?StopReason = null,

    pub fn parse(val: std.json.Value) !StateUpdatePayload {
        if (val != .object) return error.InvalidStateUpdate;
        const obj = val.object;
        const raw_state = getRequiredString(obj, "state") orelse return error.MissingStateField;
        const raw_sr = getOptionalString(obj, "stopReason");
        return .{
            .state = ForegroundState.fromString(raw_state),
            .stop_reason = if (raw_sr) |sr| StopReason.fromString(sr) else null,
        };
    }
};

pub const ToolCallPayload = struct {
    is_new: bool,
    kind: ?ToolKind = null,
    status: ?ToolCallStatus = null,
};

pub const TerminalUpdatePayload = struct {
    exited: bool = false,
    exit_code: ?i64 = null,
};

pub const SessionUpdate = union(enum) {
    user_message,
    agent_message: AgentMessageContent,
    agent_thought,
    state_update: StateUpdatePayload,
    tool_call: ToolCallPayload,
    working_chunk,
    terminal_update: TerminalUpdatePayload,
    planning,
    metadata_noop,
    notice: NoticeSeverity,
    compaction_update: ?CompactionStatus,
    replay_complete,
    subagent_update: ?StateUpdatePayload,
    other: []const u8,

    pub fn parse(val: std.json.Value) !SessionUpdate {
        if (val != .object) return error.InvalidSessionUpdate;
        const obj = val.object;
        const tag = getRequiredString(obj, "sessionUpdate") orelse return error.MissingSessionUpdateTag;

        if (std.mem.eql(u8, tag, "user_message_chunk")) {
            _ = try parseContentChunk(obj);
            return .user_message;
        }
        if (std.mem.eql(u8, tag, "user_message")) {
            _ = getRequiredString(obj, "messageId") orelse return error.MissingMessageId;
            return .user_message;
        }
        if (std.mem.eql(u8, tag, "agent_message_chunk")) {
            const block = try parseContentChunk(obj);
            return .{ .agent_message = .{
                .text = block.textSlice(),
                .audio = block.audioContent(),
            } };
        }
        if (std.mem.eql(u8, tag, "agent_message")) {
            return .{ .agent_message = try parseMessageUpsertContent(obj) };
        }
        if (std.mem.eql(u8, tag, "agent_thought_chunk")) {
            _ = try parseContentChunk(obj);
            return .agent_thought;
        }
        if (std.mem.eql(u8, tag, "agent_thought")) {
            _ = try parseMessageUpsertFirstText(obj);
            return .agent_thought;
        }
        if (std.mem.eql(u8, tag, "state_update")) {
            return .{ .state_update = try StateUpdatePayload.parse(val) };
        }
        if (std.mem.eql(u8, tag, "tool_call")) {
            return .{ .tool_call = try parseToolCall(obj, true) };
        }
        if (std.mem.eql(u8, tag, "tool_call_update")) {
            return .{ .tool_call = try parseToolCall(obj, false) };
        }
        if (std.mem.eql(u8, tag, "tool_call_content_chunk") or
            std.mem.eql(u8, tag, "terminal_output_chunk") or
            std.mem.eql(u8, tag, "compaction_summary_chunk") or
            std.mem.eql(u8, tag, "session_message") or
            std.mem.eql(u8, tag, "session_message_chunk"))
        {
            return .working_chunk;
        }
        if (std.mem.eql(u8, tag, "terminal_update")) {
            return .{ .terminal_update = try parseTerminalUpdate(obj) };
        }
        if (std.mem.eql(u8, tag, "plan") or std.mem.eql(u8, tag, "plan_update")) {
            return .planning;
        }
        if (std.mem.eql(u8, tag, "plan_removed") or
            std.mem.eql(u8, tag, "available_commands_update") or
            std.mem.eql(u8, tag, "current_mode_update") or
            std.mem.eql(u8, tag, "config_option_update") or
            std.mem.eql(u8, tag, "session_info_update") or
            std.mem.eql(u8, tag, "usage_update"))
        {
            return .metadata_noop;
        }
        if (std.mem.eql(u8, tag, "notice")) {
            const raw_sev = getRequiredString(obj, "severity") orelse return error.MissingNoticeSeverity;
            _ = getRequiredString(obj, "title") orelse return error.MissingNoticeTitle;
            return .{ .notice = NoticeSeverity.fromString(raw_sev) };
        }
        if (std.mem.eql(u8, tag, "compaction_update")) {
            _ = getRequiredString(obj, "compactionId") orelse return error.MissingCompactionId;
            const st = getOptionalString(obj, "status");
            return .{ .compaction_update = if (st) |s| CompactionStatus.fromString(s) else null };
        }
        if (std.mem.eql(u8, tag, "replay_complete")) {
            return .replay_complete;
        }
        if (std.mem.eql(u8, tag, "subagent_update")) {
            _ = getRequiredString(obj, "sessionId") orelse return error.MissingSessionId;
            const st = if (obj.get("state")) |sv|
                if (sv == .object) try StateUpdatePayload.parse(sv) else null
            else
                null;
            return .{ .subagent_update = st };
        }

        return .{ .other = tag };
    }
};

pub const UpdateSessionNotification = struct {
    session_id: []const u8,
    update: SessionUpdate,

    pub fn parse(val: std.json.Value) !UpdateSessionNotification {
        if (val != .object) return error.InvalidUpdateSessionNotification;
        const obj = val.object;
        const sid = getRequiredString(obj, "sessionId") orelse return error.MissingSessionId;
        const upd_val = obj.get("update") orelse return error.MissingUpdateField;
        return .{
            .session_id = sid,
            .update = try SessionUpdate.parse(upd_val),
        };
    }
};

pub const PromptResponse = struct {
    stop_reason: ?StopReason = null,

    pub fn parse(val: std.json.Value) !PromptResponse {
        if (val != .object) return error.InvalidPromptResponse;
        const obj = val.object;
        const sr = getOptionalString(obj, "stopReason");
        return .{
            .stop_reason = if (sr) |s| StopReason.fromString(s) else null,
        };
    }
};

pub const RequestPermissionInfo = struct {
    session_id: []const u8,
    tool_kind: ?ToolKind = null,
    allow_option_id: ?[]const u8 = null,

    pub fn parse(val: std.json.Value) !RequestPermissionInfo {
        if (val != .object) return error.InvalidPermissionRequest;
        const obj = val.object;
        const sid = getRequiredString(obj, "sessionId") orelse return error.MissingSessionId;

        var kind: ?ToolKind = null;
        if (getOptionalString(obj, "kind")) |k| {
            kind = ToolKind.fromString(k);
        }
        if (obj.get("toolCall")) |tc| {
            if (tc == .object) {
                if (getOptionalString(tc.object, "kind")) |k| kind = ToolKind.fromString(k);
            }
        }
        if (obj.get("subject")) |subj| {
            if (subj == .object) {
                if (kind == null) {
                    if (getOptionalString(subj.object, "kind")) |k| kind = ToolKind.fromString(k);
                }
                if (subj.object.get("toolCall")) |tc| {
                    if (tc == .object and kind == null) {
                        if (getOptionalString(tc.object, "kind")) |k| kind = ToolKind.fromString(k);
                    }
                }
            }
        }

        var allow_id: ?[]const u8 = null;
        if (obj.get("options")) |opts| {
            if (opts == .array) {
                for (opts.array.items) |item| {
                    if (item != .object) continue;
                    const opt_id = getOptionalString(item.object, "optionId") orelse continue;
                    const opt_kind = getOptionalString(item.object, "kind") orelse "";
                    if (std.mem.startsWith(u8, opt_kind, "allow")) {
                        allow_id = opt_id;
                        break;
                    }
                }
            }
        }

        return .{
            .session_id = sid,
            .tool_kind = kind,
            .allow_option_id = allow_id,
        };
    }

    pub fn isReadOnlyApprovable(self: RequestPermissionInfo) bool {
        const tk = self.tool_kind orelse return false;
        return tk.isReadOnly() and self.allow_option_id != null;
    }
};

pub fn buildInitializeNdjsonAlloc(
    gpa: std.mem.Allocator,
    id: i64,
    version: u16,
    client_name: []const u8,
    client_version: []const u8,
) ![]u8 {
    const raw = if (version >= protocol_v2) blk: {
        const FrameV2 = struct {
            jsonrpc: []const u8 = "2.0",
            id: i64,
            method: []const u8 = "initialize",
            params: struct {
                protocolVersion: u16,
                info: Implementation,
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
                clientInfo: Implementation,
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
    return appendNewlineAlloc(gpa, raw);
}

pub fn buildPermissionAllowNdjsonAlloc(
    gpa: std.mem.Allocator,
    id: RequestId,
    option_id: []const u8,
) ![]u8 {
    const Reply = struct {
        jsonrpc: []const u8 = "2.0",
        id: RequestId,
        result: struct {
            outcome: struct {
                outcome: []const u8 = "selected",
                optionId: []const u8,
            },
        },
    };
    const raw = try std.json.Stringify.valueAlloc(gpa, Reply{
        .id = id,
        .result = .{
            .outcome = .{ .optionId = option_id },
        },
    }, .{ .whitespace = .minified });
    defer gpa.free(raw);
    return appendNewlineAlloc(gpa, raw);
}

fn appendNewlineAlloc(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    const out = try gpa.alloc(u8, raw.len + 1);
    @memcpy(out[0..raw.len], raw);
    out[raw.len] = '\n';
    return out;
}

fn parseAudioContent(obj: std.json.ObjectMap) ?AudioContent {
    if (getOptionalString(obj, "data")) |data| {
        if (data.len > 0) {
            const mime = getOptionalString(obj, "mimeType") orelse
                getOptionalString(obj, "mediaType") orelse
                getOptionalString(obj, "mime_type") orelse
                "audio/wav";
            return .{ .mime_type = mime, .data = data };
        }
    }
    if (obj.get("source")) |src_val| {
        if (src_val == .object) {
            if (getOptionalString(src_val.object, "data")) |data| {
                if (data.len > 0) {
                    const mime = getOptionalString(src_val.object, "mimeType") orelse
                        getOptionalString(src_val.object, "mediaType") orelse
                        getOptionalString(src_val.object, "media_type") orelse
                        getOptionalString(src_val.object, "mime_type") orelse
                        "audio/wav";
                    return .{ .mime_type = mime, .data = data };
                }
            }
        }
    }
    return null;
}

fn parseContentChunk(obj: std.json.ObjectMap) !ContentBlock {
    const content_val = obj.get("content") orelse return error.MissingContentField;
    return ContentBlock.parse(content_val);
}

fn parseMessageUpsertContent(obj: std.json.ObjectMap) !AgentMessageContent {
    const msg_id = getRequiredString(obj, "messageId") orelse return error.MissingMessageId;
    var out: AgentMessageContent = .{
        .message_id = msg_id,
        .is_upsert = true,
    };
    if (obj.get("content")) |cval| {
        if (cval == .array) {
            for (cval.array.items) |item| {
                const blk = ContentBlock.parse(item) catch continue;
                if (out.text == null) {
                    if (blk.textSlice()) |t| out.text = t;
                }
                if (out.audio == null) {
                    if (blk.audioContent()) |a| out.audio = a;
                }
            }
        }
    }
    return out;
}

fn parseMessageUpsertFirstText(obj: std.json.ObjectMap) !?[]const u8 {
    return (try parseMessageUpsertContent(obj)).text;
}

fn parseToolCall(obj: std.json.ObjectMap, is_new: bool) !ToolCallPayload {
    _ = getRequiredString(obj, "toolCallId") orelse return error.MissingToolCallId;
    const kind_str = getOptionalString(obj, "kind");
    const status_str = getOptionalString(obj, "status");
    return .{
        .is_new = is_new,
        .kind = if (kind_str) |k| ToolKind.fromString(k) else null,
        .status = if (status_str) |s| ToolCallStatus.fromString(s) else null,
    };
}

fn parseTerminalUpdate(obj: std.json.ObjectMap) !TerminalUpdatePayload {
    _ = getRequiredString(obj, "terminalId") orelse return error.MissingTerminalId;
    var exited = false;
    var exit_code: ?i64 = null;
    if (obj.get("exitStatus")) |es| {
        if (es == .object) {
            exited = true;
            if (es.object.get("exitCode")) |ec| {
                if (ec == .integer) exit_code = ec.integer;
            }
        }
    }
    return .{
        .exited = exited,
        .exit_code = exit_code,
    };
}

fn getRequiredString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn getOptionalString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

fn safeAsciiWord(smith: *std.testing.Smith, buf: []u8) []const u8 {
    const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789_/-";
    const len: usize = smith.valueRangeAtMost(u8, 1, @intCast(buf.len));
    for (buf[0..len]) |*slot| {
        slot.* = alphabet[smith.valueRangeAtMost(u8, 0, @intCast(alphabet.len - 1))];
    }
    return buf[0..len];
}

test "protocol jsonrpc framing and line buffer roundtrip requests, responses, errors, and notifications" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var method_buf: [20]u8 = undefined;
            const method = safeAsciiWord(smith, &method_buf);
            const id_num = smith.valueRangeAtMost(i64, 1, 10000);
            const id: RequestId = if (smith.value(bool)) .{ .number = id_num } else .{ .str = "req-1" };

            const kind = smith.valueRangeAtMost(u8, 0, 3);
            const line = switch (kind) {
                0 => try serializeNdjsonAlloc(gpa, .{ .request = .{ .id = id, .method = method } }),
                1 => try serializeNdjsonAlloc(gpa, .{ .response = .{ .id = id, .result = .{ .bool = true } } }),
                2 => try serializeNdjsonAlloc(gpa, .{ .error_response = .{ .id = id, .err = .{ .code = ErrorCode.request_cancelled, .message = method } } }),
                else => try serializeNdjsonAlloc(gpa, .{ .notification = .{ .method = method } }),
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
                0 => try std.testing.expect(RequestId.eql(id, parsed.frame.request.id)),
                1 => try std.testing.expect(RequestId.eql(id, parsed.frame.response.id)),
                2 => try std.testing.expectEqual(ErrorCode.request_cancelled, parsed.frame.error_response.err.code),
                else => try std.testing.expectEqualStrings(method, parsed.frame.notification.method),
            }
        }
    }.property, .{});
}

test "protocol parses ACP v1/v2 initialize, session updates, permission requests, and unknown extensions" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const ver: u16 = if (smith.value(bool)) protocol_v1 else protocol_v2;
            const init_bytes = try buildInitializeNdjsonAlloc(gpa, 7, ver, "puppet", "0.1.0");
            defer gpa.free(init_bytes);

            var init_frame = try parseFrame(gpa, init_bytes);
            defer init_frame.deinit();
            const init_req = try InitializeRequest.parse(init_frame.frame.request.params.?);
            try std.testing.expectEqual(ver, init_req.protocol_version);
            try std.testing.expectEqualStrings("puppet", init_req.info.?.name);

            const perm_json =
                \\{"jsonrpc":"2.0","id":12,"method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"t1","kind":"read"},"options":[{"optionId":"opt_allow","kind":"allow_once"},{"optionId":"opt_deny","kind":"reject_once"}]}}
            ;
            var perm_frame = try parseFrame(gpa, perm_json);
            defer perm_frame.deinit();
            const perm_info = try RequestPermissionInfo.parse(perm_frame.frame.request.params.?);
            try std.testing.expect(perm_info.isReadOnlyApprovable());
            try std.testing.expectEqualStrings("opt_allow", perm_info.allow_option_id.?);

            const reply = try buildPermissionAllowNdjsonAlloc(gpa, perm_frame.frame.request.id, perm_info.allow_option_id.?);
            defer gpa.free(reply);
            var reply_frame = try parseFrame(gpa, reply);
            defer reply_frame.deinit();
            try std.testing.expect(reply_frame.frame == .response);

            const unknown_upd =
                \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"future_custom_tag","extra":true}}}
            ;
            var upd_frame = try parseFrame(gpa, unknown_upd);
            defer upd_frame.deinit();
            const su = try UpdateSessionNotification.parse(upd_frame.frame.notification.params.?);
            try std.testing.expectEqualStrings("future_custom_tag", su.update.other);

            const audio_upd = if (smith.value(bool))
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"audio\",\"mimeType\":\"audio/wav\",\"data\":\"UklGRg==\"}}}}"
            else
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_message\",\"messageId\":\"m2\",\"content\":[{\"type\":\"text\",\"text\":\"hi\"},{\"type\":\"audio\",\"source\":{\"type\":\"base64\",\"mediaType\":\"audio/wav\",\"data\":\"UklGRg==\"}}]}}}";
            var audio_frame = try parseFrame(gpa, audio_upd);
            defer audio_frame.deinit();
            const audio_su = try UpdateSessionNotification.parse(audio_frame.frame.notification.params.?);
            const audio_blk = audio_su.update.agent_message.audio orelse return error.TestUnexpectedResult;
            try std.testing.expectEqualStrings("audio/wav", audio_blk.mime_type);
            try std.testing.expectEqualStrings("UklGRg==", audio_blk.data);

            var comp_ev = try parseCompanionEvent(gpa,
                \\{"seq":42,"channel_id":"discord:1","event":"chunk","text":"こんにちは"}
            );
            defer comp_ev.deinit();
            try std.testing.expectEqual(CompanionEventKind.chunk, comp_ev.event.kind);
            try std.testing.expectEqual(@as(?u64, 42), comp_ev.event.seq);
            try std.testing.expectEqualStrings("こんにちは", comp_ev.event.text.?);

            var unpacked: std.ArrayList([]u8) = .empty;
            defer {
                for (unpacked.items) |f| gpa.free(f);
                unpacked.deinit(gpa);
            }
            const pretty_json = "{\n  \"jsonrpc\": \"2.0\",\n  \"method\": \"session/cancel\"\n}";
            try std.testing.expectEqual(@as(usize, 1), try unpackPayloadFramesAlloc(gpa, pretty_json, &unpacked));
            const batch_json = "[{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}},{\"jsonrpc\":\"2.0\",\"method\":\"session/cancel\"}]";
            try std.testing.expectEqual(@as(usize, 2), try unpackPayloadFramesAlloc(gpa, batch_json, &unpacked));
            try std.testing.expectEqual(@as(usize, 3), unpacked.items.len);
        }
    }.property, .{});
}
