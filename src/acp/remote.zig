const std = @import("std");
const prop = @import("prop");
const protocol = @import("protocol.zig");

const ws_guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const max_remote_message_bytes: usize = 8 * 1024 * 1024;
const reconnect_delay_ms: u64 = 1000;
const reconnect_poll_ms: u64 = 50;
const default_connection_header = "Acp-Connection-Id";

fn isSessionConnectionHeader(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, "acp-connection-id") or
        std.ascii.eqlIgnoreCase(name, "acp-session-id") or
        std.ascii.eqlIgnoreCase(name, "mcp-session-id");
}

pub const SseEvent = struct {
    event: []u8,
    id: ?[]u8 = null,
    data: []u8,

    pub fn deinit(self: *SseEvent, gpa: std.mem.Allocator) void {
        gpa.free(self.event);
        if (self.id) |id_val| gpa.free(id_val);
        gpa.free(self.data);
    }
};

pub const SseParser = struct {
    line_buf: std.ArrayList(u8) = .empty,
    pending_cr: bool = false,
    event_buf: std.ArrayList(u8) = .empty,
    data_buf: std.ArrayList(u8) = .empty,
    id_buf: std.ArrayList(u8) = .empty,
    has_id: bool = false,
    has_data: bool = false,
    last_event_id: std.ArrayList(u8) = .empty,
    max_line_bytes: usize = max_remote_message_bytes,
    max_event_bytes: usize = max_remote_message_bytes,

    pub fn deinit(self: *SseParser, gpa: std.mem.Allocator) void {
        self.line_buf.deinit(gpa);
        self.event_buf.deinit(gpa);
        self.data_buf.deinit(gpa);
        self.id_buf.deinit(gpa);
        self.last_event_id.deinit(gpa);
    }

    pub fn clearCurrentEvent(self: *SseParser) void {
        self.event_buf.clearRetainingCapacity();
        self.data_buf.clearRetainingCapacity();
        self.id_buf.clearRetainingCapacity();
        self.has_id = false;
        self.has_data = false;
    }

    pub fn lastEventId(self: *const SseParser) []const u8 {
        return self.last_event_id.items;
    }

    pub fn pushBytes(
        self: *SseParser,
        gpa: std.mem.Allocator,
        chunk: []const u8,
        out_events: *std.ArrayList(SseEvent),
    ) !void {
        for (chunk) |b| {
            if (self.pending_cr) {
                self.pending_cr = false;
                if (b == '\n') continue;
            }
            if (b == '\r') {
                self.pending_cr = true;
                try self.processLine(gpa, self.line_buf.items, out_events);
                self.line_buf.clearRetainingCapacity();
                continue;
            }
            if (b == '\n') {
                try self.processLine(gpa, self.line_buf.items, out_events);
                self.line_buf.clearRetainingCapacity();
                continue;
            }
            if (self.line_buf.items.len >= self.max_line_bytes) {
                self.line_buf.clearRetainingCapacity();
                return error.LineTooLong;
            }
            try self.line_buf.append(gpa, b);
        }
    }

    pub fn flush(
        self: *SseParser,
        gpa: std.mem.Allocator,
        out_events: *std.ArrayList(SseEvent),
    ) !void {
        if (self.line_buf.items.len > 0) {
            try self.processLine(gpa, self.line_buf.items, out_events);
            self.line_buf.clearRetainingCapacity();
        }
        try self.dispatchEvent(gpa, out_events);
    }

    fn processLine(
        self: *SseParser,
        gpa: std.mem.Allocator,
        line: []const u8,
        out_events: *std.ArrayList(SseEvent),
    ) !void {
        if (line.len == 0) {
            try self.dispatchEvent(gpa, out_events);
            return;
        }
        if (line[0] == ':') return;

        var field: []const u8 = line;
        var value: []const u8 = "";
        if (std.mem.indexOfScalar(u8, line, ':')) |colon| {
            field = line[0..colon];
            const rest = line[colon + 1 ..];
            value = if (std.mem.startsWith(u8, rest, " ")) rest[1..] else rest;
        }

        if (std.mem.eql(u8, field, "data")) {
            const extra = value.len + @intFromBool(self.has_data);
            if (self.data_buf.items.len + extra > self.max_event_bytes) {
                self.clearCurrentEvent();
                return error.EventTooLarge;
            }
            if (self.has_data) try self.data_buf.append(gpa, '\n');
            try self.data_buf.appendSlice(gpa, value);
            self.has_data = true;
        } else if (std.mem.eql(u8, field, "event")) {
            self.event_buf.clearRetainingCapacity();
            try self.event_buf.appendSlice(gpa, value);
        } else if (std.mem.eql(u8, field, "id")) {
            if (std.mem.indexOfScalar(u8, value, 0) == null) {
                self.id_buf.clearRetainingCapacity();
                try self.id_buf.appendSlice(gpa, value);
                self.has_id = true;
            }
        }
    }

    fn dispatchEvent(
        self: *SseParser,
        gpa: std.mem.Allocator,
        out_events: *std.ArrayList(SseEvent),
    ) !void {
        defer self.clearCurrentEvent();
        if (self.has_id) {
            self.last_event_id.clearRetainingCapacity();
            try self.last_event_id.appendSlice(gpa, self.id_buf.items);
        }
        if (!self.has_data) return;

        const ev_name = if (self.event_buf.items.len > 0) self.event_buf.items else "message";
        const ev_copy = try gpa.dupe(u8, ev_name);
        errdefer gpa.free(ev_copy);
        const id_copy: ?[]u8 = if (self.has_id) try gpa.dupe(u8, self.id_buf.items) else null;
        errdefer if (id_copy) |ic| gpa.free(ic);
        const data_copy = try gpa.dupe(u8, self.data_buf.items);
        errdefer gpa.free(data_copy);

        try out_events.append(gpa, .{
            .event = ev_copy,
            .id = id_copy,
            .data = data_copy,
        });
    }
};

pub const WsOpcode = enum(u4) {
    continuation = 0,
    text = 1,
    binary = 2,
    close = 8,
    ping = 9,
    pong = 10,
    _,
};

const WsHeader0 = packed struct(u8) {
    opcode: WsOpcode,
    rsv3: bool = false,
    rsv2: bool = false,
    rsv1: bool = false,
    fin: bool,
};

const WsHeader1 = packed struct(u8) {
    payload_len: u7,
    mask: bool,
};

pub const WsMessage = union(enum) {
    text: []u8,
    binary: []u8,
    ping: []u8,
    pong: []u8,
    close,

    pub fn deinit(self: *WsMessage, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .text => |b| gpa.free(b),
            .binary => |b| gpa.free(b),
            .ping => |b| gpa.free(b),
            .pong => |b| gpa.free(b),
            .close => {},
        }
    }
};

pub fn generateClientKey(io: std.Io, out: *[24]u8) void {
    var nonce: [16]u8 = undefined;
    io.random(&nonce);
    const encoded = std.base64.standard.Encoder.encode(out, &nonce);
    std.debug.assert(encoded.len == out.len);
}

pub fn computeAcceptKey(client_key: []const u8, out: *[28]u8) void {
    var sha1 = std.crypto.hash.Sha1.init(.{});
    sha1.update(client_key);
    sha1.update(ws_guid);
    var digest: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
    sha1.final(&digest);
    const encoded = std.base64.standard.Encoder.encode(out, &digest);
    std.debug.assert(encoded.len == out.len);
}

