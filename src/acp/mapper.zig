const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const protocol = @import("protocol.zig");

pub const MapperOutput = struct {
    emotion: core.avatar.Emotion,
    activity: core.avatar.ActivityState,
    speech_delta: []const u8 = "",
    speech_active: bool = false,
    bubble_snippet: ?[]const u8 = null,
    bubble_thinking: bool = false,
    wake_active: bool = false,
    is_idle: bool = false,
    in_replay: bool = false,
};

pub const AcpAvatarMapper = struct {
    emotion: core.avatar.Emotion = .neutral,
    activity: core.avatar.ActivityState = .idle,
    in_replay: bool = false,
    active_tools: u32 = 0,
    pending_permissions: u32 = 0,
    compacting: bool = false,
    speech_active: bool = false,

    pub fn reset(self: *AcpAvatarMapper) void {
        self.* = .{};
    }

    pub fn beginReplay(self: *AcpAvatarMapper) void {
        self.in_replay = true;
        self.speech_active = false;
    }

    pub fn snapshot(self: *const AcpAvatarMapper) MapperOutput {
        return .{
            .emotion = self.emotion,
            .activity = self.activity,
            .speech_active = self.speech_active,
            .bubble_thinking = self.activity == .thinking,
            .wake_active = self.activity != .idle,
            .is_idle = self.activity == .idle,
            .in_replay = self.in_replay,
        };
    }

    pub fn onSessionUpdate(self: *AcpAvatarMapper, update: protocol.SessionUpdate) MapperOutput {
        var speech_delta: []const u8 = "";
        var bubble_snippet: ?[]const u8 = null;
        var wake_active = false;

        switch (update) {
            .agent_message_chunk => |chunk| {
                self.activity = .talking;
                if (self.emotion == .think) self.emotion = .neutral;
                if (!self.in_replay) {
                    if (chunk.content.textSlice()) |t| {
                        speech_delta = t;
                        self.speech_active = t.len > 0;
                    }
                    wake_active = true;
                }
            },
            .agent_message => |msg| {
                self.activity = .talking;
                if (!self.in_replay) {
                    if (msg.first_text) |t| {
                        speech_delta = t;
                        self.speech_active = t.len > 0;
                    }
                    wake_active = true;
                }
            },
            .agent_thought_chunk, .agent_thought => {
                self.activity = .thinking;
                self.emotion = .think;
                self.speech_active = false;
                bubble_snippet = "Thinking...";
                wake_active = !self.in_replay;
            },
            .user_message_chunk, .user_message => {
                self.activity = .thinking;
                self.emotion = .curious;
                self.speech_active = false;
                wake_active = !self.in_replay;
            },
            .tool_call => |tc| {
                self.active_tools +|= 1;
                self.applyToolUpdate(tc, &bubble_snippet);
                wake_active = !self.in_replay;
            },
            .tool_call_update => |tc| {
                self.applyToolUpdate(tc, &bubble_snippet);
                wake_active = !self.in_replay;
            },
            .tool_call_content_chunk, .terminal_output_chunk => {
                self.activity = .working;
                self.speech_active = false;
                wake_active = !self.in_replay;
            },
            .terminal_update => |term| {
                if (term.exited) {
                    if (term.exit_code) |code| {
                        if (code != 0) {
                            self.emotion = .awkward;
                            self.activity = .alert;
                            bubble_snippet = "Command failed";
                        } else {
                            bubble_snippet = "Command exited";
                        }
                    }
                } else {
                    self.activity = .working;
                    bubble_snippet = term.command orelse "Running command";
                }
                wake_active = !self.in_replay;
            },
            .state_update => |st| {
                self.applyStateUpdate(st, &bubble_snippet, &wake_active);
            },
            .plan, .plan_update => {
                self.activity = .thinking;
                self.emotion = .think;
                bubble_snippet = "Planning...";
                wake_active = !self.in_replay;
            },
            .plan_removed, .available_commands_update, .config_option_update, .session_info_update, .usage_update, .current_mode_update => {},
            .notice => |n| {
                bubble_snippet = n.title;
                switch (n.severity) {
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
            .compaction_update => |cu| {
                if (cu.status) |st| {
                    switch (st) {
                        .in_progress => {
                            self.compacting = true;
                            self.activity = .working;
                            self.emotion = .think;
                            bubble_snippet = "Compacting...";
                        },
                        .completed => {
                            self.compacting = false;
                            self.emotion = .happy;
                            bubble_snippet = "Compacted";
                        },
                        .failed => {
                            self.compacting = false;
                            self.activity = .alert;
                            self.emotion = .awkward;
                            bubble_snippet = cu.error_text orelse "Compaction failed";
                        },
                        .cancelled, .other => {
                            self.compacting = false;
                        },
                    }
                }
                wake_active = !self.in_replay;
            },
            .compaction_summary_chunk => {
                self.activity = .working;
                wake_active = !self.in_replay;
            },
            .replay_complete => {
                self.in_replay = false;
                bubble_snippet = "History synced";
                wake_active = true;
            },
            .subagent_update => |sub| {
                self.activity = .working;
                self.emotion = .curious;
                bubble_snippet = sub.title orelse "Subagent active";
                if (sub.state) |st| {
                    self.applyStateUpdate(st, &bubble_snippet, &wake_active);
                } else {
                    wake_active = !self.in_replay;
                }
            },
            .session_message, .session_message_chunk => {
                self.activity = .working;
                wake_active = !self.in_replay;
            },
            .other => {
                wake_active = !self.in_replay;
            },
        }

        return .{
            .emotion = self.emotion,
            .activity = self.activity,
            .speech_delta = speech_delta,
            .speech_active = self.speech_active,
            .bubble_snippet = bubble_snippet,
            .bubble_thinking = self.activity == .thinking,
            .wake_active = wake_active,
            .is_idle = self.activity == .idle,
            .in_replay = self.in_replay,
        };
    }

    pub fn onAgentRequest(self: *AcpAvatarMapper, method: protocol.Method, params: ?std.json.Value) MapperOutput {
        var snippet: ?[]const u8 = null;
        var wake_active = false;
        switch (method) {
            .session_request_permission => {
                self.pending_permissions +|= 1;
                self.activity = .alert;
                self.emotion = .question;
                self.speech_active = false;
                snippet = "Permission needed";
                if (params) |p| {
                    if (protocol.RequestPermissionRequest.parse(p)) |req| {
                        if (req.title) |t| snippet = t;
                    } else |_| {}
                }
                wake_active = true;
            },
            .elicitation_create => {
                self.activity = .alert;
                self.emotion = .curious;
                self.speech_active = false;
                snippet = "Input requested";
                wake_active = true;
            },
            else => {},
        }
        var out = self.snapshot();
        out.bubble_snippet = snippet;
        out.wake_active = wake_active or out.wake_active;
        return out;
    }

    pub fn onClientRequest(self: *AcpAvatarMapper, method: protocol.Method) MapperOutput {
        var snippet: ?[]const u8 = null;
        var wake_active = false;
        switch (method) {
            .session_prompt => {
                self.activity = .thinking;
                self.emotion = .curious;
                self.speech_active = false;
                snippet = "Thinking...";
                wake_active = true;
            },
            .session_cancel => {
                self.activity = .idle;
                self.emotion = .neutral;
                self.speech_active = false;
                self.active_tools = 0;
                self.pending_permissions = 0;
            },
            .session_resume => {
                self.beginReplay();
                wake_active = true;
            },
            .initialize, .proxy_initialize => {
                wake_active = true;
            },
            else => {},
        }
        var out = self.snapshot();
        out.bubble_snippet = snippet;
        out.wake_active = wake_active or out.wake_active;
        return out;
    }

    pub fn onPromptResponse(self: *AcpAvatarMapper, resp: protocol.PromptResponse) MapperOutput {
        if (resp.stop_reason) |sr| {
            self.activity = .idle;
            self.speech_active = false;
            self.emotion = emotionForStopReason(sr);
        }
        return self.snapshot();
    }

    pub fn onPermissionResolved(self: *AcpAvatarMapper, approved: bool) MapperOutput {
        if (self.pending_permissions > 0) self.pending_permissions -= 1;
        if (self.pending_permissions == 0) {
            self.activity = if (approved) .working else .neutralOrThink(self.active_tools > 0);
            self.emotion = if (approved) .happy else .awkward;
        }
        return self.snapshot();
    }

    fn applyToolUpdate(self: *AcpAvatarMapper, tc: protocol.ToolCallPayload, bubble_snippet: *?[]const u8) void {
        self.speech_active = false;
        const status = tc.status orelse .in_progress;
        switch (status) {
            .pending, .in_progress, .paused, .other => {
                self.activity = .working;
                self.emotion = if (tc.kind == .think) .think else .curious;
                bubble_snippet.* = tc.title orelse tc.name orelse "Running tool";
            },
            .completed, .cancelled => {
                if (self.active_tools > 0) self.active_tools -= 1;
                self.activity = if (self.active_tools > 0) .working else .thinking;
                if (status == .completed) {
                    self.emotion = .happy;
                } else {
                    self.emotion = .neutral;
                }
                bubble_snippet.* = tc.title orelse tc.name;
            },
            .failed => {
                if (self.active_tools > 0) self.active_tools -= 1;
                self.activity = .alert;
                self.emotion = .awkward;
                bubble_snippet.* = tc.title orelse tc.name orelse "Tool failed";
            },
        }
    }

    fn applyStateUpdate(self: *AcpAvatarMapper, st: protocol.StateUpdatePayload, bubble_snippet: *?[]const u8, wake_active: *bool) void {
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
                bubble_snippet.* = "Action required";
                wake_active.* = true;
            },
            .idle => {
                self.activity = .idle;
                self.speech_active = false;
                self.active_tools = 0;
                self.pending_permissions = 0;
                if (st.stop_reason) |sr| {
                    self.emotion = emotionForStopReason(sr);
                } else {
                    self.emotion = .neutral;
                }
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

fn neutralOrThink(has_tools: bool) core.avatar.ActivityState {
    return if (has_tools) .working else .thinking;
}

test "mapper transitions emotion, activity, speech delta, and wakeup across ACP updates" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            var mapper: AcpAvatarMapper = .{};
            const c_out = mapper.onClientRequest(.session_prompt);
            try std.testing.expectEqual(core.avatar.ActivityState.thinking, c_out.activity);
            try std.testing.expect(c_out.wake_active);
            try std.testing.expect(c_out.bubble_thinking);

            const chunk_text = if (smith.value(bool)) "hello" else "world";
            const s_out = mapper.onSessionUpdate(.{ .agent_message_chunk = .{
                .message_id = "m1",
                .content = .{ .text = chunk_text },
            } });
            try std.testing.expectEqual(core.avatar.ActivityState.talking, s_out.activity);
            try std.testing.expectEqualStrings(chunk_text, s_out.speech_delta);
            try std.testing.expect(s_out.speech_active);

            const req_out = mapper.onAgentRequest(.session_request_permission, null);
            try std.testing.expectEqual(core.avatar.ActivityState.alert, req_out.activity);
            try std.testing.expectEqual(core.avatar.Emotion.question, req_out.emotion);
            try std.testing.expect(req_out.bubble_snippet != null);

            const stop_kind = smith.value(protocol.StopReason);
            const idle_out = mapper.onSessionUpdate(.{ .state_update = .{
                .state = .idle,
                .raw_state = "idle",
                .stop_reason = stop_kind,
            } });
            try std.testing.expectEqual(core.avatar.ActivityState.idle, idle_out.activity);
            try std.testing.expect(idle_out.is_idle);
            try std.testing.expect(!idle_out.speech_active);
        }
    }.property, .{});
}
