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

    runDesktop(gpa, io, init.environ_map) catch |err| switch (err) {
        error.FatalReported => std.process.exit(1),
        else => return err,
    };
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

pub const StartupReport = struct {
    version: []const u8,
    config_path: []const u8 = "",
    config_loaded_files: usize = 1,
    config_bootstrapped: bool = false,
    video_driver: []const u8 = "unknown",
    window_width: u32,
    window_height: u32,
    window_pos_x: i32 = 64,
    window_pos_y: i32 = 64,
    window_borderless: bool = true,
    window_always_on_top: bool = true,
    window_click_through: bool = false,
    cubism_loaded: bool = false,
    cubism_version: u32 = 0,
    cubism_path: []const u8 = "",
    cubism_status: puppet.live2d.cubism_dyn.LoadStatus = .library_not_found,
    cubism_probes: usize = 0,
    cubism_missing_symbol: ?[]const u8 = null,
    sdk_bootstrapped: bool = false,
    requested_kind: puppet.core.avatar.AvatarModelType = .live2d,
    requested_path: []const u8 = "",
    active_kind: puppet.core.avatar.AvatarModelType,
    active_path: []const u8,
    load_outcome: puppet.LoadOutcome = .loaded_requested,
    texture_count: usize = 0,
    drawable_count: usize = 0,
    has_physics: bool = false,
    idle_motion_count: usize = 0,
    expression_count: usize = 0,
    active_fps: u16 = 60,
    idle_fps: u16 = 20,
    idle_timeout_sec: f32 = 3.0,
    pause_when_occluded: bool = true,
    acp_enabled: bool = true,
    acp_transport: puppet.core.settings.AcpTransport = .stdio,
    acp_protocol: puppet.core.settings.AcpProtocolPreference = .auto,
    acp_running: bool = false,
    acp_command: []const u8 = "",
    acp_url: []const u8 = "",
    tts_enabled: bool = false,
    tts_protocol: puppet.core.settings.TtsProtocol = .openai,
    tts_url: []const u8 = "",
    tts_voice: []const u8 = "",
    webui_url: []const u8,
};

fn kindLabel(kind: puppet.core.avatar.AvatarModelType) []const u8 {
    return switch (kind) {
        .live2d => "Live2D",
        .vrm => "VRM",
    };
}

pub fn formatVerboseStartupStatusAlloc(
    gpa: std.mem.Allocator,
    report: StartupReport,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;

    try w.print("{s}\n\nStarting puppet v{s}...\n\n", .{ startup_banner, report.version });

    if (report.config_path.len > 0) {
        try w.print(
            "Config: {s} ({d} loaded file(s), bootstrapped={any})\n",
            .{ report.config_path, report.config_loaded_files, report.config_bootstrapped },
        );
    }

    try w.print(
        "Display: driver={s}, Window size {d}x{d} at ({d}, {d}), borderless={any}, always_on_top={any}, click_through={any}\n",
        .{
            if (report.video_driver.len > 0) report.video_driver else "unknown",
            report.window_width,
            report.window_height,
            report.window_pos_x,
            report.window_pos_y,
            report.window_borderless,
            report.window_always_on_top,
            report.window_click_through,
        },
    );

    if (report.cubism_loaded) {
        var ver_buf: [48]u8 = undefined;
        const ver_str = puppet.live2d.cubism_dyn.formatCubismVersion(report.cubism_version, &ver_buf);
        const shown_lib = if (report.cubism_path.len > 0) report.cubism_path else "(system dynamic linker)";
        try w.print(
            "CubismCore: loaded v{s} from {s} (bootstrapped={any})\n",
            .{ ver_str, shown_lib, report.sdk_bootstrapped },
        );
    } else {
        if (report.cubism_missing_symbol) |sym| {
            try w.print(
                "CubismCore: unavailable (status={s}, probes={d}, missing_symbol={s})\n",
                .{ @tagName(report.cubism_status), report.cubism_probes, sym },
            );
        } else {
            try w.print(
                "CubismCore: unavailable (status={s}, probes={d})\n",
                .{ @tagName(report.cubism_status), report.cubism_probes },
            );
        }
    }

    const req_target = if (report.requested_path.len > 0) report.requested_path else "(built-in default Hiyori)";
    try w.print("Model requested: {s} ({s})\n", .{ kindLabel(report.requested_kind), req_target });

    if (report.active_kind == .live2d and report.active_path.len > 0) {
        try w.print(
            "Model status: outcome={s}, textures={d}, drawables={d}, physics={any}, idle_motions={d}, expressions={d}\n",
            .{
                @tagName(report.load_outcome),
                report.texture_count,
                report.drawable_count,
                report.has_physics,
                report.idle_motion_count,
                report.expression_count,
            },
        );
    } else {
        try w.print("Model status: outcome={s}\n", .{@tagName(report.load_outcome)});
    }

    const active_label = kindLabel(report.active_kind);
    const active_shown = if (report.active_path.len > 0) report.active_path else "(built-in default Hiyori)";
    try w.print("Using {s} model at {s}\n", .{ active_label, active_shown });

    try w.print(
        "Pacer: active={d}fps, idle={d}fps, idle_timeout={d:.1}s, pause_occluded={any}\n",
        .{ report.active_fps, report.idle_fps, report.idle_timeout_sec, report.pause_when_occluded },
    );

    if (report.acp_transport == .stdio) {
        const shown_cmd = if (report.acp_command.len > 0) report.acp_command else "(none)";
        try w.print(
            "ACP: enabled={any}, transport={s}, protocol={s}, running={any}, command={s}\n",
            .{ report.acp_enabled, @tagName(report.acp_transport), @tagName(report.acp_protocol), report.acp_running, shown_cmd },
        );
    } else {
        const shown_url = if (report.acp_url.len > 0) report.acp_url else "(none)";
        try w.print(
            "ACP: enabled={any}, transport={s}, protocol={s}, running={any}, url={s}\n",
            .{ report.acp_enabled, @tagName(report.acp_transport), @tagName(report.acp_protocol), report.acp_running, shown_url },
        );
    }

    const shown_tts_url = if (report.tts_url.len > 0)
        report.tts_url
    else
        puppet.audio.tts.defaultUrl(report.tts_protocol);
    const shown_tts_voice = if (report.tts_voice.len > 0)
        report.tts_voice
    else blk: {
        const def_voice = puppet.audio.tts.defaultVoice(report.tts_protocol);
        break :blk if (def_voice.len > 0) def_voice else "(default)";
    };
    try w.print(
        "TTS: enabled={any}, protocol={s}, voice={s}, url={s}\n",
        .{ report.tts_enabled, @tagName(report.tts_protocol), shown_tts_voice, shown_tts_url },
    );

    try w.print("WebUI launched at {s}\n", .{report.webui_url});
    return out.toOwnedSlice();
}