pub fn writeClientFrame(
    writer: *std.Io.Writer,
    io: std.Io,
    opcode: WsOpcode,
    payload: []const u8,
) !void {
    try writer.writeByte(@bitCast(WsHeader0{ .opcode = opcode, .fin = true }));
    if (payload.len <= 125) {
        try writer.writeByte(@bitCast(WsHeader1{ .payload_len = @intCast(payload.len), .mask = true }));
    } else if (payload.len <= 0xffff) {
        try writer.writeByte(@bitCast(WsHeader1{ .payload_len = 126, .mask = true }));
        try writer.writeInt(u16, @intCast(payload.len), .big);
    } else {
        try writer.writeByte(@bitCast(WsHeader1{ .payload_len = 127, .mask = true }));
        try writer.writeInt(u64, payload.len, .big);
    }

    var mask: [4]u8 = undefined;
    io.random(&mask);
    try writer.writeAll(&mask);

    var scratch: [1024]u8 = undefined;
    var offset: usize = 0;
    while (offset < payload.len) {
        const take = @min(payload.len - offset, scratch.len);
        for (0..take) |i| {
            scratch[i] = payload[offset + i] ^ mask[(offset + i) & 3];
        }
        try writer.writeAll(scratch[0..take]);
        offset += take;
    }
}

pub const WsControlHandler = struct {
    ctx: *anyopaque,
    on_ping: *const fn (ctx: *anyopaque, payload: []const u8) void,
};

pub fn readServerMessage(
    gpa: std.mem.Allocator,
    reader: *std.Io.Reader,
    max_bytes: usize,
) !WsMessage {
    return readServerMessageWithHandler(gpa, reader, max_bytes, null);
}

pub fn readServerMessageWithHandler(
    gpa: std.mem.Allocator,
    reader: *std.Io.Reader,
    max_bytes: usize,
    handler: ?WsControlHandler,
) !WsMessage {
    var frag_opcode: ?WsOpcode = null;
    var frag_buf: std.ArrayList(u8) = .empty;
    errdefer frag_buf.deinit(gpa);

    while (true) {
        const hdr = try reader.takeArray(2);
        const h0: WsHeader0 = @bitCast(hdr[0]);
        const h1: WsHeader1 = @bitCast(hdr[1]);

        if (h0.rsv1 or h0.rsv2 or h0.rsv3) return error.InvalidWebSocketFrame;

        const len: usize = switch (h1.payload_len) {
            126 => try reader.takeInt(u16, .big),
            127 => std.math.cast(usize, try reader.takeInt(u64, .big)) orelse return error.MessageTooLarge,
            else => h1.payload_len,
        };
        if (len > max_bytes) return error.MessageTooLarge;

        var mask: [4]u8 = @splat(0);
        if (h1.mask) {
            mask = (try reader.takeArray(4)).*;
        }

        const is_control = (@backingInt(h0.opcode) & 0x08) != 0;
        if (is_control) {
            if (!h0.fin or len > 125) return error.InvalidWebSocketFrame;
            const payload = try gpa.alloc(u8, len);
            errdefer gpa.free(payload);
            if (len > 0) try reader.readSliceAll(payload);
            if (h1.mask) unmaskInPlace(payload, mask);

            switch (h0.opcode) {
                .close => {
                    gpa.free(payload);
                    frag_buf.deinit(gpa);
                    return .close;
                },
                .ping => {
                    if (handler) |h| {
                        defer gpa.free(payload);
                        h.on_ping(h.ctx, payload);
                        continue;
                    }
                    return .{ .ping = payload };
                },
                .pong => {
                    if (handler != null) {
                        gpa.free(payload);
                        continue;
                    }
                    return .{ .pong = payload };
                },
                else => return error.InvalidWebSocketFrame,
            }
        }

        switch (h0.opcode) {
            .text, .binary => {
                if (frag_opcode != null) return error.InvalidWebSocketFrame;
                frag_opcode = h0.opcode;
            },
            .continuation => {
                if (frag_opcode == null) return error.InvalidWebSocketFrame;
            },
            else => return error.InvalidWebSocketFrame,
        }

        if (frag_buf.items.len + len > max_bytes) return error.MessageTooLarge;
        const start = frag_buf.items.len;
        try frag_buf.resize(gpa, start + len);
        if (len > 0) try reader.readSliceAll(frag_buf.items[start..]);
        if (h1.mask) unmaskInPlace(frag_buf.items[start..], mask);

        if (h0.fin) {
            const op = frag_opcode.?;
            const data = try frag_buf.toOwnedSlice(gpa);
            return if (op == .text) .{ .text = data } else .{ .binary = data };
        }
    }
}

fn unmaskInPlace(data: []u8, mask: [4]u8) void {
    for (data, 0..) |*b, i| {
        b.* ^= mask[i & 3];
    }
}

pub fn normalizeWsUriAlloc(gpa: std.mem.Allocator, raw_url: []const u8) ![]u8 {
    const trimmed = std.mem.trim(u8, raw_url, " \t\r\n");
    if (trimmed.len == 0) return error.EmptyUrl;
    if (std.mem.startsWith(u8, trimmed, "ws://")) {
        return std.fmt.allocPrint(gpa, "http://{s}", .{trimmed["ws://".len..]});
    }
    if (std.mem.startsWith(u8, trimmed, "wss://")) {
        return std.fmt.allocPrint(gpa, "https://{s}", .{trimmed["wss://".len..]});
    }
    if (std.mem.startsWith(u8, trimmed, "http://") or std.mem.startsWith(u8, trimmed, "https://")) {
        return gpa.dupe(u8, trimmed);
    }
    return error.UnsupportedScheme;
}

pub fn validateHttpUrl(raw_url: []const u8) ![]const u8 {
    const trimmed = std.mem.trim(u8, raw_url, " \t\r\n");
    if (trimmed.len == 0) return error.EmptyUrl;
    if (!std.mem.startsWith(u8, trimmed, "http://") and !std.mem.startsWith(u8, trimmed, "https://")) {
        return error.UnsupportedScheme;
    }
    return trimmed;
}

pub fn headerHasToken(value: []const u8, token: []const u8) bool {
    var it = std.mem.splitScalar(u8, value, ',');
    while (it.next()) |part| {
        const trimmed = std.mem.trim(u8, part, " \t");
        if (std.ascii.eqlIgnoreCase(trimmed, token)) return true;
    }
    return false;
}

fn isEventStreamContentType(content_type: ?[]const u8) bool {
    const ct = content_type orelse return false;
    const semi = std.mem.indexOfScalar(u8, ct, ';') orelse ct.len;
    return std.ascii.eqlIgnoreCase(std.mem.trim(u8, ct[0..semi], " \t"), "text/event-stream");
}

fn makeAuthHeaderAlloc(gpa: std.mem.Allocator, token: []const u8) !?[]u8 {
    const trimmed = std.mem.trim(u8, token, " \t\r\n");
    if (trimmed.len == 0) return null;
    return try std.fmt.allocPrint(gpa, "Bearer {s}", .{trimmed});
}

fn trimFramePayload(bytes: []const u8) []const u8 {
    return std.mem.trim(u8, bytes, " \t\r\n");
}

fn sleepInterruptible(io: std.Io, stop_requested: *const std.atomic.Value(bool), total_ms: u64) void {
    var elapsed: u64 = 0;
    while (elapsed < total_ms and !stop_requested.load(.acquire)) {
        const step = @min(reconnect_poll_ms, total_ms - elapsed);
        std.Io.sleep(io, .fromMilliseconds(@intCast(step)), .awake) catch return;
        elapsed += step;
    }
}

pub const PushFn = *const fn (ctx: *anyopaque, gpa: std.mem.Allocator, io: std.Io, payload: []const u8) void;

pub const RemoteSink = struct {
    ctx: *anyopaque,
    push_fn: PushFn,

    pub fn push(self: RemoteSink, gpa: std.mem.Allocator, io: std.Io, payload: []const u8) void {
        self.push_fn(self.ctx, gpa, io, payload);
    }
};

pub const TransportKind = enum {
    http,
    websocket,
};

