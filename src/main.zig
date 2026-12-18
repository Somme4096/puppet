const builtin = @import("builtin");
const std = @import("std");
const puppet = @import("puppet");
const prop = @import("prop");

pub fn validateZeroCliArgs(args: []const []const u8) error{CliNotSupported}!void {
    if (args.len > 1) return error.CliNotSupported;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    validateZeroCliArgs(args) catch {
        try printStderr(
            io,
            "puppet takes no command-line arguments. Configure via $XDG_CONFIG_HOME/puppet/config.toml and the WebUI server.\n",
            .{},
        );
        std.process.exit(2);
    };

    try runDesktop(gpa, io, init.environ_map);
}

fn printStream(io: std.Io, file: std.Io.File, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var w: std.Io.File.Writer = .init(file, io, &buf);
    try w.interface.print(fmt, args);
    try w.interface.flush();
}

fn printStdout(io: std.Io, comptime fmt: []const u8, args: anytype) !void {
    return printStream(io, .stdout(), fmt, args);
}

fn printStderr(io: std.Io, comptime fmt: []const u8, args: anytype) !void {
    return printStream(io, .stderr(), fmt, args);
}

const startup_banner =
    \\    ____  __  ______  ____  ____________
    \\   / __ \/ / / / __ \/ __ \/ ____/_  __/
    \\  / /_/ / / / / /_/ / /_/ / __/   / /   
    \\ / ____/ /_/ / ____/ ____/ /___  / /    
    \\/_/    \____/_/   /_/   /_____/ /_/
;

pub fn formatStartupStatusAlloc(
    gpa: std.mem.Allocator,
    version: []const u8,
    webui_url: []const u8,
    model_kind: puppet.core.avatar.AvatarModelType,
    model_path: []const u8,
    window_width: u32,
    window_height: u32,
) ![]u8 {
    const kind_label = switch (model_kind) {
        .live2d => "Live2D",
        .vrm => "VRM",
    };
    const model_line = if (model_path.len > 0)
        try std.fmt.allocPrint(gpa, "Using {s} model at {s}", .{ kind_label, model_path })
    else
        try std.fmt.allocPrint(gpa, "Using {s} procedural fallback", .{kind_label});
    defer gpa.free(model_line);

    return std.fmt.allocPrint(
        gpa,
        "{s}\n\nStarting puppet v{s}...\n\n{s}\nWindow size {d}x{d}\nWebUI launched at {s}\n",
        .{ startup_banner, version, model_line, window_width, window_height, webui_url },
    );
}

fn openUrlInBrowser(io: std.Io, url: []const u8) void {
    const argv: []const []const u8 = switch (builtin.os.tag) {
        .macos => &.{ "open", url },
        .windows => &.{ "cmd", "/c", "start", "", url },
        else => &.{ "xdg-open", url },
    };
    if (std.process.spawn(io, .{
        .argv = argv,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    })) |spawned| {
        var child = spawned;
        _ = child.wait(io) catch {};
    } else |_| {}
}

fn loadConfiguredModel(
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
    rt: *puppet.PuppetRuntime,
) puppet.LoadOutcome {
    var req_buf: [puppet.core.settings.path_capacity]u8 = undefined;
    const cur = rt.settings.model.modelPath();
    const req: ?[]const u8 = if (cur.len > 0) blk: {
        const len = @min(cur.len, req_buf.len);
        @memcpy(req_buf[0..len], cur[0..len]);
        break :blk req_buf[0..len];
    } else null;
    return rt.loadModelWithFallback(io, environ_map, req);
}

