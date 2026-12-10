const builtin = @import("builtin");
const std = @import("std");
const puppet = @import("puppet");
const prop = @import("prop");

pub const Mode = enum {
    desktop,
    proxy,
    headless_acp,
    check_sdl3,
    version,
    help,
};

pub const CliOptions = struct {
    mode: Mode = .desktop,
    open_settings: bool = false,
    config_port: u16 = 4173,
    config_port_explicit: bool = false,
    model_path: ?[]const u8 = null,
    cubism_lib_path: ?[]const u8 = null,
    config_path: ?[]const u8 = null,
    acp_cmd: ?[]const u8 = null,
    sdl_path: ?[]const u8 = null,
    proxy_argv: []const []const u8 = &.{},

    pub fn parse(args: []const []const u8) !CliOptions {
        var opts: CliOptions = .{};
        var i: usize = 1;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-V")) {
                opts.mode = .version;
                return opts;
            }
            if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
                opts.mode = .help;
                return opts;
            }
            if (std.mem.eql(u8, arg, "--check-sdl3")) {
                opts.mode = .check_sdl3;
            } else if (std.mem.eql(u8, arg, "--headless-acp")) {
                opts.mode = .headless_acp;
            } else if (std.mem.eql(u8, arg, "--settings")) {
                opts.open_settings = true;
            } else if (std.mem.eql(u8, arg, "--config-port")) {
                i += 1;
                if (i >= args.len) return error.MissingFlagValue;
                opts.config_port = std.fmt.parseInt(u16, args[i], 10) catch return error.InvalidConfigPort;
                opts.config_port_explicit = true;
            } else if (std.mem.eql(u8, arg, "--model")) {
                i += 1;
                if (i >= args.len) return error.MissingFlagValue;
                opts.model_path = args[i];
            } else if (std.mem.eql(u8, arg, "--cubism-lib")) {
                i += 1;
                if (i >= args.len) return error.MissingFlagValue;
                opts.cubism_lib_path = args[i];
            } else if (std.mem.eql(u8, arg, "--config")) {
                i += 1;
                if (i >= args.len) return error.MissingFlagValue;
                opts.config_path = args[i];
            } else if (std.mem.eql(u8, arg, "--acp-cmd")) {
                i += 1;
                if (i >= args.len) return error.MissingFlagValue;
                opts.acp_cmd = args[i];
            } else if (std.mem.eql(u8, arg, "--sdl-path")) {
                i += 1;
                if (i >= args.len) return error.MissingFlagValue;
                opts.sdl_path = args[i];
            } else if (std.mem.eql(u8, arg, "proxy")) {
                opts.mode = .proxy;
                if (i + 1 < args.len and std.mem.eql(u8, args[i + 1], "--")) {
                    i += 1;
                }
                if (i + 1 >= args.len) return error.MissingProxyCommand;
                opts.proxy_argv = args[i + 1 ..];
                return opts;
            } else {
                return error.UnknownArgument;
            }
        }
        return opts;
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    const opts = CliOptions.parse(args) catch |err| {
        try printStderr(io, "puppet error: {s}\n", .{@errorName(err)});
        try printUsage(io);
        std.process.exit(2);
    };

    switch (opts.mode) {
        .version => try printStdout(io, "puppet {s}\n", .{puppet.version}),
        .help => try printUsage(io),
        .check_sdl3 => try runCheckSdl3(io, opts.sdl_path),
        .headless_acp => try runHeadlessAcp(gpa, io, init.environ_map, opts),
        .proxy => try runProxy(gpa, io, opts),
        .desktop => try runDesktop(gpa, io, init.environ_map, opts),
    }
}

fn printStdout(io: std.Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var w: std.Io.File.Writer = .init(.stdout(), io, &buf);
    try w.interface.print(fmt, args);
    try w.interface.flush();
}

fn printStderr(io: std.Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var w: std.Io.File.Writer = .init(.stderr(), io, &buf);
    try w.interface.print(fmt, args);
    try w.interface.flush();
}