pub const RemoteConfig = struct {
    kind: TransportKind,
    url: []const u8,
    auth_token: []const u8 = "",
    protocol_version: u16 = protocol.protocol_v2,
    client_name: []const u8 = "puppet",
    client_version: []const u8 = "0.0.0",
    request_id: i64 = 1,
};

pub const RemoteClient = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    sink: RemoteSink,
    kind: TransportKind,
    url: []u8,
    auth_token: []u8,
    init_payload: []u8,
    stop_requested: std.atomic.Value(bool) = .init(false),
    connected: std.atomic.Value(bool) = .init(false),
    http_initialized: std.atomic.Value(bool) = .init(false),
    http_passive_sse: std.atomic.Value(bool) = .init(false),
    http_get_unsupported: std.atomic.Value(bool) = .init(false),
    state_mutex: std.Io.Mutex = .init,
    write_mutex: std.Io.Mutex = .init,
    active_streams: [2]?std.Io.net.Stream = @splat(null),
    active_conn: ?*std.http.Client.Connection = null,
    connection_header_buf: [32]u8 = initDefaultConnectionHeader(),
    connection_header_len: usize = default_connection_header.len,
    connection_id: std.ArrayList(u8) = .empty,
    last_event_id: std.ArrayList(u8) = .empty,
    worker_thread: ?std.Thread = null,

    fn initDefaultConnectionHeader() [32]u8 {
        var buf: [32]u8 = @splat(0);
        @memcpy(buf[0..default_connection_header.len], default_connection_header);
        return buf;
    }

    pub fn start(
        gpa: std.mem.Allocator,
        io: std.Io,
        sink: RemoteSink,
        cfg: RemoteConfig,
    ) !*RemoteClient {
        const normalized_url = switch (cfg.kind) {
            .http => try gpa.dupe(u8, try validateHttpUrl(cfg.url)),
            .websocket => try normalizeWsUriAlloc(gpa, cfg.url),
        };
        errdefer gpa.free(normalized_url);

        const tok_copy = try gpa.dupe(u8, std.mem.trim(u8, cfg.auth_token, " \t\r\n"));
        errdefer gpa.free(tok_copy);

        const init_ndjson = try protocol.buildInitializeNdjsonAlloc(
            gpa,
            cfg.request_id,
            cfg.protocol_version,
            cfg.client_name,
            cfg.client_version,
        );
        errdefer gpa.free(init_ndjson);

        const self = try gpa.create(RemoteClient);
        errdefer gpa.destroy(self);

        self.* = .{
            .gpa = gpa,
            .io = io,
            .sink = sink,
            .kind = cfg.kind,
            .url = normalized_url,
            .auth_token = tok_copy,
            .init_payload = init_ndjson,
        };

        self.worker_thread = try std.Thread.spawn(.{}, workerMain, .{self});
        return self;
    }

    pub fn isConnected(self: *const RemoteClient) bool {
        return self.connected.load(.acquire);
    }

    pub fn connectionIdAlloc(self: *RemoteClient, gpa: std.mem.Allocator) !?[]u8 {
        self.state_mutex.lockUncancelable(self.io);
        defer self.state_mutex.unlock(self.io);
        if (self.connection_id.items.len == 0) return null;
        return try gpa.dupe(u8, self.connection_id.items);
    }

    pub fn sendBytes(self: *RemoteClient, raw_bytes: []const u8) !void {
        const payload = trimFramePayload(raw_bytes);
        if (payload.len == 0) return;
        if (self.stop_requested.load(.acquire)) return error.Stopped;
        return switch (self.kind) {
            .websocket => self.sendWsText(payload),
            .http => self.sendHttpPost(payload),
        };
    }

    pub fn stop(self: *RemoteClient) void {
        const already_stopped = self.stop_requested.swap(true, .acq_rel);
        self.shutdownActiveStream();

        if (self.worker_thread) |t| {
            t.join();
            self.worker_thread = null;
        }
        if (!already_stopped and self.kind == .http) {
            self.sendHttpDeleteBestEffort();
        }
        self.connected.store(false, .release);
    }

    pub fn deinit(self: *RemoteClient) void {
        self.stop();
        self.connection_id.deinit(self.gpa);
        self.last_event_id.deinit(self.gpa);
        self.gpa.free(self.init_payload);
        self.gpa.free(self.auth_token);
        self.gpa.free(self.url);
        self.gpa.destroy(self);
    }

    fn setActiveStreamSlot(self: *RemoteClient, slot: usize, stream: ?std.Io.net.Stream, conn: ?*std.http.Client.Connection) void {
        self.state_mutex.lockUncancelable(self.io);
        defer self.state_mutex.unlock(self.io);
        if (slot < self.active_streams.len) {
            self.active_streams[slot] = stream;
        }
        if (slot == 0) {
            self.active_conn = conn;
        }
    }

    fn shutdownActiveStream(self: *RemoteClient) void {
        self.state_mutex.lockUncancelable(self.io);
        const streams = self.active_streams;
        self.state_mutex.unlock(self.io);
        for (streams) |maybe_stream| {
            if (maybe_stream) |s| {
                s.shutdown(self.io, .both) catch {};
            }
        }
    }

    fn setConnectionHeaderAndId(self: *RemoteClient, header_name: []const u8, value: []const u8) void {
        const trimmed = std.mem.trim(u8, value, " \t\r\n");
        if (trimmed.len == 0) return;
        const clean_name = std.mem.trim(u8, header_name, " \t\r\n");
        self.state_mutex.lockUncancelable(self.io);
        defer self.state_mutex.unlock(self.io);
        if (clean_name.len > 0 and clean_name.len <= self.connection_header_buf.len) {
            @memcpy(self.connection_header_buf[0..clean_name.len], clean_name);
            self.connection_header_len = clean_name.len;
        }
        self.connection_id.clearRetainingCapacity();
        self.connection_id.appendSlice(self.gpa, trimmed) catch {};
    }

    fn connectionHeaderAlloc(self: *RemoteClient, gpa: std.mem.Allocator) !?struct { name: []u8, value: []u8 } {
        self.state_mutex.lockUncancelable(self.io);
        defer self.state_mutex.unlock(self.io);
        if (self.connection_id.items.len == 0) return null;
        const name_len = @min(self.connection_header_len, self.connection_header_buf.len);
        const name_slice = if (name_len > 0) self.connection_header_buf[0..name_len] else default_connection_header;
        const name_copy = try gpa.dupe(u8, name_slice);
        errdefer gpa.free(name_copy);
        const val_copy = try gpa.dupe(u8, self.connection_id.items);
        return .{ .name = name_copy, .value = val_copy };
    }

    fn clearHttpSession(self: *RemoteClient) void {
        self.http_initialized.store(false, .release);
        self.http_get_unsupported.store(false, .release);
        self.state_mutex.lockUncancelable(self.io);
        defer self.state_mutex.unlock(self.io);
        self.connection_id.clearRetainingCapacity();
        self.last_event_id.clearRetainingCapacity();
    }

    fn setLastEventId(self: *RemoteClient, value: []const u8) void {
        self.state_mutex.lockUncancelable(self.io);
        defer self.state_mutex.unlock(self.io);
        self.last_event_id.clearRetainingCapacity();
        self.last_event_id.appendSlice(self.gpa, value) catch {};
    }

    fn lastEventIdAlloc(self: *RemoteClient, gpa: std.mem.Allocator) !?[]u8 {
        self.state_mutex.lockUncancelable(self.io);
        defer self.state_mutex.unlock(self.io);
        if (self.last_event_id.items.len == 0) return null;
        return try gpa.dupe(u8, self.last_event_id.items);
    }

    fn workerMain(self: *RemoteClient) void {
        while (!self.stop_requested.load(.acquire)) {
            switch (self.kind) {
                .websocket => self.runWebSocketOnce() catch {},
                .http => self.runHttpOnce() catch {},
            }
            self.connected.store(false, .release);
            self.setActiveStreamSlot(0, null, null);
            if (self.stop_requested.load(.acquire)) break;
            sleepInterruptible(self.io, &self.stop_requested, reconnect_delay_ms);
        }
    }

    fn sendWsText(self: *RemoteClient, payload: []const u8) !void {
        self.write_mutex.lockUncancelable(self.io);
        defer self.write_mutex.unlock(self.io);
        if (!self.connected.load(.acquire)) return error.NotConnected;
        const conn = self.active_conn orelse return error.NotConnected;
        try writeClientFrame(conn.writer(), self.io, .text, payload);
        try conn.flush();
    }

    fn sendWsControl(self: *RemoteClient, opcode: WsOpcode, payload: []const u8) void {
        self.write_mutex.lockUncancelable(self.io);
        defer self.write_mutex.unlock(self.io);
        const conn = self.active_conn orelse return;
        writeClientFrame(conn.writer(), self.io, opcode, payload) catch return;
        conn.flush() catch {};
    }

    fn runWebSocketOnce(self: *RemoteClient) !void {
        const uri = try std.Uri.parse(self.url);
        var client: std.http.Client = .{ .allocator = self.gpa, .io = self.io };
        defer client.deinit();

        const auth_header = try makeAuthHeaderAlloc(self.gpa, self.auth_token);
        defer if (auth_header) |h| self.gpa.free(h);

        var ws_key: [24]u8 = undefined;
        generateClientKey(self.io, &ws_key);
        var expected_accept: [28]u8 = undefined;
        computeAcceptKey(&ws_key, &expected_accept);

        const extra_headers = [_]std.http.Header{
            .{ .name = "Upgrade", .value = "websocket" },
            .{ .name = "Sec-WebSocket-Key", .value = &ws_key },
            .{ .name = "Sec-WebSocket-Version", .value = "13" },
        };

        var req = try client.request(.GET, uri, .{
            .keep_alive = false,
            .redirect_behavior = .not_allowed,
            .headers = .{
                .authorization = if (auth_header) |h| .{ .override = h } else .default,
                .connection = .{ .override = "Upgrade" },
                .accept_encoding = .{ .override = "identity" },
            },
            .extra_headers = &extra_headers,
        });
        defer {
            self.connected.store(false, .release);
            self.write_mutex.lockUncancelable(self.io);
            self.state_mutex.lockUncancelable(self.io);
            self.active_conn = null;
            self.active_streams[0] = null;
            self.state_mutex.unlock(self.io);
            self.write_mutex.unlock(self.io);
            if (req.connection) |c| c.closing = true;
            req.deinit();
        }

        const conn = req.connection orelse return error.MissingConnection;
        self.setActiveStreamSlot(0, conn.stream_reader.stream, null);

        try req.sendBodiless();
        var response = try req.receiveHead(&.{});
        conn.closing = true;

        if (response.head.status != .switching_protocols) return error.UpgradeRejected;

        var saw_accept = false;
        var saw_upgrade = false;
        var saw_connection = false;
        var it = response.head.iterateHeaders();
        while (it.next()) |h| {
            if (std.ascii.eqlIgnoreCase(h.name, "sec-websocket-accept")) {
                if (std.mem.eql(u8, std.mem.trim(u8, h.value, " \t"), &expected_accept)) {
                    saw_accept = true;
                }
            } else if (std.ascii.eqlIgnoreCase(h.name, "upgrade")) {
                if (headerHasToken(h.value, "websocket")) saw_upgrade = true;
            } else if (std.ascii.eqlIgnoreCase(h.name, "connection")) {
                if (headerHasToken(h.value, "upgrade")) saw_connection = true;
            }
        }
        if (!saw_accept or !saw_upgrade or !saw_connection) return error.InvalidUpgradeResponse;

        self.state_mutex.lockUncancelable(self.io);
        self.active_conn = conn;
        self.state_mutex.unlock(self.io);
        self.connected.store(true, .release);

        const init_trimmed = trimFramePayload(self.init_payload);
        try self.sendWsText(init_trimmed);

        const WsPongBridge = struct {
            fn handlePing(ctx: *anyopaque, ping_data: []const u8) void {
                const rc: *RemoteClient = @ptrCast(@alignCast(ctx));
                rc.sendWsControl(.pong, ping_data);
            }
        };

        const reader = conn.reader();
        while (!self.stop_requested.load(.acquire)) {
            var msg = readServerMessageWithHandler(
                self.gpa,
                reader,
                max_remote_message_bytes,
                .{ .ctx = self, .on_ping = WsPongBridge.handlePing },
            ) catch break;
            defer msg.deinit(self.gpa);

            switch (msg) {
                .text => |txt| {
                    const trimmed = trimFramePayload(txt);
                    if (trimmed.len > 0) self.sink.push(self.gpa, self.io, trimmed);
                },
                .binary => |bin| {
                    if (std.unicode.utf8ValidateSlice(bin)) {
                        const trimmed = trimFramePayload(bin);
                        if (trimmed.len > 0) self.sink.push(self.gpa, self.io, trimmed);
                    }
                },
                .ping => |ping_data| self.sendWsControl(.pong, ping_data),
                .pong => {},
                .close => {
                    self.sendWsControl(.close, &.{});
                    break;
                },
            }
        }
    }

    fn runHttpOnce(self: *RemoteClient) !void {
        if (!self.http_initialized.load(.acquire) and !self.http_passive_sse.load(.acquire)) {
            const init_trimmed = trimFramePayload(self.init_payload);
            const init_status = try self.postJsonAndIngest(init_trimmed, 0);
            if (init_status == .method_not_allowed or init_status == .not_implemented) {
                self.http_passive_sse.store(true, .release);
            } else if (@backingInt(init_status) >= 400) {
                if (init_status == .not_found or init_status == .gone) {
                    self.clearHttpSession();
                }
                return error.HttpStatusError;
            } else {
                self.http_initialized.store(true, .release);
                self.connected.store(true, .release);
            }
        }
        if (self.stop_requested.load(.acquire)) return;

        if (self.http_get_unsupported.load(.acquire)) {
            self.connected.store(true, .release);
            while (!self.stop_requested.load(.acquire) and self.http_initialized.load(.acquire)) {
                sleepInterruptible(self.io, &self.stop_requested, 200);
            }
            return;
        }

        try self.openSseStream();
    }

    fn sendHttpPost(self: *RemoteClient, payload: []const u8) !void {
        if (self.http_passive_sse.load(.acquire)) return error.PassiveStreamOnly;
        const status = try self.postJsonAndIngest(payload, 1);
        if (status == .not_found or status == .gone) {
            self.clearHttpSession();
            self.shutdownActiveStream();
        }
        if (@backingInt(status) >= 400) return error.HttpStatusError;
    }

    fn postJsonAndIngest(self: *RemoteClient, payload: []const u8, stream_slot: usize) !std.http.Status {
        const uri = try std.Uri.parse(self.url);
        var client: std.http.Client = .{ .allocator = self.gpa, .io = self.io };
        defer client.deinit();

        const auth_header = try makeAuthHeaderAlloc(self.gpa, self.auth_token);
        defer if (auth_header) |h| self.gpa.free(h);

        const conn_hdr = try self.connectionHeaderAlloc(self.gpa);
        defer if (conn_hdr) |ch| {
            self.gpa.free(ch.name);
            self.gpa.free(ch.value);
        };

        var headers_buf: [2]std.http.Header = undefined;
        var h_len: usize = 0;
        headers_buf[h_len] = .{ .name = "Accept", .value = "application/json, text/event-stream" };
        h_len += 1;
        if (conn_hdr) |ch| {
            headers_buf[h_len] = .{ .name = ch.name, .value = ch.value };
            h_len += 1;
        }

        var req = try client.request(.POST, uri, .{
            .keep_alive = false,
            .headers = .{
                .authorization = if (auth_header) |h| .{ .override = h } else .default,
                .content_type = .{ .override = "application/json" },
                .accept_encoding = .{ .override = "identity" },
            },
            .extra_headers = headers_buf[0..h_len],
        });
        defer {
            self.setActiveStreamSlot(stream_slot, null, null);
            req.deinit();
        }

        if (req.connection) |c| self.setActiveStreamSlot(stream_slot, c.stream_reader.stream, null);

        req.transfer_encoding = .{ .content_length = payload.len };
        var bw = try req.sendBodyUnflushed(&.{});
        if (payload.len > 0) try bw.writer.writeAll(payload);
        try bw.end();
        try req.connection.?.flush();

        var response = try req.receiveHead(&.{});
        const status = response.head.status;
        const is_sse = isEventStreamContentType(response.head.content_type);

        var it = response.head.iterateHeaders();
        while (it.next()) |h| {
            if (isSessionConnectionHeader(h.name)) {
                self.setConnectionHeaderAndId(h.name, h.value);
            }
        }

        if (status == .accepted or status == .no_content) return status;

        if (stream_slot == 0 and @backingInt(status) < 400) {
            self.connected.store(true, .release);
        }

        var transfer_buf: [8192]u8 = undefined;
        const body_reader = response.reader(&transfer_buf);

        if (is_sse) {
            try self.consumeSseReader(body_reader);
        } else {
            var out: std.Io.Writer.Allocating = .init(self.gpa);
            defer out.deinit();
            _ = body_reader.streamRemaining(&out.writer) catch {};
            const body = trimFramePayload(out.written());
            if (body.len > 0 and @backingInt(status) < 400) {
                self.sink.push(self.gpa, self.io, body);
            }
        }

        return status;
    }

    fn openSseStream(self: *RemoteClient) !void {
        const uri = try std.Uri.parse(self.url);
        var client: std.http.Client = .{ .allocator = self.gpa, .io = self.io };
        defer client.deinit();

        const auth_header = try makeAuthHeaderAlloc(self.gpa, self.auth_token);
        defer if (auth_header) |h| self.gpa.free(h);

        const conn_hdr = try self.connectionHeaderAlloc(self.gpa);
        defer if (conn_hdr) |ch| {
            self.gpa.free(ch.name);
            self.gpa.free(ch.value);
        };

        const last_id = try self.lastEventIdAlloc(self.gpa);
        defer if (last_id) |id| self.gpa.free(id);

        var headers_buf: [4]std.http.Header = undefined;
        var h_len: usize = 0;
        headers_buf[h_len] = .{ .name = "Accept", .value = "text/event-stream" };
        h_len += 1;
        headers_buf[h_len] = .{ .name = "Cache-Control", .value = "no-cache" };
        h_len += 1;
        if (conn_hdr) |ch| {
            headers_buf[h_len] = .{ .name = ch.name, .value = ch.value };
            h_len += 1;
        }
        if (last_id) |id| {
            headers_buf[h_len] = .{ .name = "Last-Event-ID", .value = id };
            h_len += 1;
        }

        var req = try client.request(.GET, uri, .{
            .keep_alive = false,
            .headers = .{
                .authorization = if (auth_header) |h| .{ .override = h } else .default,
                .accept_encoding = .{ .override = "identity" },
            },
            .extra_headers = headers_buf[0..h_len],
        });
        defer {
            self.setActiveStreamSlot(0, null, null);
            req.deinit();
        }

        if (req.connection) |c| self.setActiveStreamSlot(0, c.stream_reader.stream, null);

        try req.sendBodiless();
        var response = try req.receiveHead(&.{});

        var it = response.head.iterateHeaders();
        while (it.next()) |h| {
            if (isSessionConnectionHeader(h.name)) {
                self.setConnectionHeaderAndId(h.name, h.value);
            }
        }

        if ((response.head.status == .method_not_allowed or response.head.status == .not_implemented) and
            self.http_initialized.load(.acquire))
        {
            self.http_get_unsupported.store(true, .release);
            self.connected.store(true, .release);
            return;
        }
        if ((response.head.status == .not_found or response.head.status == .gone) and
            !self.http_passive_sse.load(.acquire))
        {
            self.clearHttpSession();
            return error.HttpStatusError;
        }
        if (response.head.status != .ok) return error.HttpStatusError;
        if (!isEventStreamContentType(response.head.content_type)) return error.InvalidContentType;

        self.connected.store(true, .release);

        var transfer_buf: [8192]u8 = undefined;
        const body_reader = response.reader(&transfer_buf);
        try self.consumeSseReader(body_reader);
    }

    fn consumeSseReader(self: *RemoteClient, reader: *std.Io.Reader) !void {
        var parser: SseParser = .{};
        defer parser.deinit(self.gpa);

        var events: std.ArrayList(SseEvent) = .empty;
        defer {
            for (events.items) |*ev| ev.deinit(self.gpa);
            events.deinit(self.gpa);
        }

        while (!self.stop_requested.load(.acquire)) {
            const bytes = reader.peekGreedy(1) catch break;
            parser.pushBytes(self.gpa, bytes, &events) catch {
                reader.toss(bytes.len);
                continue;
            };
            reader.toss(bytes.len);
            self.flushSseEvents(&parser, &events);
        }
        parser.flush(self.gpa, &events) catch {};
        self.flushSseEvents(&parser, &events);
    }

    fn flushSseEvents(
        self: *RemoteClient,
        parser: *const SseParser,
        events: *std.ArrayList(SseEvent),
    ) void {
        if (parser.lastEventId().len > 0) {
            self.setLastEventId(parser.lastEventId());
        }
        for (events.items) |*ev| {
            defer ev.deinit(self.gpa);
            const data = trimFramePayload(ev.data);
            if (data.len > 0) self.sink.push(self.gpa, self.io, data);
        }
        events.clearRetainingCapacity();
    }

    fn sendHttpDeleteBestEffort(self: *RemoteClient) void {
        const conn_hdr = (self.connectionHeaderAlloc(self.gpa) catch null) orelse return;
        defer {
            self.gpa.free(conn_hdr.name);
            self.gpa.free(conn_hdr.value);
        }

        const uri = std.Uri.parse(self.url) catch return;
        var client: std.http.Client = .{ .allocator = self.gpa, .io = self.io };
        defer client.deinit();

        const auth_header = makeAuthHeaderAlloc(self.gpa, self.auth_token) catch null;
        defer if (auth_header) |h| self.gpa.free(h);

        const extra_headers = [_]std.http.Header{
            .{ .name = conn_hdr.name, .value = conn_hdr.value },
        };

        var req = client.request(.DELETE, uri, .{
            .keep_alive = false,
            .headers = .{
                .authorization = if (auth_header) |h| .{ .override = h } else .default,
                .accept_encoding = .{ .override = "identity" },
            },
            .extra_headers = &extra_headers,
        }) catch return;
        defer req.deinit();

        req.sendBodiless() catch return;
        _ = req.receiveHead(&.{}) catch {};
    }
};

