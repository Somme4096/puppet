const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const protocol = @import("protocol.zig");
const remote = @import("remote.zig");

const max_tracked_message_bytes: usize = 256 * 1024;

pub const IngestOutput = struct {
    emotion: core.avatar.Emotion,
    activity: core.avatar.ActivityState,
    speech_delta: []const u8 = "",
    audio_mime: []const u8 = "",
    audio_base64: []const u8 = "",
    turn_received_audio: bool = false,
    turn_finished: bool = false,
    speech_flush: bool = false,
    cancelled: bool = false,
    speech_active: bool = false,
    wake_active: bool = false,
    is_idle: bool = false,
    in_replay: bool = false,
};

pub const AcpEngine = struct {
    emotion: core.avatar.Emotion = .neutral,
    activity: core.avatar.ActivityState = .idle,
    in_replay: bool = false,
    active_tools: u32 = 0,
    pending_permissions: u32 = 0,
    compacting: bool = false,
    speech_active: bool = false,
    turn_received_audio: bool = false,
    turn_received_chunk: bool = false,
    last_companion_seq: ?u64 = null,
    auto_approve_readonly: bool = false,
    negotiated_protocol: u16 = protocol.protocol_v2,
    processed_frames: u64 = 0,
    active_msg_id_buf: [128]u8 = @splat(0),
    active_msg_id_len: usize = 0,
    emitted_msg_buf: std.ArrayList(u8) = .empty,
    pending_replies: std.ArrayList([]u8) = .empty,
    speech_buf: std.ArrayList(u8) = .empty,
    audio_mime_buf: std.ArrayList(u8) = .empty,
    audio_data_buf: std.ArrayList(u8) = .empty,

    pub fn deinit(self: *AcpEngine, gpa: std.mem.Allocator) void {
        self.clearReplies(gpa);
        self.pending_replies.deinit(gpa);
        self.emitted_msg_buf.deinit(gpa);
        self.speech_buf.deinit(gpa);
        self.audio_mime_buf.deinit(gpa);
        self.audio_data_buf.deinit(gpa);
    }

    pub fn clearReplies(self: *AcpEngine, gpa: std.mem.Allocator) void {
        for (self.pending_replies.items) |reply| {
            gpa.free(reply);
        }
        self.pending_replies.clearRetainingCapacity();
    }

    pub fn reset(self: *AcpEngine, gpa: std.mem.Allocator) void {
        const keep_auto = self.auto_approve_readonly;
        self.clearReplies(gpa);
        var replies = self.pending_replies;
        replies.clearRetainingCapacity();
        var emitted = self.emitted_msg_buf;
        emitted.clearRetainingCapacity();
        var speech = self.speech_buf;
        speech.clearRetainingCapacity();
        var audio_mime = self.audio_mime_buf;
        audio_mime.clearRetainingCapacity();
        var audio_data = self.audio_data_buf;
        audio_data.clearRetainingCapacity();
        self.* = .{
            .auto_approve_readonly = keep_auto,
            .emitted_msg_buf = emitted,
            .pending_replies = replies,
            .speech_buf = speech,
            .audio_mime_buf = audio_mime,
            .audio_data_buf = audio_data,
        };
    }

    fn clearTrackedMessage(self: *AcpEngine) void {
        self.active_msg_id_len = 0;
        self.emitted_msg_buf.clearRetainingCapacity();
    }

    fn activeMsgId(self: *const AcpEngine) []const u8 {
        return self.active_msg_id_buf[0..@min(self.active_msg_id_len, self.active_msg_id_buf.len)];
    }

    fn setActiveMsgId(self: *AcpEngine, id: []const u8) void {
        const len = @min(id.len, self.active_msg_id_buf.len);
        if (len > 0) @memcpy(self.active_msg_id_buf[0..len], id[0..len]);
        self.active_msg_id_len = len;
    }

    fn appendTrackedMessage(self: *AcpEngine, gpa: std.mem.Allocator, text: []const u8) void {
        if (text.len == 0) return;
        if (self.emitted_msg_buf.items.len + text.len > max_tracked_message_bytes) return;
        self.emitted_msg_buf.appendSlice(gpa, text) catch {};
    }

    fn resolveMessageDelta(self: *AcpEngine, gpa: std.mem.Allocator, content: protocol.AgentMessageContent) []const u8 {
        const txt = content.text orelse return "";
        if (txt.len == 0) return "";
        if (!content.is_upsert) {
            self.appendTrackedMessage(gpa, txt);
            return txt;
        }

        const msg_id = content.message_id orelse "";
        if (self.active_msg_id_len > 0 and msg_id.len > 0 and !std.mem.eql(u8, self.activeMsgId(), msg_id)) {
            self.emitted_msg_buf.clearRetainingCapacity();
            self.setActiveMsgId(msg_id);
        } else if (self.active_msg_id_len == 0 and msg_id.len > 0) {
            self.setActiveMsgId(msg_id);
        }

        const prev = self.emitted_msg_buf.items;
        if (prev.len > 0) {
            if (std.mem.eql(u8, txt, prev)) return "";
            if (txt.len > prev.len and std.mem.startsWith(u8, txt, prev)) {
                const delta = txt[prev.len..];
                self.appendTrackedMessage(gpa, delta);
                return delta;
            }
            if (prev.len > txt.len and std.mem.startsWith(u8, prev, txt)) {
                return "";
            }
        }

        self.emitted_msg_buf.clearRetainingCapacity();
        self.appendTrackedMessage(gpa, txt);
        return txt;
    }

    pub fn takeNextReply(self: *AcpEngine) ?[]u8 {
        if (self.pending_replies.items.len == 0) return null;
        return self.pending_replies.orderedRemove(0);
    }

    pub fn beginReplay(self: *AcpEngine) void {
        self.in_replay = true;
        self.speech_active = false;
    }

    pub fn snapshot(self: *const AcpEngine) IngestOutput {
        return .{
            .emotion = self.emotion,
            .activity = self.activity,
            .turn_received_audio = self.turn_received_audio,
            .speech_active = self.speech_active,
            .wake_active = self.activity != .idle,
            .is_idle = self.activity == .idle,
            .in_replay = self.in_replay,
        };
    }

    pub fn ingestLine(self: *AcpEngine, gpa: std.mem.Allocator, raw_line: []const u8) !IngestOutput {
        const line = std.mem.trim(u8, raw_line, " \t\r\n");
        if (line.len == 0) return self.snapshot();

        var parsed_rpc: ?protocol.ParsedFrame = null;
        var parsed_comp: ?protocol.ParsedCompanionEvent = null;
        defer if (parsed_rpc) |*p| p.deinit();
        defer if (parsed_comp) |*p| p.deinit();

        if (protocol.parseFrame(gpa, line)) |pf| {
            parsed_rpc = pf;
        } else |rpc_err| {
            if (protocol.parseCompanionEvent(gpa, line)) |ce| {
                parsed_comp = ce;
            } else |_| {
                return rpc_err;
            }
        }
        self.processed_frames +|= 1;

        var out = if (parsed_rpc) |pf| switch (pf.frame) {
            .notification => |note| blk: {
                const method = protocol.Method.fromString(note.method);
                if (method == .session_update) {
                    if (note.params) |p| {
                        const su = try protocol.UpdateSessionNotification.parse(p);
                        break :blk self.onSessionUpdateWithAllocator(gpa, su.update);
                    }
                }
                break :blk self.onClientMethod(method);
            },
            .request => |req| blk: {
                const method = protocol.Method.fromString(req.method);
                if (method == .session_request_permission or method == .elicitation_create) {
                    break :blk try self.onAgentRequest(gpa, req.id, method, req.params);
                }
                if (method == .initialize or method == .proxy_initialize) {
                    if (req.params) |p| {
                        if (protocol.InitializeRequest.parse(p)) |ir| {
                            self.negotiated_protocol = ir.protocol_version;
                        } else |_| {}
                    }
                }
                break :blk self.onClientMethod(method);
            },
            .response => |resp| blk: {
                if (protocol.InitializeResponse.parse(resp.result)) |ir| {
                    self.negotiated_protocol = ir.protocol_version;
                    break :blk self.snapshot();
                } else |_| {}
                if (protocol.PromptResponse.parse(resp.result)) |pr| {
                    if (pr.stop_reason != null) {
                        break :blk self.onPromptResponse(pr);
                    }
                } else |_| {}
                break :blk self.snapshot();
            },
            .error_response => self.snapshot(),
        } else self.onCompanionEvent(parsed_comp.?.event);
        if (out.speech_delta.len > 0) {
            self.speech_buf.clearRetainingCapacity();
            try self.speech_buf.appendSlice(gpa, out.speech_delta);
            out.speech_delta = self.speech_buf.items;
        }
        if (out.audio_base64.len > 0) {
            self.audio_mime_buf.clearRetainingCapacity();
            try self.audio_mime_buf.appendSlice(gpa, out.audio_mime);
            out.audio_mime = self.audio_mime_buf.items;

            self.audio_data_buf.clearRetainingCapacity();
            try self.audio_data_buf.appendSlice(gpa, out.audio_base64);
            out.audio_base64 = self.audio_data_buf.items;
        }
        return out;
    }

    pub fn onCompanionEvent(self: *AcpEngine, ev: protocol.CompanionEvent) IngestOutput {
        if (ev.seq) |seq| {
            if (self.last_companion_seq) |prev| {
                if (seq <= prev) return self.snapshot();
            }
            self.last_companion_seq = seq;
        }

        switch (ev.kind) {
            .input => {
                self.turn_received_chunk = false;
                return self.onSessionUpdate(.user_message);
            },
            .start => {
                self.turn_received_chunk = false;
                return self.onSessionUpdate(.{ .state_update = .{ .state = .running } });
            },
            .tool => {
                return self.onSessionUpdate(.{ .tool_call = .{
                    .is_new = false,
                    .status = ev.tool_status orelse .in_progress,
                } });
            },
            .chunk => {
                const txt = ev.text orelse "";
                if (txt.len > 0) self.turn_received_chunk = true;
                return self.onSessionUpdate(.{ .agent_message = .{
                    .text = if (txt.len > 0) txt else null,
                } });
            },
            .done => {
                const had_chunks = self.turn_received_chunk;
                self.turn_received_chunk = false;
                var out = self.onSessionUpdate(.{ .state_update = .{
                    .state = .idle,
                    .stop_reason = ev.stop_reason orelse .end_turn,
                } });
                if (!had_chunks) {
                    if (ev.text) |txt| {
                        if (txt.len > 0) {
                            out.speech_delta = txt;
                            out.wake_active = true;
                        }
                    }
                }
                return out;
            },
            .err => {
                self.turn_received_chunk = false;
                var out = self.onSessionUpdate(.{ .notice = .error_severity });
                out.turn_finished = true;
                return out;
            },
            .other => {
                return self.onSessionUpdate(.{ .other = "companion_event" });
            },
        }
    }

    pub fn onSessionUpdate(self: *AcpEngine, update: protocol.SessionUpdate) IngestOutput {
        return self.onSessionUpdateInner(null, update);
    }

    pub fn onSessionUpdateWithAllocator(
        self: *AcpEngine,
        gpa: std.mem.Allocator,
        update: protocol.SessionUpdate,
    ) IngestOutput {
        return self.onSessionUpdateInner(gpa, update);
    }

    fn onSessionUpdateInner(
        self: *AcpEngine,
        maybe_gpa: ?std.mem.Allocator,
        update: protocol.SessionUpdate,
    ) IngestOutput {
        const was_speaking = self.speech_active;
        const prev_turn_audio = self.turn_received_audio;
        var speech_delta: []const u8 = "";
        var audio_mime: []const u8 = "";
        var audio_base64: []const u8 = "";
        var turn_finished = false;
        var speech_flush = false;
        var wake_active = false;

        switch (update) {
            .agent_message => |content| {
                self.activity = .talking;
                if (self.emotion == .think) self.emotion = .neutral;
                if (!self.in_replay) {
                    if (content.audio) |audio_blk| {
                        audio_mime = audio_blk.mime_type;
                        audio_base64 = audio_blk.data;
                        self.turn_received_audio = true;
                        self.speech_active = true;
                    }
                    speech_delta = if (maybe_gpa) |gpa|
                        self.resolveMessageDelta(gpa, content)
                    else
                        (content.text orelse "");
                    if (speech_delta.len > 0) self.speech_active = true;
                    wake_active = true;
                }
            },
            .agent_thought => {
                self.activity = .thinking;
                self.emotion = .think;
                self.speech_active = false;
                self.clearTrackedMessage();
                speech_flush = was_speaking;
                wake_active = !self.in_replay;
            },
            .user_message => {
                self.activity = .thinking;
                self.emotion = .curious;
                self.speech_active = false;
                self.turn_received_audio = false;
                self.clearTrackedMessage();
                speech_flush = was_speaking;
                wake_active = !self.in_replay;
            },
            .tool_call => |tc| {
                if (tc.is_new) self.active_tools +|= 1;
                self.applyToolUpdate(tc);
                self.clearTrackedMessage();
                speech_flush = was_speaking;
                wake_active = !self.in_replay;
            },
            .working_chunk => {
                self.activity = .working;
                self.speech_active = false;
                speech_flush = was_speaking;
                wake_active = !self.in_replay;
            },
            .terminal_update => |term| {
                if (term.exited) {
                    if (term.exit_code) |code| {
                        if (code != 0) {
                            self.emotion = .awkward;
                            self.activity = .alert;
                        }
                    }
                } else {
                    self.activity = .working;
                }
                wake_active = !self.in_replay;
            },
            .state_update => |st| {
                if (st.state == .idle and !self.in_replay) {
                    turn_finished = true;
                }
                if ((st.state == .idle or st.state == .requires_action) and !self.in_replay) {
                    speech_flush = was_speaking;
                    self.clearTrackedMessage();
                }
                self.applyStateUpdate(st, &wake_active);
            },
            .planning => {
                self.activity = .thinking;
                self.emotion = .think;
                self.clearTrackedMessage();
                speech_flush = was_speaking;
                wake_active = !self.in_replay;
            },
            .metadata_noop => {},
            .notice => |severity| {
                switch (severity) {
                    .error_severity => {
                        self.activity = .alert;
                        self.emotion = .surprised;
                    },
                    .warning => {
                        self.activity = .notice;
                        self.emotion = .awkward;
                    },
                    .info, .other => {
                        self.activity = .notice;
                        self.emotion = .curious;
                    },
                }
                wake_active = true;
            },
            .compaction_update => |maybe_status| {
                if (maybe_status) |st| {
                    switch (st) {
                        .in_progress => {
                            self.compacting = true;
                            self.activity = .working;
                            self.emotion = .think;
                        },
                        .completed => {
                            self.compacting = false;
                            self.emotion = .happy;
                        },
                        .failed => {
                            self.compacting = false;
                            self.activity = .alert;
                            self.emotion = .awkward;
                        },
                        .cancelled, .other => {
                            self.compacting = false;
                        },
                    }
                }
                wake_active = !self.in_replay;
            },
            .replay_complete => {
                self.in_replay = false;
                wake_active = true;
            },
            .subagent_update => |maybe_state| {
                self.activity = .working;
                self.emotion = .curious;
                if (maybe_state) |st| {
                    self.applyStateUpdate(st, &wake_active);
                } else {
                    wake_active = !self.in_replay;
                }
            },
            .other => {
                wake_active = !self.in_replay;
            },
        }

        return .{
            .emotion = self.emotion,
            .activity = self.activity,
            .speech_delta = speech_delta,
            .audio_mime = audio_mime,
            .audio_base64 = audio_base64,
            .turn_received_audio = if (turn_finished) prev_turn_audio else self.turn_received_audio,
            .turn_finished = turn_finished,
            .speech_flush = speech_flush,
            .speech_active = self.speech_active,
            .wake_active = wake_active,
            .is_idle = self.activity == .idle,
            .in_replay = self.in_replay,
        };
    }

    pub fn onAgentRequest(
        self: *AcpEngine,
        gpa: std.mem.Allocator,
        id: protocol.RequestId,
        method: protocol.Method,
        params: ?std.json.Value,
    ) !IngestOutput {
        const was_speaking = self.speech_active;
        var wake_active = false;
        switch (method) {
            .session_request_permission => {
                self.speech_active = false;
                self.clearTrackedMessage();
                var auto_approved = false;
                if (self.auto_approve_readonly) {
                    if (params) |p| {
                        if (protocol.RequestPermissionInfo.parse(p)) |info| {
                            if (info.isReadOnlyApprovable()) {
                                const reply = try protocol.buildPermissionAllowNdjsonAlloc(
                                    gpa,
                                    id,
                                    info.allow_option_id.?,
                                );
                                errdefer gpa.free(reply);
                                try self.pending_replies.append(gpa, reply);
                                self.activity = .working;
                                self.emotion = .curious;
                                auto_approved = true;
                            }
                        } else |_| {}
                    }
                }
                if (!auto_approved) {
                    self.pending_permissions +|= 1;
                    self.activity = .alert;
                    self.emotion = .question;
                }
                wake_active = true;
            },
            .elicitation_create => {
                self.activity = .alert;
                self.emotion = .curious;
                self.speech_active = false;
                self.clearTrackedMessage();
                wake_active = true;
            },
            else => {},
        }
        var out = self.snapshot();
        out.wake_active = wake_active or out.wake_active;
        out.speech_flush = was_speaking and !self.speech_active;
        return out;
    }

    pub fn onClientMethod(self: *AcpEngine, method: protocol.Method) IngestOutput {
        const was_speaking = self.speech_active;
        var wake_active = false;
        var cancelled = false;
        var speech_flush = false;
        switch (method) {
            .session_prompt => {
                self.activity = .thinking;
                self.emotion = .curious;
                self.speech_active = false;
                self.turn_received_audio = false;
                self.clearTrackedMessage();
                speech_flush = was_speaking;
                wake_active = true;
            },
            .session_cancel => {
                self.activity = .idle;
                self.emotion = .neutral;
                self.speech_active = false;
                self.turn_received_audio = false;
                self.clearTrackedMessage();
                self.active_tools = 0;
                self.pending_permissions = 0;
                cancelled = true;
            },
            .session_resume => {
                self.clearTrackedMessage();
                self.beginReplay();
                wake_active = true;
            },
            .initialize, .proxy_initialize => {
                wake_active = true;
            },
            else => {},
        }
        var out = self.snapshot();
        out.wake_active = wake_active or out.wake_active;
        out.cancelled = cancelled;
        out.speech_flush = speech_flush;
        return out;
    }

    pub fn onPromptResponse(self: *AcpEngine, resp: protocol.PromptResponse) IngestOutput {
        const had_turn_audio = self.turn_received_audio;
        var turn_finished = false;
        if (resp.stop_reason) |sr| {
            self.activity = .idle;
            self.speech_active = false;
            self.turn_received_audio = false;
            self.clearTrackedMessage();
            self.emotion = emotionForStopReason(sr);
            turn_finished = true;
        }
        var out = self.snapshot();
        if (turn_finished) out.turn_received_audio = had_turn_audio;
        out.turn_finished = turn_finished;
        return out;
    }

    pub fn onPermissionResolved(self: *AcpEngine, approved: bool) IngestOutput {
        if (self.pending_permissions > 0) self.pending_permissions -= 1;
        if (self.pending_permissions == 0) {
            self.activity = if (approved or self.active_tools > 0) .working else .thinking;
            self.emotion = if (approved) .happy else .awkward;
        }
        return self.snapshot();
    }

    fn applyToolUpdate(self: *AcpEngine, tc: protocol.ToolCallPayload) void {
        self.speech_active = false;
        const status = tc.status orelse .in_progress;
        switch (status) {
            .pending, .in_progress, .paused, .other => {
                self.activity = .working;
                self.emotion = if (tc.kind == .think) .think else .curious;
            },
            .completed, .cancelled => {
                if (self.active_tools > 0) self.active_tools -= 1;
                self.activity = if (self.active_tools > 0) .working else .thinking;
                self.emotion = if (status == .completed) .happy else .neutral;
            },
            .failed => {
                if (self.active_tools > 0) self.active_tools -= 1;
                self.activity = .alert;
                self.emotion = .awkward;
            },
        }
    }

    fn applyStateUpdate(self: *AcpEngine, st: protocol.StateUpdatePayload, wake_active: *bool) void {
        switch (st.state) {
            .running => {
                self.activity = .working;
                if (self.emotion == .neutral) self.emotion = .curious;
                wake_active.* = !self.in_replay;
            },
            .requires_action => {
                self.activity = .alert;
                self.emotion = .question;
                self.speech_active = false;
                wake_active.* = true;
            },
            .idle => {
                self.activity = .idle;
                self.speech_active = false;
                self.turn_received_audio = false;
                self.active_tools = 0;
                self.pending_permissions = 0;
                self.emotion = if (st.stop_reason) |sr| emotionForStopReason(sr) else .neutral;
                wake_active.* = false;
            },
            .unknown, .other => {
                self.activity = .thinking;
                self.emotion = .question;
                wake_active.* = !self.in_replay;
            },
        }
    }
};