fn printUsage(io: std.Io) !void {
    try printStdout(io,
        \\Usage: puppet [options]
        \\       puppet proxy -- <agent-cmd> [args...]
        \\
        \\Options:
        \\  --settings          Open the web configuration UI in your browser at startup
        \\  --config-port <n>   Port for the local web configuration server (default 4173)
        \\  --model <path>      Load a .model3.json (Live2D) or .vrm/.glb (VRM) model
        \\  --cubism-lib <path> Path to optional Live2DCubismCore shared library
        \\  --config <path>     Override persisted settings JSON path
        \\  --acp-cmd <cmd>     Spawn an ACP v1/v2 agent subprocess in client mode
        \\  --sdl-path <path>   Override SDL3 shared library path
        \\  --headless-acp      Read ACP v1/v2 NDJSON from stdin and print runtime state JSON
        \\  --check-sdl3        Verify dynamic SDL 3.4.20 library and symbol resolution
        \\  -V, --version       Print puppet version
        \\  -h, --help          Show this help message
        \\
    , .{});
}

fn openBrowserUrl(io: std.Io, port: u16) void {
    var url_buf: [64]u8 = undefined;
    const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/", .{port}) catch return;
    const argv: []const []const u8 = switch (builtin.os.tag) {
        .macos => &.{ "open", url },
        .windows => &.{ "cmd", "/c", "start", "", url },
        else => &.{ "xdg-open", url },
    };
    var child = std.process.spawn(io, .{
        .argv = argv,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return;
    child.id = null;
}

fn loadSettings(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
    opts: CliOptions,
) !struct { path: []u8, settings: puppet.core.settings.AppSettings, loaded_from_file: bool } {
    const cfg_path = if (opts.config_path) |p|
        try gpa.dupe(u8, p)
    else
        try puppet.core.settings.AppSettings.resolveConfigPathAlloc(gpa, environ_map);
    errdefer gpa.free(cfg_path);

    var loaded_from_file = false;
    var settings = puppet.core.settings.AppSettings.default();
    if (std.Io.Dir.cwd().readFileAlloc(io, cfg_path, gpa, .limited(1024 * 1024))) |raw| {
        defer gpa.free(raw);
        if (puppet.core.settings.AppSettings.fromJsonSlice(gpa, raw)) |parsed| {
            settings = parsed;
            loaded_from_file = true;
        } else |_| {}
    } else |_| {}

    if (opts.model_path) |m| {
        settings.model.setModelPath(m);
        if (std.mem.endsWith(u8, m, ".vrm") or std.mem.endsWith(u8, m, ".glb")) {
            settings.model.kind = .vrm;
        } else {
            settings.model.kind = .live2d;
        }
    }
    if (opts.cubism_lib_path) |cl| {
        settings.model.setCubismLibPath(cl);
    }
    if (opts.acp_cmd) |cmd| {
        settings.acp.setCommand(cmd);
        settings.acp.mode = .client;
    }
    settings.sanitize();
    return .{ .path = cfg_path, .settings = settings, .loaded_from_file = loaded_from_file };
}

fn saveSettings(
    gpa: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    settings: *const puppet.core.settings.AppSettings,
) !void {
    if (std.fs.path.dirname(path)) |parent| {
        if (parent.len > 0) {
            std.Io.Dir.cwd().createDirPath(io, parent) catch {};
        }
    }
    const json = try settings.toJsonAlloc(gpa);
    defer gpa.free(json);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = json });
}

fn loadInitialModel(
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
    rt: *puppet.PuppetRuntime,
    explicit_model: ?[]const u8,
) puppet.LoadOutcome {
    var req_buf: [puppet.core.settings.path_capacity]u8 = undefined;
    const req: ?[]const u8 = if (explicit_model) |m| blk: {
        const len = @min(m.len, req_buf.len);
        @memcpy(req_buf[0..len], m[0..len]);
        break :blk req_buf[0..len];
    } else if (rt.settings.model.kind == .live2d and rt.settings.model.modelPath().len > 0) blk: {
        const cfg_path = rt.settings.model.modelPath();
        const len = @min(cfg_path.len, req_buf.len);
        @memcpy(req_buf[0..len], cfg_path[0..len]);
        break :blk req_buf[0..len];
    } else null;

    const outcome = rt.loadModelWithFallback(io, environ_map, req);
    switch (outcome) {
        .loaded_requested, .loaded_default_hiyori => {},
        .fallback_hiyori => {
            const bad = req orelse "";
            printStderr(io, "puppet warning: failed to render '{s}', falling back to default Hiyori avatar\n", .{bad}) catch {};
        },
        .fallback_procedural => {
            printStderr(io, "puppet: Live2D sample avatar not found, run 'zig build fetch-live2d' to install Hiyori and CubismCore\n", .{}) catch {};
        },
    }
    return outcome;
}

