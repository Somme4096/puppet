const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const DynLib = core.dynlib.DynLib;
const abi = @import("sdl3_abi.zig");

pub const BackendKind = enum {
    sdl_native,
    win32,
    cocoa,
    x11,
    wayland,
    unsupported,
};

pub fn selectBackend(
    os_tag: std.Target.Os.Tag,
    has_sdl_native: bool,
    video_driver: []const u8,
) BackendKind {
    if (has_sdl_native) return .sdl_native;
    return switch (os_tag) {
        .windows => .win32,
        .macos => .cocoa,
        .linux => if (std.ascii.eqlIgnoreCase(video_driver, "x11"))
            .x11
        else if (std.ascii.eqlIgnoreCase(video_driver, "wayland"))
            .wayland
        else
            .unsupported,
        else => .unsupported,
    };
}

pub const GWL_EXSTYLE: i32 = -20;
pub const WS_EX_TRANSPARENT: i32 = 0x00000020;
pub const WS_EX_LAYERED: i32 = 0x00080000;
pub const LWA_ALPHA: u32 = 0x00000002;
const SWP_NOSIZE: u32 = 0x0001;
const SWP_NOMOVE: u32 = 0x0002;
const SWP_NOZORDER: u32 = 0x0004;
const SWP_NOACTIVATE: u32 = 0x0010;
const SWP_FRAMECHANGED: u32 = 0x0020;

pub const Win32ExStyleUpdate = struct {
    ex_style: i32,
    layered: bool,
    alpha: u8,
};

pub fn computeWin32ExStyleUpdate(
    current_ex_style: i32,
    click_through: bool,
    opacity: f32,
) Win32ExStyleUpdate {
    const clamped = if (std.math.isFinite(opacity)) core.avatar.clamp01(opacity) else 1.0;
    const alpha: u8 = @intFromFloat(@round(clamped * 255.0));
    const layered = click_through or clamped < 1.0;
    var style = current_ex_style;
    if (click_through) {
        style |= WS_EX_TRANSPARENT;
    } else {
        style &= ~WS_EX_TRANSPARENT;
    }
    if (layered) {
        style |= WS_EX_LAYERED;
    } else {
        style &= ~WS_EX_LAYERED;
    }
    return .{
        .ex_style = style,
        .layered = layered,
        .alpha = alpha,
    };
}

pub const X11ShapeKind = struct {
    pub const bounding: c_int = 0;
    pub const clip: c_int = 1;
    pub const input: c_int = 2;
};

pub const X11ShapeOp = struct {
    pub const set: c_int = 0;
};

pub const X11RectOrder = struct {
    pub const unsorted: c_int = 0;
};

pub const XRectangle = extern struct {
    x: i16 = 0,
    y: i16 = 0,
    width: u16 = 0,
    height: u16 = 0,
};

pub const WlProxy = opaque {};
pub const WlEventQueue = opaque {};

pub const WlInterface = extern struct {
    name: [*:0]const u8,
    version: c_int,
    method_count: c_int,
    methods: ?*const anyopaque,
    event_count: c_int,
    events: ?*const anyopaque,
};

pub const WlArgument = extern union {
    i: i32,
    u: u32,
    f: i32,
    s: ?[*:0]const u8,
    o: ?*anyopaque,
    n: u32,
    a: ?*anyopaque,
    h: i32,
};

const WlRegistryListener = extern struct {
    global: *const fn (
        data: ?*anyopaque,
        registry: *WlProxy,
        name: u32,
        interface: [*:0]const u8,
        version: u32,
    ) callconv(.c) void,
    global_remove: *const fn (
        data: ?*anyopaque,
        registry: *WlProxy,
        name: u32,
    ) callconv(.c) void,
};

const WlRegistryContext = struct {
    compositor_name: ?u32 = null,
};

