const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const acp = @import("../acp/mod.zig");
const store_mod = @import("store.zig");

pub const ConfigStore = store_mod.ConfigStore;
pub const RuntimeStatus = store_mod.RuntimeStatus;
pub const StatusSnapshot = store_mod.StatusSnapshot;
pub const PendingActions = store_mod.PendingActions;

pub const ConfigServerOptions = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 4173,
    fallback_ephemeral: bool = true,
    static_dir: ?[]const u8 = null,
};

const max_concurrent_workers: u32 = 16;
const max_keep_alive_requests: usize = 16;

const cors_headers = [_]std.http.Header{
    .{ .name = "Access-Control-Allow-Origin", .value = "*" },
    .{ .name = "Access-Control-Allow-Methods", .value = "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS" },
    .{ .name = "Access-Control-Allow-Headers", .value = "Content-Type" },
};

const json_api_headers = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "application/json; charset=utf-8" },
    .{ .name = "Cache-Control", .value = "no-store" },
    .{ .name = "Access-Control-Allow-Origin", .value = "*" },
    .{ .name = "Access-Control-Allow-Methods", .value = "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS" },
    .{ .name = "Access-Control-Allow-Headers", .value = "Content-Type" },
};

const toml_api_headers = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "application/toml; charset=utf-8" },
    .{ .name = "Cache-Control", .value = "no-store" },
    .{ .name = "Access-Control-Allow-Origin", .value = "*" },
    .{ .name = "Access-Control-Allow-Methods", .value = "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS" },
    .{ .name = "Access-Control-Allow-Headers", .value = "Content-Type" },
};

const embedded_index_html = @embedFile("ui/index.html");
const embedded_styles_css = @embedFile("ui/styles.css");
const embedded_app_js = @embedFile("ui/app.js");

fn embeddedAssetForPath(rel_path: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, rel_path, "index.html")) return embedded_index_html;
    if (std.mem.eql(u8, rel_path, "styles.css")) return embedded_styles_css;
    if (std.mem.eql(u8, rel_path, "app.js")) return embedded_app_js;
    return null;
}

const ConnCtx = struct {
    srv: *ConfigServer,
    stream: std.Io.net.Stream,
};

fn normalizeHost(raw_host: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, raw_host, " \t\r\n");
    if (trimmed.len == 0 or std.ascii.eqlIgnoreCase(trimmed, "localhost")) {
        return "127.0.0.1";
    }
    return trimmed;
}

fn wakeupHost(bound_host: []const u8) []const u8 {
    if (std.mem.eql(u8, bound_host, "0.0.0.0")) return "127.0.0.1";
    if (std.mem.eql(u8, bound_host, "::")) return "::1";
    return bound_host;
}