fn runCheckSdl3(io: std.Io, sdl_path: ?[]const u8) !void {
    var lib = puppet.desktop.sdl3_abi.Library.openWithPath(sdl_path) catch |err| {
        try printStderr(io, "sdl3 check failed: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    defer lib.close();
    const sym_count = @typeInfo(puppet.desktop.sdl3_abi.Symbols).@"struct".field_names.len;
    try printStdout(io, "sdl3 ok: {d} symbols resolved\n", .{sym_count});
}

fn runHeadlessAcp(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
    opts: CliOptions,
) !void {
    const loaded = try loadSettings(gpa, io, environ_map, opts);
    defer gpa.free(loaded.path);

    var rt = try puppet.PuppetRuntime.init(gpa, loaded.settings, 0x5055_5050_4554_0001, 1000);
    defer rt.deinit();

    _ = loadInitialModel(io, environ_map, &rt, opts.model_path);

    var in_buf: [65536]u8 = undefined;
    var fr = std.Io.File.stdin().readerStreaming(io, &in_buf);
    const reader = &fr.interface;

    var out_buf: [8192]u8 = undefined;
    var fw: std.Io.File.Writer = .init(.stdout(), io, &out_buf);
    const writer = &fw.interface;

    var now_ms: u64 = 1000;
    while (try reader.takeDelimiter('\n')) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;

        _ = rt.ingestAcpLine(line, now_ms) catch continue;
        now_ms += 50;
        const snap = try rt.step(0.05, now_ms, .{});

        const Telemetry = struct {
            emotion: []const u8,
            activity: []const u8,
            mouth_open: f32,
            pacer_mode: []const u8,
            target_fps: u16,
            bubble: []const u8,
        };
        const row = try std.json.Stringify.valueAlloc(gpa, Telemetry{
            .emotion = snap.emotion.toName(),
            .activity = @tagName(snap.activity),
            .mouth_open = snap.pose.mouth_open,
            .pacer_mode = @tagName(snap.pacer_mode),
            .target_fps = snap.target_fps,
            .bubble = snap.bubble_text,
        }, .{ .whitespace = .minified });
        defer gpa.free(row);

        try writer.writeAll(row);
        try writer.writeByte('\n');
        try writer.flush();
    }
}

const ProxyRelayCtx = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    proxy: *puppet.acp.transport.ObserverProxy,
    mutex: *std.Io.Mutex,
    src: std.Io.File,
    dst: std.Io.File,
    from_client: bool,
};

fn proxyRelayWorker(ctx: *ProxyRelayCtx) void {
    var chunk_buf: [4096]u8 = undefined;
    var dst_buf: [4096]u8 = undefined;
    var dst_w = ctx.dst.writerStreaming(ctx.io, &dst_buf);
    var scratch: std.ArrayList(u8) = .empty;
    defer scratch.deinit(ctx.gpa);

    while (true) {
        var vecs = [_][]u8{&chunk_buf};
        const n = ctx.src.readStreaming(ctx.io, &vecs) catch break;
        if (n == 0) break;
        const slice = chunk_buf[0..n];

        dst_w.interface.writeAll(slice) catch break;
        dst_w.interface.flush() catch break;

        ctx.mutex.lockUncancelable(ctx.io);
        scratch.clearRetainingCapacity();
        if (ctx.from_client) {
            ctx.proxy.feedClientChunk(ctx.gpa, slice, &scratch, null) catch {};
        } else {
            ctx.proxy.feedAgentChunk(ctx.gpa, slice, &scratch, null) catch {};
        }
        ctx.mutex.unlock(ctx.io);
    }
    if (ctx.from_client) {
        ctx.dst.close(ctx.io);
    }
}