fn wlRegistryGlobal(
    data: ?*anyopaque,
    registry: *WlProxy,
    name: u32,
    interface: [*:0]const u8,
    version: u32,
) callconv(.c) void {
    _ = registry;
    _ = version;
    const raw = data orelse return;
    const ctx: *WlRegistryContext = @ptrCast(@alignCast(raw));
    if (std.mem.eql(u8, std.mem.span(interface), "wl_compositor")) {
        ctx.compositor_name = name;
    }
}

fn wlRegistryGlobalRemove(
    data: ?*anyopaque,
    registry: *WlProxy,
    name: u32,
) callconv(.c) void {
    _ = data;
    _ = registry;
    _ = name;
}

const wl_registry_listener: WlRegistryListener = .{
    .global = wlRegistryGlobal,
    .global_remove = wlRegistryGlobalRemove,
};

const wl_display_op_get_registry: u32 = 1;
const wl_registry_op_bind: u32 = 0;
const wl_compositor_op_create_region: u32 = 1;
const wl_surface_op_set_input_region: u32 = 5;
const wl_surface_op_commit: u32 = 6;
const wl_region_op_destroy: u32 = 0;

const X11Library = struct {
    xext: DynLib,
    x11: DynLib,
    XShapeCombineRectangles: *const fn (
        dpy: *anyopaque,
        dest: c_ulong,
        dest_kind: c_int,
        x_off: c_int,
        y_off: c_int,
        rects: ?[*]const XRectangle,
        n_rects: c_int,
        op: c_int,
        ordering: c_int,
    ) callconv(.c) void,
    XShapeCombineMask: *const fn (
        dpy: *anyopaque,
        dest: c_ulong,
        dest_kind: c_int,
        x_off: c_int,
        y_off: c_int,
        src: c_ulong,
        op: c_int,
    ) callconv(.c) void,
    XFlush: *const fn (dpy: *anyopaque) callconv(.c) c_int,

    fn open() ?X11Library {
        var xext = openFirst(&.{ "libXext.so.6", "libXext.so" }) orelse return null;
        errdefer xext.close();
        var x11 = openFirst(&.{ "libX11.so.6", "libX11.so" }) orelse return null;
        errdefer x11.close();

        const combine_rects = xext.lookup(
            *const fn (*anyopaque, c_ulong, c_int, c_int, c_int, ?[*]const XRectangle, c_int, c_int, c_int) callconv(.c) void,
            "XShapeCombineRectangles",
        ) orelse return null;
        const combine_mask = xext.lookup(
            *const fn (*anyopaque, c_ulong, c_int, c_int, c_int, c_ulong, c_int) callconv(.c) void,
            "XShapeCombineMask",
        ) orelse return null;
        const flush = x11.lookup(
            *const fn (*anyopaque) callconv(.c) c_int,
            "XFlush",
        ) orelse return null;

        return .{
            .xext = xext,
            .x11 = x11,
            .XShapeCombineRectangles = combine_rects,
            .XShapeCombineMask = combine_mask,
            .XFlush = flush,
        };
    }

    fn close(self: *X11Library) void {
        self.x11.close();
        self.xext.close();
    }
};