const TestCaptureSink = struct {
    mutex: std.Io.Mutex = .init,
    messages: std.ArrayList([]u8) = .empty,

    fn deinit(self: *TestCaptureSink, gpa: std.mem.Allocator) void {
        for (self.messages.items) |m| gpa.free(m);
        self.messages.deinit(gpa);
    }

    fn sink(self: *TestCaptureSink) RemoteSink {
        return .{ .ctx = self, .push_fn = push };
    }

    fn push(ctx: *anyopaque, gpa: std.mem.Allocator, io: std.Io, payload: []const u8) void {
        const self: *TestCaptureSink = @ptrCast(@alignCast(ctx));
        const copy = gpa.dupe(u8, payload) catch return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.messages.append(gpa, copy) catch gpa.free(copy);
    }

    fn count(self: *TestCaptureSink, io: std.Io) usize {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.messages.items.len;
    }

    fn contains(self: *TestCaptureSink, io: std.Io, needle: []const u8) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (self.messages.items) |m| {
            if (std.mem.indexOf(u8, m, needle) != null) return true;
        }
        return false;
    }
};

test "SseParser handles arbitrary chunk splits, CRLF endings, multiline data, comments, and event IDs" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const stream =
                ": heartbeat\r\n" ++
                "id: evt-1\r\n" ++
                "event: message\r\n" ++
                "data: {\"a\":\r\n" ++
                "data: 1}\r\n\r\n" ++
                "id: bad\x00id\n" ++
                "data: second\n\n";

            var parser: SseParser = .{};
            defer parser.deinit(gpa);
            var events: std.ArrayList(SseEvent) = .empty;
            defer {
                for (events.items) |*ev| ev.deinit(gpa);
                events.deinit(gpa);
            }

            const split: usize = smith.valueRangeAtMost(u8, 1, @intCast(stream.len - 1));
            try parser.pushBytes(gpa, stream[0..split], &events);
            try parser.pushBytes(gpa, stream[split..], &events);
            try parser.flush(gpa, &events);

            try std.testing.expectEqual(@as(usize, 2), events.items.len);
            try std.testing.expectEqualStrings("message", events.items[0].event);
            try std.testing.expectEqualStrings("evt-1", events.items[0].id.?);
            try std.testing.expectEqualStrings("{\"a\":\n1}", events.items[0].data);
            try std.testing.expectEqualStrings("evt-1", parser.lastEventId());
            try std.testing.expectEqualStrings("second", events.items[1].data);
        }
    }.property, .{});
}