fn emotionForStopReason(sr: protocol.StopReason) core.avatar.Emotion {
    return switch (sr) {
        .end_turn => .happy,
        .refusal => .awkward,
        .error_reason => .sad,
        .max_tokens, .max_turn_requests => .surprised,
        .cancelled, .other => .neutral,
    };
}

pub const AcpInbox = struct {
    mutex: std.Io.Mutex = .init,
    lines: std.ArrayList([]u8) = .empty,
    max_queued: usize = 256,

    pub fn deinit(self: *AcpInbox, gpa: std.mem.Allocator) void {
        for (self.lines.items) |line| {
            gpa.free(line);
        }
        self.lines.deinit(gpa);
    }

    pub fn clear(self: *AcpInbox, gpa: std.mem.Allocator, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (self.lines.items) |line| {
            gpa.free(line);
        }
        self.lines.clearRetainingCapacity();
    }

    pub fn push(
        self: *AcpInbox,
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

    pub fn pushChunk(
        self: *AcpInbox,
        gpa: std.mem.Allocator,
        io: std.Io,
        payload: []const u8,
    ) !usize {
        var unpacked: std.ArrayList([]u8) = .empty;
        defer {
            for (unpacked.items) |f| gpa.free(f);
            unpacked.deinit(gpa);
        }
        const count = try protocol.unpackPayloadFramesAlloc(gpa, payload, &unpacked);
        for (unpacked.items) |frame_str| {
            try self.push(gpa, io, frame_str);
        }
        return count;
    }

    pub fn drain(
        self: *AcpInbox,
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

const ReaderWorkerCtx = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    stdout: std.Io.File,
    inbox: *AcpInbox,
    alive: std.atomic.Value(bool) = .init(true),
};

fn readerWorkerMain(ctx: *ReaderWorkerCtx) void {
    defer ctx.alive.store(false, .release);
    var io_buf: [16384]u8 = undefined;
    var fr = ctx.stdout.readerStreaming(ctx.io, &io_buf);
    const reader = &fr.interface;
    var line_buf: protocol.LineBuffer = .{ .max_line_bytes = 8 * 1024 * 1024 };
    defer line_buf.deinit(ctx.gpa);

    while (true) {
        const bytes = reader.peekGreedy(1) catch break;
        line_buf.pushBytes(ctx.gpa, bytes) catch {
            reader.toss(bytes.len);
            line_buf.clear();
            continue;
        };
        reader.toss(bytes.len);
        while (line_buf.nextLineAlloc(ctx.gpa) catch null) |line| {
            defer ctx.gpa.free(line);
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (trimmed.len > 0) {
                ctx.inbox.push(ctx.gpa, ctx.io, trimmed) catch return;
            }
        }
    }
    if (line_buf.flushRemainingAlloc(ctx.gpa) catch null) |tail| {
        defer ctx.gpa.free(tail);
        const trimmed = std.mem.trim(u8, tail, " \t\r");
        if (trimmed.len > 0) {
            ctx.inbox.push(ctx.gpa, ctx.io, trimmed) catch {};
        }
    }
}

fn pushInboxFromRemote(ctx: *anyopaque, gpa: std.mem.Allocator, io: std.Io, payload: []const u8) void {
    const inbox: *AcpInbox = @ptrCast(@alignCast(ctx));
    _ = inbox.pushChunk(gpa, io, payload) catch {};
}

pub const SyncOutcome = enum {
    unchanged,
    restarted,
    stopped,
};

pub const AcpRunner = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    inbox: *AcpInbox,
    child: ?std.process.Child = null,
    remote_client: ?*remote.RemoteClient = null,
    reader_ctx: ?*ReaderWorkerCtx = null,
    reader_thread: ?std.Thread = null,
    active_transport: core.settings.AcpTransport = .stdio,
    active_cmd_buf: [core.settings.path_capacity]u8 = @splat(0),
    active_cmd_len: usize = 0,
    active_cwd_buf: [core.settings.path_capacity]u8 = @splat(0),
    active_cwd_len: usize = 0,
    active_url_buf: [core.settings.path_capacity]u8 = @splat(0),
    active_url_len: usize = 0,
    active_auth_buf: [core.settings.path_capacity]u8 = @splat(0),
    active_auth_len: usize = 0,
    active_protocol: core.settings.AcpProtocolPreference = .auto,
    next_id: i64 = 1,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, inbox: *AcpInbox) AcpRunner {
        return .{
            .gpa = gpa,
            .io = io,
            .inbox = inbox,
        };
    }

    pub fn deinit(self: *AcpRunner) void {
        self.stop();
    }

    fn hasActiveTransport(self: *const AcpRunner) bool {
        return self.child != null or self.remote_client != null;
    }

    pub fn isRunning(self: *const AcpRunner) bool {
        if (self.remote_client) |rc| return rc.isConnected();
        if (self.child != null) {
            if (self.reader_ctx) |ctx| return ctx.alive.load(.acquire);
            return true;
        }
        return false;
    }

    pub fn activeCommand(self: *const AcpRunner) []const u8 {
        return self.active_cmd_buf[0..@min(self.active_cmd_len, self.active_cmd_buf.len)];
    }

    fn activeCwd(self: *const AcpRunner) []const u8 {
        return self.active_cwd_buf[0..@min(self.active_cwd_len, self.active_cwd_buf.len)];
    }

    pub fn activeUrl(self: *const AcpRunner) []const u8 {
        return self.active_url_buf[0..@min(self.active_url_len, self.active_url_buf.len)];
    }

    fn activeAuth(self: *const AcpRunner) []const u8 {
        return self.active_auth_buf[0..@min(self.active_auth_len, self.active_auth_buf.len)];
    }

    pub fn stop(self: *AcpRunner) void {
        if (self.remote_client) |rc| {
            rc.deinit();
            self.remote_client = null;
        }
        if (self.child) |*c| {
            if (c.stdin) |stdin_file| {
                stdin_file.close(self.io);
                c.stdin = null;
            }
            c.kill(self.io);
            self.child = null;
        }
        if (self.reader_thread) |t| {
            t.join();
            self.reader_thread = null;
        }
        if (self.reader_ctx) |ctx_ptr| {
            self.gpa.destroy(ctx_ptr);
            self.reader_ctx = null;
        }
        self.active_cmd_len = 0;
        self.active_cwd_len = 0;
        self.active_url_len = 0;
        self.active_auth_len = 0;
    }

    pub fn sendNdjsonBytes(self: *AcpRunner, bytes: []const u8) !void {
        if (self.remote_client) |rc| {
            return rc.sendBytes(bytes);
        }
        const c = if (self.child) |*ptr| ptr else return error.NotRunning;
        const stdin_file = c.stdin orelse return error.StdinClosed;
        var buf: [4096]u8 = undefined;
        var fw = stdin_file.writerStreaming(self.io, &buf);
        try fw.interface.writeAll(bytes);
        try fw.interface.flush();
    }

    pub fn flushEngineReplies(self: *AcpRunner, engine: *AcpEngine) void {
        while (engine.takeNextReply()) |reply| {
            defer self.gpa.free(reply);
            self.sendNdjsonBytes(reply) catch {};
        }
    }

    pub fn syncSettings(
        self: *AcpRunner,
        cfg: *const core.settings.AcpSettings,
        client_name: []const u8,
        client_version: []const u8,
    ) SyncOutcome {
        if (!cfg.enabled) {
            if (self.hasActiveTransport()) {
                self.stop();
                return .stopped;
            }
            return .unchanged;
        }

        const init_ver: u16 = switch (cfg.protocol) {
            .v1 => protocol.protocol_v1,
            .auto, .v2 => protocol.protocol_v2,
        };

        switch (cfg.transport) {
            .http, .websocket => {
                const desired_url = std.mem.trim(u8, cfg.url(), " \t\r\n");
                const desired_auth = std.mem.trim(u8, cfg.authToken(), " \t\r\n");
                if (desired_url.len == 0) {
                    if (self.hasActiveTransport()) {
                        self.stop();
                        return .stopped;
                    }
                    return .unchanged;
                }
                if (self.remote_client != null and
                    self.active_transport == cfg.transport and
                    std.mem.eql(u8, self.activeUrl(), desired_url) and
                    std.mem.eql(u8, self.activeAuth(), desired_auth) and
                    self.active_protocol == cfg.protocol)
                {
                    return .unchanged;
                }
                const had_prev = self.hasActiveTransport();
                self.stop();

                const req_id = self.next_id;
                self.next_id += 1;
                const kind: remote.TransportKind = if (cfg.transport == .http) .http else .websocket;
                const rc = remote.RemoteClient.start(
                    self.gpa,
                    self.io,
                    .{ .ctx = self.inbox, .push_fn = pushInboxFromRemote },
                    .{
                        .kind = kind,
                        .url = desired_url,
                        .auth_token = desired_auth,
                        .protocol_version = init_ver,
                        .client_name = client_name,
                        .client_version = client_version,
                        .request_id = req_id,
                    },
                ) catch return if (had_prev) .stopped else .unchanged;

                self.remote_client = rc;
                self.active_transport = cfg.transport;
                const url_len = @min(desired_url.len, self.active_url_buf.len);
                if (url_len > 0) @memcpy(self.active_url_buf[0..url_len], desired_url[0..url_len]);
                self.active_url_len = url_len;
                const auth_len = @min(desired_auth.len, self.active_auth_buf.len);
                if (auth_len > 0) @memcpy(self.active_auth_buf[0..auth_len], desired_auth[0..auth_len]);
                self.active_auth_len = auth_len;
                self.active_protocol = cfg.protocol;
                return .restarted;
            },
            .stdio => {},
        }

        const desired_cmd = std.mem.trim(u8, cfg.command(), " \t\r\n");
        const desired_cwd = std.mem.trim(u8, cfg.cwd(), " \t\r\n");

        if (desired_cmd.len == 0) {
            if (self.hasActiveTransport()) {
                self.stop();
                return .stopped;
            }
            return .unchanged;
        }

        if (self.child != null and
            self.active_transport == .stdio and
            std.mem.eql(u8, self.activeCommand(), desired_cmd) and
            std.mem.eql(u8, self.activeCwd(), desired_cwd) and
            self.active_protocol == cfg.protocol)
        {
            return .unchanged;
        }

        const had_prev = self.hasActiveTransport();
        self.stop();

        const argv: []const []const u8 = if (builtin.os.tag == .windows)
            &.{ "cmd.exe", "/d", "/s", "/c", desired_cmd }
        else
            &.{ "/bin/sh", "-c", desired_cmd };
        const spawned = std.process.spawn(self.io, .{
            .argv = argv,
            .cwd = if (desired_cwd.len > 0) .{ .path = desired_cwd } else .inherit,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .inherit,
        }) catch return if (had_prev) .stopped else .unchanged;

        self.child = spawned;
        self.active_transport = .stdio;
        const cmd_len = @min(desired_cmd.len, self.active_cmd_buf.len);
        if (cmd_len > 0) @memcpy(self.active_cmd_buf[0..cmd_len], desired_cmd[0..cmd_len]);
        self.active_cmd_len = cmd_len;

        const cwd_len = @min(desired_cwd.len, self.active_cwd_buf.len);
        if (cwd_len > 0) @memcpy(self.active_cwd_buf[0..cwd_len], desired_cwd[0..cwd_len]);
        self.active_cwd_len = cwd_len;
        self.active_protocol = cfg.protocol;

        if (self.child.?.stdout) |child_out| {
            if (self.gpa.create(ReaderWorkerCtx)) |ctx_ptr| {
                ctx_ptr.* = .{
                    .gpa = self.gpa,
                    .io = self.io,
                    .stdout = child_out,
                    .inbox = self.inbox,
                };
                if (std.Thread.spawn(.{}, readerWorkerMain, .{ctx_ptr})) |th| {
                    self.reader_ctx = ctx_ptr;
                    self.reader_thread = th;
                } else |_| {
                    self.gpa.destroy(ctx_ptr);
                }
            } else |_| {}
        }

        const req_id = self.next_id;
        self.next_id += 1;
        if (protocol.buildInitializeNdjsonAlloc(self.gpa, req_id, init_ver, client_name, client_version)) |init_bytes| {
            defer self.gpa.free(init_bytes);
            self.sendNdjsonBytes(init_bytes) catch {};
        } else |_| {}
        return .restarted;
    }
};