fn buildVrmMeshSlice(
    gpa: std.mem.Allocator,
    rt: *puppet.PuppetRuntime,
    win_cfg: puppet.core.settings.WindowSettings,
    verts: *std.ArrayList(puppet.desktop.sdl3_abi.SDL_Vertex),
    indices: *std.ArrayList(c_int),
) ?puppet.desktop.sdl3_app.MeshSlice {
    if (rt.active_model_kind != .vrm) return null;
    verts.clearRetainingCapacity();
    indices.clearRetainingCapacity();

    const win_w: f32 = @floatFromInt(@max(@as(u32, 160), win_cfg.width));
    const win_h: f32 = @floatFromInt(@max(@as(u32, 160), win_cfg.height));
    const tris = rt.vrm_avatar.projectTriangles(win_w, win_h) catch return null;
    if (tris.len == 0) return null;

    const scale = puppet.core.avatar.clampRange(rt.settings.model.scale, 0.25, 4.0);
    const cx = win_w * 0.5;
    const cy = win_h * 0.5;
    const shift_x = puppet.core.avatar.clampRange(rt.settings.model.offset_x, -2.0, 2.0) * win_w * 0.25;
    const shift_y = -puppet.core.avatar.clampRange(rt.settings.model.offset_y, -2.0, 2.0) * win_h * 0.25;
    const op = puppet.core.avatar.clampRange(win_cfg.opacity, 0.1, 1.0);

    verts.ensureTotalCapacity(gpa, tris.len * 3) catch return null;
    indices.ensureTotalCapacity(gpa, tris.len * 3) catch return null;

    for (tris) |tri| {
        const col: puppet.desktop.sdl3_abi.SDL_FColor = .{
            .r = @as(f32, @floatFromInt(tri.color[0])) / 255.0,
            .g = @as(f32, @floatFromInt(tri.color[1])) / 255.0,
            .b = @as(f32, @floatFromInt(tri.color[2])) / 255.0,
            .a = (@as(f32, @floatFromInt(tri.color[3])) / 255.0) * op,
        };
        const pts = [3][2]f32{ tri.p0, tri.p1, tri.p2 };
        for (pts) |pt| {
            const idx: c_int = @intCast(verts.items.len);
            const sx = cx + (pt[0] - cx) * scale + shift_x;
            const sy = cy + (pt[1] - cy) * scale + shift_y;
            verts.appendAssumeCapacity(.{
                .position = .{ .x = sx, .y = sy },
                .color = col,
                .tex_coord = .{ .x = 0.5, .y = 0.5 },
            });
            indices.appendAssumeCapacity(idx);
        }
    }

    return .{
        .vertices = verts.items,
        .indices = indices.items,
    };
}

fn isDefaultWindowDimensions(w: puppet.core.settings.WindowSettings) bool {
    return (w.width == 360 and w.height == 480) or
        (w.width == 450 and w.height == 600) or
        (w.width * 3 < w.height);
}