test "WebSocket framing handles masking, fragmentation, interleaved ping, and URI normalization" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            const ws_http = try normalizeWsUriAlloc(gpa, "ws://127.0.0.1:8080/acp");
            defer gpa.free(ws_http);
            try std.testing.expectEqualStrings("http://127.0.0.1:8080/acp", ws_http);

            const wss_https = try normalizeWsUriAlloc(gpa, "wss://example.com/acp");
            defer gpa.free(wss_https);
            try std.testing.expectEqualStrings("https://example.com/acp", wss_https);

            try std.testing.expectError(error.UnsupportedScheme, normalizeWsUriAlloc(gpa, "ftp://example.com"));

            const payload_len: usize = smith.valueRangeAtMost(u8, 2, 160);
            const payload = try gpa.alloc(u8, payload_len);
            defer gpa.free(payload);
            for (payload, 0..) |*b, i| {
                b.* = 'a' + @as(u8, @intCast(i % 26));
            }

            var out: std.Io.Writer.Allocating = .init(gpa);
            defer out.deinit();
            try writeClientFrame(&out.writer, io, .text, payload);

            var r: std.Io.Reader = .fixed(out.written());
            var decoded = try readServerMessage(gpa, &r, 4096);
            defer decoded.deinit(gpa);
            try std.testing.expectEqualStrings(payload, decoded.text);

            const frag_len: usize = @min(payload_len, 120);
            const split: usize = smith.valueRangeAtMost(u8, 1, @intCast(frag_len - 1));
            var frag_wire: std.Io.Writer.Allocating = .init(gpa);
            defer frag_wire.deinit();
            try frag_wire.writer.writeByte(@bitCast(WsHeader0{ .opcode = .text, .fin = false }));
            try frag_wire.writer.writeByte(@bitCast(WsHeader1{ .payload_len = @intCast(split), .mask = false }));
            try frag_wire.writer.writeAll(payload[0..split]);
            try frag_wire.writer.writeByte(@bitCast(WsHeader0{ .opcode = .ping, .fin = true }));
            try frag_wire.writer.writeByte(@bitCast(WsHeader1{ .payload_len = 2, .mask = false }));
            try frag_wire.writer.writeAll("hi");
            try frag_wire.writer.writeByte(@bitCast(WsHeader0{ .opcode = .continuation, .fin = true }));
            try frag_wire.writer.writeByte(@bitCast(WsHeader1{ .payload_len = @intCast(frag_len - split), .mask = false }));
            try frag_wire.writer.writeAll(payload[split..frag_len]);

            const PingCounter = struct {
                seen: bool = false,
                fn onPing(ctx: *anyopaque, data: []const u8) void {
                    const self: *@This() = @ptrCast(@alignCast(ctx));
                    self.seen = std.mem.eql(u8, data, "hi");
                }
            };
            var pc: PingCounter = .{};
            var fr: std.Io.Reader = .fixed(frag_wire.written());
            var frag_msg = try readServerMessageWithHandler(gpa, &fr, 4096, .{ .ctx = &pc, .on_ping = PingCounter.onPing });
            defer frag_msg.deinit(gpa);
            try std.testing.expect(pc.seen);
            try std.testing.expectEqualStrings(payload[0..frag_len], frag_msg.text);
        }
    }.property, .{});
}