pub const Engine = AcpEngine;
pub const Inbox = AcpInbox;
pub const Runner = AcpRunner;

test "AcpEngine maps ACP v1/v2 lines, speech deltas, stop reasons, and read-only permission auto-approval" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var engine: AcpEngine = .{
                .auto_approve_readonly = smith.value(bool),
            };
            defer engine.deinit(gpa);

            const prompt_line =
                \\{"jsonrpc":"2.0","id":1,"method":"session/prompt","params":{"sessionId":"s1"}}
            ;
            const out_prompt = try engine.ingestLine(gpa, prompt_line);
            try std.testing.expectEqual(core.avatar.ActivityState.thinking, out_prompt.activity);
            try std.testing.expect(out_prompt.wake_active);

            const chunk_line = if (smith.value(bool))
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"hello\"}}}}"
            else
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_message\",\"messageId\":\"m1\",\"content\":[{\"type\":\"text\",\"text\":\"world\"}]}}}";
            const out_talk = try engine.ingestLine(gpa, chunk_line);
            try std.testing.expectEqual(core.avatar.ActivityState.talking, out_talk.activity);
            try std.testing.expect(out_talk.speech_delta.len > 0);

            const perm_line =
                \\{"jsonrpc":"2.0","id":9,"method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"t1","kind":"read"},"options":[{"optionId":"allow_1","kind":"allow_once"}]}}
            ;
            const out_perm = try engine.ingestLine(gpa, perm_line);
            if (engine.auto_approve_readonly) {
                try std.testing.expectEqual(core.avatar.ActivityState.working, out_perm.activity);
                const reply = engine.takeNextReply() orelse return error.TestUnexpectedResult;
                defer gpa.free(reply);
                try std.testing.expect(std.mem.indexOf(u8, reply, "\"allow_1\"") != null);
            } else {
                try std.testing.expectEqual(core.avatar.ActivityState.alert, out_perm.activity);
                try std.testing.expectEqual(core.avatar.Emotion.question, out_perm.emotion);
                try std.testing.expect(engine.takeNextReply() == null);
            }

            const stop_line =
                \\{"jsonrpc":"2.0","id":1,"result":{"stopReason":"end_turn"}}
            ;
            const out_stop = try engine.ingestLine(gpa, stop_line);
            try std.testing.expectEqual(core.avatar.ActivityState.idle, out_stop.activity);
            try std.testing.expectEqual(core.avatar.Emotion.happy, out_stop.emotion);
            try std.testing.expect(out_stop.turn_finished);
            try std.testing.expectEqual(@as(u64, 4), engine.processed_frames);

            const audio_line =
                \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"audio","mimeType":"audio/wav","data":"UklGRg=="}}}}
            ;
            const out_audio = try engine.ingestLine(gpa, audio_line);
            try std.testing.expectEqual(core.avatar.ActivityState.talking, out_audio.activity);
            try std.testing.expect(out_audio.turn_received_audio);
            try std.testing.expectEqualStrings("audio/wav", out_audio.audio_mime);
            try std.testing.expectEqualStrings("UklGRg==", out_audio.audio_base64);

            const finish_after_audio = try engine.ingestLine(gpa, stop_line);
            try std.testing.expect(finish_after_audio.turn_finished);
            try std.testing.expect(finish_after_audio.turn_received_audio);
        }
    }.property, .{});
}