const WaylandLibrary = struct {
    dyn: DynLib,
    wl_proxy_marshal_array: *const fn (proxy: *WlProxy, opcode: u32, args: ?[*]WlArgument) callconv(.c) void,
    wl_proxy_marshal_array_constructor: *const fn (
        proxy: *WlProxy,
        opcode: u32,
        args: ?[*]WlArgument,
        interface: *const WlInterface,
    ) callconv(.c) ?*WlProxy,
    wl_proxy_marshal_array_constructor_versioned: *const fn (
        proxy: *WlProxy,
        opcode: u32,
        args: ?[*]WlArgument,
        interface: *const WlInterface,
        version: u32,
    ) callconv(.c) ?*WlProxy,
    wl_proxy_destroy: *const fn (proxy: *WlProxy) callconv(.c) void,
    wl_proxy_add_listener: *const fn (
        proxy: *WlProxy,
        implementation: *const anyopaque,
        data: ?*anyopaque,
    ) callconv(.c) c_int,
    wl_proxy_create_wrapper: *const fn (proxy: *anyopaque) callconv(.c) ?*anyopaque,
    wl_proxy_wrapper_destroy: *const fn (proxy_wrapper: *anyopaque) callconv(.c) void,
    wl_proxy_set_queue: *const fn (proxy: *WlProxy, queue: ?*WlEventQueue) callconv(.c) void,
    wl_display_create_queue: *const fn (display: *WlProxy) callconv(.c) ?*WlEventQueue,
    wl_event_queue_destroy: *const fn (queue: *WlEventQueue) callconv(.c) void,
    wl_display_roundtrip_queue: *const fn (display: *WlProxy, queue: *WlEventQueue) callconv(.c) c_int,
    wl_display_flush: *const fn (display: *WlProxy) callconv(.c) c_int,
    wl_registry_interface: *const WlInterface,
    wl_compositor_interface: *const WlInterface,
    wl_region_interface: *const WlInterface,

    fn open() ?WaylandLibrary {
        var dyn = openFirst(&.{ "libwayland-client.so.0", "libwayland-client.so" }) orelse return null;
        errdefer dyn.close();

        return .{
            .dyn = dyn,
            .wl_proxy_marshal_array = dyn.lookup(
                *const fn (*WlProxy, u32, ?[*]WlArgument) callconv(.c) void,
                "wl_proxy_marshal_array",
            ) orelse return null,
            .wl_proxy_marshal_array_constructor = dyn.lookup(
                *const fn (*WlProxy, u32, ?[*]WlArgument, *const WlInterface) callconv(.c) ?*WlProxy,
                "wl_proxy_marshal_array_constructor",
            ) orelse return null,
            .wl_proxy_marshal_array_constructor_versioned = dyn.lookup(
                *const fn (*WlProxy, u32, ?[*]WlArgument, *const WlInterface, u32) callconv(.c) ?*WlProxy,
                "wl_proxy_marshal_array_constructor_versioned",
            ) orelse return null,
            .wl_proxy_destroy = dyn.lookup(
                *const fn (*WlProxy) callconv(.c) void,
                "wl_proxy_destroy",
            ) orelse return null,
            .wl_proxy_add_listener = dyn.lookup(
                *const fn (*WlProxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
                "wl_proxy_add_listener",
            ) orelse return null,
            .wl_proxy_create_wrapper = dyn.lookup(
                *const fn (*anyopaque) callconv(.c) ?*anyopaque,
                "wl_proxy_create_wrapper",
            ) orelse return null,
            .wl_proxy_wrapper_destroy = dyn.lookup(
                *const fn (*anyopaque) callconv(.c) void,
                "wl_proxy_wrapper_destroy",
            ) orelse return null,
            .wl_proxy_set_queue = dyn.lookup(
                *const fn (*WlProxy, ?*WlEventQueue) callconv(.c) void,
                "wl_proxy_set_queue",
            ) orelse return null,
            .wl_display_create_queue = dyn.lookup(
                *const fn (*WlProxy) callconv(.c) ?*WlEventQueue,
                "wl_display_create_queue",
            ) orelse return null,
            .wl_event_queue_destroy = dyn.lookup(
                *const fn (*WlEventQueue) callconv(.c) void,
                "wl_event_queue_destroy",
            ) orelse return null,
            .wl_display_roundtrip_queue = dyn.lookup(
                *const fn (*WlProxy, *WlEventQueue) callconv(.c) c_int,
                "wl_display_roundtrip_queue",
            ) orelse return null,
            .wl_display_flush = dyn.lookup(
                *const fn (*WlProxy) callconv(.c) c_int,
                "wl_display_flush",
            ) orelse return null,
            .wl_registry_interface = dyn.lookup(
                *const WlInterface,
                "wl_registry_interface",
            ) orelse return null,
            .wl_compositor_interface = dyn.lookup(
                *const WlInterface,
                "wl_compositor_interface",
            ) orelse return null,
            .wl_region_interface = dyn.lookup(
                *const WlInterface,
                "wl_region_interface",
            ) orelse return null,
        };
    }

    fn close(self: *WaylandLibrary) void {
        self.dyn.close();
    }
};

const ObjcBool = if (builtin.cpu.arch == .aarch64) bool else i8;

const ObjcLibrary = struct {
    dyn: DynLib,
    objc_msgSend: *const fn (receiver: *anyopaque, op: *anyopaque, flag: ObjcBool) callconv(.c) void,
    sel_set_ignores_mouse_events: *anyopaque,

    fn open() ?ObjcLibrary {
        var dyn = openFirst(&.{
            "/usr/lib/libobjc.A.dylib",
            "libobjc.A.dylib",
            "libobjc.dylib",
        }) orelse return null;
        errdefer dyn.close();

        const sel_register = dyn.lookup(
            *const fn ([*:0]const u8) callconv(.c) ?*anyopaque,
            "sel_registerName",
        ) orelse return null;
        const msg_send = dyn.lookup(
            *const fn (*anyopaque, *anyopaque, ObjcBool) callconv(.c) void,
            "objc_msgSend",
        ) orelse return null;
        const sel = sel_register("setIgnoresMouseEvents:") orelse return null;

        return .{
            .dyn = dyn,
            .objc_msgSend = msg_send,
            .sel_set_ignores_mouse_events = sel,
        };
    }

    fn close(self: *ObjcLibrary) void {
        self.dyn.close();
    }
};

fn openFirst(candidates: []const []const u8) ?DynLib {
    for (candidates) |cand| {
        if (DynLib.open(cand)) |lib| {
            return lib;
        } else |_| {}
    }
    return null;
}

const Win32 = struct {
    extern "user32" fn GetWindowLongW(hWnd: *anyopaque, nIndex: i32) callconv(.winapi) i32;
    extern "user32" fn SetWindowLongW(hWnd: *anyopaque, nIndex: i32, dwNewLong: i32) callconv(.winapi) i32;
    extern "user32" fn SetLayeredWindowAttributes(hWnd: *anyopaque, crKey: u32, bAlpha: u8, dwFlags: u32) callconv(.winapi) i32;
    extern "user32" fn SetWindowPos(
        hWnd: *anyopaque,
        hWndInsertAfter: ?*anyopaque,
        X: i32,
        Y: i32,
        cx: i32,
        cy: i32,
        uFlags: u32,
    ) callconv(.winapi) i32;
    extern "kernel32" fn SetLastError(dwErrCode: u32) callconv(.winapi) void;
    extern "kernel32" fn GetLastError() callconv(.winapi) u32;
};

pub const Controller = struct {
    x11: ?X11Library = null,
    x11_attempted: bool = false,
    wayland: ?WaylandLibrary = null,
    wayland_attempted: bool = false,
    objc: ?ObjcLibrary = null,
    objc_attempted: bool = false,

    pub fn deinit(self: *Controller) void {
        if (self.x11) |*x| {
            x.close();
            self.x11 = null;
        }
        if (self.wayland) |*w| {
            w.close();
            self.wayland = null;
        }
        if (self.objc) |*o| {
            o.close();
            self.objc = null;
        }
    }

    pub fn apply(
        self: *Controller,
        lib: *const abi.Library,
        window: *abi.SDL_Window,
        video_driver: []const u8,
        click_through: bool,
        opacity: f32,
    ) bool {
        if (lib.opt.SDL_SetWindowMousePassthrough) |set_passthrough| {
            if (set_passthrough(window, click_through)) return true;
        }

        const kind = selectBackend(builtin.os.tag, false, video_driver);
        return switch (kind) {
            .win32 => applyWin32(lib, window, click_through, opacity),
            .cocoa => self.applyCocoa(lib, window, click_through),
            .x11 => self.applyX11(lib, window, click_through),
            .wayland => self.applyWayland(lib, window, click_through),
            .sdl_native, .unsupported => false,
        };
    }

    fn applyWin32(
        lib: *const abi.Library,
        window: *abi.SDL_Window,
        click_through: bool,
        opacity: f32,
    ) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const props = lib.syms.SDL_GetWindowProperties(window);
        const hwnd = lib.syms.SDL_GetPointerProperty(
            props,
            abi.SDL_PROP_WINDOW_WIN32_HWND_POINTER,
            null,
        ) orelse return false;
        const cur_style = Win32.GetWindowLongW(hwnd, GWL_EXSTYLE);
        const upd = computeWin32ExStyleUpdate(cur_style, click_through, opacity);
        Win32.SetLastError(0);
        if (Win32.SetWindowLongW(hwnd, GWL_EXSTYLE, upd.ex_style) == 0 and Win32.GetLastError() != 0) {
            return false;
        }
        if (upd.layered) {
            if (Win32.SetLayeredWindowAttributes(hwnd, 0, upd.alpha, LWA_ALPHA) == 0) {
                return false;
            }
        }
        _ = Win32.SetWindowPos(
            hwnd,
            null,
            0,
            0,
            0,
            0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED,
        );
        return true;
    }

    fn applyCocoa(
        self: *Controller,
        lib: *const abi.Library,
        window: *abi.SDL_Window,
        click_through: bool,
    ) bool {
        if (comptime builtin.os.tag != .macos) return false;
        const props = lib.syms.SDL_GetWindowProperties(window);
        const nswindow = lib.syms.SDL_GetPointerProperty(
            props,
            abi.SDL_PROP_WINDOW_COCOA_WINDOW_POINTER,
            null,
        ) orelse return false;
        if (!self.objc_attempted) {
            self.objc_attempted = true;
            self.objc = ObjcLibrary.open();
        }
        const rt = self.objc orelse return false;
        const flag: ObjcBool = if (comptime builtin.cpu.arch == .aarch64)
            click_through
        else
            @as(i8, if (click_through) 1 else 0);
        rt.objc_msgSend(nswindow, rt.sel_set_ignores_mouse_events, flag);
        return true;
    }

    fn applyX11(
        self: *Controller,
        lib: *const abi.Library,
        window: *abi.SDL_Window,
        click_through: bool,
    ) bool {
        if (comptime builtin.os.tag != .linux) return false;
        const props = lib.syms.SDL_GetWindowProperties(window);
        const display = lib.syms.SDL_GetPointerProperty(
            props,
            abi.SDL_PROP_WINDOW_X11_DISPLAY_POINTER,
            null,
        ) orelse return false;
        const xwin_num = lib.syms.SDL_GetNumberProperty(
            props,
            abi.SDL_PROP_WINDOW_X11_WINDOW_NUMBER,
            0,
        );
        if (xwin_num <= 0) return false;
        const xwin: c_ulong = @intCast(xwin_num);

        if (!self.x11_attempted) {
            self.x11_attempted = true;
            self.x11 = X11Library.open();
        }
        const x11 = self.x11 orelse return false;
        if (click_through) {
            x11.XShapeCombineRectangles(
                display,
                xwin,
                X11ShapeKind.input,
                0,
                0,
                null,
                0,
                X11ShapeOp.set,
                X11RectOrder.unsorted,
            );
        } else {
            x11.XShapeCombineMask(
                display,
                xwin,
                X11ShapeKind.input,
                0,
                0,
                0,
                X11ShapeOp.set,
            );
        }
        _ = x11.XFlush(display);
        return true;
    }

    fn applyWayland(
        self: *Controller,
        lib: *const abi.Library,
        window: *abi.SDL_Window,
        click_through: bool,
    ) bool {
        if (comptime builtin.os.tag != .linux) return false;
        const props = lib.syms.SDL_GetWindowProperties(window);
        const display_raw = lib.syms.SDL_GetPointerProperty(
            props,
            abi.SDL_PROP_WINDOW_WAYLAND_DISPLAY_POINTER,
            null,
        ) orelse return false;
        const surface_raw = lib.syms.SDL_GetPointerProperty(
            props,
            abi.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER,
            null,
        ) orelse return false;
        const display: *WlProxy = @ptrCast(display_raw);
        const surface: *WlProxy = @ptrCast(surface_raw);

        if (!self.wayland_attempted) {
            self.wayland_attempted = true;
            self.wayland = WaylandLibrary.open();
        }
        const wl = self.wayland orelse return false;

        if (!click_through) {
            var reset_args = [_]WlArgument{.{ .o = null }};
            wl.wl_proxy_marshal_array(surface, wl_surface_op_set_input_region, &reset_args);
            wl.wl_proxy_marshal_array(surface, wl_surface_op_commit, null);
            _ = wl.wl_display_flush(display);
            return true;
        }

        const queue = wl.wl_display_create_queue(display) orelse return false;
        defer wl.wl_event_queue_destroy(queue);

        const wrapper_raw = wl.wl_proxy_create_wrapper(display_raw) orelse return false;
        defer wl.wl_proxy_wrapper_destroy(wrapper_raw);
        const wrapper: *WlProxy = @ptrCast(wrapper_raw);
        wl.wl_proxy_set_queue(wrapper, queue);

        var reg_args = [_]WlArgument{.{ .o = null }};
        const registry = wl.wl_proxy_marshal_array_constructor(
            wrapper,
            wl_display_op_get_registry,
            &reg_args,
            wl.wl_registry_interface,
        ) orelse return false;
        defer wl.wl_proxy_destroy(registry);

        var ctx: WlRegistryContext = .{};
        if (wl.wl_proxy_add_listener(registry, &wl_registry_listener, &ctx) != 0) {
            return false;
        }
        if (wl.wl_display_roundtrip_queue(display, queue) < 0) {
            return false;
        }
        const compositor_name = ctx.compositor_name orelse return false;

        var bind_args = [_]WlArgument{
            .{ .u = compositor_name },
            .{ .s = wl.wl_compositor_interface.name },
            .{ .u = 1 },
            .{ .o = null },
        };
        const compositor = wl.wl_proxy_marshal_array_constructor_versioned(
            registry,
            wl_registry_op_bind,
            &bind_args,
            wl.wl_compositor_interface,
            1,
        ) orelse return false;
        defer wl.wl_proxy_destroy(compositor);

        var region_args = [_]WlArgument{.{ .o = null }};
        const region = wl.wl_proxy_marshal_array_constructor(
            compositor,
            wl_compositor_op_create_region,
            &region_args,
            wl.wl_region_interface,
        ) orelse return false;

        var input_args = [_]WlArgument{.{ .o = region }};
        wl.wl_proxy_marshal_array(surface, wl_surface_op_set_input_region, &input_args);
        wl.wl_proxy_marshal_array(region, wl_region_op_destroy, null);
        wl.wl_proxy_destroy(region);
        wl.wl_proxy_marshal_array(surface, wl_surface_op_commit, null);
        _ = wl.wl_display_flush(display);
        return true;
    }
};