pub const ConfigServer = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    store: *ConfigStore,
    listener: std.Io.net.Server,
    host: []u8,
    port: u16,
    static_dir: ?[]u8,
    stop_requested: std.atomic.Value(bool) = .init(false),
    active_workers: std.atomic.Value(u32) = .init(0),
    streams_mutex: std.Io.Mutex = .init,
    active_streams: [max_concurrent_workers + 1]?std.Io.net.Stream = @splat(null),
    thread: ?std.Thread = null,

    pub fn start(
        gpa: std.mem.Allocator,
        io: std.Io,
        store: *ConfigStore,
        options: ConfigServerOptions,
    ) !*ConfigServer {
        const host_norm = normalizeHost(options.host);
        const host_copy = try gpa.dupe(u8, host_norm);
        errdefer gpa.free(host_copy);

        const listener = blk: {
            const addr = try std.Io.net.IpAddress.parse(host_norm, options.port);
            break :blk addr.listen(io, .{ .reuse_address = true }) catch |err| {
                if (err == error.AddressInUse and options.fallback_ephemeral and options.port != 0) {
                    const ephem = try std.Io.net.IpAddress.parse(host_norm, 0);
                    break :blk try ephem.listen(io, .{ .reuse_address = true });
                }
                return err;
            };
        };
        errdefer {
            var l = listener;
            l.deinit(io);
        }

        const bound_port = listener.socket.address.getPort();
        const static_dir = resolveStaticDirAlloc(gpa, io, options.static_dir);
        errdefer if (static_dir) |d| gpa.free(d);

        const srv = try gpa.create(ConfigServer);
        errdefer gpa.destroy(srv);

        srv.* = .{
            .gpa = gpa,
            .io = io,
            .store = store,
            .listener = listener,
            .host = host_copy,
            .port = bound_port,
            .static_dir = static_dir,
        };
        srv.thread = try std.Thread.spawn(.{}, acceptLoop, .{srv});
        return srv;
    }

    pub fn urlAlloc(self: *const ConfigServer, gpa: std.mem.Allocator) ![]u8 {
        const connect_host = wakeupHost(self.host);
        if (std.mem.indexOfScalar(u8, connect_host, ':') != null) {
            return std.fmt.allocPrint(gpa, "http://[{s}]:{d}", .{ connect_host, self.port });
        }
        return std.fmt.allocPrint(gpa, "http://{s}:{d}", .{ connect_host, self.port });
    }

    pub fn stop(self: *ConfigServer) void {
        if (!self.stop_requested.swap(true, .seq_cst)) {
            if (std.Io.net.IpAddress.parse(wakeupHost(self.host), self.port)) |addr| {
                if (addr.connect(self.io, .{ .mode = .stream })) |s| {
                    s.close(self.io);
                } else |_| {}
            } else |_| {}
        }
        self.shutdownActiveStreams();
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
        while (self.active_workers.load(.seq_cst) > 0) {
            std.Io.sleep(self.io, .fromMilliseconds(1), .awake) catch break;
        }
    }

    fn registerActiveStream(self: *ConfigServer, stream: std.Io.net.Stream) ?usize {
        self.streams_mutex.lockUncancelable(self.io);
        defer self.streams_mutex.unlock(self.io);
        if (self.stop_requested.load(.seq_cst)) return null;
        for (&self.active_streams, 0..) |*slot, i| {
            if (slot.* == null) {
                slot.* = stream;
                return i;
            }
        }
        return null;
    }

    fn unregisterActiveStream(self: *ConfigServer, slot: usize) void {
        self.streams_mutex.lockUncancelable(self.io);
        defer self.streams_mutex.unlock(self.io);
        self.active_streams[slot] = null;
    }

    fn shutdownActiveStreams(self: *ConfigServer) void {
        self.streams_mutex.lockUncancelable(self.io);
        defer self.streams_mutex.unlock(self.io);
        for (self.active_streams) |stream_opt| {
            if (stream_opt) |s| {
                s.shutdown(self.io, .both) catch {};
            }
        }
    }

    pub fn deinit(self: *ConfigServer) void {
        self.stop();
        self.listener.deinit(self.io);
        if (self.static_dir) |d| self.gpa.free(d);
        self.gpa.free(self.host);
        self.gpa.destroy(self);
    }

    fn acceptLoop(self: *ConfigServer) void {
        while (!self.stop_requested.load(.seq_cst)) {
            var stream = self.listener.accept(self.io) catch |err| {
                if (self.stop_requested.load(.seq_cst)) break;
                switch (err) {
                    error.ConnectionAborted, error.SocketNotListening, error.Canceled => break,
                    else => continue,
                }
            };
            if (self.stop_requested.load(.seq_cst)) {
                stream.close(self.io);
                break;
            }

            if (self.active_workers.load(.seq_cst) < max_concurrent_workers) {
                if (self.gpa.create(ConnCtx)) |ctx| {
                    ctx.* = .{ .srv = self, .stream = stream };
                    _ = self.active_workers.fetchAdd(1, .seq_cst);
                    if (std.Thread.spawn(.{}, connectionWorker, .{ctx})) |th| {
                        th.detach();
                        continue;
                    } else |_| {
                        _ = self.active_workers.fetchSub(1, .seq_cst);
                        self.gpa.destroy(ctx);
                    }
                } else |_| {}
            }

            defer stream.close(self.io);
            self.handleConnection(&stream);
        }
    }

    fn connectionWorker(ctx: *ConnCtx) void {
        const srv = ctx.srv;
        var stream = ctx.stream;
        srv.gpa.destroy(ctx);
        defer _ = srv.active_workers.fetchSub(1, .seq_cst);
        defer stream.close(srv.io);
        srv.handleConnection(&stream);
    }

    fn handleConnection(self: *ConfigServer, stream: *std.Io.net.Stream) void {
        const slot = self.registerActiveStream(stream.*) orelse return;
        defer self.unregisterActiveStream(slot);

        var r_buf: [8192]u8 = undefined;
        var w_buf: [8192]u8 = undefined;
        var net_reader = stream.reader(self.io, &r_buf);
        var net_writer = stream.writer(self.io, &w_buf);
        var http_server = std.http.Server.init(&net_reader.interface, &net_writer.interface);

        var req_count: usize = 0;
        while (req_count < max_keep_alive_requests and !self.stop_requested.load(.seq_cst)) : (req_count += 1) {
            var req = http_server.receiveHead() catch break;
            const keep_alive = req.head.keep_alive and
                (req_count + 1 < max_keep_alive_requests) and
                !self.stop_requested.load(.seq_cst);
            if (!self.dispatchRequest(&req, keep_alive)) break;
            if (!keep_alive) break;
        }
    }

    fn dispatchRequest(self: *ConfigServer, req: *std.http.Server.Request, keep_alive: bool) bool {
        const method = req.head.method;

        var target_buf: [2048]u8 = undefined;
        if (req.head.target.len > target_buf.len) {
            respondJsonError(req, .uri_too_long, "URI too long", null, false);
            return false;
        }
        @memcpy(target_buf[0..req.head.target.len], req.head.target);
        const target = target_buf[0..req.head.target.len];
        const q_idx = std.mem.indexOfAny(u8, target, "?#") orelse target.len;
        const hash_idx = std.mem.indexOfScalar(u8, target, '#') orelse target.len;
        const path = target[0..q_idx];
        const query = if (q_idx < hash_idx and target[q_idx] == '?') target[q_idx + 1 .. hash_idx] else "";

        if (method == .OPTIONS) {
            req.respond("", .{
                .status = .no_content,
                .keep_alive = keep_alive,
                .extra_headers = &cors_headers,
            }) catch return false;
            return true;
        }

        if (std.mem.eql(u8, path, "/api/health")) {
            if (method != .GET and method != .HEAD) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            const rev = self.store.getRevision(self.io);
            var hbuf: [256]u8 = undefined;
            const payload = std.fmt.bufPrint(
                &hbuf,
                "{{\"status\":\"ok\",\"host\":\"{s}\",\"port\":{d},\"revision\":{d}}}",
                .{ self.host, self.port, rev },
            ) catch return false;
            return respondJsonOk(req, payload, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/status")) {
            if (method != .GET and method != .HEAD) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            const json = self.store.getStatusJsonAlloc(self.gpa, self.io) catch {
                respondJsonError(req, .internal_server_error, "Failed to serialize status", null, false);
                return false;
            };
            defer self.gpa.free(json);
            return respondJsonOk(req, json, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/config") or std.mem.eql(u8, path, "/api/settings")) {
            if (method == .GET or method == .HEAD) {
                return self.respondConfigEnvelope(req, keep_alive);
            }
            if (method == .PUT or method == .PATCH or method == .POST) {
                const body = readRequestBodyAlloc(self.gpa, req) catch |err| {
                    switch (err) {
                        error.StreamTooLong => respondJsonError(req, .payload_too_large, "Payload too large", null, false),
                        else => respondJsonError(req, .bad_request, "Failed to read request body", null, false),
                    }
                    return false;
                };
                defer self.gpa.free(body);

                const replace_all = (method == .PUT);
                self.store.applyStructuredJson(self.gpa, self.io, body, replace_all) catch {
                    respondJsonError(req, .bad_request, "Invalid configuration JSON", null, keep_alive);
                    return true;
                };
                return self.respondConfigEnvelope(req, keep_alive);
            }
            respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
            return true;
        }

        if (std.mem.eql(u8, path, "/api/config/toml")) {
            return self.handleConfigFileRoute(req, method, core.settings.primary_file_name, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/config/reload")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            discardRequestBody(self.gpa, req);
            var diag: core.toml.Diagnostic = .{};
            self.store.reloadFromDisk(self.io, &diag) catch {
                const msg = if (diag.message.len > 0) diag.message else "Failed to reload TOML configuration";
                respondJsonError(req, .bad_request, msg, if (diag.line > 0) diag.line else null, keep_alive);
                return true;
            };
            return self.respondConfigEnvelope(req, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/config/reset") or std.mem.eql(u8, path, "/api/settings/reset")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            discardRequestBody(self.gpa, req);
            var diag: core.toml.Diagnostic = .{};
            self.store.resetPrimaryToDefault(self.io, &diag) catch {
                respondJsonError(req, .internal_server_error, "Failed to reset configuration", null, false);
                return false;
            };
            return self.respondConfigEnvelope(req, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/config/files")) {
            if (method != .GET and method != .HEAD) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            const json = self.store.listFilesJsonAlloc(self.gpa, self.io) catch {
                respondJsonError(req, .internal_server_error, "Failed to list configuration files", null, false);
                return false;
            };
            defer self.gpa.free(json);
            return respondJsonOk(req, json, keep_alive);
        }

        if (std.mem.startsWith(u8, path, "/api/config/files/")) {
            const raw_tail = path["/api/config/files/".len..];
            var rel_buf: [core.settings.path_capacity + 16]u8 = undefined;
            const rel_path = decodeRelativeConfigPath(raw_tail, &rel_buf) orelse {
                respondJsonError(req, .bad_request, "Invalid relative .toml file path", null, keep_alive);
                return true;
            };
            return self.handleConfigFileRoute(req, method, rel_path, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/runtime/emotion") or std.mem.eql(u8, path, "/api/preview/emotion")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            const body = readRequestBodyAlloc(self.gpa, req) catch {
                respondJsonError(req, .bad_request, "Failed to read request body", null, false);
                return false;
            };
            defer self.gpa.free(body);

            const EmotionPayload = struct {
                emotion: []const u8,
            };
            const parsed = std.json.parseFromSlice(EmotionPayload, self.gpa, body, .{
                .ignore_unknown_fields = true,
            }) catch {
                respondJsonError(req, .bad_request, "Invalid emotion JSON", null, keep_alive);
                return true;
            };
            defer parsed.deinit();

            const emo = parseEmotionToken(parsed.value.emotion) orelse {
                respondJsonError(req, .bad_request, "Unknown emotion", null, keep_alive);
                return true;
            };

            self.store.queueEmotion(self.io, emo);
            var ebuf: [96]u8 = undefined;
            const resp = std.fmt.bufPrint(&ebuf, "{{\"ok\":true,\"emotion\":\"{s}\"}}", .{emo.toName()}) catch return false;
            return respondJsonOk(req, resp, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/runtime/reset-view")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            discardRequestBody(self.gpa, req);
            self.store.queueResetView(self.io) catch {
                respondJsonError(req, .internal_server_error, "Failed to reset view", null, false);
                return false;
            };
            return self.respondConfigEnvelope(req, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/runtime/shutdown")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            discardRequestBody(self.gpa, req);
            self.store.queueShutdown(self.io);
            return respondJsonOk(req, "{\"ok\":true,\"shutting_down\":true}", keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/acp/ingest")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            const body = readRequestBodyWithLimitAlloc(self.gpa, req, 8 * 1024 * 1024) catch |err| {
                switch (err) {
                    error.StreamTooLong => respondJsonError(req, .payload_too_large, "Payload too large", null, false),
                    else => respondJsonError(req, .bad_request, "Failed to read request body", null, false),
                }
                return false;
            };
            defer self.gpa.free(body);

            const count = self.store.ingestAcpPayload(self.gpa, self.io, body) catch |err| {
                switch (err) {
                    error.AcpInboxUnavailable => respondJsonError(req, .service_unavailable, "ACP inbox unavailable", null, keep_alive),
                    else => respondJsonError(req, .bad_request, "Invalid JSON-RPC ACP payload", null, keep_alive),
                }
                return true;
            };
            var abuf: [96]u8 = undefined;
            const resp = std.fmt.bufPrint(&abuf, "{{\"ok\":true,\"queued\":{d}}}", .{count}) catch return false;
            return respondJsonOk(req, resp, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/tts/test")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            const body = readRequestBodyWithLimitAlloc(self.gpa, req, 4096) catch |err| {
                switch (err) {
                    error.StreamTooLong => respondJsonError(req, .payload_too_large, "Payload too large", null, false),
                    else => respondJsonError(req, .bad_request, "Failed to read request body", null, false),
                }
                return false;
            };
            defer self.gpa.free(body);

            var sample_text: []const u8 = "Hello! Testing puppet voice output.";
            const TtsTestPayload = struct {
                text: ?[]const u8 = null,
            };
            var parsed_opt: ?std.json.Parsed(TtsTestPayload) = null;
            defer if (parsed_opt) |p| p.deinit();
            if (std.mem.trim(u8, body, " \t\r\n").len > 0) {
                parsed_opt = std.json.parseFromSlice(TtsTestPayload, self.gpa, body, .{
                    .ignore_unknown_fields = true,
                }) catch {
                    respondJsonError(req, .bad_request, "Invalid TTS test JSON", null, keep_alive);
                    return true;
                };
                if (parsed_opt.?.value.text) |t| {
                    const trimmed = std.mem.trim(u8, t, " \t\r\n");
                    if (trimmed.len > 0) sample_text = trimmed;
                }
            }
            self.store.queueTtsTest(self.io, sample_text);
            return respondJsonOk(req, "{\"ok\":true}", keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/acp/reset")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            discardRequestBody(self.gpa, req);
            self.store.queueAcpReset(self.io);
            return respondJsonOk(req, "{\"ok\":true}", keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/avatars")) {
            if (method == .GET or method == .HEAD) {
                return self.respondAvatarsEnvelope(req, keep_alive);
            }
            if (method == .DELETE) {
                discardRequestBody(self.gpa, req);
                var id_buf: [512]u8 = undefined;
                const avatar_id = decodeQueryParam(query, "id", &id_buf) orelse {
                    respondJsonError(req, .bad_request, "Missing avatar id parameter", null, keep_alive);
                    return true;
                };
                self.store.deleteAvatar(self.gpa, self.io, avatar_id) catch |err| {
                    switch (err) {
                        error.CannotDeleteBuiltinAvatar => respondJsonError(req, .bad_request, "Cannot delete built-in avatar", null, keep_alive),
                        error.AvatarNotFound => respondJsonError(req, .not_found, "Avatar not found", null, keep_alive),
                        else => respondJsonError(req, .bad_request, "Invalid avatar identifier", null, keep_alive),
                    }
                    return true;
                };
                return self.respondAvatarsEnvelope(req, keep_alive);
            }
            respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
            return true;
        }

        if (std.mem.eql(u8, path, "/api/avatars/thumb")) {
            if (method != .GET and method != .HEAD) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            var id_buf: [512]u8 = undefined;
            const avatar_id = decodeQueryParam(query, "id", &id_buf) orelse {
                respondJsonError(req, .bad_request, "Missing avatar id parameter", null, keep_alive);
                return true;
            };
            var thumb = self.store.getAvatarThumbnailAlloc(self.gpa, self.io, avatar_id) catch |err| {
                switch (err) {
                    error.AvatarNotFound => respondJsonError(req, .not_found, "Avatar not found", null, keep_alive),
                    else => respondJsonError(req, .internal_server_error, "Failed rendering avatar preview", null, false),
                }
                return err == error.AvatarNotFound;
            };
            defer thumb.deinit(self.gpa);

            const headers = [_]std.http.Header{
                .{ .name = "Content-Type", .value = thumb.mime },
                .{ .name = "Cache-Control", .value = "no-cache" },
                .{ .name = "Access-Control-Allow-Origin", .value = "*" },
            };
            req.respond(thumb.bytes, .{
                .status = .ok,
                .keep_alive = keep_alive,
                .extra_headers = &headers,
            }) catch return false;
            return true;
        }

        if (std.mem.eql(u8, path, "/api/avatars/select")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            const body = readRequestBodyAlloc(self.gpa, req) catch {
                respondJsonError(req, .bad_request, "Failed to read request body", null, false);
                return false;
            };
            defer self.gpa.free(body);

            const SelectPayload = struct {
                id: []const u8,
            };
            const parsed = std.json.parseFromSlice(SelectPayload, self.gpa, body, .{
                .ignore_unknown_fields = true,
            }) catch {
                respondJsonError(req, .bad_request, "Invalid select JSON", null, keep_alive);
                return true;
            };
            defer parsed.deinit();

            self.store.selectAvatarById(self.gpa, self.io, parsed.value.id) catch |err| {
                switch (err) {
                    error.AvatarNotFound => respondJsonError(req, .not_found, "Avatar not found", null, keep_alive),
                    else => respondJsonError(req, .bad_request, "Failed selecting avatar", null, keep_alive),
                }
                return true;
            };
            return self.respondAvatarsEnvelope(req, keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/avatars/upload")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            var name_buf: [256]u8 = undefined;
            const upload_name = decodeQueryParam(query, "name", &name_buf) orelse {
                respondJsonError(req, .bad_request, "Missing upload filename parameter", null, keep_alive);
                return true;
            };
            const body = readRequestBodyWithLimitAlloc(self.gpa, req, 128 * 1024 * 1024) catch |err| {
                switch (err) {
                    error.StreamTooLong => respondJsonError(req, .payload_too_large, "Avatar upload exceeds 128 MiB limit", null, false),
                    else => respondJsonError(req, .bad_request, "Failed reading upload body", null, false),
                }
                return false;
            };
            defer self.gpa.free(body);

            self.store.uploadAvatarArchiveOrVrm(self.gpa, self.io, upload_name, body) catch |err| {
                const msg = switch (err) {
                    error.InvalidVrmBinary => "Invalid VRM or GLB binary header",
                    error.NoAvatarModelInArchive => "ZIP archive contains no .model3.json or .vrm/.glb file",
                    error.UnsupportedAvatarUploadFormat => "Upload a .vrm, .glb, or Live2D .zip archive",
                    error.ArchiveTooLarge => "Extracted archive exceeds size limit",
                    else => "Failed storing uploaded avatar",
                };
                respondJsonError(req, .bad_request, msg, null, keep_alive);
                return true;
            };
            return self.respondAvatarsEnvelope(req, keep_alive);
        }

        if (std.mem.startsWith(u8, path, "/api/avatars/folder/")) {
            if (method != .PUT) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            const tail = path["/api/avatars/folder/".len..];
            const slash_idx = std.mem.indexOfScalar(u8, tail, '/') orelse {
                respondJsonError(req, .bad_request, "Expected /api/avatars/folder/<slug>/<path>", null, keep_alive);
                return true;
            };
            var slug_buf: [128]u8 = undefined;
            var rel_buf: [512]u8 = undefined;
            const slug = percentDecodeSlice(tail[0..slash_idx], &slug_buf, false) orelse {
                respondJsonError(req, .bad_request, "Invalid folder slug", null, keep_alive);
                return true;
            };
            const rel_path = percentDecodeSlice(tail[slash_idx + 1 ..], &rel_buf, false) orelse {
                respondJsonError(req, .bad_request, "Invalid relative file path", null, keep_alive);
                return true;
            };
            const body = readRequestBodyWithLimitAlloc(self.gpa, req, 64 * 1024 * 1024) catch |err| {
                switch (err) {
                    error.StreamTooLong => respondJsonError(req, .payload_too_large, "File exceeds 64 MiB limit", null, false),
                    else => respondJsonError(req, .bad_request, "Failed reading file body", null, false),
                }
                return false;
            };
            defer self.gpa.free(body);

            self.store.uploadAvatarFolderFile(self.gpa, self.io, slug, rel_path, body) catch {
                respondJsonError(req, .bad_request, "Rejected unsafe folder upload path", null, keep_alive);
                return true;
            };
            return respondJsonOk(req, "{\"ok\":true}", keep_alive);
        }

        if (std.mem.eql(u8, path, "/api/avatars/finalize-folder")) {
            if (method != .POST) {
                respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
                return true;
            }
            discardRequestBody(self.gpa, req);
            var slug_buf: [128]u8 = undefined;
            const slug = decodeQueryParam(query, "slug", &slug_buf) orelse {
                respondJsonError(req, .bad_request, "Missing slug parameter", null, keep_alive);
                return true;
            };
            self.store.finalizeAvatarFolder(self.gpa, self.io, slug) catch |err| {
                const msg = switch (err) {
                    error.NoLive2dModelJsonInFolder => "Uploaded folder contains no .model3.json file",
                    else => "Failed finalizing Live2D folder upload",
                };
                respondJsonError(req, .bad_request, msg, null, keep_alive);
                return true;
            };
            return self.respondAvatarsEnvelope(req, keep_alive);
        }

        if (std.mem.startsWith(u8, path, "/api/")) {
            respondJsonError(req, .not_found, "API route not found", null, keep_alive);
            return true;
        }

        if (method != .GET and method != .HEAD) {
            respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
            return true;
        }

        return self.serveStaticAsset(req, path, keep_alive);
    }

    fn handleConfigFileRoute(
        self: *ConfigServer,
        req: *std.http.Server.Request,
        method: std.http.Method,
        rel_path: []const u8,
        keep_alive: bool,
    ) bool {
        if (method == .GET or method == .HEAD) {
            const bytes = self.store.readFileAlloc(self.gpa, self.io, rel_path) catch |err| {
                switch (err) {
                    error.InvalidRelativeTomlPath => respondJsonError(req, .bad_request, "Invalid relative .toml file path", null, keep_alive),
                    error.FileNotFound => respondJsonError(req, .not_found, "Configuration file not found", null, keep_alive),
                    else => respondJsonError(req, .internal_server_error, "Failed reading configuration file", null, false),
                }
                return err == error.InvalidRelativeTomlPath or err == error.FileNotFound;
            };
            defer self.gpa.free(bytes);
            req.respond(bytes, .{
                .status = .ok,
                .keep_alive = keep_alive,
                .extra_headers = &toml_api_headers,
            }) catch return false;
            return true;
        }

        if (method == .PUT) {
            const body = readRequestBodyAlloc(self.gpa, req) catch |err| {
                switch (err) {
                    error.StreamTooLong => respondJsonError(req, .payload_too_large, "Payload too large", null, false),
                    else => respondJsonError(req, .bad_request, "Failed to read request body", null, false),
                }
                return false;
            };
            defer self.gpa.free(body);

            var diag: core.toml.Diagnostic = .{};
            self.store.writeFile(self.io, rel_path, body, &diag) catch {
                const msg = if (diag.message.len > 0) diag.message else "Invalid TOML configuration";
                respondJsonError(req, .bad_request, msg, if (diag.line > 0) diag.line else null, keep_alive);
                return true;
            };
            return self.respondConfigEnvelope(req, keep_alive);
        }

        if (method == .DELETE) {
            discardRequestBody(self.gpa, req);
            var diag: core.toml.Diagnostic = .{};
            self.store.deleteFile(self.io, rel_path, &diag) catch |err| {
                switch (err) {
                    error.CannotDeletePrimaryConfig, error.InvalidRelativeTomlPath => {
                        const msg = if (diag.message.len > 0) diag.message else "Cannot delete primary config.toml";
                        respondJsonError(req, .bad_request, msg, null, keep_alive);
                    },
                    error.ConfigFileStillIncluded => {
                        const msg = if (diag.message.len > 0) diag.message else "File is still referenced in includes";
                        respondJsonError(req, .conflict, msg, null, keep_alive);
                    },
                    error.FileNotFound => respondJsonError(req, .not_found, "Configuration file not found", null, keep_alive),
                    else => {
                        respondJsonError(req, .internal_server_error, "Failed deleting configuration file", null, false);
                        return false;
                    },
                }
                return true;
            };
            return self.respondConfigEnvelope(req, keep_alive);
        }

        respondJsonError(req, .method_not_allowed, "Method not allowed", null, keep_alive);
        return true;
    }

    fn respondConfigEnvelope(self: *ConfigServer, req: *std.http.Server.Request, keep_alive: bool) bool {
        const json = self.store.getConfigEnvelopeJsonAlloc(self.gpa, self.io) catch {
            respondJsonError(req, .internal_server_error, "Failed to serialize configuration", null, false);
            return false;
        };
        defer self.gpa.free(json);
        return respondJsonOk(req, json, keep_alive);
    }

    fn respondAvatarsEnvelope(self: *ConfigServer, req: *std.http.Server.Request, keep_alive: bool) bool {
        const json = self.store.listAvatarsJsonAlloc(self.gpa, self.io) catch {
            respondJsonError(req, .internal_server_error, "Failed to serialize avatars", null, false);
            return false;
        };
        defer self.gpa.free(json);
        return respondJsonOk(req, json, keep_alive);
    }

    fn serveStaticAsset(self: *ConfigServer, req: *std.http.Server.Request, path: []const u8, keep_alive: bool) bool {
        var rel_buf: [2048]u8 = undefined;
        const rel_path = sanitizeAssetPath(path, &rel_buf) orelse {
            respondJsonError(req, .forbidden, "Forbidden path", null, keep_alive);
            return true;
        };

        const is_index = std.mem.eql(u8, rel_path, "index.html");
        const is_spa_route = is_index or isSpaRoutePath(rel_path);

        if (self.static_dir) |dir_path| {
            if (std.Io.Dir.cwd().openDir(self.io, dir_path, .{})) |opened| {
                var dir = opened;
                defer dir.close(self.io);

                if (dir.readFileAlloc(self.io, rel_path, self.gpa, .limited(16 * 1024 * 1024))) |bytes| {
                    defer self.gpa.free(bytes);
                    const mime = mimeTypeForPath(rel_path);
                    const cache = cacheControlForPath(rel_path);
                    const headers = [_]std.http.Header{
                        .{ .name = "Content-Type", .value = mime },
                        .{ .name = "Cache-Control", .value = cache },
                        .{ .name = "Access-Control-Allow-Origin", .value = "*" },
                    };
                    req.respond(bytes, .{
                        .status = .ok,
                        .keep_alive = keep_alive,
                        .extra_headers = &headers,
                    }) catch return false;
                    return true;
                } else |_| {}

                if (is_spa_route) {
                    if (dir.readFileAlloc(self.io, "index.html", self.gpa, .limited(4 * 1024 * 1024))) |index_bytes| {
                        defer self.gpa.free(index_bytes);
                        return respondHtml(req, index_bytes, keep_alive);
                    } else |_| {}
                }
            } else |_| {}
        }

        if (embeddedAssetForPath(rel_path)) |embedded_bytes| {
            const headers = [_]std.http.Header{
                .{ .name = "Content-Type", .value = mimeTypeForPath(rel_path) },
                .{ .name = "Cache-Control", .value = "no-cache" },
                .{ .name = "Access-Control-Allow-Origin", .value = "*" },
            };
            req.respond(embedded_bytes, .{
                .status = .ok,
                .keep_alive = keep_alive,
                .extra_headers = &headers,
            }) catch return false;
            return true;
        }

        if (is_spa_route) {
            return respondHtml(req, embedded_index_html, keep_alive);
        }
        respondJsonError(req, .not_found, "Static asset not found", null, keep_alive);
        return true;
    }
};

fn readRequestBodyWithLimitAlloc(
    gpa: std.mem.Allocator,
    req: *std.http.Server.Request,
    max_bytes: usize,
) ![]u8 {
    var body_buf: [8192]u8 = undefined;
    const body_reader = try req.readerExpectContinue(&body_buf);
    return body_reader.allocRemaining(gpa, .limited(max_bytes));
}

fn readRequestBodyAlloc(gpa: std.mem.Allocator, req: *std.http.Server.Request) ![]u8 {
    return readRequestBodyWithLimitAlloc(gpa, req, 1024 * 1024);
}

fn discardRequestBody(gpa: std.mem.Allocator, req: *std.http.Server.Request) void {
    if (readRequestBodyAlloc(gpa, req)) |b| {
        gpa.free(b);
    } else |_| {}
}

fn respondJsonOk(req: *std.http.Server.Request, payload: []const u8, keep_alive: bool) bool {
    req.respond(payload, .{
        .status = .ok,
        .keep_alive = keep_alive,
        .extra_headers = &json_api_headers,
    }) catch return false;
    return true;
}

fn respondJsonError(
    req: *std.http.Server.Request,
    status: std.http.Status,
    msg: []const u8,
    maybe_line: ?usize,
    keep_alive: bool,
) void {
    var buf: [384]u8 = undefined;
    const payload = if (maybe_line) |ln|
        std.fmt.bufPrint(
            &buf,
            "{{\"error\":{{\"message\":\"{s}\",\"code\":{d},\"line\":{d}}}}}",
            .{ msg, @backingInt(status), ln },
        ) catch "{\"error\":{\"message\":\"Error\",\"code\":400}}"
    else
        std.fmt.bufPrint(
            &buf,
            "{{\"error\":{{\"message\":\"{s}\",\"code\":{d}}}}}",
            .{ msg, @backingInt(status) },
        ) catch "{\"error\":{\"message\":\"Error\",\"code\":500}}";
    req.respond(payload, .{
        .status = status,
        .keep_alive = keep_alive,
        .extra_headers = &json_api_headers,
    }) catch {};
}

fn respondHtml(req: *std.http.Server.Request, html: []const u8, keep_alive: bool) bool {
    const headers = [_]std.http.Header{
        .{ .name = "Content-Type", .value = "text/html; charset=utf-8" },
        .{ .name = "Cache-Control", .value = "no-cache" },
    };
    req.respond(html, .{
        .status = .ok,
        .keep_alive = keep_alive,
        .extra_headers = &headers,
    }) catch return false;
    return true;
}

pub fn parseEmotionToken(raw: []const u8) ?core.avatar.Emotion {
    if (core.avatar.Emotion.fromString(raw)) |e| return e;
    if (std.ascii.eqlIgnoreCase(raw, "sleep")) return .neutral;
    return null;
}

pub fn resolveStaticDirAlloc(gpa: std.mem.Allocator, io: std.Io, configured_dir: ?[]const u8) ?[]u8 {
    if (configured_dir) |d| {
        const trimmed = std.mem.trim(u8, d, " \t\r\n");
        if (trimmed.len == 0) return null;
        return gpa.dupe(u8, trimmed) catch null;
    }
    _ = io;
    return null;
}

pub fn percentDecodeSlice(raw: []const u8, out_buf: []u8, plus_as_space: bool) ?[]const u8 {
    var out_len: usize = 0;
    var i: usize = 0;
    while (i < raw.len) {
        const ch = raw[i];
        var decoded: u8 = ch;
        if (ch == '%') {
            if (i + 2 >= raw.len) return null;
            const hi = hexDigit(raw[i + 1]) orelse return null;
            const lo = hexDigit(raw[i + 2]) orelse return null;
            decoded = (hi << 4) | lo;
            i += 3;
        } else if (plus_as_space and ch == '+') {
            decoded = ' ';
            i += 1;
        } else {
            i += 1;
        }
        if (decoded == 0) return null;
        if (out_len >= out_buf.len) return null;
        out_buf[out_len] = decoded;
        out_len += 1;
    }
    return out_buf[0..out_len];
}

pub fn decodeQueryParam(query: []const u8, key: []const u8, out_buf: []u8) ?[]const u8 {
    if (query.len == 0) return null;
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |pair| {
        if (pair.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (!std.mem.eql(u8, pair[0..eq], key)) continue;
        const val = percentDecodeSlice(pair[eq + 1 ..], out_buf, true) orelse return null;
        if (val.len == 0) return null;
        return val;
    }
    return null;
}

pub fn decodeRelativeConfigPath(raw_tail: []const u8, out_buf: []u8) ?[]const u8 {
    if (raw_tail.len == 0) return null;
    var out_len: usize = 0;
    var i: usize = 0;
    while (i < raw_tail.len) {
        const ch = raw_tail[i];
        var decoded: u8 = ch;
        if (ch == '%') {
            if (i + 2 >= raw_tail.len) return null;
            const hi = hexDigit(raw_tail[i + 1]) orelse return null;
            const lo = hexDigit(raw_tail[i + 2]) orelse return null;
            decoded = (hi << 4) | lo;
            i += 3;
        } else {
            i += 1;
        }
        if (decoded == 0 or decoded == '\\') return null;
        if (out_len >= out_buf.len) return null;
        out_buf[out_len] = decoded;
        out_len += 1;
    }
    const candidate = out_buf[0..out_len];
    core.settings.validateRelativeTomlPath(candidate) catch return null;
    return candidate;
}

pub fn sanitizeAssetPath(raw_path: []const u8, out_buf: []u8) ?[]const u8 {
    if (raw_path.len == 0 or raw_path[0] != '/') return null;

    var out_len: usize = 0;
    var i: usize = 1;
    while (i < raw_path.len) {
        const ch = raw_path[i];
        var decoded: u8 = ch;
        if (ch == '%') {
            if (i + 2 >= raw_path.len) return null;
            const hi = hexDigit(raw_path[i + 1]) orelse return null;
            const lo = hexDigit(raw_path[i + 2]) orelse return null;
            decoded = (hi << 4) | lo;
            i += 3;
        } else {
            i += 1;
        }
        if (decoded == 0 or decoded == '\\') return null;
        if (out_len >= out_buf.len) return null;
        out_buf[out_len] = decoded;
        out_len += 1;
    }

    const decoded_slice = out_buf[0..out_len];
    if (decoded_slice.len == 0) return "index.html";

    var seg_it = std.mem.splitScalar(u8, decoded_slice, '/');
    while (seg_it.next()) |seg| {
        if (std.mem.eql(u8, seg, "..") or std.mem.eql(u8, seg, ".")) {
            return null;
        }
    }

    const trimmed = std.mem.trim(u8, decoded_slice, "/");
    if (trimmed.len == 0) return "index.html";
    return trimmed;
}

fn hexDigit(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

fn isSpaRoutePath(rel_path: []const u8) bool {
    if (std.mem.eql(u8, rel_path, "index.html")) return true;
    const base = std.fs.path.basename(rel_path);
    return std.mem.indexOfScalar(u8, base, '.') == null;
}

pub fn cacheControlForPath(rel_path: []const u8) []const u8 {
    if (std.mem.eql(u8, rel_path, "index.html") or
        std.mem.eql(u8, rel_path, "styles.css") or
        std.mem.eql(u8, rel_path, "app.js"))
    {
        return "no-cache";
    }
    return "public, max-age=31536000, immutable";
}

pub fn mimeTypeForPath(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(ext, ".html")) return "text/html; charset=utf-8";
    if (std.ascii.eqlIgnoreCase(ext, ".js") or std.ascii.eqlIgnoreCase(ext, ".mjs")) return "application/javascript";
    if (std.ascii.eqlIgnoreCase(ext, ".css")) return "text/css";
    if (std.ascii.eqlIgnoreCase(ext, ".svg")) return "image/svg+xml";
    if (std.ascii.eqlIgnoreCase(ext, ".png")) return "image/png";
    if (std.ascii.eqlIgnoreCase(ext, ".jpg") or std.ascii.eqlIgnoreCase(ext, ".jpeg")) return "image/jpeg";
    if (std.ascii.eqlIgnoreCase(ext, ".webp")) return "image/webp";
    if (std.ascii.eqlIgnoreCase(ext, ".ico")) return "image/x-icon";
    if (std.ascii.eqlIgnoreCase(ext, ".json") or std.ascii.eqlIgnoreCase(ext, ".map")) return "application/json";
    if (std.ascii.eqlIgnoreCase(ext, ".toml")) return "application/toml; charset=utf-8";
    if (std.ascii.eqlIgnoreCase(ext, ".webmanifest")) return "application/manifest+json";
    if (std.ascii.eqlIgnoreCase(ext, ".woff")) return "font/woff";
    if (std.ascii.eqlIgnoreCase(ext, ".woff2")) return "font/woff2";
    if (std.ascii.eqlIgnoreCase(ext, ".wasm")) return "application/wasm";
    return "application/octet-stream";
}

const TestHttpReply = struct {
    status: std.http.Status,
    content_type: []u8,
    cache_control: []u8,
    allow_origin: []u8,
    body: []u8,

    fn deinit(self: *TestHttpReply, gpa: std.mem.Allocator) void {
        gpa.free(self.content_type);
        gpa.free(self.cache_control);
        gpa.free(self.allow_origin);
        gpa.free(self.body);
    }
};

fn testHttpRequest(
    gpa: std.mem.Allocator,
    io: std.Io,
    port: u16,
    method: std.http.Method,
    path: []const u8,
    content_type: ?[]const u8,
    payload: ?[]const u8,
) !TestHttpReply {
    const url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}{s}", .{ port, path });
    defer gpa.free(url);
    const uri = try std.Uri.parse(url);

    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();

    var req = try client.request(method, uri, .{
        .keep_alive = false,
        .headers = .{
            .content_type = if (content_type) |ct|
                .{ .override = ct }
            else if (payload != null)
                .{ .override = "application/json" }
            else
                .default,
        },
    });
    defer req.deinit();

    if (payload) |p| {
        req.transfer_encoding = .{ .content_length = p.len };
        var bw = try req.sendBodyUnflushed(&.{});
        try bw.writer.writeAll(p);
        try bw.end();
        try req.connection.?.flush();
    } else {
        try req.sendBodiless();
    }

    var response = try req.receiveHead(&.{});
    const status = response.head.status;
    const ct = try gpa.dupe(u8, response.head.content_type orelse "");
    errdefer gpa.free(ct);

    var cc_slice: []const u8 = "";
    var acao_slice: []const u8 = "";
    var hit = response.head.iterateHeaders();
    while (hit.next()) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "cache-control")) {
            cc_slice = h.value;
        } else if (std.ascii.eqlIgnoreCase(h.name, "access-control-allow-origin")) {
            acao_slice = h.value;
        }
    }
    const cc = try gpa.dupe(u8, cc_slice);
    errdefer gpa.free(cc);
    const acao = try gpa.dupe(u8, acao_slice);
    errdefer gpa.free(acao);

    var body_writer: std.Io.Writer.Allocating = .init(gpa);
    errdefer body_writer.deinit();

    if (method != .HEAD and status != .no_content) {
        var transfer_buf: [4096]u8 = undefined;
        const body_reader = response.reader(&transfer_buf);
        _ = try body_reader.streamRemaining(&body_writer.writer);
    }

    return .{
        .status = status,
        .content_type = ct,
        .cache_control = cc,
        .allow_origin = acao,
        .body = try body_writer.toOwnedSlice(),
    };
}

test "mimeTypeForPath, sanitizeAssetPath, and decodeRelativeConfigPath reject path traversal" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const exts = [_]struct { path: []const u8, mime: []const u8 }{
                .{ .path = "index.html", .mime = "text/html; charset=utf-8" },
                .{ .path = "assets/app.js", .mime = "application/javascript" },
                .{ .path = "assets/app.css", .mime = "text/css" },
                .{ .path = "config.toml", .mime = "application/toml; charset=utf-8" },
                .{ .path = "icon.png", .mime = "image/png" },
                .{ .path = "data.json", .mime = "application/json" },
                .{ .path = "mod.wasm", .mime = "application/wasm" },
                .{ .path = "blob.bin", .mime = "application/octet-stream" },
            };
            const pick = exts[smith.valueRangeAtMost(u8, 0, exts.len - 1)];
            try std.testing.expectEqualStrings(pick.mime, mimeTypeForPath(pick.path));

            var buf: [256]u8 = undefined;
            try std.testing.expectEqualStrings("index.html", sanitizeAssetPath("/", &buf).?);
            try std.testing.expect(sanitizeAssetPath("/%2e%2e/secret", &buf) == null);
            try std.testing.expectEqualStrings("conf.d/10-ui.toml", decodeRelativeConfigPath("conf.d%2F10-ui.toml", &buf).?);
            try std.testing.expect(decodeRelativeConfigPath("..%2Fevil.toml", &buf) == null);
            try std.testing.expect(decodeRelativeConfigPath("notes.txt", &buf) == null);
        }
    }.property, .{});
}

test "ConfigServer serves TOML file-set CRUD, JSON config patches, runtime actions, ACP ingest, and static files" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();

            try tmp.dir.createDirPath(io, "static/assets");
            try tmp.dir.writeFile(io, .{ .sub_path = "static/index.html", .data = "<!doctype html><html><body>UI</body></html>" });
            try tmp.dir.writeFile(io, .{ .sub_path = "static/assets/app.js", .data = "console.log(1);" });

            const cfg_dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/puppet", .{tmp.sub_path});
            defer gpa.free(cfg_dir);
            const static_dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/static", .{tmp.sub_path});
            defer gpa.free(static_dir);

            var inbox: acp.AcpInbox = .{};
            defer inbox.deinit(gpa);

            var diag: core.toml.Diagnostic = .{};
            var store = try ConfigStore.initFromDir(gpa, io, cfg_dir, true, &inbox, &diag);
            defer store.deinit();

            const srv = try ConfigServer.start(gpa, io, &store, .{
                .host = "127.0.0.1",
                .port = 0,
                .fallback_ephemeral = true,
                .static_dir = static_dir,
            });
            defer srv.deinit();

            var health = try testHttpRequest(gpa, io, srv.port, .GET, "/api/health", null, null);
            defer health.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, health.status);
            try std.testing.expectEqualStrings("*", health.allow_origin);

            var raw_toml = try testHttpRequest(gpa, io, srv.port, .GET, "/api/config/toml", null, null);
            defer raw_toml.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, raw_toml.status);
            try std.testing.expect(std.mem.indexOf(u8, raw_toml.content_type, "application/toml") != null);
            try std.testing.expect(std.mem.indexOf(u8, raw_toml.body, "[window]") != null);

            const target_width = smith.valueRangeAtMost(u16, 360, 1200);
            const dropin_body = try std.fmt.allocPrint(gpa, "[window]\nwidth = {d}\n", .{target_width});
            defer gpa.free(dropin_body);

            var put_dropin = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .PUT,
                "/api/config/files/conf.d/10-size.toml",
                "application/toml",
                dropin_body,
            );
            defer put_dropin.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, put_dropin.status);
            try std.testing.expectEqual(@as(u32, target_width), store.getSettings(io).window.width);

            var list_files = try testHttpRequest(gpa, io, srv.port, .GET, "/api/config/files", null, null);
            defer list_files.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, list_files.status);
            try std.testing.expect(std.mem.indexOf(u8, list_files.body, "conf.d/10-size.toml") != null);

            var bad_toml = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .PUT,
                "/api/config/files/conf.d/99-bad.toml",
                "application/toml",
                "[unknown_section]\nx = 1\n",
            );
            defer bad_toml.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.bad_request, bad_toml.status);
            try std.testing.expect(std.mem.indexOf(u8, bad_toml.body, "\"line\":") != null);

            var del_primary = try testHttpRequest(gpa, io, srv.port, .DELETE, "/api/config/files/config.toml", null, null);
            defer del_primary.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.bad_request, del_primary.status);

            var del_dropin = try testHttpRequest(gpa, io, srv.port, .DELETE, "/api/config/files/conf.d/10-size.toml", null, null);
            defer del_dropin.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, del_dropin.status);
            try std.testing.expectEqual(@as(u32, 450), store.getSettings(io).window.width);

            var patch_cfg = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .PATCH,
                "/api/config",
                "application/json",
                "{\"motion\":{\"auto_blink\":false},\"model\":{\"scale\":1.5},\"tts\":{\"enabled\":true,\"protocol\":\"openai\",\"voice\":\"nova\"}}",
            );
            defer patch_cfg.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, patch_cfg.status);
            try std.testing.expect(!store.getSettings(io).motion.auto_blink);
            try std.testing.expectApproxEqAbs(@as(f32, 1.5), store.getSettings(io).model.scale, 1e-3);
            try std.testing.expect(store.getSettings(io).tts.enabled);
            try std.testing.expectEqual(core.settings.TtsProtocol.openai, store.getSettings(io).tts.protocol);
            try std.testing.expectEqualStrings("nova", store.getSettings(io).tts.voice());

            var tts_test_resp = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .POST,
                "/api/tts/test",
                "application/json",
                "{\"text\":\"Hello puppet\"}",
            );
            defer tts_test_resp.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, tts_test_resp.status);

            var reset_view = try testHttpRequest(gpa, io, srv.port, .POST, "/api/runtime/reset-view", null, "{}");
            defer reset_view.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, reset_view.status);
            try std.testing.expectApproxEqAbs(@as(f32, 1.0), store.getSettings(io).model.scale, 1e-3);

            const emo = smith.value(core.avatar.Emotion);
            const emo_payload = try std.fmt.allocPrint(gpa, "{{\"emotion\":\"{s}\"}}", .{emo.toName()});
            defer gpa.free(emo_payload);
            var emo_resp = try testHttpRequest(gpa, io, srv.port, .POST, "/api/runtime/emotion", null, emo_payload);
            defer emo_resp.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, emo_resp.status);

            var acp_resp = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .POST,
                "/api/acp/ingest",
                "application/x-ndjson",
                "{\"jsonrpc\":\"2.0\",\"method\":\"session/cancel\",\"params\":{\"sessionId\":\"s1\"}}\n",
            );
            defer acp_resp.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, acp_resp.status);

            var shutdown_resp = try testHttpRequest(gpa, io, srv.port, .POST, "/api/runtime/shutdown", null, "{}");
            defer shutdown_resp.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, shutdown_resp.status);

            const pending = store.takePendingActions(io);
            try std.testing.expect(pending.shutdown);
            try std.testing.expect(pending.reset_view);
            try std.testing.expectEqual(emo, pending.preview_emotion.?);
            try std.testing.expectEqualStrings("Hello puppet", pending.ttsTestText());

            var asset_resp = try testHttpRequest(gpa, io, srv.port, .GET, "/assets/app.js", null, null);
            defer asset_resp.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, asset_resp.status);
        }
    }.property, .{ .trials = 6 });
}