fn runDesktop(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
) !void {
    const config_dir = try puppet.core.settings.AppSettings.resolveConfigDirAlloc(gpa, environ_map);
    defer gpa.free(config_dir);

    const primary_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{
        config_dir,
        puppet.core.settings.primary_file_name,
    });
    defer gpa.free(primary_path);
    const had_existing_primary = if (std.Io.Dir.cwd().access(io, primary_path, .{})) |_| true else |_| false;

    var acp_inbox: puppet.acp.AcpInbox = .{};
    defer acp_inbox.deinit(gpa);

    var diag: puppet.core.toml.Diagnostic = .{};
    var config_store = puppet.web.ConfigStore.initFromDir(
        gpa,
        io,
        config_dir,
        true,
        &acp_inbox,
        &diag,
    ) catch |err| {
        if (diag.message.len > 0) {
            try printStderr(
                io,
                "puppet config error ({s}:{d}): {s}\n",
                .{ primary_path, diag.line, diag.message },
            );
        } else {
            try printStderr(io, "puppet config error ({s}): {s}\n", .{ primary_path, @errorName(err) });
        }
        return err;
    };
    defer config_store.deinit();

    const initial_settings = config_store.getSettings(io);
    const start_ms = @as(u64, @intCast(@max(0, std.Io.Clock.awake.now(io).toMilliseconds())));
    var rt = try puppet.PuppetRuntime.init(gpa, initial_settings, 0x5055_5050_4554_0002, start_ms);
    defer rt.deinit();

    const ModelLoadJob = struct {
        io: std.Io,
        environ_map: *const std.process.Environ.Map,
        rt: *puppet.PuppetRuntime,
        outcome: puppet.LoadOutcome = .fallback_procedural,

        fn run(job: *@This()) void {
            job.outcome = loadConfiguredModel(job.io, job.environ_map, job.rt);
        }
    };

    const app_init_settings = rt.settings;
    var load_job: ModelLoadJob = .{
        .io = io,
        .environ_map = environ_map,
        .rt = &rt,
    };
    var load_thread: ?std.Thread = std.Thread.spawn(.{}, ModelLoadJob.run, .{&load_job}) catch null;
    defer if (load_thread) |th| th.join();
    if (load_thread == null) {
        load_job.run();
    }

    const sdl_path_slice = app_init_settings.window.sdlPath();
    var app = try puppet.desktop.sdl3_app.DesktopApp.init(gpa, app_init_settings, .{
        .auto_size_window = !had_existing_primary or isDefaultWindowDimensions(initial_settings.window),
        .sdl_path = if (sdl_path_slice.len > 0) sdl_path_slice else null,
        .io = io,
        .environ_map = environ_map,
    });
    defer app.deinit();

    if (load_thread) |th| {
        th.join();
        load_thread = null;
    }
    var load_outcome = load_job.outcome;

    var synced_settings = app.settings;
    synced_settings.model = rt.settings.model;
    rt.applySettings(synced_settings);
    app.settings = rt.settings;

    var acp_runner = puppet.acp.AcpRunner.init(gpa, io, &acp_inbox);
    defer acp_runner.deinit();
    acp_runner.syncSettings(&rt.settings.acp, "puppet", puppet.version);

    config_store.updateStatus(io, .{
        .fps = @floatFromInt(rt.settings.performance.active_fps),
        .target_fps = rt.settings.performance.active_fps,
        .pacer_mode = @tagName(rt.pacer.mode(start_ms)),
        .emotion = rt.acp_engine.emotion,
        .activity = rt.acp_engine.activity,
        .model_kind = rt.active_model_kind,
        .model_path = rt.activeModelPath(),
        .load_outcome = @tagName(load_outcome),
        .window_width = app.settings.window.width,
        .window_height = app.settings.window.height,
        .acp_running = acp_runner.isRunning(),
        .acp_protocol = rt.acp_engine.negotiated_protocol,
        .acp_processed_frames = rt.acp_engine.processed_frames,
    });

    const static_dir_slice = rt.settings.web.staticDir();
    const config_server = try puppet.web.ConfigServer.start(gpa, io, &config_store, .{
        .host = rt.settings.web.host(),
        .port = rt.settings.web.port,
        .fallback_ephemeral = rt.settings.web.fallback_ephemeral,
        .static_dir = if (static_dir_slice.len > 0) static_dir_slice else null,
    });
    defer config_server.deinit();

    if (config_server.urlAlloc(gpa)) |url| {
        defer gpa.free(url);
        const raw_model_path = rt.activeModelPath();
        const abs_model_path: ?[:0]u8 = if (raw_model_path.len > 0)
            std.Io.Dir.cwd().realPathFileAlloc(io, raw_model_path, gpa) catch null
        else
            null;
        defer if (abs_model_path) |p| gpa.free(p);
        const shown_model_path: []const u8 = if (abs_model_path) |p| p else raw_model_path;
        if (formatStartupStatusAlloc(
            gpa,
            puppet.version,
            url,
            rt.active_model_kind,
            shown_model_path,
            app.settings.window.width,
            app.settings.window.height,
        )) |banner| {
            defer gpa.free(banner);
            printStdout(io, "{s}", .{banner}) catch {};
        } else |_| {}
        if (config_server.port != rt.settings.web.port) {
            printStderr(
                io,
                "puppet web server bound to {s} (configured port {d} was already in use)\n",
                .{ url, rt.settings.web.port },
            ) catch {};
        }
    } else |_| {}

    if (rt.settings.web.open_browser) {
        if (config_server.urlAlloc(gpa)) |url| {
            defer gpa.free(url);
            openUrlInBrowser(io, url);
        } else |_| {}
    }

    var drained_lines: std.ArrayList([]u8) = .empty;
    defer {
        for (drained_lines.items) |l| gpa.free(l);
        drained_lines.deinit(gpa);
    }

    var vrm_verts: std.ArrayList(puppet.desktop.sdl3_abi.SDL_Vertex) = .empty;
    defer vrm_verts.deinit(gpa);
    var vrm_indices: std.ArrayList(c_int) = .empty;
    defer vrm_indices.deinit(gpa);

    var smoothed_fps: f32 = 0.0;
    var prev_ticks: u64 = app.lib.syms.SDL_GetTicks();
    var last_disk_poll_ms: u64 = prev_ticks;
    var trimmed_after_render_gen: u64 = 0;
    var prev_headpat_active = false;
    while (app.running) {
        const now_ticks = app.lib.syms.SDL_GetTicks();
        const dt_ms = now_ticks -| prev_ticks;
        prev_ticks = now_ticks;
        const dt = @as(f32, @floatFromInt(@max(@as(u64, 1), @min(dt_ms, 250)))) / 1000.0;

        if (now_ticks -| last_disk_poll_ms >= 400) {
            last_disk_poll_ms = now_ticks;
            _ = config_store.pollDiskChanges(io);
        }

        drained_lines.clearRetainingCapacity();
        acp_inbox.drain(gpa, io, &drained_lines) catch {};
        for (drained_lines.items) |line| {
            defer gpa.free(line);
            if (rt.ingestAcpLine(line, now_ticks)) |out| {
                acp_runner.flushEngineReplies(&rt.acp_engine);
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

        const actions = config_store.takePendingActions(io);
        if (actions.shutdown) {
            app.running = false;
            break;
        }
        if (actions.reset_acp) {
            rt.resetAcpState();
            app.pacer.markActivity(now_ticks);
        }

        if (actions.settings) |next_settings| {
            var prev_path_buf: [puppet.core.settings.path_capacity]u8 = undefined;
            const prev_slice = rt.settings.model.modelPath();
            const prev_len = @min(prev_slice.len, prev_path_buf.len);
            @memcpy(prev_path_buf[0..prev_len], prev_slice[0..prev_len]);
            const prev_kind = rt.settings.model.kind;

            rt.applySettings(next_settings);
            app.settings = rt.settings;
            app.applySettingsSync();
            app.settings_changed = false;
            acp_runner.syncSettings(&rt.settings.acp, "puppet", puppet.version);

            const next_path = rt.settings.model.modelPath();
            if (!std.mem.eql(u8, prev_path_buf[0..prev_len], next_path) or prev_kind != rt.settings.model.kind) {
                load_outcome = loadConfiguredModel(io, environ_map, &rt);
                app.settings = rt.settings;
            }
            app.requestImmediateRender();
            app.pacer.markActivity(now_ticks);
        } else if (app.settings_changed) {
            app.settings_changed = false;
            rt.applySettings(app.settings);
            config_store.syncWindowFromRuntime(io, rt.settings.window);
        }

        if (actions.reset_view) {
            app.requestImmediateRender();
            app.pacer.markActivity(now_ticks);
        }
        if (actions.preview_emotion) |emo| {
            rt.setPreviewEmotion(emo);
            app.preview_emotion = null;
            app.requestImmediateRender();
            app.pacer.markActivity(now_ticks);
        }

        rt.setHeadHover(app.hovering_head);
        const snap = try rt.step(dt, now_ticks, app.cursor_gaze);
        const headpat_active = rt.isHeadpatActive();
        if (headpat_active != prev_headpat_active) {
            prev_headpat_active = headpat_active;
            app.requestImmediateRender();
            app.pacer.markActivity(now_ticks);
        }
        const inst_fps: f32 = if (dt_ms > 0)
            1000.0 / @as(f32, @floatFromInt(dt_ms))
        else
            @floatFromInt(snap.target_fps);
        smoothed_fps = if (smoothed_fps <= 0.0) inst_fps else smoothed_fps * 0.85 + inst_fps * 0.15;

        config_store.updateStatus(io, .{
            .fps = smoothed_fps,
            .target_fps = snap.target_fps,
            .pacer_mode = @tagName(snap.pacer_mode),
            .emotion = snap.emotion,
            .activity = snap.activity,
            .model_kind = rt.active_model_kind,
            .model_path = rt.activeModelPath(),
            .load_outcome = @tagName(load_outcome),
            .window_width = app.settings.window.width,
            .window_height = app.settings.window.height,
            .acp_running = acp_runner.isRunning(),
            .acp_protocol = rt.acp_engine.negotiated_protocol,
            .acp_processed_frames = rt.acp_engine.processed_frames,
        });

        if (rt.active_model_kind == .live2d and rt.live2d_avatar.hasCpuTexturePixels()) {
            try app.uploadLive2dTexturesAndRelease(&rt.live2d_avatar);
        }
        const vrm_mesh = buildVrmMeshSlice(gpa, &rt, app.settings.window, &vrm_verts, &vrm_indices);
        const keep_running = try app.step(snap.pose, snap.emotion, rt.live2dScene(), vrm_mesh);
        if (rt.active_model_kind == .live2d and
            trimmed_after_render_gen != rt.live2d_avatar.texture_generation and
            app.hasUploadedTextures(rt.live2d_avatar.texture_generation))
        {
            trimmed_after_render_gen = rt.live2d_avatar.texture_generation;
            rt.releaseUploadedTexturePixels();
        }
        if (!keep_running) break;
    }
}

test "validateZeroCliArgs accepts empty invocation and rejects all command-line flags or subcommands" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const empty_invocation = [_][]const u8{"puppet"};
            try validateZeroCliArgs(&empty_invocation);

            const rejected = [_][]const []const u8{
                &.{ "puppet", "--help" },
                &.{ "puppet", "--version" },
                &.{ "puppet", "--config-port", "4173" },
                &.{ "puppet", "proxy", "--", "agy", "acp" },
                &.{ "puppet", "--headless-acp" },
            };
            const pick = rejected[smith.valueRangeAtMost(u8, 0, @intCast(rejected.len - 1))];
            try std.testing.expectError(error.CliNotSupported, validateZeroCliArgs(pick));
        }
    }.property, .{});
}