test "selectBackend and computeWin32ExStyleUpdate preserve visibility across platforms" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            try std.testing.expectEqual(BackendKind.sdl_native, selectBackend(.windows, true, "windows"));
            try std.testing.expectEqual(BackendKind.sdl_native, selectBackend(.macos, true, "cocoa"));
            try std.testing.expectEqual(BackendKind.sdl_native, selectBackend(.linux, true, "x11"));
            try std.testing.expectEqual(BackendKind.win32, selectBackend(.windows, false, "windows"));
            try std.testing.expectEqual(BackendKind.cocoa, selectBackend(.macos, false, "cocoa"));
            try std.testing.expectEqual(BackendKind.x11, selectBackend(.linux, false, "x11"));
            try std.testing.expectEqual(BackendKind.wayland, selectBackend(.linux, false, "wayland"));
            try std.testing.expectEqual(BackendKind.unsupported, selectBackend(.linux, false, "dummy"));

            const base_style: i32 = @bitCast(smith.value(u32));
            const click_through = smith.value(bool);
            const opacity_pct = smith.valueRangeAtMost(u8, 0, 100);
            const opacity = @as(f32, @floatFromInt(opacity_pct)) / 100.0;

            const upd = computeWin32ExStyleUpdate(base_style, click_through, opacity);
            try std.testing.expectEqual(click_through, (upd.ex_style & WS_EX_TRANSPARENT) != 0);
            try std.testing.expectEqual(click_through or opacity < 1.0, upd.layered);
            try std.testing.expectEqual(upd.layered, (upd.ex_style & WS_EX_LAYERED) != 0);
            const other_mask: i32 = ~(WS_EX_TRANSPARENT | WS_EX_LAYERED);
            try std.testing.expectEqual(base_style & other_mask, upd.ex_style & other_mask);

            if (opacity_pct == 100) {
                try std.testing.expectEqual(@as(u8, 255), upd.alpha);
            } else if (opacity_pct == 0) {
                try std.testing.expectEqual(@as(u8, 0), upd.alpha);
            }

            const nan_upd = computeWin32ExStyleUpdate(0, true, std.math.nan(f32));
            try std.testing.expect(nan_upd.layered);
            try std.testing.expectEqual(@as(u8, 255), nan_upd.alpha);
            try std.testing.expect((nan_upd.ex_style & WS_EX_LAYERED) != 0);
            try std.testing.expect((nan_upd.ex_style & WS_EX_TRANSPARENT) != 0);
        }
    }.property, .{});
}