test "AcpEngine deduplicates ACP v2 agent_message upserts after chunks, computes progressive upsert deltas, and marks speech_flush" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var engine: AcpEngine = .{};
            defer engine.deinit(gpa);

            if (smith.value(bool)) {
                const c1 = try engine.ingestLine(gpa,
                    \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello "}}}}
                );
                try std.testing.expectEqualStrings("Hello ", c1.speech_delta);
                const c2 = try engine.ingestLine(gpa,
                    \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"world!"}}}}
                );
                try std.testing.expectEqualStrings("world!", c2.speech_delta);
                const final_upsert = try engine.ingestLine(gpa,
                    \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message","messageId":"m1","content":[{"type":"text","text":"Hello world!"}]}}}
                );
                try std.testing.expectEqualStrings("", final_upsert.speech_delta);
            } else {
                const up1 = try engine.ingestLine(gpa,
                    \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message","messageId":"m1","content":[{"type":"text","text":"Checking"}]}}}
                );
                try std.testing.expectEqualStrings("Checking", up1.speech_delta);
                const up2 = try engine.ingestLine(gpa,
                    \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message","messageId":"m1","content":[{"type":"text","text":"Checking files"}]}}}
                );
                try std.testing.expectEqualStrings(" files", up2.speech_delta);
            }

            const tool_out = try engine.ingestLine(gpa,
                \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"tool_call","toolCallId":"t1","kind":"read","status":"in_progress"}}}
            );
            try std.testing.expect(tool_out.speech_flush);
            try std.testing.expect(!tool_out.speech_active);
        }
    }.property, .{});
}