test "formatStartupStatusAlloc formats banner, version, model line, window size, and webui address" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const port = smith.valueRangeAtMost(u16, 1024, 65535);
            const width = smith.valueRangeAtMost(u32, 160, 3840);
            const height = smith.valueRangeAtMost(u32, 160, 2160);
            const kind = smith.value(puppet.core.avatar.AvatarModelType);
            const use_empty_path = smith.value(bool);
            const model_path = if (use_empty_path) "" else "/abs/path/Hiyori.model3.json";

            const url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}", .{port});
            defer gpa.free(url);

            const banner = try formatStartupStatusAlloc(gpa, puppet.version, url, kind, model_path, width, height);
            defer gpa.free(banner);

            const expected_kind = switch (kind) {
                .live2d => "Live2D",
                .vrm => "VRM",
            };
            const expected_version = try std.fmt.allocPrint(gpa, "Starting puppet v{s}...", .{puppet.version});
            defer gpa.free(expected_version);
            const expected_size = try std.fmt.allocPrint(gpa, "Window size {d}x{d}", .{ width, height });
            defer gpa.free(expected_size);
            const expected_webui = try std.fmt.allocPrint(gpa, "WebUI launched at {s}", .{url});
            defer gpa.free(expected_webui);

            try std.testing.expect(std.mem.indexOf(u8, banner, "/_/    \\____/_/") != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, "@Somme4096") == null);
            try std.testing.expect(std.mem.indexOf(u8, banner, expected_version) != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, expected_kind) != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, if (use_empty_path) "procedural fallback" else model_path) != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, expected_size) != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, expected_webui) != null);
            try std.testing.expect(std.mem.endsWith(u8, banner, "\n"));
        }
    }.property, .{});
}