test "native click-through dynamic libraries resolve host symbols and ABI layouts" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            _ = smith.value(u8);
            try std.testing.expectEqual(@as(usize, 8), @sizeOf(XRectangle));
            try std.testing.expectEqual(@as(usize, 8), @sizeOf(WlArgument));
            try std.testing.expectEqual(@as(c_int, 2), X11ShapeKind.input);
            try std.testing.expectEqual(@as(c_int, 0), X11ShapeOp.set);

            if (comptime builtin.os.tag == .linux) {
                if (X11Library.open()) |opened| {
                    var x11 = opened;
                    defer x11.close();
                    try std.testing.expect(@intFromPtr(x11.XShapeCombineRectangles) != 0);
                    try std.testing.expect(@intFromPtr(x11.XShapeCombineMask) != 0);
                    try std.testing.expect(@intFromPtr(x11.XFlush) != 0);
                }
                if (WaylandLibrary.open()) |opened| {
                    var wl = opened;
                    defer wl.close();
                    try std.testing.expectEqualStrings("wl_registry", std.mem.span(wl.wl_registry_interface.name));
                    try std.testing.expectEqualStrings("wl_compositor", std.mem.span(wl.wl_compositor_interface.name));
                    try std.testing.expectEqualStrings("wl_region", std.mem.span(wl.wl_region_interface.name));
                }
            }
            if (comptime builtin.os.tag == .macos) {
                if (ObjcLibrary.open()) |opened| {
                    var objc = opened;
                    defer objc.close();
                    try std.testing.expect(@intFromPtr(objc.objc_msgSend) != 0);
                    try std.testing.expect(@intFromPtr(objc.sel_set_ignores_mouse_events) != 0);
                }
            }
        }
    }.property, .{ .trials = 1 });
}