pub fn formatStartupStatusAlloc(
    gpa: std.mem.Allocator,
    version: []const u8,
    webui_url: []const u8,
    model_kind: puppet.core.avatar.AvatarModelType,
    model_path: []const u8,
    window_width: u32,
    window_height: u32,
) ![]u8 {
    return formatVerboseStartupStatusAlloc(gpa, .{
        .version = version,
        .window_width = window_width,
        .window_height = window_height,
        .requested_kind = model_kind,
        .requested_path = model_path,
        .active_kind = model_kind,
        .active_path = model_path,
        .load_outcome = if (model_path.len > 0) .loaded_requested else .loaded_default_hiyori,
        .webui_url = webui_url,
    });
}

pub const ModelLoadErrorReport = struct {
    phase: []const u8 = "startup",
    requested_kind: puppet.core.avatar.AvatarModelType = .live2d,
    requested_path: []const u8 = "",
    error_name: []const u8,
    config_path: []const u8 = "",
    cubism_loaded: bool = false,
    cubism_version: u32 = 0,
    cubism_path: []const u8 = "",
    cubism_status: puppet.live2d.cubism_dyn.LoadStatus = .library_not_found,
    cubism_probes: usize = 0,
    cubism_missing_symbol: ?[]const u8 = null,
    sdk_bootstrapped: bool = false,
};

fn endsWithIgnoreCase(haystack: []const u8, suffix: []const u8) bool {
    if (haystack.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[haystack.len - suffix.len ..], suffix);
}

fn inferRequestedKind(
    fallback_kind: puppet.core.avatar.AvatarModelType,
    path: []const u8,
) puppet.core.avatar.AvatarModelType {
    if (endsWithIgnoreCase(path, ".vrm") or endsWithIgnoreCase(path, ".glb")) return .vrm;
    if (endsWithIgnoreCase(path, ".model3.json") or endsWithIgnoreCase(path, ".moc3")) return .live2d;
    return fallback_kind;
}