test "RemoteClient connects over WebSocket and Streamable HTTP+SSE against local servers" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;
            const mode = smith.value(TransportKind);

            const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
            var listener = try addr.listen(io, .{ .reuse_address = true });
            defer listener.deinit(io);
            const port = listener.socket.address.getPort();

            const ServerState = struct {
                io: std.Io,
                listener: *std.Io.net.Server,
                mode: TransportKind,
                saw_init: std.atomic.Value(bool) = .init(false),
                saw_reply: std.atomic.Value(bool) = .init(false),
                saw_delete: std.atomic.Value(bool) = .init(false),
                saw_conn_id: std.atomic.Value(bool) = .init(false),
                saw_auth: std.atomic.Value(bool) = .init(false),
                stop: std.atomic.Value(bool) = .init(false),

                fn run(st: *@This()) void {
                    switch (st.mode) {
                        .websocket => st.runWs(),
                        .http => st.runHttp(),
                    }
                }

                fn runWs(st: *@This()) void {
                    var stream = st.listener.accept(st.io) catch return;
                    defer stream.close(st.io);
                    var rbuf: [8192]u8 = undefined;
                    var wbuf: [8192]u8 = undefined;
                    var sr = stream.reader(st.io, &rbuf);
                    var sw = stream.writer(st.io, &wbuf);
                    var http_srv = std.http.Server.init(&sr.interface, &sw.interface);
                    var req = http_srv.receiveHead() catch return;

                    var it = req.iterateHeaders();
                    while (it.next()) |h| {
                        if (std.ascii.eqlIgnoreCase(h.name, "authorization") and
                            std.mem.eql(u8, h.value, "Bearer secret-tok"))
                        {
                            st.saw_auth.store(true, .release);
                        }
                    }

                    const key = req.upgradeRequested().websocket orelse return;
                    var ws = req.respondWebSocket(.{ .key = key }) catch return;
                    ws.flush() catch return;

                    const msg1 = ws.readSmallMessage() catch return;
                    if (std.mem.indexOf(u8, msg1.data, "\"initialize\"") != null) {
                        st.saw_init.store(true, .release);
                    }
                    ws.writeMessage(
                        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":2}}",
                        .text,
                    ) catch return;
                    ws.writeMessage(
                        "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_thought_chunk\",\"content\":{\"type\":\"text\",\"text\":\"ok\"}}}}",
                        .text,
                    ) catch return;

                    const msg2 = ws.readSmallMessage() catch return;
                    if (std.mem.indexOf(u8, msg2.data, "\"allow_1\"") != null) {
                        st.saw_reply.store(true, .release);
                    }
                    while (!st.stop.load(.acquire)) {
                        std.Io.sleep(st.io, .fromMilliseconds(5), .awake) catch break;
                    }
                }

                fn runHttp(st: *@This()) void {
                    var handled: usize = 0;
                    while (handled < 4 and !st.stop.load(.acquire)) {
                        var stream = st.listener.accept(st.io) catch return;
                        defer stream.close(st.io);
                        var rbuf: [8192]u8 = undefined;
                        var wbuf: [8192]u8 = undefined;
                        var sr = stream.reader(st.io, &rbuf);
                        var sw = stream.writer(st.io, &wbuf);
                        var http_srv = std.http.Server.init(&sr.interface, &sw.interface);
                        var req = http_srv.receiveHead() catch continue;
                        handled += 1;

                        var conn_id_ok = false;
                        var it = req.iterateHeaders();
                        while (it.next()) |h| {
                            if (std.ascii.eqlIgnoreCase(h.name, "authorization") and
                                std.mem.eql(u8, h.value, "Bearer secret-tok"))
                            {
                                st.saw_auth.store(true, .release);
                            }
                            if (std.ascii.eqlIgnoreCase(h.name, "acp-connection-id") and
                                std.mem.eql(u8, h.value, "conn-42"))
                            {
                                conn_id_ok = true;
                            }
                        }

                        if (req.head.method == .POST) {
                            var tbuf: [2048]u8 = undefined;
                            const br = req.readerExpectNone(&tbuf);
                            var body_buf: [2048]u8 = undefined;
                            const n = br.readSliceShort(&body_buf) catch 0;
                            const body = body_buf[0..n];
                            if (std.mem.indexOf(u8, body, "\"initialize\"") != null) {
                                st.saw_init.store(true, .release);
                                const resp_headers = [_]std.http.Header{
                                    .{ .name = "content-type", .value = "application/json" },
                                    .{ .name = "acp-connection-id", .value = "conn-42" },
                                };
                                req.respond("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":2}}", .{
                                    .status = .ok,
                                    .keep_alive = false,
                                    .extra_headers = &resp_headers,
                                }) catch return;
                            } else {
                                if (conn_id_ok) st.saw_conn_id.store(true, .release);
                                if (std.mem.indexOf(u8, body, "\"allow_1\"") != null) {
                                    st.saw_reply.store(true, .release);
                                }
                                req.respond("", .{
                                    .status = .accepted,
                                    .keep_alive = false,
                                }) catch return;
                            }
                        } else if (req.head.method == .GET) {
                            if (conn_id_ok) st.saw_conn_id.store(true, .release);
                            sw.interface.writeAll(
                                "HTTP/1.1 200 OK\r\n" ++
                                    "content-type: text/event-stream\r\n" ++
                                    "connection: close\r\n\r\n" ++
                                    "id: 7\n" ++
                                    "data: {\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_thought_chunk\",\"content\":{\"type\":\"text\",\"text\":\"ok\"}}}}\n\n",
                            ) catch return;
                            sw.interface.flush() catch return;
                        } else if (req.head.method == .DELETE) {
                            if (conn_id_ok) st.saw_delete.store(true, .release);
                            req.respond("", .{ .status = .no_content, .keep_alive = false }) catch return;
                        }
                    }
                }
            };

            var srv_state: ServerState = .{
                .io = io,
                .listener = &listener,
                .mode = mode,
            };
            const th = try std.Thread.spawn(.{}, ServerState.run, .{&srv_state});

            var capture: TestCaptureSink = .{};
            defer capture.deinit(gpa);

            const url = if (mode == .websocket)
                try std.fmt.allocPrint(gpa, "ws://127.0.0.1:{d}/acp", .{port})
            else
                try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}/acp", .{port});
            defer gpa.free(url);

            const client = try RemoteClient.start(gpa, io, capture.sink(), .{
                .kind = mode,
                .url = url,
                .auth_token = "secret-tok",
                .protocol_version = protocol.protocol_v2,
                .client_name = "puppet",
                .client_version = "0.1.0",
                .request_id = 1,
            });
            defer client.deinit();

            var waited: usize = 0;
            while (waited < 400 and capture.count(io) < 2) : (waited += 1) {
                try std.Io.sleep(io, .fromMilliseconds(5), .awake);
            }

            try std.testing.expect(srv_state.saw_auth.load(.acquire));
            try std.testing.expect(srv_state.saw_init.load(.acquire));
            try std.testing.expect(capture.contains(io, "\"protocolVersion\":2"));
            try std.testing.expect(capture.contains(io, "agent_thought_chunk"));

            try client.sendBytes("{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"allow_1\"}}}\n");

            waited = 0;
            while (waited < 400 and !srv_state.saw_reply.load(.acquire)) : (waited += 1) {
                try std.Io.sleep(io, .fromMilliseconds(5), .awake);
            }
            try std.testing.expect(srv_state.saw_reply.load(.acquire));

            if (mode == .http) {
                client.stop();
                srv_state.stop.store(true, .release);
            } else {
                srv_state.stop.store(true, .release);
                client.stop();
            }
            if (std.Io.net.IpAddress.parse("127.0.0.1", port)) |wake_addr| {
                if (wake_addr.connect(io, .{ .mode = .stream })) |s| s.close(io) else |_| {}
            } else |_| {}
            th.join();

            if (mode == .http) {
                try std.testing.expect(srv_state.saw_conn_id.load(.acquire));
                try std.testing.expect(srv_state.saw_delete.load(.acquire));
            }
        }
    }.property, .{ .trials = 4 });
}