fn runProxy(gpa: std.mem.Allocator, io: std.Io, opts: CliOptions) !void {
    var transport = try puppet.acp.transport.ClientTransport.spawn(io, opts.proxy_argv, null);
    var proxy: puppet.acp.transport.ObserverProxy = .{};
    defer proxy.deinit(gpa);
    var mutex: std.Io.Mutex = .init;

    const child_stdin = transport.child.stdin orelse return error.StdinClosed;
    const child_stdout = transport.child.stdout orelse return error.StdoutClosed;

    var up_ctx: ProxyRelayCtx = .{
        .gpa = gpa,
        .io = io,
        .proxy = &proxy,
        .mutex = &mutex,
        .src = std.Io.File.stdin(),
        .dst = child_stdin,
        .from_client = true,
    };
    var down_ctx: ProxyRelayCtx = .{
        .gpa = gpa,
        .io = io,
        .proxy = &proxy,
        .mutex = &mutex,
        .src = child_stdout,
        .dst = std.Io.File.stdout(),
        .from_client = false,
    };

    const t_up = try std.Thread.spawn(.{}, proxyRelayWorker, .{&up_ctx});
    const t_down = try std.Thread.spawn(.{}, proxyRelayWorker, .{&down_ctx});
    t_up.join();
    transport.child.stdin = null;
    t_down.join();

    _ = try transport.child.wait(io);
}

const DesktopAcpReaderCtx = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    stdout: std.Io.File,
    inbox: *puppet.acp.transport.AcpLineInbox,
};

fn desktopAcpReaderWorker(ctx: *DesktopAcpReaderCtx) void {
    var buf: [65536]u8 = undefined;
    var fr = ctx.stdout.readerStreaming(ctx.io, &buf);
    const reader = &fr.interface;
    while (reader.takeDelimiter('\n') catch null) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len > 0) {
            ctx.inbox.push(ctx.gpa, ctx.io, line) catch break;
        }
    }
}