test "AcpInbox enforces bounded FIFO queue across single lines and multiline chunks" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;
            const cap: u8 = smith.valueRangeAtMost(u8, 2, 8);
            var inbox: AcpInbox = .{ .max_queued = cap };
            defer inbox.deinit(gpa);

            const pushed = try inbox.pushChunk(gpa, io, "  \nfirst\r\nsecond\n\n");
            try std.testing.expectEqual(@as(usize, 2), pushed);

            const extra: u8 = smith.valueRangeAtMost(u8, 1, 12);
            var buf: [32]u8 = undefined;
            for (0..extra) |idx| {
                const msg = try std.fmt.bufPrint(&buf, "item-{d}", .{idx});
                try inbox.push(gpa, io, msg);
            }

            var drained: std.ArrayList([]u8) = .empty;
            defer {
                for (drained.items) |l| gpa.free(l);
                drained.deinit(gpa);
            }
            try inbox.drain(gpa, io, &drained);
            try std.testing.expectEqual(@as(usize, @min(@as(usize, cap), 2 + @as(usize, extra))), drained.items.len);
        }
    }.property, .{});
}

test "AcpEngine ingests companion SSE events, deduplicates seq, and handles non-streamed done text" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var engine: AcpEngine = .{};
            defer engine.deinit(gpa);

            const base_seq: u64 = smith.valueRangeAtMost(u32, 1, 10000);
            const input_ev = try std.fmt.allocPrint(
                gpa,
                "{{\"seq\":{d},\"event\":\"input\",\"source\":\"discord\",\"text\":\"hi\"}}",
                .{base_seq},
            );
            defer gpa.free(input_ev);
            const out_in = try engine.ingestLine(gpa, input_ev);
            try std.testing.expectEqual(core.avatar.ActivityState.thinking, out_in.activity);
            try std.testing.expectEqual(core.avatar.Emotion.curious, out_in.emotion);

            const chunk_ev = try std.fmt.allocPrint(
                gpa,
                "{{\"seq\":{d},\"event\":\"chunk\",\"text\":\"ご主人さま、こんにちは！\"}}",
                .{base_seq + 1},
            );
            defer gpa.free(chunk_ev);
            const out_chunk = try engine.ingestLine(gpa, chunk_ev);
            try std.testing.expectEqual(core.avatar.ActivityState.talking, out_chunk.activity);
            try std.testing.expectEqualStrings("ご主人さま、こんにちは！", out_chunk.speech_delta);

            // Replayed seq must not re-emit speech.
            const out_dup = try engine.ingestLine(gpa, chunk_ev);
            try std.testing.expectEqualStrings("", out_dup.speech_delta);

            const done_ev = try std.fmt.allocPrint(
                gpa,
                "{{\"seq\":{d},\"event\":\"done\",\"stop_reason\":\"end_turn\",\"text\":\"ご主人さま、こんにちは！\"}}",
                .{base_seq + 2},
            );
            defer gpa.free(done_ev);
            const out_done = try engine.ingestLine(gpa, done_ev);
            try std.testing.expect(out_done.turn_finished);
            try std.testing.expectEqual(core.avatar.ActivityState.idle, out_done.activity);
            try std.testing.expectEqual(core.avatar.Emotion.happy, out_done.emotion);
            try std.testing.expectEqualStrings("", out_done.speech_delta);

            // Non-streamed turn with only done.text should still emit speech_delta.
            const solo_done = try std.fmt.allocPrint(
                gpa,
                "{{\"seq\":{d},\"event\":\"done\",\"stop_reason\":\"end_turn\",\"text\":\"お帰りなさい！\"}}",
                .{base_seq + 3},
            );
            defer gpa.free(solo_done);
            const out_solo = try engine.ingestLine(gpa, solo_done);
            try std.testing.expect(out_solo.turn_finished);
            try std.testing.expectEqualStrings("お帰りなさい！", out_solo.speech_delta);
        }
    }.property, .{});
}