test "RemoteClient HTTP falls back to passive chunked SSE on 405 and delivers live events immediately" {
    try prop.check({}, struct {
        fn property(_: void, _: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
            var listener = try addr.listen(io, .{ .reuse_address = true });
            defer listener.deinit(io);
            const port = listener.socket.address.getPort();

            const PassiveServer = struct {
                io: std.Io,
                listener: *std.Io.net.Server,
                stop: std.atomic.Value(bool) = .init(false),
                saw_auth: std.atomic.Value(bool) = .init(false),

                fn run(st: *@This()) void {
                    var handled: usize = 0;
                    while (handled < 2 and !st.stop.load(.acquire)) {
                        var stream = st.listener.accept(st.io) catch return;
                        defer stream.close(st.io);
                        var rbuf: [4096]u8 = undefined;
                        var wbuf: [4096]u8 = undefined;
                        var sr = stream.reader(st.io, &rbuf);
                        var sw = stream.writer(st.io, &wbuf);
                        var http_srv = std.http.Server.init(&sr.interface, &sw.interface);
                        var req = http_srv.receiveHead() catch continue;
                        handled += 1;

                        var it = req.iterateHeaders();
                        while (it.next()) |h| {
                            if (std.ascii.eqlIgnoreCase(h.name, "authorization") and
                                std.mem.eql(u8, h.value, "Bearer pass-tok"))
                            {
                                st.saw_auth.store(true, .release);
                            }
                        }

                        if (req.head.method == .POST) {
                            var tbuf: [1024]u8 = undefined;
                            const br = req.readerExpectNone(&tbuf);
                            var discard_buf: [1024]u8 = undefined;
                            _ = br.readSliceShort(&discard_buf) catch 0;
                            req.respond("{\"detail\":\"Method Not Allowed\"}", .{
                                .status = .method_not_allowed,
                                .keep_alive = false,
                                .extra_headers = &.{.{ .name = "content-type", .value = "application/json" }},
                            }) catch return;
                        } else if (req.head.method == .GET) {
                            const ev_payload = "data: {\"seq\":1,\"event\":\"chunk\",\"text\":\"live-sse\"}\n\n";
                            var hdr_buf: [256]u8 = undefined;
                            const wire = std.fmt.bufPrint(
                                &hdr_buf,
                                "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream; charset=utf-8\r\ntransfer-encoding: chunked\r\n\r\n{x}\r\n{s}\r\n",
                                .{ ev_payload.len, ev_payload },
                            ) catch return;
                            sw.interface.writeAll(wire) catch return;
                            sw.interface.flush() catch return;
                            // Keep stream open without closing to verify immediate streaming delivery.
                            while (!st.stop.load(.acquire)) {
                                std.Io.sleep(st.io, .fromMilliseconds(10), .awake) catch break;
                            }
                        }
                    }
                }
            };

            var srv: PassiveServer = .{ .io = io, .listener = &listener };
            const th = try std.Thread.spawn(.{}, PassiveServer.run, .{&srv});

            var capture: TestCaptureSink = .{};
            defer capture.deinit(gpa);

            const url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}/events?history=0", .{port});
            defer gpa.free(url);

            const client = try RemoteClient.start(gpa, io, capture.sink(), .{
                .kind = .http,
                .url = url,
                .auth_token = "pass-tok",
            });
            defer client.deinit();

            var waited: usize = 0;
            while (waited < 400 and capture.count(io) == 0) : (waited += 1) {
                try std.Io.sleep(io, .fromMilliseconds(5), .awake);
            }

            try std.testing.expect(srv.saw_auth.load(.acquire));
            try std.testing.expect(client.isConnected());
            try std.testing.expect(capture.contains(io, "\"live-sse\""));

            srv.stop.store(true, .release);
            client.stop();
            th.join();
        }
    }.property, .{ .trials = 1 });
}