test "ConfigServer serves embedded Vanilla ESM WebUI and avatar drawer upload/select/thumb/delete endpoints" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            _ = smith;
            const gpa = std.testing.allocator;
            const io = std.testing.io;

            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();
            const cfg_dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/puppet", .{tmp.sub_path});
            defer gpa.free(cfg_dir);

            var store = try ConfigStore.initFromDir(gpa, io, cfg_dir, true, null, null);
            defer store.deinit();

            const srv = try ConfigServer.start(gpa, io, &store, .{
                .port = 0,
                .fallback_ephemeral = true,
            });
            defer srv.deinit();

            var root_page = try testHttpRequest(gpa, io, srv.port, .GET, "/", null, null);
            defer root_page.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, root_page.status);
            try std.testing.expectEqualStrings("text/html; charset=utf-8", root_page.content_type);
            try std.testing.expect(std.mem.indexOf(u8, root_page.body, "id=\"upload-tile\"") != null);
            try std.testing.expect(std.mem.indexOf(u8, root_page.body, "id=\"sel-tts-protocol\"") != null);
            try std.testing.expect(std.mem.indexOf(u8, root_page.body, "src=\"/app.js") != null);

            var css_resp = try testHttpRequest(gpa, io, srv.port, .GET, "/styles.css", null, null);
            defer css_resp.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, css_resp.status);
            try std.testing.expectEqualStrings("text/css", css_resp.content_type);

            var js_resp = try testHttpRequest(gpa, io, srv.port, .GET, "/app.js", null, null);
            defer js_resp.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, js_resp.status);
            try std.testing.expectEqualStrings("application/javascript", js_resp.content_type);

            var list_av = try testHttpRequest(gpa, io, srv.port, .GET, "/api/avatars", null, null);
            defer list_av.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, list_av.status);
            try std.testing.expect(std.mem.indexOf(u8, list_av.body, "\"avatars\":") != null);

            var vrm_bin: [36]u8 = undefined;
            const vrm_verts = [_]f32{ -0.2, 1.2, 0.0, 0.2, 1.2, 0.0, 0.0, 1.55, 0.0 };
            for (vrm_verts, 0..) |f, i| {
                std.mem.writeInt(u32, vrm_bin[i * 4 ..][0..4], @bitCast(f), .little);
            }
            const json_chunk =
                "{\"asset\":{\"version\":\"2.0\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}]," ++
                "\"nodes\":[{\"name\":\"head\",\"mesh\":0}]," ++
                "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0}}]}]," ++
                "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36}]," ++
                "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"}]}";
            const json_pad = (4 - (json_chunk.len % 4)) % 4;
            const json_padded_len = json_chunk.len + json_pad;
            var glb: std.ArrayList(u8) = .empty;
            defer glb.deinit(gpa);
            try glb.appendSlice(gpa, "glTF");
            var num_buf: [4]u8 = undefined;
            std.mem.writeInt(u32, &num_buf, 2, .little);
            try glb.appendSlice(gpa, &num_buf);
            std.mem.writeInt(u32, &num_buf, @intCast(12 + 8 + json_padded_len + 8 + vrm_bin.len), .little);
            try glb.appendSlice(gpa, &num_buf);
            std.mem.writeInt(u32, &num_buf, @intCast(json_padded_len), .little);
            try glb.appendSlice(gpa, &num_buf);
            std.mem.writeInt(u32, &num_buf, 0x4E4F534A, .little);
            try glb.appendSlice(gpa, &num_buf);
            try glb.appendSlice(gpa, json_chunk);
            for (0..json_pad) |_| try glb.append(gpa, ' ');
            std.mem.writeInt(u32, &num_buf, vrm_bin.len, .little);
            try glb.appendSlice(gpa, &num_buf);
            std.mem.writeInt(u32, &num_buf, 0x004E4942, .little);
            try glb.appendSlice(gpa, &num_buf);
            try glb.appendSlice(gpa, &vrm_bin);

            var up_vrm = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .POST,
                "/api/avatars/upload?name=TestRig.vrm",
                "application/octet-stream",
                glb.items,
            );
            defer up_vrm.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, up_vrm.status);
            try std.testing.expect(std.mem.indexOf(u8, up_vrm.body, "vrm:testrig/testrig.vrm") != null);
            try std.testing.expectEqual(core.avatar.AvatarModelType.vrm, store.getSettings(io).model.kind);

            var thumb_vrm = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .GET,
                "/api/avatars/thumb?id=vrm%3Atestrig%2Ftestrig.vrm",
                null,
                null,
            );
            defer thumb_vrm.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, thumb_vrm.status);
            try std.testing.expectEqualStrings("image/png", thumb_vrm.content_type);
            try std.testing.expect(thumb_vrm.body.len > 32);

            var put_folder = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .PUT,
                "/api/avatars/folder/haru-skin/Haru.model3.json",
                "application/octet-stream",
                "{\"Version\":3,\"FileReferences\":{\"Moc\":\"Haru.moc3\",\"Textures\":[]}}",
            );
            defer put_folder.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, put_folder.status);

            var fin_folder = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .POST,
                "/api/avatars/finalize-folder?slug=haru-skin",
                null,
                null,
            );
            defer fin_folder.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, fin_folder.status);
            try std.testing.expectEqual(core.avatar.AvatarModelType.live2d, store.getSettings(io).model.kind);

            var sel_vrm = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .POST,
                "/api/avatars/select",
                "application/json",
                "{\"id\":\"vrm:testrig/testrig.vrm\"}",
            );
            defer sel_vrm.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, sel_vrm.status);
            try std.testing.expectEqual(core.avatar.AvatarModelType.vrm, store.getSettings(io).model.kind);

            var del_vrm = try testHttpRequest(
                gpa,
                io,
                srv.port,
                .DELETE,
                "/api/avatars?id=vrm%3Atestrig%2Ftestrig.vrm",
                null,
                null,
            );
            defer del_vrm.deinit(gpa);
            try std.testing.expectEqual(std.http.Status.ok, del_vrm.status);
            try std.testing.expectEqual(core.avatar.AvatarModelType.live2d, store.getSettings(io).model.kind);
        }
    }.property, .{ .trials = 2 });
}