test "AcpRunner stdio reader streams short JSON-RPC frames immediately without waiting for EOF" {
    try prop.check({}, struct {
        fn property(_: void, _: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var inbox: AcpInbox = .{};
            defer inbox.deinit(gpa);
            var runner = AcpRunner.init(gpa, io, &inbox);
            defer runner.deinit();

            var cfg: core.settings.AcpSettings = .{
                .enabled = true,
                .transport = .stdio,
                .protocol = .auto,
            };
            cfg.setCommand("read line; printf '%s\\n' '{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":1}}'; exec cat");
            try std.testing.expectEqual(SyncOutcome.restarted, runner.syncSettings(&cfg, "puppet", "0.1.0"));
            try std.testing.expectEqual(SyncOutcome.unchanged, runner.syncSettings(&cfg, "puppet", "0.1.0"));

            var drained: std.ArrayList([]u8) = .empty;
            defer {
                for (drained.items) |l| gpa.free(l);
                drained.deinit(gpa);
            }
            var waited: usize = 0;
            while (drained.items.len == 0 and waited < 400) : (waited += 1) {
                try inbox.drain(gpa, io, &drained);
                if (drained.items.len == 0) {
                    std.Io.sleep(io, .fromMilliseconds(5), .awake) catch break;
                }
            }
            try std.testing.expectEqual(@as(usize, 1), drained.items.len);
            try std.testing.expect(std.mem.indexOf(u8, drained.items[0], "\"protocolVersion\":1") != null);
            try std.testing.expect(runner.isRunning());
        }
    }.property, .{ .trials = 1 });
}
