const std = @import("std");
const prop = @import("prop");

pub const protocol_v1: u16 = 1;
pub const protocol_v2: u16 = 2;

pub const Method = enum {
    initialize,
    authenticate,
    auth_login,
    logout,
    auth_logout,
    auth_status,
    auth_status_update,
    session_new,
    session_load,
    session_resume,
    session_close,
    session_list,
    session_delete,
    session_set_title,
    session_prompt,
    session_cancel,
    session_set_mode,
    session_set_config_option,
    session_update,
    session_request_permission,
    tool_call_cancel,
    terminal_cancel,
    fs_read_text_file,
    fs_write_text_file,
    terminal_create,
    terminal_output,
    terminal_release,
    terminal_wait_for_exit,
    terminal_kill,
    elicitation_create,
    elicitation_complete,
    proxy_initialize,
    proxy_successor,
    cancel_request,
    ext,

    pub fn fromString(name: []const u8) Method {
        const map = .{
            .{ "initialize", Method.initialize },
            .{ "authenticate", Method.authenticate },
            .{ "auth/login", Method.auth_login },
            .{ "logout", Method.logout },
            .{ "auth/logout", Method.auth_logout },
            .{ "auth/status", Method.auth_status },
            .{ "auth/status_update", Method.auth_status_update },
            .{ "session/new", Method.session_new },
            .{ "session/load", Method.session_load },
            .{ "session/resume", Method.session_resume },
            .{ "session/close", Method.session_close },
            .{ "session/list", Method.session_list },
            .{ "session/delete", Method.session_delete },
            .{ "session/set_title", Method.session_set_title },
            .{ "session/prompt", Method.session_prompt },
            .{ "session/cancel", Method.session_cancel },
            .{ "session/set_mode", Method.session_set_mode },
            .{ "session/set_config_option", Method.session_set_config_option },
            .{ "session/update", Method.session_update },
            .{ "session/request_permission", Method.session_request_permission },
            .{ "tool_call/cancel", Method.tool_call_cancel },
            .{ "terminal/cancel", Method.terminal_cancel },
            .{ "fs/read_text_file", Method.fs_read_text_file },
            .{ "fs/write_text_file", Method.fs_write_text_file },
            .{ "terminal/create", Method.terminal_create },
            .{ "terminal/output", Method.terminal_output },
            .{ "terminal/release", Method.terminal_release },
            .{ "terminal/wait_for_exit", Method.terminal_wait_for_exit },
            .{ "terminal/kill", Method.terminal_kill },
            .{ "elicitation/create", Method.elicitation_create },
            .{ "elicitation/complete", Method.elicitation_complete },
            .{ "proxy/initialize", Method.proxy_initialize },
            .{ "proxy/successor", Method.proxy_successor },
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
            .authenticate => "authenticate",
            .auth_login => "auth/login",
            .logout => "logout",
            .auth_logout => "auth/logout",
            .auth_status => "auth/status",
            .auth_status_update => "auth/status_update",
            .session_new => "session/new",
            .session_load => "session/load",
            .session_resume => "session/resume",
            .session_close => "session/close",
            .session_list => "session/list",
            .session_delete => "session/delete",
            .session_set_title => "session/set_title",
            .session_prompt => "session/prompt",
            .session_cancel => "session/cancel",
            .session_set_mode => "session/set_mode",
            .session_set_config_option => "session/set_config_option",
            .session_update => "session/update",
            .session_request_permission => "session/request_permission",
            .tool_call_cancel => "tool_call/cancel",
            .terminal_cancel => "terminal/cancel",
            .fs_read_text_file => "fs/read_text_file",
            .fs_write_text_file => "fs/write_text_file",
            .terminal_create => "terminal/create",
            .terminal_output => "terminal/output",
            .terminal_release => "terminal/release",
            .terminal_wait_for_exit => "terminal/wait_for_exit",
            .terminal_kill => "terminal/kill",
            .elicitation_create => "elicitation/create",
            .elicitation_complete => "elicitation/complete",
            .proxy_initialize => "proxy/initialize",
            .proxy_successor => "proxy/successor",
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
    capabilities: ?std.json.Value = null,
    is_proxy: bool = false,

    pub fn parse(val: std.json.Value, is_proxy: bool) !InitializeRequest {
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

        const caps = obj.get("capabilities") orelse obj.get("clientCapabilities");
        return .{
            .protocol_version = pv,
            .info = info,
            .capabilities = caps,
            .is_proxy = is_proxy,
        };
    }

    pub fn serializeParamsAlloc(self: InitializeRequest, gpa: std.mem.Allocator) ![]u8 {
        if (self.protocol_version >= protocol_v2) {
            const V2Params = struct {
                protocolVersion: u16,
                info: Implementation,
                capabilities: std.json.Value,
            };
            return std.json.Stringify.valueAlloc(gpa, V2Params{
                .protocolVersion = self.protocol_version,
                .info = self.info orelse .{ .name = "puppet", .version = "0.1.0" },
                .capabilities = self.capabilities orelse .{ .object = .empty },
            }, .{ .whitespace = .minified });
        }
        const V1Params = struct {
            protocolVersion: u16,
            clientInfo: ?Implementation = null,
            clientCapabilities: std.json.Value,
        };
        return std.json.Stringify.valueAlloc(gpa, V1Params{
            .protocolVersion = self.protocol_version,
            .clientInfo = self.info,
            .clientCapabilities = self.capabilities orelse .{ .object = .empty },
        }, .{ .whitespace = .minified });
    }
};

pub const InitializeResponse = struct {
    protocol_version: u16,
    info: ?Implementation = null,
    capabilities: ?std.json.Value = null,
    auth_methods_count: usize = 0,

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

        const caps = obj.get("capabilities") orelse obj.get("agentCapabilities");
        const auth_len: usize = if (obj.get("authMethods")) |am|
            if (am == .array) am.array.items.len else 0
        else
            0;

        return .{
            .protocol_version = pv,
            .info = info,
            .capabilities = caps,
            .auth_methods_count = auth_len,
        };
    }
};

pub const ContentBlock = union(enum) {
    text: []const u8,
    image: struct {
        mime_type: []const u8,
        data: []const u8,
    },
    audio: struct {
        mime_type: []const u8,
        data: []const u8,
    },
    resource_link: struct {
        uri: []const u8,
        name: []const u8,
    },
    resource: struct {
        uri: []const u8,
        mime_type: ?[]const u8 = null,
    },
    other: struct {
        block_type: []const u8,
        raw: std.json.Value,
    },

    pub fn parse(val: std.json.Value) !ContentBlock {
        if (val != .object) return error.InvalidContentBlock;
        const obj = val.object;
        const kind = getRequiredString(obj, "type") orelse return error.MissingContentType;
        if (std.mem.eql(u8, kind, "text")) {
            return .{ .text = getRequiredString(obj, "text") orelse return error.MissingTextField };
        }
        if (std.mem.eql(u8, kind, "image")) {
            return .{ .image = .{
                .mime_type = getRequiredString(obj, "mimeType") orelse "",
                .data = getRequiredString(obj, "data") orelse "",
            } };
        }
        if (std.mem.eql(u8, kind, "audio")) {
            return .{ .audio = .{
                .mime_type = getRequiredString(obj, "mimeType") orelse "",
                .data = getRequiredString(obj, "data") orelse "",
            } };
        }
        if (std.mem.eql(u8, kind, "resource_link")) {
            return .{ .resource_link = .{
                .uri = getRequiredString(obj, "uri") orelse "",
                .name = getRequiredString(obj, "name") orelse "",
            } };
        }
        if (std.mem.eql(u8, kind, "resource")) {
            const res = obj.get("resource");
            const uri = if (res) |r| (if (r == .object) getRequiredString(r.object, "uri") else null) else null;
            const mime = if (res) |r| (if (r == .object) getOptionalString(r.object, "mimeType") else null) else null;
            return .{ .resource = .{
                .uri = uri orelse "",
                .mime_type = mime,
            } };
        }
        return .{ .other = .{
            .block_type = kind,
            .raw = val,
        } };
    }

    pub fn textSlice(self: ContentBlock) ?[]const u8 {
        return switch (self) {
            .text => |t| t,
            else => null,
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

pub const ContentChunkPayload = struct {
    message_id: ?[]const u8 = null,
    content: ContentBlock,
};

pub const MessageUpsertPayload = struct {
    message_id: []const u8,
    first_text: ?[]const u8 = null,
    block_count: usize = 0,
};

pub const StateUpdatePayload = struct {
    state: ForegroundState,
    raw_state: []const u8,
    stop_reason: ?StopReason = null,
    raw_stop_reason: ?[]const u8 = null,
    background_count: usize = 0,

    pub fn parse(val: std.json.Value) !StateUpdatePayload {
        if (val != .object) return error.InvalidStateUpdate;
        const obj = val.object;
        const raw_state = getRequiredString(obj, "state") orelse return error.MissingStateField;
        const raw_sr = getOptionalString(obj, "stopReason");
        const bg_count: usize = if (obj.get("background")) |bg|
            if (bg == .array) bg.array.items.len else 0
        else
            0;
        return .{
            .state = ForegroundState.fromString(raw_state),
            .raw_state = raw_state,
            .stop_reason = if (raw_sr) |sr| StopReason.fromString(sr) else null,
            .raw_stop_reason = raw_sr,
            .background_count = bg_count,
        };
    }
};

pub const ToolCallPayload = struct {
    tool_call_id: []const u8,
    title: ?[]const u8 = null,
    name: ?[]const u8 = null,
    kind: ?ToolKind = null,
    status: ?ToolCallStatus = null,
    cancellable: bool = false,
};

pub const ToolCallContentChunkPayload = struct {
    tool_call_id: []const u8,
    content_type: []const u8,
    text: ?[]const u8 = null,
};

pub const TerminalUpdatePayload = struct {
    terminal_id: []const u8,
    command: ?[]const u8 = null,
    exited: bool = false,
    exit_code: ?i64 = null,
};

pub const TerminalOutputChunkPayload = struct {
    terminal_id: []const u8,
    data_base64: []const u8,
};

pub const PlanPayload = struct {
    entry_count: usize = 0,
    first_entry: ?[]const u8 = null,
};

pub const PlanUpdatePayload = struct {
    plan_id: []const u8,
    plan_type: []const u8,
    entry_count: usize = 0,
};

pub const PlanRemovedPayload = struct {
    plan_id: []const u8,
};

pub const AvailableCommandsPayload = struct {
    command_count: usize = 0,
};

pub const CurrentModePayload = struct {
    current_mode_id: []const u8,
};

pub const ConfigOptionUpdatePayload = struct {
    option_count: usize = 0,
};

pub const SessionInfoUpdatePayload = struct {
    title: ?[]const u8 = null,
    updated_at: ?[]const u8 = null,
};

pub const UsageUpdatePayload = struct {
    used: ?u64 = null,
    size: ?u64 = null,
    cost_amount: ?f64 = null,
    cost_currency: ?[]const u8 = null,
};

pub const NoticePayload = struct {
    severity: NoticeSeverity,
    raw_severity: []const u8,
    title: []const u8,
    description: ?[]const u8 = null,
};

pub const CompactionUpdatePayload = struct {
    compaction_id: []const u8,
    status: ?CompactionStatus = null,
    error_text: ?[]const u8 = null,
};

pub const CompactionSummaryChunkPayload = struct {
    compaction_id: []const u8,
    content: ContentBlock,
};

pub const SubagentUpdatePayload = struct {
    session_id: []const u8,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    state: ?StateUpdatePayload = null,
};

pub const SessionMessagePayload = struct {
    message_id: []const u8,
    sender_session_id: ?[]const u8 = null,
    recipient_session_id: ?[]const u8 = null,
    first_text: ?[]const u8 = null,
};

pub const SessionMessageChunkPayload = struct {
    message_id: []const u8,
    content: ContentBlock,
};

pub const SessionUpdate = union(enum) {
    user_message_chunk: ContentChunkPayload,
    user_message: MessageUpsertPayload,
    agent_message_chunk: ContentChunkPayload,
    agent_message: MessageUpsertPayload,
    agent_thought_chunk: ContentChunkPayload,
    agent_thought: MessageUpsertPayload,
    state_update: StateUpdatePayload,
    tool_call: ToolCallPayload,
    tool_call_update: ToolCallPayload,
    tool_call_content_chunk: ToolCallContentChunkPayload,
    terminal_update: TerminalUpdatePayload,
    terminal_output_chunk: TerminalOutputChunkPayload,
    plan: PlanPayload,
    plan_update: PlanUpdatePayload,
    plan_removed: PlanRemovedPayload,
    available_commands_update: AvailableCommandsPayload,
    current_mode_update: CurrentModePayload,
    config_option_update: ConfigOptionUpdatePayload,
    session_info_update: SessionInfoUpdatePayload,
    usage_update: UsageUpdatePayload,
    notice: NoticePayload,
    compaction_update: CompactionUpdatePayload,
    compaction_summary_chunk: CompactionSummaryChunkPayload,
    replay_complete,
    subagent_update: SubagentUpdatePayload,
    session_message: SessionMessagePayload,
    session_message_chunk: SessionMessageChunkPayload,
    other: struct {
        tag: []const u8,
        raw: std.json.Value,
    },

    pub fn parse(val: std.json.Value) !SessionUpdate {
        if (val != .object) return error.InvalidSessionUpdate;
        const obj = val.object;
        const tag = getRequiredString(obj, "sessionUpdate") orelse return error.MissingSessionUpdateTag;

        if (std.mem.eql(u8, tag, "user_message_chunk")) return .{ .user_message_chunk = try parseContentChunk(obj) };
        if (std.mem.eql(u8, tag, "user_message")) return .{ .user_message = try parseMessageUpsert(obj) };
        if (std.mem.eql(u8, tag, "agent_message_chunk")) return .{ .agent_message_chunk = try parseContentChunk(obj) };
        if (std.mem.eql(u8, tag, "agent_message")) return .{ .agent_message = try parseMessageUpsert(obj) };
        if (std.mem.eql(u8, tag, "agent_thought_chunk")) return .{ .agent_thought_chunk = try parseContentChunk(obj) };
        if (std.mem.eql(u8, tag, "agent_thought")) return .{ .agent_thought = try parseMessageUpsert(obj) };
        if (std.mem.eql(u8, tag, "state_update")) return .{ .state_update = try StateUpdatePayload.parse(val) };
        if (std.mem.eql(u8, tag, "tool_call")) return .{ .tool_call = try parseToolCall(obj) };
        if (std.mem.eql(u8, tag, "tool_call_update")) return .{ .tool_call_update = try parseToolCall(obj) };
        if (std.mem.eql(u8, tag, "tool_call_content_chunk")) return .{ .tool_call_content_chunk = try parseToolCallContentChunk(obj) };
        if (std.mem.eql(u8, tag, "terminal_update")) return .{ .terminal_update = try parseTerminalUpdate(obj) };
        if (std.mem.eql(u8, tag, "terminal_output_chunk")) return .{ .terminal_output_chunk = try parseTerminalOutputChunk(obj) };
        if (std.mem.eql(u8, tag, "plan")) return .{ .plan = parsePlan(obj) };
        if (std.mem.eql(u8, tag, "plan_update")) return .{ .plan_update = try parsePlanUpdate(obj) };
        if (std.mem.eql(u8, tag, "plan_removed")) return .{ .plan_removed = .{ .plan_id = getRequiredString(obj, "planId") orelse return error.MissingPlanId } };
        if (std.mem.eql(u8, tag, "available_commands_update")) return .{ .available_commands_update = .{ .command_count = arrayLen(obj, "availableCommands") } };
        if (std.mem.eql(u8, tag, "current_mode_update")) return .{ .current_mode_update = .{ .current_mode_id = getRequiredString(obj, "currentModeId") orelse return error.MissingModeId } };
        if (std.mem.eql(u8, tag, "config_option_update")) return .{ .config_option_update = .{ .option_count = arrayLen(obj, "configOptions") } };
        if (std.mem.eql(u8, tag, "session_info_update")) return .{ .session_info_update = .{ .title = getOptionalString(obj, "title"), .updated_at = getOptionalString(obj, "updatedAt") } };
        if (std.mem.eql(u8, tag, "usage_update")) return .{ .usage_update = parseUsageUpdate(obj) };
        if (std.mem.eql(u8, tag, "notice")) return .{ .notice = try parseNotice(obj) };
        if (std.mem.eql(u8, tag, "compaction_update")) return .{ .compaction_update = try parseCompactionUpdate(obj) };
        if (std.mem.eql(u8, tag, "compaction_summary_chunk")) return .{ .compaction_summary_chunk = try parseCompactionSummaryChunk(obj) };
        if (std.mem.eql(u8, tag, "replay_complete")) return .replay_complete;
        if (std.mem.eql(u8, tag, "subagent_update")) return .{ .subagent_update = try parseSubagentUpdate(obj) };
        if (std.mem.eql(u8, tag, "session_message")) return .{ .session_message = try parseSessionMessage(obj) };
        if (std.mem.eql(u8, tag, "session_message_chunk")) return .{ .session_message_chunk = try parseSessionMessageChunk(obj) };

        return .{ .other = .{
            .tag = tag,
            .raw = val,
        } };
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
    message_id: ?[]const u8 = null,

    pub fn parse(val: std.json.Value) !PromptResponse {
        if (val != .object) return error.InvalidPromptResponse;
        const obj = val.object;
        const sr = getOptionalString(obj, "stopReason");
        const mid = getOptionalString(obj, "messageId");
        return .{
            .stop_reason = if (sr) |s| StopReason.fromString(s) else null,
            .message_id = mid,
        };
    }
};

pub const NewSessionResponse = struct {
    session_id: []const u8,
    current_mode_id: ?[]const u8 = null,

    pub fn parse(val: std.json.Value) !NewSessionResponse {
        if (val != .object) return error.InvalidNewSessionResponse;
        const obj = val.object;
        const sid = getRequiredString(obj, "sessionId") orelse return error.MissingSessionId;
        var mode_id: ?[]const u8 = null;
        if (obj.get("modes")) |modes_val| {
            if (modes_val == .object) {
                mode_id = getOptionalString(modes_val.object, "currentModeId");
            }
        }
        return .{
            .session_id = sid,
            .current_mode_id = mode_id,
        };
    }
};

pub const PermissionOutcome = union(enum) {
    cancelled,
    selected: []const u8,
    other: []const u8,
};

pub const RequestPermissionRequest = struct {
    session_id: []const u8,
    title: ?[]const u8 = null,
    tool_call_id: ?[]const u8 = null,
    option_count: usize = 0,

    pub fn parse(val: std.json.Value) !RequestPermissionRequest {
        if (val != .object) return error.InvalidPermissionRequest;
        const obj = val.object;
        const sid = getRequiredString(obj, "sessionId") orelse return error.MissingSessionId;
        var title = getOptionalString(obj, "title");
        var tc_id: ?[]const u8 = null;

        if (obj.get("toolCall")) |tc| {
            if (tc == .object) {
                tc_id = getOptionalString(tc.object, "toolCallId");
                if (title == null) title = getOptionalString(tc.object, "title");
            }
        }
        if (obj.get("subject")) |subj| {
            if (subj == .object) {
                if (tc_id == null) tc_id = getOptionalString(subj.object, "toolCallId");
                if (subj.object.get("toolCall")) |tc| {
                    if (tc == .object and tc_id == null) {
                        tc_id = getOptionalString(tc.object, "toolCallId");
                    }
                }
            }
        }

        return .{
            .session_id = sid,
            .title = title,
            .tool_call_id = tc_id,
            .option_count = arrayLen(obj, "options"),
        };
    }
};

pub const ElicitationRequest = struct {
    message: []const u8,
    mode: []const u8,
    elicitation_id: ?[]const u8 = null,

    pub fn parse(val: std.json.Value) !ElicitationRequest {
        if (val != .object) return error.InvalidElicitationRequest;
        const obj = val.object;
        return .{
            .message = getRequiredString(obj, "message") orelse "",
            .mode = getOptionalString(obj, "mode") orelse if (obj.get("url") != null) "url" else "form",
            .elicitation_id = getOptionalString(obj, "elicitationId"),
        };
    }
};

pub const ProxySuccessorEnvelope = struct {
    has_message: bool = false,
    method: ?[]const u8 = null,
    raw: std.json.Value,

    pub fn parse(val: std.json.Value) !ProxySuccessorEnvelope {
        if (val != .object) return error.InvalidProxySuccessor;
        const obj = val.object;
        if (obj.get("message")) |msg| {
            const inner_method = if (msg == .object) getOptionalString(msg.object, "method") else null;
            return .{
                .has_message = true,
                .method = inner_method,
                .raw = msg,
            };
        }
        return .{
            .has_message = false,
            .method = getOptionalString(obj, "method"),
            .raw = val,
        };
    }
};

fn parseContentChunk(obj: std.json.ObjectMap) !ContentChunkPayload {
    const content_val = obj.get("content") orelse return error.MissingContentField;
    return .{
        .message_id = getOptionalString(obj, "messageId"),
        .content = try ContentBlock.parse(content_val),
    };
}

fn parseMessageUpsert(obj: std.json.ObjectMap) !MessageUpsertPayload {
    const mid = getRequiredString(obj, "messageId") orelse return error.MissingMessageId;
    var first_text: ?[]const u8 = null;
    var count: usize = 0;
    if (obj.get("content")) |cval| {
        if (cval == .array) {
            count = cval.array.items.len;
            first_text = firstTextInArray(cval.array.items);
        }
    }
    return .{
        .message_id = mid,
        .first_text = first_text,
        .block_count = count,
    };
}

fn parseToolCall(obj: std.json.ObjectMap) !ToolCallPayload {
    const id = getRequiredString(obj, "toolCallId") orelse return error.MissingToolCallId;
    const kind_str = getOptionalString(obj, "kind");
    const status_str = getOptionalString(obj, "status");
    var cancellable = false;
    if (obj.get("capabilities")) |caps| {
        if (caps == .object) {
            if (caps.object.get("cancel")) |c| {
                cancellable = (c != .null);
            }
        }
    }
    return .{
        .tool_call_id = id,
        .title = getOptionalString(obj, "title"),
        .name = getOptionalString(obj, "name"),
        .kind = if (kind_str) |k| ToolKind.fromString(k) else null,
        .status = if (status_str) |s| ToolCallStatus.fromString(s) else null,
        .cancellable = cancellable,
    };
}

fn parseToolCallContentChunk(obj: std.json.ObjectMap) !ToolCallContentChunkPayload {
    const id = getRequiredString(obj, "toolCallId") orelse return error.MissingToolCallId;
    const content = obj.get("content") orelse return error.MissingContentField;
    if (content != .object) return error.InvalidToolCallContent;
    const ctype = getRequiredString(content.object, "type") orelse return error.MissingContentType;
    var text: ?[]const u8 = null;
    if (content.object.get("content")) |inner| {
        if (inner == .object) text = getOptionalString(inner.object, "text");
    }
    return .{
        .tool_call_id = id,
        .content_type = ctype,
        .text = text,
    };
}

fn parseTerminalUpdate(obj: std.json.ObjectMap) !TerminalUpdatePayload {
    const id = getRequiredString(obj, "terminalId") orelse return error.MissingTerminalId;
    var exited = false;
    var exit_code: ?i64 = null;
    if (obj.get("exitStatus")) |es| {
        if (es == .object) {
            exited = true;
            exit_code = getOptionalInt(es.object, "exitCode");
        }
    }
    return .{
        .terminal_id = id,
        .command = getOptionalString(obj, "command"),
        .exited = exited,
        .exit_code = exit_code,
    };
}

fn parseTerminalOutputChunk(obj: std.json.ObjectMap) !TerminalOutputChunkPayload {
    return .{
        .terminal_id = getRequiredString(obj, "terminalId") orelse return error.MissingTerminalId,
        .data_base64 = getRequiredString(obj, "data") orelse return error.MissingDataField,
    };
}

fn parsePlan(obj: std.json.ObjectMap) PlanPayload {
    var first_entry: ?[]const u8 = null;
    var count: usize = 0;
    if (obj.get("entries")) |ev| {
        if (ev == .array) {
            count = ev.array.items.len;
            if (count > 0 and ev.array.items[0] == .object) {
                first_entry = getOptionalString(ev.array.items[0].object, "content");
            }
        }
    }
    return .{
        .entry_count = count,
        .first_entry = first_entry,
    };
}

fn parsePlanUpdate(obj: std.json.ObjectMap) !PlanUpdatePayload {
    const plan = obj.get("plan") orelse return error.MissingPlanField;
    if (plan != .object) return error.InvalidPlanUpdate;
    const plan_obj = plan.object;
    return .{
        .plan_id = getRequiredString(plan_obj, "planId") orelse return error.MissingPlanId,
        .plan_type = getOptionalString(plan_obj, "type") orelse "other",
        .entry_count = arrayLen(plan_obj, "entries"),
    };
}

fn parseUsageUpdate(obj: std.json.ObjectMap) UsageUpdatePayload {
    var cost_amount: ?f64 = null;
    var cost_currency: ?[]const u8 = null;
    if (obj.get("cost")) |cval| {
        if (cval == .object) {
            cost_amount = getOptionalFloat(cval.object, "amount");
            cost_currency = getOptionalString(cval.object, "currency");
        }
    }
    return .{
        .used = if (getOptionalInt(obj, "used")) |v| (if (v >= 0) @intCast(v) else null) else null,
        .size = if (getOptionalInt(obj, "size")) |v| (if (v >= 0) @intCast(v) else null) else null,
        .cost_amount = cost_amount,
        .cost_currency = cost_currency,
    };
}

fn parseNotice(obj: std.json.ObjectMap) !NoticePayload {
    const sev = getRequiredString(obj, "severity") orelse return error.MissingNoticeSeverity;
    const title = getRequiredString(obj, "title") orelse return error.MissingNoticeTitle;
    return .{
        .severity = NoticeSeverity.fromString(sev),
        .raw_severity = sev,
        .title = title,
        .description = getOptionalString(obj, "description"),
    };
}

fn parseCompactionUpdate(obj: std.json.ObjectMap) !CompactionUpdatePayload {
    const cid = getRequiredString(obj, "compactionId") orelse return error.MissingCompactionId;
    const st = getOptionalString(obj, "status");
    return .{
        .compaction_id = cid,
        .status = if (st) |s| CompactionStatus.fromString(s) else null,
        .error_text = getOptionalString(obj, "error"),
    };
}

fn parseCompactionSummaryChunk(obj: std.json.ObjectMap) !CompactionSummaryChunkPayload {
    const cid = getRequiredString(obj, "compactionId") orelse return error.MissingCompactionId;
    const content = obj.get("content") orelse return error.MissingContentField;
    return .{
        .compaction_id = cid,
        .content = try ContentBlock.parse(content),
    };
}

fn parseSubagentUpdate(obj: std.json.ObjectMap) !SubagentUpdatePayload {
    const sid = getRequiredString(obj, "sessionId") orelse return error.MissingSessionId;
    var st: ?StateUpdatePayload = null;
    if (obj.get("state")) |sval| {
        if (sval == .object) {
            st = try StateUpdatePayload.parse(sval);
        }
    }
    return .{
        .session_id = sid,
        .title = getOptionalString(obj, "title"),
        .description = getOptionalString(obj, "description"),
        .state = st,
    };
}

fn parseSessionMessage(obj: std.json.ObjectMap) !SessionMessagePayload {
    const mid = getRequiredString(obj, "messageId") orelse return error.MissingMessageId;
    var first_text: ?[]const u8 = null;
    if (obj.get("content")) |cval| {
        if (cval == .array) first_text = firstTextInArray(cval.array.items);
    }
    return .{
        .message_id = mid,
        .sender_session_id = getOptionalString(obj, "senderSessionId"),
        .recipient_session_id = getOptionalString(obj, "recipientSessionId"),
        .first_text = first_text,
    };
}

fn parseSessionMessageChunk(obj: std.json.ObjectMap) !SessionMessageChunkPayload {
    const mid = getRequiredString(obj, "messageId") orelse return error.MissingMessageId;
    const content = obj.get("content") orelse return error.MissingContentField;
    return .{
        .message_id = mid,
        .content = try ContentBlock.parse(content),
    };
}

fn firstTextInArray(items: []const std.json.Value) ?[]const u8 {
    for (items) |item| {
        const block = ContentBlock.parse(item) catch continue;
        if (block.textSlice()) |t| return t;
    }
    return null;
}

fn arrayLen(obj: std.json.ObjectMap, key: []const u8) usize {
    const v = obj.get(key) orelse return 0;
    return if (v == .array) v.array.items.len else 0;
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

fn getOptionalInt(obj: std.json.ObjectMap, key: []const u8) ?i64 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .integer => |n| n,
        else => null,
    };
}

fn getOptionalFloat(obj: std.json.ObjectMap, key: []const u8) ?f64 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .float => |f| f,
        .integer => |n| @floatFromInt(n),
        else => null,
    };
}

test "protocol parses all 27 SessionUpdate variants plus forward-compatible other" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const samples = [_][]const u8{
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"user_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"hi\"}}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"user_message\",\"messageId\":\"m1\",\"content\":[{\"type\":\"text\",\"text\":\"u\"}]}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"messageId\":\"m2\",\"content\":{\"type\":\"text\",\"text\":\"hello\"}}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_message\",\"messageId\":\"m2\",\"content\":[{\"type\":\"text\",\"text\":\"done\"}]}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_thought_chunk\",\"messageId\":\"t1\",\"content\":{\"type\":\"text\",\"text\":\"hmm\"}}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_thought\",\"messageId\":\"t1\",\"content\":[]}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"state_update\",\"state\":\"idle\",\"stopReason\":\"end_turn\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"tc1\",\"title\":\"Read\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"tc1\",\"status\":\"completed\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"tool_call_content_chunk\",\"toolCallId\":\"tc1\",\"content\":{\"type\":\"content\",\"content\":{\"type\":\"text\",\"text\":\"ok\"}}}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"terminal_update\",\"terminalId\":\"term1\",\"command\":\"zig test\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"terminal_output_chunk\",\"terminalId\":\"term1\",\"data\":\"b2s=\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"plan\",\"entries\":[{\"content\":\"step1\",\"priority\":\"high\",\"status\":\"pending\"}]}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"plan_update\",\"plan\":{\"type\":\"items\",\"planId\":\"p1\",\"entries\":[]}}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"plan_removed\",\"planId\":\"p1\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"available_commands_update\",\"availableCommands\":[]}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"current_mode_update\",\"currentModeId\":\"code\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"config_option_update\",\"configOptions\":[]}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"session_info_update\",\"title\":\"Chat\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"usage_update\",\"used\":100,\"size\":1000}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"notice\",\"severity\":\"info\",\"title\":\"FYI\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"compaction_update\",\"compactionId\":\"c1\",\"status\":\"in_progress\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"compaction_summary_chunk\",\"compactionId\":\"c1\",\"content\":{\"type\":\"text\",\"text\":\"sum\"}}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"replay_complete\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"subagent_update\",\"sessionId\":\"child1\",\"title\":\"Helper\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"session_message\",\"messageId\":\"sm1\"}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"session_message_chunk\",\"messageId\":\"sm1\",\"content\":{\"type\":\"text\",\"text\":\"ping\"}}}",
                "{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"_custom_vendor_event\",\"foo\":42}}",
            };
            const idx: usize = smith.valueRangeAtMost(u8, 0, samples.len - 1);
            const parsed = try std.json.parseFromSlice(std.json.Value, gpa, samples[idx], .{});
            defer parsed.deinit();

            const note = try UpdateSessionNotification.parse(parsed.value);
            try std.testing.expectEqualStrings("s1", note.session_id);
            if (idx == samples.len - 1) {
                try std.testing.expect(note.update == .other);
                try std.testing.expectEqualStrings("_custom_vendor_event", note.update.other.tag);
            } else {
                try std.testing.expect(note.update != .other);
            }
        }
    }.property, .{});
}

test "protocol negotiates v1 and v2 initialize payloads and methods consistently" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const ver: u16 = if (smith.value(bool)) protocol_v1 else protocol_v2;
            const req: InitializeRequest = .{
                .protocol_version = ver,
                .info = .{ .name = "puppet", .version = "0.1.0" },
            };
            const serialized = try req.serializeParamsAlloc(gpa);
            defer gpa.free(serialized);

            const parsed = try std.json.parseFromSlice(std.json.Value, gpa, serialized, .{});
            defer parsed.deinit();

            const round = try InitializeRequest.parse(parsed.value, false);
            try std.testing.expectEqual(ver, round.protocol_version);
            try std.testing.expectEqualStrings("puppet", round.info.?.name);

            const supported = [_]u16{ 1, 2 };
            try std.testing.expectEqual(@as(?u16, ver), negotiateProtocolVersion(ver, &supported));
            try std.testing.expectEqual(@as(?u16, null), negotiateProtocolVersion(0, &supported));
            try std.testing.expectEqual(Method.proxy_initialize, Method.fromString("proxy/initialize"));
            try std.testing.expectEqual(Method.proxy_successor, Method.fromString("proxy/successor"));
        }
    }.property, .{});
}