test "RemoteClient HTTP handles POST-only 405 GET, SSE reconnect without re-initializing, and 404 session expiry" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;
            const post_only = smith.value(bool);

            const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
            var listener = try addr.listen(io, .{ .reuse_address = true });
            defer listener.deinit(io);
            const port = listener.socket.address.getPort();

            const LifecycleServer = struct {
                io: std.Io,
                listener: *std.Io.net.Server,
                post_only: bool,
                stop: std.atomic.Value(bool) = .init(false),
                close_sse: std.atomic.Value(bool) = .init(false),
                init_count: std.atomic.Value(u32) = .init(0),
                get_count: std.atomic.Value(u32) = .init(0),
                saw_resume_id: std.atomic.Value(bool) = .init(false),
                saw_session_hdr: std.atomic.Value(bool) = .init(false),

                fn run(st: *@This()) void {
                    while (!st.stop.load(.acquire)) {
                        var stream = st.listener.accept(st.io) catch return;
                        defer stream.close(st.io);
                        if (st.stop.load(.acquire)) return;

                        var rbuf: [4096]u8 = undefined;
                        var wbuf: [4096]u8 = undefined;
                        var sr = stream.reader(st.io, &rbuf);
                        var sw = stream.writer(st.io, &wbuf);
                        var http_srv = std.http.Server.init(&sr.interface, &sw.interface);
                        var req = http_srv.receiveHead() catch continue;

                        var has_sess = false;
                        var has_last_id = false;
                        var it = req.iterateHeaders();
                        while (it.next()) |h| {
                            if (std.ascii.eqlIgnoreCase(h.name, "acp-session-id") and
                                std.mem.eql(u8, h.value, "sess-1"))
                            {
                                has_sess = true;
                            }
                            if (std.ascii.eqlIgnoreCase(h.name, "last-event-id") and
                                std.mem.eql(u8, h.value, "ev-1"))
                            {
                                has_last_id = true;
                            }
                        }
                        if (has_sess) st.saw_session_hdr.store(true, .release);
                        if (has_last_id) st.saw_resume_id.store(true, .release);

                        if (req.head.method == .POST) {
                            var tbuf: [1024]u8 = undefined;
                            const br = req.readerExpectNone(&tbuf);
                            var body_buf: [1024]u8 = undefined;
                            const n = br.readSliceShort(&body_buf) catch 0;
                            if (std.mem.indexOf(u8, body_buf[0..n], "\"initialize\"") != null) {
                                _ = st.init_count.fetchAdd(1, .acq_rel);
                                const hdrs = [_]std.http.Header{
                                    .{ .name = "content-type", .value = "application/json" },
                                    .{ .name = "Acp-Session-Id", .value = "sess-1" },
                                };
                                req.respond("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":2}}", .{
                                    .status = .ok,
                                    .keep_alive = false,
                                    .extra_headers = &hdrs,
                                }) catch return;
                            } else {
                                req.respond("", .{ .status = .accepted, .keep_alive = false }) catch return;
                            }
                        } else if (req.head.method == .GET) {
                            const g = st.get_count.fetchAdd(1, .acq_rel) + 1;
                            if (st.post_only) {
                                req.respond("", .{ .status = .method_not_allowed, .keep_alive = false }) catch return;
                            } else if (g == 1) {
                                sw.interface.writeAll(
                                    "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\nconnection: close\r\n\r\n" ++
                                        "id: ev-1\ndata: [{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_thought_chunk\",\"content\":{\"type\":\"text\",\"text\":\"t1\"}}}}]\n\n",
                                ) catch return;
                                sw.interface.flush() catch return;
                            } else if (g == 2) {
                                req.respond("", .{ .status = .not_found, .keep_alive = false }) catch return;
                            } else {
                                sw.interface.writeAll(
                                    "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\nconnection: close\r\n\r\n" ++
                                        "id: ev-2\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"replay_complete\"}}}\n\n",
                                ) catch return;
                                sw.interface.flush() catch return;
                                while (!st.close_sse.load(.acquire) and !st.stop.load(.acquire)) {
                                    std.Io.sleep(st.io, .fromMilliseconds(10), .awake) catch break;
                                }
                            }
                        } else if (req.head.method == .DELETE) {
                            req.respond("", .{ .status = .no_content, .keep_alive = false }) catch return;
                        }
                    }
                }
            };

            var srv: LifecycleServer = .{ .io = io, .listener = &listener, .post_only = post_only };
            const th = try std.Thread.spawn(.{}, LifecycleServer.run, .{&srv});

            var capture: TestCaptureSink = .{};
            defer capture.deinit(gpa);

            const url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}/acp", .{port});
            defer gpa.free(url);

            const client = try RemoteClient.start(gpa, io, capture.sink(), .{
                .kind = .http,
                .url = url,
            });
            defer client.deinit();

            if (post_only) {
                var waited: usize = 0;
                while (waited < 200 and srv.get_count.load(.acquire) == 0) : (waited += 1) {
                    try std.Io.sleep(io, .fromMilliseconds(5), .awake);
                }
                try std.Io.sleep(io, .fromMilliseconds(60), .awake);
                try std.testing.expect(client.isConnected());
                try std.testing.expectEqual(@as(u32, 1), srv.init_count.load(.acquire));
                try std.testing.expectEqual(@as(u32, 1), srv.get_count.load(.acquire));
            } else {
                var waited: usize = 0;
                while (waited < 700 and !capture.contains(io, "replay_complete")) : (waited += 1) {
                    try std.Io.sleep(io, .fromMilliseconds(5), .awake);
                }
                try std.testing.expect(srv.saw_session_hdr.load(.acquire));
                try std.testing.expect(srv.saw_resume_id.load(.acquire));
                try std.testing.expectEqual(@as(u32, 2), srv.init_count.load(.acquire));
                try std.testing.expect(capture.contains(io, "replay_complete"));
            }

            srv.close_sse.store(true, .release);
            client.stop();
            srv.stop.store(true, .release);
            if (std.Io.net.IpAddress.parse("127.0.0.1", port)) |wake_addr| {
                if (wake_addr.connect(io, .{ .mode = .stream })) |s| s.close(io) else |_| {}
            } else |_| {}
            th.join();
        }
    }.property, .{ .trials = 2 });
}