fn runDesktop(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
    opts: CliOptions,
) !void {
    const loaded = try loadSettings(gpa, io, environ_map, opts);
    defer gpa.free(loaded.path);

    const start_ms = @as(u64, @intCast(@max(0, std.Io.Clock.awake.now(io).toMilliseconds())));
    var rt = try puppet.PuppetRuntime.init(gpa, loaded.settings, 0x5055_5050_4554_0002, start_ms);
    defer rt.deinit();

    var load_outcome = loadInitialModel(io, environ_map, &rt, opts.model_path);

    const is_default_size = (loaded.settings.window.width == 360 and loaded.settings.window.height == 480) or
        (loaded.settings.window.width == 450 and loaded.settings.window.height == 600) or
        (loaded.settings.window.width * 3 < loaded.settings.window.height);
    var app = try puppet.desktop.sdl3_app.DesktopApp.init(gpa, rt.settings, .{
        .open_settings = opts.open_settings,
        .auto_size_window = !loaded.loaded_from_file or is_default_size,
        .sdl_path = opts.sdl_path,
    });
    defer app.deinit();
    rt.applySettings(app.settings);

    var config_bridge = puppet.web.ConfigBridge.init(rt.settings, loaded.path);
    config_bridge.updateStatus(io, .{
        .fps = @floatFromInt(rt.settings.performance.active_fps),
        .target_fps = rt.settings.performance.active_fps,
        .emotion = rt.acp_proxy.avatar_mapper.emotion,
        .activity = rt.acp_proxy.avatar_mapper.activity,
        .model_kind = rt.settings.model.kind,
        .model_path = rt.settings.model.modelPath(),
        .load_outcome = @tagName(load_outcome),
    });

    const config_server = try puppet.web.ConfigServer.start(gpa, io, &config_bridge, .{
        .port = opts.config_port,
        .fallback_ephemeral = !opts.config_port_explicit,
    });
    defer config_server.deinit();

    var acp_inbox: puppet.acp.transport.AcpLineInbox = .{};
    defer acp_inbox.deinit(gpa);
    var acp_child: ?puppet.acp.transport.ClientTransport = null;
    var acp_reader_ctx: DesktopAcpReaderCtx = undefined;
    var acp_reader_thread: ?std.Thread = null;
    defer {
        if (acp_child) |*c| c.kill();
        if (acp_reader_thread) |t| t.join();
    }

    const acp_cmd = rt.settings.acp.command();
    if (acp_cmd.len > 0) {
        const argv = [_][]const u8{ "/bin/sh", "-c", acp_cmd };
        const acp_cwd = rt.settings.acp.cwd();
        if (puppet.acp.transport.ClientTransport.spawn(io, &argv, if (acp_cwd.len > 0) acp_cwd else null)) |spawned| {
            var tr = spawned;
            _ = tr.sendInitialize(gpa, puppet.acp.protocol.protocol_v2, "puppet", puppet.version) catch {};
            acp_child = tr;
            if (acp_child.?.child.stdout) |child_out| {
                acp_reader_ctx = .{
                    .gpa = gpa,
                    .io = io,
                    .stdout = child_out,
                    .inbox = &acp_inbox,
                };
                acp_reader_thread = std.Thread.spawn(.{}, desktopAcpReaderWorker, .{&acp_reader_ctx}) catch null;
            }
        } else |_| {}
    }

    var drained_lines: std.ArrayList([]u8) = .empty;
    defer {
        for (drained_lines.items) |l| gpa.free(l);
        drained_lines.deinit(gpa);
    }

    var smoothed_fps: f32 = 0.0;
    var prev_ticks: u64 = app.lib.syms.SDL_GetTicks();
    while (app.running) {
        if (app.open_settings_requested) {
            app.open_settings_requested = false;
            openBrowserUrl(io, config_server.port);
        }

        const now_ticks = app.lib.syms.SDL_GetTicks();
        const dt_ms = now_ticks -| prev_ticks;
        prev_ticks = now_ticks;
        const dt = @as(f32, @floatFromInt(@max(@as(u64, 1), @min(dt_ms, 250)))) / 1000.0;

        drained_lines.clearRetainingCapacity();
        acp_inbox.drain(gpa, io, &drained_lines) catch {};
        for (drained_lines.items) |line| {
            defer gpa.free(line);
            if (rt.ingestAcpLine(line, now_ticks)) |out| {
                app.pacer.setExternalActive(out.wake_active, now_ticks);
                if (out.wake_active) {
                    app.pacer.markActivity(now_ticks);
                }
            } else |_| {}
        }
        drained_lines.clearRetainingCapacity();

        for (app.pointer_events.items) |pev| {
            switch (pev.kind) {
                .down => rt.onPointerDown(pev.x, pev.y, pev.at_ms),
                .move => rt.onPointerMove(pev.x, pev.y, pev.at_ms),
                .up => rt.onPointerUp(pev.x, pev.y, pev.at_ms),
                .cancel => rt.onPointerCancel(),
            }
        }
        app.pointer_events.clearRetainingCapacity();

        if (config_bridge.takePendingUpdate(io)) |pending| {
            var prev_path_buf: [puppet.core.settings.path_capacity]u8 = undefined;
            const prev_slice = rt.settings.model.modelPath();
            const prev_len = @min(prev_slice.len, prev_path_buf.len);
            @memcpy(prev_path_buf[0..prev_len], prev_slice[0..prev_len]);
            const prev_kind = rt.settings.model.kind;

            rt.applySettings(pending.settings);
            app.settings = rt.settings;
            app.applySettingsSync();
            app.settings_changed = false;

            const next_path = rt.settings.model.modelPath();
            if (!std.mem.eql(u8, prev_path_buf[0..prev_len], next_path) or prev_kind != rt.settings.model.kind) {
                load_outcome = loadInitialModel(io, environ_map, &rt, if (next_path.len > 0) next_path else null);
                app.settings = rt.settings;
            }
            if (pending.save) {
                saveSettings(gpa, io, loaded.path, &rt.settings) catch {};
            }
            config_bridge.syncFromRuntime(io, &rt.settings);
            app.pacer.markActivity(now_ticks);
        } else if (app.settings_changed) {
            app.settings_changed = false;
            rt.applySettings(app.settings);
            config_bridge.syncFromRuntime(io, &rt.settings);
            saveSettings(gpa, io, loaded.path, &rt.settings) catch {};
        }

        if (config_bridge.takePendingEmotion(io)) |emo| {
            rt.setPreviewEmotion(emo);
            app.preview_emotion = null;
            app.pacer.markActivity(now_ticks);
        }

        const snap = try rt.step(dt, now_ticks, app.cursor_gaze);
        const inst_fps: f32 = if (dt_ms > 0)
            1000.0 / @as(f32, @floatFromInt(dt_ms))
        else
            @floatFromInt(snap.target_fps);
        smoothed_fps = if (smoothed_fps <= 0.0) inst_fps else smoothed_fps * 0.85 + inst_fps * 0.15;

        config_bridge.updateStatus(io, .{
            .fps = smoothed_fps,
            .target_fps = snap.target_fps,
            .emotion = snap.emotion,
            .activity = snap.activity,
            .model_kind = rt.settings.model.kind,
            .model_path = rt.settings.model.modelPath(),
            .load_outcome = @tagName(load_outcome),
        });

        const bubble_overlay: puppet.desktop.sdl3_app.BubbleOverlay = .{
            .text = snap.bubble_text,
            .visible = snap.bubble_visible,
            .opacity = snap.bubble_opacity,
        };

        const keep_running = try app.step(snap.pose, snap.emotion, rt.live2dScene(), null, bubble_overlay);
        if (!keep_running) break;
    }
}