test "ConfigServer.stop shuts down idle keep-alive connections without hanging" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const io = std.testing.io;
            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();

            const dir_path = try tmp.dir.realPathFileAlloc(io, ".", gpa);
            defer gpa.free(dir_path);

            var diag: core.toml.Diagnostic = .{};
            var store = try ConfigStore.initFromDir(gpa, io, dir_path, true, null, &diag);
            defer store.deinit();

            const srv = try ConfigServer.start(gpa, io, &store, .{
                .port = 0,
                .fallback_ephemeral = true,
            });
            errdefer srv.deinit();

            const conn_count = smith.valueRangeAtMost(u8, 1, 4);
            var conns: [4]std.Io.net.Stream = undefined;
            var opened: usize = 0;
            defer {
                for (conns[0..opened]) |s| {
                    s.close(io);
                }
            }
            const addr = try std.Io.net.IpAddress.parse("127.0.0.1", srv.port);
            for (0..conn_count) |i| {
                var stream = try addr.connect(io, .{ .mode = .stream });
                conns[i] = stream;
                opened += 1;
                var wbuf: [256]u8 = undefined;
                var rbuf: [1024]u8 = undefined;
                var sw = stream.writer(io, &wbuf);
                var sr = stream.reader(io, &rbuf);
                try sw.interface.writeAll("GET /api/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n");
                try sw.interface.flush();
                const status_line = try sr.interface.takeDelimiterInclusive('\n');
                try std.testing.expect(std.mem.indexOf(u8, status_line, "200") != null);
            }

            // Wait briefly so workers finish responding and block in receiveHead.
            try std.Io.sleep(io, .fromMilliseconds(20), .awake);

            srv.deinit();
        }
    }.property, .{ .trials = 2 });
}