pub fn formatModelLoadErrorAlloc(
    gpa: std.mem.Allocator,
    report: ModelLoadErrorReport,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;

    const eff_kind = inferRequestedKind(report.requested_kind, report.requested_path);
    const target = if (report.requested_path.len > 0)
        report.requested_path
    else switch (eff_kind) {
        .live2d => "(built-in default Hiyori)",
        .vrm => "(unconfigured VRM model_path)",
    };

    try w.print(
        "puppet avatar error ({s}): failed to load {s} model {s}: {s}\n",
        .{ report.phase, kindLabel(eff_kind), target, report.error_name },
    );

    if (eff_kind == .live2d) {
        if (report.cubism_loaded) {
            var ver_buf: [48]u8 = undefined;
            const ver_str = puppet.live2d.cubism_dyn.formatCubismVersion(report.cubism_version, &ver_buf);
            const shown_lib = if (report.cubism_path.len > 0) report.cubism_path else "(system dynamic linker)";
            try w.print(
                "  CubismCore: loaded v{s} from {s} (bootstrapped={any})\n",
                .{ ver_str, shown_lib, report.sdk_bootstrapped },
            );
        } else if (report.cubism_missing_symbol) |sym| {
            try w.print(
                "  CubismCore: unavailable (status={s}, probes={d}, missing_symbol={s}, bootstrapped={any})\n",
                .{ @tagName(report.cubism_status), report.cubism_probes, sym, report.sdk_bootstrapped },
            );
        } else {
            try w.print(
                "  CubismCore: unavailable (status={s}, probes={d}, bootstrapped={any})\n",
                .{ @tagName(report.cubism_status), report.cubism_probes, report.sdk_bootstrapped },
            );
        }
    }

    if (std.mem.eql(u8, report.error_name, "CubismCoreLibraryNotFound") or
        std.mem.eql(u8, report.error_name, "MissingRequiredSymbol") or
        std.mem.eql(u8, report.error_name, "InvalidCoreVersion"))
    {
        try w.print(
            "  Hint: install {s}, set PUPPET_CUBISM_PATH or model.cubism_lib_path, or run 'zig build fetch-live2d'.\n",
            .{puppet.platformCubismLibName()},
        );
    } else if (std.mem.eql(u8, report.error_name, "DefaultHiyoriNotFound")) {
        try w.print(
            "  Hint: set model.model_path in config.toml or allow Live2D SDK provisioning into $XDG_DATA_HOME/puppet/live2d.\n",
            .{},
        );
    } else if (std.mem.eql(u8, report.error_name, "MissingVrmModelPath")) {
        try w.print(
            "  Hint: model.kind is set to 'vrm', set a valid .vrm or .glb path in model.model_path.\n",
            .{},
        );
    } else if (std.mem.eql(u8, report.error_name, "FileNotFound") or
        std.mem.eql(u8, report.error_name, "AccessDenied") or
        std.mem.eql(u8, report.error_name, "NotDir"))
    {
        try w.print(
            "  Hint: verify that the model path and all referenced asset files exist and are readable.\n",
            .{},
        );
    } else if (eff_kind == .vrm) {
        try w.print(
            "  Hint: verify that the VRM or GLB file is a valid glTF 2.0 binary containing at least one visible triangle mesh.\n",
            .{},
        );
    } else {
        try w.print(
            "  Hint: verify that the .model3.json file references a valid .moc3 binary and non-empty texture set.\n",
            .{},
        );
    }

    if (report.config_path.len > 0) {
        try w.print("  Config: {s}\n", .{report.config_path});
    }
    return out.toOwnedSlice();
}

fn emitFatalModelError(
    gpa: std.mem.Allocator,
    io: std.Io,
    phase: []const u8,
    requested_kind: puppet.core.avatar.AvatarModelType,
    requested_path: []const u8,
    error_name: []const u8,
    config_path: []const u8,
    rt: *const puppet.PuppetRuntime,
) void {
    const c_diag = &rt.live2d_avatar.cubism_diagnostics;
    if (formatModelLoadErrorAlloc(gpa, .{
        .phase = phase,
        .requested_kind = requested_kind,
        .requested_path = requested_path,
        .error_name = error_name,
        .config_path = config_path,
        .cubism_loaded = rt.live2d_avatar.cubism_lib != null,
        .cubism_version = c_diag.version,
        .cubism_path = rt.cubismLoadedPath(),
        .cubism_status = c_diag.status,
        .cubism_probes = c_diag.attempted_count,
        .cubism_missing_symbol = c_diag.missing_symbol,
        .sdk_bootstrapped = rt.sdk_bootstrapped,
    })) |msg| {
        defer gpa.free(msg);
        printStderr(io, "{s}", .{msg}) catch {};
    } else |_| {
        printStderr(
            io,
            "puppet avatar error ({s}): failed to load {s} model {s}: {s}\n",
            .{ phase, kindLabel(requested_kind), requested_path, error_name },
        ) catch {};
    }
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
) !puppet.LoadOutcome {
    var req_buf: [puppet.core.settings.path_capacity]u8 = undefined;
    const cur = rt.settings.model.modelPath();
    const req: ?[]const u8 = if (cur.len > 0) blk: {
        const len = @min(cur.len, req_buf.len);
        @memcpy(req_buf[0..len], cur[0..len]);
        break :blk req_buf[0..len];
    } else null;
    return rt.loadModel(io, environ_map, req);
}