test "CliOptions.parse handles desktop flags, config port, proxy passthrough, and query flags" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const pick = smith.valueRangeAtMost(u8, 0, 4);
            switch (pick) {
                0 => {
                    const args = [_][]const u8{ "puppet", "--version" };
                    const opts = try CliOptions.parse(&args);
                    try std.testing.expectEqual(Mode.version, opts.mode);
                    try std.testing.expectEqual(@as(u16, 4173), opts.config_port);
                    try std.testing.expect(!opts.config_port_explicit);
                },
                1 => {
                    const args = [_][]const u8{ "puppet", "--check-sdl3", "--sdl-path", "/tmp/libSDL3.so.0" };
                    const opts = try CliOptions.parse(&args);
                    try std.testing.expectEqual(Mode.check_sdl3, opts.mode);
                    try std.testing.expectEqualStrings("/tmp/libSDL3.so.0", opts.sdl_path.?);
                },
                2 => {
                    const args = [_][]const u8{ "puppet", "--settings", "--config-port", "4999", "--model", "hiyori.model3.json", "--headless-acp" };
                    const opts = try CliOptions.parse(&args);
                    try std.testing.expectEqual(Mode.headless_acp, opts.mode);
                    try std.testing.expect(opts.open_settings);
                    try std.testing.expectEqual(@as(u16, 4999), opts.config_port);
                    try std.testing.expect(opts.config_port_explicit);
                    try std.testing.expectEqualStrings("hiyori.model3.json", opts.model_path.?);
                },
                3 => {
                    const args = [_][]const u8{ "puppet", "proxy", "--", "agy", "acp" };
                    const opts = try CliOptions.parse(&args);
                    try std.testing.expectEqual(Mode.proxy, opts.mode);
                    try std.testing.expectEqual(@as(usize, 2), opts.proxy_argv.len);
                    try std.testing.expectEqualStrings("agy", opts.proxy_argv[0]);
                    try std.testing.expectEqualStrings("acp", opts.proxy_argv[1]);
                },
                else => {
                    const args = [_][]const u8{ "puppet", "--unknown-flag" };
                    try std.testing.expectError(error.UnknownArgument, CliOptions.parse(&args));
                },
            }
        }
    }.property, .{});
}