fn buildVrmMeshSlice(
    gpa: std.mem.Allocator,
    rt: *puppet.PuppetRuntime,
    win_cfg: puppet.core.settings.WindowSettings,
    verts: *std.ArrayList(puppet.desktop.sdl3_abi.SDL_Vertex),
    indices: *std.ArrayList(c_int),
) !?puppet.desktop.sdl3_app.MeshSlice {
    if (rt.active_model_kind != .vrm) return null;
    verts.clearRetainingCapacity();
    indices.clearRetainingCapacity();

    const win_w: f32 = @floatFromInt(@max(@as(u32, 160), win_cfg.width));
    const win_h: f32 = @floatFromInt(@max(@as(u32, 160), win_cfg.height));
    const tris = try rt.vrm_avatar.projectTriangles(win_w, win_h);
    if (tris.len == 0) return error.EmptyProjectedVrmMesh;

    const scale = puppet.core.avatar.clampRange(rt.settings.model.scale, 0.25, 4.0);
    const cx = win_w * 0.5;
    const cy = win_h * 0.5;
    const shift_x = puppet.core.avatar.clampRange(rt.settings.model.offset_x, -2.0, 2.0) * win_w * 0.25;
    const shift_y = -puppet.core.avatar.clampRange(rt.settings.model.offset_y, -2.0, 2.0) * win_h * 0.25;
    const op = puppet.core.avatar.clampRange(win_cfg.opacity, 0.1, 1.0);

    try verts.ensureTotalCapacity(gpa, tris.len * 3);
    try indices.ensureTotalCapacity(gpa, tris.len * 3);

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
            printStderr(
                io,
                "puppet config error ({s}:{d}): {s}\n",
                .{ primary_path, diag.line, diag.message },
            ) catch {};
        } else {
            printStderr(io, "puppet config error ({s}): {s}\n", .{ primary_path, @errorName(err) }) catch {};
        }
        return error.FatalReported;
    };
    defer config_store.deinit();

    const initial_settings = config_store.getSettings(io);
    const start_ms = @as(u64, @intCast(@max(0, std.Io.Clock.awake.now(io).toMilliseconds())));
    var rt = try puppet.PuppetRuntime.init(gpa, initial_settings, 0x5055_5050_4554_0002, start_ms);
    defer rt.deinit();
    rt.allow_sdk_bootstrap = true;

    const ModelLoadJob = struct {
        io: std.Io,
        environ_map: *const std.process.Environ.Map,
        rt: *puppet.PuppetRuntime,
        result: anyerror!puppet.LoadOutcome = error.ModelNotLoaded,

        fn run(job: *@This()) void {
            job.result = loadConfiguredModel(job.io, job.environ_map, job.rt);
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
    var app = puppet.desktop.sdl3_app.DesktopApp.init(gpa, app_init_settings, .{
        .auto_size_window = !had_existing_primary or isDefaultWindowDimensions(initial_settings.window),
        .sdl_path = if (sdl_path_slice.len > 0) sdl_path_slice else null,
        .io = io,
        .environ_map = environ_map,
    }) catch |err| {
        printStderr(io, "puppet desktop init error: {s}\n", .{@errorName(err)}) catch {};
        return error.FatalReported;
    };
    defer app.deinit();

    if (load_thread) |th| {
        th.join();
        load_thread = null;
    }
    var load_outcome = load_job.result catch |err| {
        emitFatalModelError(
            gpa,
            io,
            "startup",
            initial_settings.model.kind,
            initial_settings.model.modelPath(),
            @errorName(err),
            primary_path,
            &rt,
        );
        return error.FatalReported;
    };

    var synced_settings = app.settings;
    synced_settings.model = rt.settings.model;
    rt.applySettings(synced_settings);
    app.settings = rt.settings;

    var acp_runner = puppet.acp.AcpRunner.init(gpa, io, &acp_inbox);
    defer acp_runner.deinit();
    _ = acp_runner.syncSettings(&rt.settings.acp, "puppet", puppet.version);

    const config_loaded_files_count = config_store.loaded.loaded_files.len;

    config_store.updateStatus(io, .{
        .fps = @floatFromInt(rt.settings.performance.active_fps),
        .target_fps = rt.settings.performance.active_fps,
        .pacer_mode = @tagName(rt.pacer.mode(start_ms)),
        .emotion = rt.acp_engine.emotion,
        .activity = rt.acp_engine.activity,
        .model_kind = rt.active_model_kind,
        .model_path = rt.activeModelPath(),
        .requested_model_path = rt.settings.model.modelPath(),
        .load_outcome = @tagName(load_outcome),
        .last_load_error = rt.last_load_error orelse "",
        .cubism_loaded = rt.live2d_avatar.cubism_lib != null,
        .cubism_lib_path = rt.cubismLoadedPath(),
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

        const raw_cubism_path = rt.cubismLoadedPath();
        const abs_cubism_path: ?[:0]u8 = if (raw_cubism_path.len > 0)
            std.Io.Dir.cwd().realPathFileAlloc(io, raw_cubism_path, gpa) catch null
        else
            null;
        defer if (abs_cubism_path) |p| gpa.free(p);
        const shown_cubism_path: []const u8 = if (abs_cubism_path) |p| p else raw_cubism_path;

        const c_diag = &rt.live2d_avatar.cubism_diagnostics;
        const drawable_count = if (rt.live2d_avatar.cubism_model) |*cm| cm.drawableCount() else 0;
        const expr_count = rt.live2d_avatar.expressions.definitions.items.len;

        if (formatVerboseStartupStatusAlloc(gpa, .{
            .version = puppet.version,
            .config_path = primary_path,
            .config_loaded_files = config_loaded_files_count,
            .config_bootstrapped = !had_existing_primary,
            .video_driver = app.videoDriverName(),
            .window_width = app.settings.window.width,
            .window_height = app.settings.window.height,
            .window_pos_x = app.settings.window.pos_x,
            .window_pos_y = app.settings.window.pos_y,
            .window_borderless = app.settings.window.borderless,
            .window_always_on_top = app.settings.window.always_on_top,
            .window_click_through = app.settings.window.click_through,
            .cubism_loaded = rt.live2d_avatar.cubism_lib != null,
            .cubism_version = c_diag.version,
            .cubism_path = shown_cubism_path,
            .cubism_status = c_diag.status,
            .cubism_probes = c_diag.attempted_count,
            .cubism_missing_symbol = c_diag.missing_symbol,
            .sdk_bootstrapped = rt.sdk_bootstrapped,
            .requested_kind = initial_settings.model.kind,
            .requested_path = initial_settings.model.modelPath(),
            .active_kind = rt.active_model_kind,
            .active_path = shown_model_path,
            .load_outcome = load_outcome,
            .texture_count = rt.live2d_avatar.textures.items.len,
            .drawable_count = drawable_count,
            .has_physics = rt.live2d_avatar.physics_rig != null,
            .idle_motion_count = rt.live2d_avatar.idle_motions.items.len,
            .expression_count = expr_count,
            .active_fps = rt.settings.performance.active_fps,
            .idle_fps = rt.settings.performance.idle_fps,
            .idle_timeout_sec = rt.settings.performance.idle_timeout_sec,
            .pause_when_occluded = rt.settings.performance.pause_when_occluded,
            .acp_enabled = rt.settings.acp.enabled,
            .acp_transport = rt.settings.acp.transport,
            .acp_protocol = rt.settings.acp.protocol,
            .acp_running = acp_runner.isRunning(),
            .acp_command = rt.settings.acp.command(),
            .acp_url = rt.settings.acp.url(),
            .tts_enabled = rt.settings.tts.enabled,
            .tts_protocol = rt.settings.tts.protocol,
            .tts_url = rt.settings.tts.url(),
            .tts_voice = rt.settings.tts.voice(),
            .webui_url = url,
        })) |banner| {
            defer gpa.free(banner);
            printStdout(io, "{s}", .{banner}) catch {};
        } else |_| {}
        if (rt.settings.web.port != 0 and config_server.port != rt.settings.web.port) {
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

    var speech_chunker: puppet.audio.tts.SpeechChunker = .{};
    defer speech_chunker.deinit(gpa);
    speech_chunker.applyTtsSettings(&rt.settings.tts);
    var speech_sentences: std.ArrayList([]u8) = .empty;
    defer {
        for (speech_sentences.items) |s| gpa.free(s);
        speech_sentences.deinit(gpa);
    }
    var ready_clips: std.ArrayList(puppet.audio.pcm.DecodedAudio) = .empty;
    defer {
        for (ready_clips.items) |*c| c.deinit(gpa);
        ready_clips.deinit(gpa);
    }
    const speech_worker = try puppet.audio.tts.SpeechWorker.init(gpa, io);
    defer speech_worker.deinit();

    var vrm_verts: std.ArrayList(puppet.desktop.sdl3_abi.SDL_Vertex) = .empty;
    defer vrm_verts.deinit(gpa);
    var vrm_indices: std.ArrayList(c_int) = .empty;
    defer vrm_indices.deinit(gpa);

    var smoothed_fps: f32 = 0.0;
    var prev_ticks: u64 = app.lib.syms.SDL_GetTicks();
    var last_disk_poll_ms: u64 = prev_ticks;
    var trimmed_after_render_gen: u64 = 0;
    var prev_headpat_active = false;
    var prev_tts_failed_jobs: u64 = 0;
    while (app.running) {
        const now_ticks = app.lib.syms.SDL_GetTicks();
        const dt_ms = now_ticks -| prev_ticks;
        prev_ticks = now_ticks;
        const dt = @as(f32, @floatFromInt(@max(@as(u64, 1), @min(dt_ms, 250)))) / 1000.0;
        const audio_dt = @as(f32, @floatFromInt(dt_ms)) / 1000.0;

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
                if (out.cancelled) {
                    speech_chunker.clear();
                    speech_worker.cancelAll();
                    app.clearAudioPlayback();
                } else if (out.audio_base64.len > 0) {
                    speech_chunker.clear();
                    speech_worker.enqueueDirectAudioBase64(out.audio_mime, out.audio_base64) catch {};
                } else if (rt.settings.tts.enabled and !out.turn_received_audio) {
                    if (out.speech_flush and out.speech_delta.len == 0) {
                        speech_chunker.flush(gpa, &speech_sentences) catch {};
                    }
                    if (out.speech_delta.len > 0) {
                        speech_chunker.pushDelta(gpa, out.speech_delta, &speech_sentences) catch {};
                    }
                    if (out.turn_finished or (out.speech_flush and out.speech_delta.len > 0)) {
                        speech_chunker.flush(gpa, &speech_sentences) catch {};
                    }
                    for (speech_sentences.items) |sentence| {
                        defer gpa.free(sentence);
                        speech_worker.enqueueTts(rt.settings.tts, sentence) catch {};
                    }
                    speech_sentences.clearRetainingCapacity();
                }
                const keep_awake = out.wake_active or rt.isAudioPlaying();
                app.pacer.setExternalActive(keep_awake, now_ticks);
                if (keep_awake) {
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
            speech_chunker.clear();
            speech_worker.cancelAll();
            app.clearAudioPlayback();
            app.pacer.markActivity(now_ticks);
        }

        if (actions.settings) |next_settings| {
            var prev_path_buf: [puppet.core.settings.path_capacity]u8 = undefined;
            const prev_slice = rt.settings.model.modelPath();
            const prev_len = @min(prev_slice.len, prev_path_buf.len);
            @memcpy(prev_path_buf[0..prev_len], prev_slice[0..prev_len]);

            var prev_cubism_buf: [puppet.core.settings.path_capacity]u8 = undefined;
            const prev_cubism_slice = rt.settings.model.cubismLibPath();
            const prev_cubism_len = @min(prev_cubism_slice.len, prev_cubism_buf.len);
            @memcpy(prev_cubism_buf[0..prev_cubism_len], prev_cubism_slice[0..prev_cubism_len]);

            const prev_kind = rt.settings.model.kind;
            const prev_tts_enabled = rt.settings.tts.enabled;

            rt.applySettings(next_settings);
            speech_chunker.applyTtsSettings(&rt.settings.tts);
            app.settings = rt.settings;
            app.applySettingsSync();
            app.setAudioVolume(rt.settings.tts.volume);
            app.settings_changed = false;
            if (prev_tts_enabled and !rt.settings.tts.enabled) {
                speech_chunker.clear();
                speech_worker.cancelAll();
                rt.clearAudioPlayback();
                app.clearAudioPlayback();
            }
            const sync_outcome = acp_runner.syncSettings(&rt.settings.acp, "puppet", puppet.version);
            if (sync_outcome != .unchanged) {
                acp_inbox.clear(gpa, io);
                rt.resetAcpState();
                speech_chunker.clear();
                speech_worker.cancelAll();
                app.clearAudioPlayback();
            }

            const next_path = rt.settings.model.modelPath();
            const path_changed = !std.mem.eql(u8, prev_path_buf[0..prev_len], next_path);
            const cubism_changed = !std.mem.eql(u8, prev_cubism_buf[0..prev_cubism_len], rt.settings.model.cubismLibPath());
            const kind_changed = prev_kind != rt.settings.model.kind;
            const requested_unloaded = if (next_path.len > 0)
                !std.mem.eql(u8, rt.activeModelPath(), next_path) or !rt.hasRenderableScene()
            else
                rt.settings.model.kind == .live2d and !rt.hasRenderableScene();

            if (path_changed or kind_changed or cubism_changed or (actions.reload_model and requested_unloaded)) {
                load_outcome = loadConfiguredModel(io, environ_map, &rt) catch |err| {
                    emitFatalModelError(
                        gpa,
                        io,
                        "reload",
                        rt.settings.model.kind,
                        next_path,
                        @errorName(err),
                        primary_path,
                        &rt,
                    );
                    return error.FatalReported;
                };
                app.settings = rt.settings;
                printStdout(
                    io,
                    "Model switched: outcome={s}, kind={s}, active={s}\n",
                    .{ @tagName(load_outcome), kindLabel(rt.active_model_kind), rt.activeModelPath() },
                ) catch {};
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
            app.requestImmediateRender();
            app.pacer.markActivity(now_ticks);
        }
        const tts_test_text = actions.ttsTestText();
        if (tts_test_text.len > 0) {
            var test_chunker: puppet.audio.tts.SpeechChunker = .{};
            defer test_chunker.deinit(gpa);
            test_chunker.applyTtsSettings(&rt.settings.tts);
            test_chunker.pushDelta(gpa, tts_test_text, &speech_sentences) catch {};
            test_chunker.flush(gpa, &speech_sentences) catch {};
            if (speech_sentences.items.len == 0) {
                speech_worker.enqueueTts(rt.settings.tts, tts_test_text) catch {};
            } else {
                for (speech_sentences.items) |sentence| {
                    defer gpa.free(sentence);
                    speech_worker.enqueueTts(rt.settings.tts, sentence) catch {};
                }
                speech_sentences.clearRetainingCapacity();
            }
            app.pacer.markActivity(now_ticks);
        }

        speech_worker.drainReadyClips(&ready_clips) catch {};
        for (ready_clips.items) |clip| {
            rt.enqueueAudioClip(clip) catch {};
        }
        ready_clips.clearRetainingCapacity();
        while (rt.takeNextDeviceAudioClip(if (app.audio_stream != null) app.audio_sample_rate else 0)) |started| {
            app.playAudioSamples(started.sample_rate, started.samples, rt.settings.tts.volume);
            app.pacer.markActivity(now_ticks);
        }

        rt.setHeadHover(app.hovering_head);
        const snap = rt.stepWithAudioDelta(dt, audio_dt, now_ticks, app.cursor_gaze) catch |err| {
            emitFatalModelError(
                gpa,
                io,
                "render",
                rt.active_model_kind,
                rt.activeModelPath(),
                @errorName(err),
                primary_path,
                &rt,
            );
            return error.FatalReported;
        };
        while (rt.takeNextDeviceAudioClip(if (app.audio_stream != null) app.audio_sample_rate else 0)) |started| {
            app.playAudioSamples(started.sample_rate, started.samples, rt.settings.tts.volume);
            app.pacer.markActivity(now_ticks);
        }
        if (rt.isAudioPlaying()) {
            app.pacer.setExternalActive(true, now_ticks);
            app.pacer.markActivity(now_ticks);
        } else if (rt.acp_engine.activity == .idle) {
            app.pacer.setExternalActive(false, now_ticks);
        }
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

        var tts_err_buf: [96]u8 = @splat(0);
        const tts_status = speech_worker.snapshotStatus(&tts_err_buf);
        if (tts_status.failed_jobs > prev_tts_failed_jobs) {
            prev_tts_failed_jobs = tts_status.failed_jobs;
            if (tts_status.last_error.len > 0) {
                printStderr(io, "puppet tts error: {s}\n", .{tts_status.last_error}) catch {};
            }
        }

        config_store.updateStatus(io, .{
            .fps = smoothed_fps,
            .target_fps = snap.target_fps,
            .pacer_mode = @tagName(snap.pacer_mode),
            .emotion = snap.emotion,
            .activity = snap.activity,
            .model_kind = rt.active_model_kind,
            .model_path = rt.activeModelPath(),
            .requested_model_path = rt.settings.model.modelPath(),
            .load_outcome = @tagName(load_outcome),
            .last_load_error = rt.last_load_error orelse "",
            .cubism_loaded = rt.live2d_avatar.cubism_lib != null,
            .cubism_lib_path = rt.cubismLoadedPath(),
            .window_width = app.settings.window.width,
            .window_height = app.settings.window.height,
            .acp_running = acp_runner.isRunning(),
            .acp_protocol = rt.acp_engine.negotiated_protocol,
            .acp_processed_frames = rt.acp_engine.processed_frames,
            .tts_pending_jobs = tts_status.pending_jobs,
            .tts_completed_clips = tts_status.completed_clips,
            .tts_failed_jobs = tts_status.failed_jobs,
            .tts_last_error = tts_status.last_error,
            .tts_playing = rt.isAudioPlaying(),
        });

        if (rt.active_model_kind == .live2d and rt.live2d_avatar.hasCpuTexturePixels()) {
            app.uploadLive2dTexturesAndRelease(&rt.live2d_avatar) catch |err| {
                emitFatalModelError(
                    gpa,
                    io,
                    "texture-upload",
                    .live2d,
                    rt.activeModelPath(),
                    @errorName(err),
                    primary_path,
                    &rt,
                );
                return error.FatalReported;
            };
        }
        const l2d_scene = rt.live2dScene();
        if (rt.active_model_kind == .live2d and l2d_scene == null) {
            emitFatalModelError(
                gpa,
                io,
                "render",
                .live2d,
                rt.activeModelPath(),
                "NoRenderableLive2dScene",
                primary_path,
                &rt,
            );
            return error.FatalReported;
        }
        if (l2d_scene == null and app.live2d_textures.items.len > 0) {
            app.clearLive2dTextures();
        }
        const vrm_mesh = buildVrmMeshSlice(gpa, &rt, app.settings.window, &vrm_verts, &vrm_indices) catch |err| {
            emitFatalModelError(
                gpa,
                io,
                "render",
                .vrm,
                rt.activeModelPath(),
                @errorName(err),
                primary_path,
                &rt,
            );
            return error.FatalReported;
        };
        const keep_running = app.step(l2d_scene, vrm_mesh) catch |err| {
            emitFatalModelError(
                gpa,
                io,
                "render",
                rt.active_model_kind,
                rt.activeModelPath(),
                @errorName(err),
                primary_path,
                &rt,
            );
            return error.FatalReported;
        };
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
            try std.testing.expect(std.mem.indexOf(u8, banner, "Display: driver=") != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, "CubismCore: ") != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, "Model requested: ") != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, "Model status: outcome=") != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, "Pacer: active=") != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, "ACP: enabled=") != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, "TTS: enabled=") != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, if (use_empty_path) "(built-in default Hiyori)" else model_path) != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, expected_size) != null);
            try std.testing.expect(std.mem.indexOf(u8, banner, expected_webui) != null);
            try std.testing.expect(std.mem.endsWith(u8, banner, "\n"));

            const l2d_err = try formatModelLoadErrorAlloc(gpa, .{
                .phase = if (smith.value(bool)) "startup" else "reload",
                .requested_kind = .live2d,
                .requested_path = "/tmp/missing/Mayoi.model3.json",
                .error_name = "CubismCoreLibraryNotFound",
                .config_path = "/tmp/puppet/config.toml",
                .cubism_loaded = false,
                .cubism_probes = 7,
                .sdk_bootstrapped = false,
            });
            defer gpa.free(l2d_err);
            try std.testing.expect(std.mem.indexOf(u8, l2d_err, "puppet avatar error (") != null);
            try std.testing.expect(std.mem.indexOf(u8, l2d_err, "failed to load Live2D model /tmp/missing/Mayoi.model3.json: CubismCoreLibraryNotFound") != null);
            try std.testing.expect(std.mem.indexOf(u8, l2d_err, "CubismCore: unavailable (status=library_not_found, probes=7, bootstrapped=false)") != null);
            try std.testing.expect(std.mem.indexOf(u8, l2d_err, "Config: /tmp/puppet/config.toml") != null);

            const vrm_err = try formatModelLoadErrorAlloc(gpa, .{
                .phase = "reload",
                .requested_kind = .vrm,
                .requested_path = "/tmp/broken/Avatar.vrm",
                .error_name = "EmptyVrmMesh",
                .config_path = "/tmp/puppet/config.toml",
            });
            defer gpa.free(vrm_err);
            try std.testing.expect(std.mem.indexOf(u8, vrm_err, "failed to load VRM model /tmp/broken/Avatar.vrm: EmptyVrmMesh") != null);
            try std.testing.expect(std.mem.indexOf(u8, vrm_err, "VRM or GLB") != null);
        }
    }.property, .{});
}
