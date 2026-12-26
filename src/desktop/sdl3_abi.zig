const builtin = @import("builtin");
const std = @import("std");
const prop = @import("prop");
const core_dynlib = @import("../core/mod.zig").dynlib;
const DynLib = core_dynlib.DynLib;

pub const SDL_InitFlags = u32;
pub const SDL_WindowFlags = u64;
pub const SDL_WindowID = u32;
pub const SDL_DisplayID = u32;
pub const SDL_KeyboardID = u32;
pub const SDL_MouseID = u32;
pub const SDL_PropertiesID = u32;
pub const SDL_BlendMode = u32;
pub const SDL_PixelFormat = u32;
pub const SDL_Keycode = u32;
pub const SDL_Keymod = u16;
pub const SDL_Scancode = u32;
pub const SDL_MouseButtonFlags = u32;
pub const SDL_EventType = u32;
pub const SDL_GPUShaderFormat = u32;
pub const SDL_AudioDeviceID = u32;
pub const SDL_AudioFormat = u32;

pub const SDL_AUDIO_F32LE: SDL_AudioFormat = 0x8120;
pub const SDL_AUDIO_F32BE: SDL_AudioFormat = 0x9120;
pub const SDL_AUDIO_F32: SDL_AudioFormat = if (builtin.cpu.arch.endian() == .big)
    SDL_AUDIO_F32BE
else
    SDL_AUDIO_F32LE;
pub const SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK: SDL_AudioDeviceID = 0xFFFFFFFF;

pub const SDL_INIT_AUDIO: SDL_InitFlags = 0x00000010;
pub const SDL_INIT_VIDEO: SDL_InitFlags = 0x00000020;
pub const SDL_INIT_JOYSTICK: SDL_InitFlags = 0x00000200;
pub const SDL_INIT_HAPTIC: SDL_InitFlags = 0x00001000;
pub const SDL_INIT_GAMEPAD: SDL_InitFlags = 0x00002000;
pub const SDL_INIT_EVENTS: SDL_InitFlags = 0x00004000;
pub const SDL_INIT_SENSOR: SDL_InitFlags = 0x00008000;
pub const SDL_INIT_CAMERA: SDL_InitFlags = 0x00010000;

pub const SDL_WINDOW_FULLSCREEN: SDL_WindowFlags = 0x0000000000000001;
pub const SDL_WINDOW_OPENGL: SDL_WindowFlags = 0x0000000000000002;
pub const SDL_WINDOW_OCCLUDED: SDL_WindowFlags = 0x0000000000000004;
pub const SDL_WINDOW_HIDDEN: SDL_WindowFlags = 0x0000000000000008;
pub const SDL_WINDOW_BORDERLESS: SDL_WindowFlags = 0x0000000000000010;
pub const SDL_WINDOW_RESIZABLE: SDL_WindowFlags = 0x0000000000000020;
pub const SDL_WINDOW_MINIMIZED: SDL_WindowFlags = 0x0000000000000040;
pub const SDL_WINDOW_MAXIMIZED: SDL_WindowFlags = 0x0000000000000080;
pub const SDL_WINDOW_MOUSE_GRABBED: SDL_WindowFlags = 0x0000000000000100;
pub const SDL_WINDOW_INPUT_FOCUS: SDL_WindowFlags = 0x0000000000000200;
pub const SDL_WINDOW_MOUSE_FOCUS: SDL_WindowFlags = 0x0000000000000400;
pub const SDL_WINDOW_EXTERNAL: SDL_WindowFlags = 0x0000000000000800;
pub const SDL_WINDOW_MODAL: SDL_WindowFlags = 0x0000000000001000;
pub const SDL_WINDOW_HIGH_PIXEL_DENSITY: SDL_WindowFlags = 0x0000000000002000;
pub const SDL_WINDOW_MOUSE_CAPTURE: SDL_WindowFlags = 0x0000000000004000;
pub const SDL_WINDOW_MOUSE_RELATIVE_MODE: SDL_WindowFlags = 0x0000000000008000;
pub const SDL_WINDOW_ALWAYS_ON_TOP: SDL_WindowFlags = 0x0000000000010000;
pub const SDL_WINDOW_UTILITY: SDL_WindowFlags = 0x0000000000020000;
pub const SDL_WINDOW_TOOLTIP: SDL_WindowFlags = 0x0000000000040000;
pub const SDL_WINDOW_POPUP_MENU: SDL_WindowFlags = 0x0000000000080000;
pub const SDL_WINDOW_KEYBOARD_GRABBED: SDL_WindowFlags = 0x0000000000100000;
pub const SDL_WINDOW_FILL_DOCUMENT: SDL_WindowFlags = 0x0000000000200000;
pub const SDL_WINDOW_VULKAN: SDL_WindowFlags = 0x0000000010000000;
pub const SDL_WINDOW_METAL: SDL_WindowFlags = 0x0000000020000000;
pub const SDL_WINDOW_TRANSPARENT: SDL_WindowFlags = 0x0000000040000000;
pub const SDL_WINDOW_NOT_FOCUSABLE: SDL_WindowFlags = 0x0000000080000000;

pub const SDL_WINDOWPOS_UNDEFINED_MASK: c_int = 0x1FFF0000;
pub const SDL_WINDOWPOS_UNDEFINED: c_int = 0x1FFF0000;
pub const SDL_WINDOWPOS_CENTERED_MASK: c_int = 0x2FFF0000;
pub const SDL_WINDOWPOS_CENTERED: c_int = 0x2FFF0000;

pub const SDL_BLENDMODE_NONE: SDL_BlendMode = 0x00000000;
pub const SDL_BLENDMODE_BLEND: SDL_BlendMode = 0x00000001;
pub const SDL_BLENDMODE_ADD: SDL_BlendMode = 0x00000002;
pub const SDL_BLENDMODE_MOD: SDL_BlendMode = 0x00000004;
pub const SDL_BLENDMODE_MUL: SDL_BlendMode = 0x00000008;
pub const SDL_BLENDMODE_BLEND_PREMULTIPLIED: SDL_BlendMode = 0x00000010;
pub const SDL_BLENDMODE_ADD_PREMULTIPLIED: SDL_BlendMode = 0x00000020;
pub const SDL_BLENDMODE_INVALID: SDL_BlendMode = 0x7FFFFFFF;

pub const SDL_GPU_SHADERFORMAT_INVALID: SDL_GPUShaderFormat = 0;
pub const SDL_GPU_SHADERFORMAT_PRIVATE: SDL_GPUShaderFormat = 1 << 0;
pub const SDL_GPU_SHADERFORMAT_SPIRV: SDL_GPUShaderFormat = 1 << 1;
pub const SDL_GPU_SHADERFORMAT_DXBC: SDL_GPUShaderFormat = 1 << 2;
pub const SDL_GPU_SHADERFORMAT_DXIL: SDL_GPUShaderFormat = 1 << 3;
pub const SDL_GPU_SHADERFORMAT_MSL: SDL_GPUShaderFormat = 1 << 4;
pub const SDL_GPU_SHADERFORMAT_METALLIB: SDL_GPUShaderFormat = 1 << 5;

pub const SDL_PIXELFORMAT_ARGB8888: SDL_PixelFormat = 0x16362004;
pub const SDL_PIXELFORMAT_RGBA8888: SDL_PixelFormat = 0x16462004;
pub const SDL_PIXELFORMAT_ABGR8888: SDL_PixelFormat = 0x16762004;
pub const SDL_PIXELFORMAT_BGRA8888: SDL_PixelFormat = 0x16862004;
pub const SDL_PIXELFORMAT_RGBA32: SDL_PixelFormat = if (builtin.cpu.arch.endian() == .big)
    SDL_PIXELFORMAT_RGBA8888
else
    SDL_PIXELFORMAT_ABGR8888;

pub const SDL_EVENT_FIRST: SDL_EventType = 0;
pub const SDL_EVENT_QUIT: SDL_EventType = 0x100;
pub const SDL_EVENT_WINDOW_SHOWN: SDL_EventType = 0x202;
pub const SDL_EVENT_WINDOW_HIDDEN: SDL_EventType = 0x203;
pub const SDL_EVENT_WINDOW_EXPOSED: SDL_EventType = 0x204;
pub const SDL_EVENT_WINDOW_MOVED: SDL_EventType = 0x205;
pub const SDL_EVENT_WINDOW_RESIZED: SDL_EventType = 0x206;
pub const SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED: SDL_EventType = 0x207;
pub const SDL_EVENT_WINDOW_METAL_VIEW_RESIZED: SDL_EventType = 0x208;
pub const SDL_EVENT_WINDOW_MINIMIZED: SDL_EventType = 0x209;
pub const SDL_EVENT_WINDOW_MAXIMIZED: SDL_EventType = 0x20A;
pub const SDL_EVENT_WINDOW_RESTORED: SDL_EventType = 0x20B;
pub const SDL_EVENT_WINDOW_MOUSE_ENTER: SDL_EventType = 0x20C;
pub const SDL_EVENT_WINDOW_MOUSE_LEAVE: SDL_EventType = 0x20D;
pub const SDL_EVENT_WINDOW_FOCUS_GAINED: SDL_EventType = 0x20E;
pub const SDL_EVENT_WINDOW_FOCUS_LOST: SDL_EventType = 0x20F;
pub const SDL_EVENT_WINDOW_CLOSE_REQUESTED: SDL_EventType = 0x210;
pub const SDL_EVENT_WINDOW_HIT_TEST: SDL_EventType = 0x211;
pub const SDL_EVENT_WINDOW_ICCPROF_CHANGED: SDL_EventType = 0x212;
pub const SDL_EVENT_WINDOW_DISPLAY_CHANGED: SDL_EventType = 0x213;
pub const SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED: SDL_EventType = 0x214;
pub const SDL_EVENT_WINDOW_SAFE_AREA_CHANGED: SDL_EventType = 0x215;
pub const SDL_EVENT_WINDOW_OCCLUDED: SDL_EventType = 0x216;
pub const SDL_EVENT_WINDOW_ENTER_FULLSCREEN: SDL_EventType = 0x217;
pub const SDL_EVENT_WINDOW_LEAVE_FULLSCREEN: SDL_EventType = 0x218;
pub const SDL_EVENT_WINDOW_DESTROYED: SDL_EventType = 0x219;
pub const SDL_EVENT_WINDOW_HDR_STATE_CHANGED: SDL_EventType = 0x21A;
pub const SDL_EVENT_KEY_DOWN: SDL_EventType = 0x300;
pub const SDL_EVENT_KEY_UP: SDL_EventType = 0x301;
pub const SDL_EVENT_TEXT_EDITING: SDL_EventType = 0x302;
pub const SDL_EVENT_TEXT_INPUT: SDL_EventType = 0x303;
pub const SDL_EVENT_MOUSE_MOTION: SDL_EventType = 0x400;
pub const SDL_EVENT_MOUSE_BUTTON_DOWN: SDL_EventType = 0x401;
pub const SDL_EVENT_MOUSE_BUTTON_UP: SDL_EventType = 0x402;
pub const SDL_EVENT_MOUSE_WHEEL: SDL_EventType = 0x403;

pub const SDLK_UNKNOWN: SDL_Keycode = 0x00000000;
pub const SDLK_BACKSPACE: SDL_Keycode = 0x00000008;
pub const SDLK_TAB: SDL_Keycode = 0x00000009;
pub const SDLK_RETURN: SDL_Keycode = 0x0000000d;
pub const SDLK_ESCAPE: SDL_Keycode = 0x0000001b;
pub const SDLK_SPACE: SDL_Keycode = 0x00000020;
pub const SDLK_S: SDL_Keycode = 0x00000073;
pub const SDLK_DELETE: SDL_Keycode = 0x0000007f;
pub const SDLK_RIGHT: SDL_Keycode = 0x4000004f;
pub const SDLK_LEFT: SDL_Keycode = 0x40000050;
pub const SDLK_DOWN: SDL_Keycode = 0x40000051;
pub const SDLK_UP: SDL_Keycode = 0x40000052;

pub const SDL_BUTTON_LEFT: u8 = 1;
pub const SDL_BUTTON_MIDDLE: u8 = 2;
pub const SDL_BUTTON_RIGHT: u8 = 3;

pub const SDL_RENDERER_VSYNC_DISABLED: c_int = 0;
pub const SDL_RENDERER_VSYNC_ADAPTIVE: c_int = -1;

pub const SDL_HINT_VIDEO_DRIVER: [:0]const u8 = "SDL_VIDEO_DRIVER";

pub const SDL_PROP_WINDOW_WIN32_HWND_POINTER: [:0]const u8 = "SDL.window.win32.hwnd";
pub const SDL_PROP_WINDOW_COCOA_WINDOW_POINTER: [:0]const u8 = "SDL.window.cocoa.window";
pub const SDL_PROP_WINDOW_X11_DISPLAY_POINTER: [:0]const u8 = "SDL.window.x11.display";
pub const SDL_PROP_WINDOW_X11_WINDOW_NUMBER: [:0]const u8 = "SDL.window.x11.window";
pub const SDL_PROP_WINDOW_WAYLAND_DISPLAY_POINTER: [:0]const u8 = "SDL.window.wayland.display";
pub const SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER: [:0]const u8 = "SDL.window.wayland.surface";

pub const SDL_Window = opaque {};
pub const SDL_Renderer = opaque {};
pub const SDL_Texture = opaque {};
pub const SDL_GPUDevice = opaque {};
pub const SDL_AudioStream = opaque {};

pub const SDL_AudioSpec = extern struct {
    format: SDL_AudioFormat,
    channels: c_int,
    freq: c_int,
};

pub const SDL_AudioStreamCallback = *const fn (
    userdata: ?*anyopaque,
    stream: *SDL_AudioStream,
    additional_amount: c_int,
    total_amount: c_int,
) callconv(.c) void;

pub const SDL_HitTestResult = enum(c_int) {
    normal = 0,
    draggable = 1,
    resize_topleft = 2,
    resize_top = 3,
    resize_topright = 4,
    resize_right = 5,
    resize_bottomright = 6,
    resize_bottom = 7,
    resize_bottomleft = 8,
    resize_left = 9,
};

pub const SDL_TextureAccess = enum(c_int) {
    static = 0,
    streaming = 1,
    target = 2,
};

pub const SDL_ScaleMode = enum(c_int) {
    invalid = -1,
    nearest = 0,
    linear = 1,
    pixelart = 2,
};

pub const SDL_BlendOperation = enum(c_int) {
    add = 0x1,
    subtract = 0x2,
    rev_subtract = 0x3,
    minimum = 0x4,
    maximum = 0x5,
};

pub const SDL_BlendFactor = enum(c_int) {
    zero = 0x1,
    one = 0x2,
    src_color = 0x3,
    one_minus_src_color = 0x4,
    src_alpha = 0x5,
    one_minus_src_alpha = 0x6,
    dst_color = 0x7,
    one_minus_dst_color = 0x8,
    dst_alpha = 0x9,
    one_minus_dst_alpha = 0xA,
};

pub const SDL_Point = extern struct {
    x: c_int,
    y: c_int,
};

pub const SDL_FPoint = extern struct {
    x: f32,
    y: f32,
};

pub const SDL_Rect = extern struct {
    x: c_int,
    y: c_int,
    w: c_int,
    h: c_int,
};

pub const SDL_FRect = extern struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
};

pub const SDL_Color = extern struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8,
};

pub const SDL_FColor = extern struct {
    r: f32,
    g: f32,
    b: f32,
    a: f32,
};

pub const SDL_Vertex = extern struct {
    position: SDL_FPoint,
    color: SDL_FColor,
    tex_coord: SDL_FPoint,
};

pub const SDL_Surface = extern struct {
    flags: u32,
    format: SDL_PixelFormat,
    w: c_int,
    h: c_int,
    pitch: c_int,
    pixels: ?*anyopaque,
    refcount: c_int,
    reserved: ?*anyopaque,
};

pub const SDL_CommonEvent = extern struct {
    type: u32,
    reserved: u32,
    timestamp: u64,
};

pub const SDL_DisplayEvent = extern struct {
    type: SDL_EventType,
    reserved: u32,
    timestamp: u64,
    displayID: SDL_DisplayID,
    data1: i32,
    data2: i32,
};

pub const SDL_WindowEvent = extern struct {
    type: SDL_EventType,
    reserved: u32,
    timestamp: u64,
    windowID: SDL_WindowID,
    data1: i32,
    data2: i32,
};

pub const SDL_KeyboardEvent = extern struct {
    type: SDL_EventType,
    reserved: u32,
    timestamp: u64,
    windowID: SDL_WindowID,
    which: SDL_KeyboardID,
    scancode: SDL_Scancode,
    key: SDL_Keycode,
    mod: SDL_Keymod,
    raw: u16,
    down: bool,
    repeat: bool,
};

pub const SDL_TextInputEvent = extern struct {
    type: SDL_EventType,
    reserved: u32,
    timestamp: u64,
    windowID: SDL_WindowID,
    text: ?[*:0]const u8,
};

pub const SDL_MouseMotionEvent = extern struct {
    type: SDL_EventType,
    reserved: u32,
    timestamp: u64,
    windowID: SDL_WindowID,
    which: SDL_MouseID,
    state: SDL_MouseButtonFlags,
    x: f32,
    y: f32,
    xrel: f32,
    yrel: f32,
};

pub const SDL_MouseButtonEvent = extern struct {
    type: SDL_EventType,
    reserved: u32,
    timestamp: u64,
    windowID: SDL_WindowID,
    which: SDL_MouseID,
    button: u8,
    down: bool,
    clicks: u8,
    padding: u8,
    x: f32,
    y: f32,
};

pub const SDL_MouseWheelEvent = extern struct {
    type: SDL_EventType,
    reserved: u32,
    timestamp: u64,
    windowID: SDL_WindowID,
    which: SDL_MouseID,
    x: f32,
    y: f32,
    direction: u32,
    mouse_x: f32,
    mouse_y: f32,
    integer_x: i32,
    integer_y: i32,
};

pub const SDL_QuitEvent = extern struct {
    type: SDL_EventType,
    reserved: u32,
    timestamp: u64,
};

pub const SDL_UserEvent = extern struct {
    type: u32,
    reserved: u32,
    timestamp: u64,
    windowID: SDL_WindowID,
    code: i32,
    data1: ?*anyopaque,
    data2: ?*anyopaque,
};

pub const SDL_Event = extern union {
    type: u32,
    common: SDL_CommonEvent,
    display: SDL_DisplayEvent,
    window: SDL_WindowEvent,
    key: SDL_KeyboardEvent,
    text: SDL_TextInputEvent,
    motion: SDL_MouseMotionEvent,
    button: SDL_MouseButtonEvent,
    wheel: SDL_MouseWheelEvent,
    quit: SDL_QuitEvent,
    user: SDL_UserEvent,
    padding: [128]u8,
};

pub const SDL_HitTest = *const fn (
    win: ?*SDL_Window,
    area: *const SDL_Point,
    data: ?*anyopaque,
) callconv(.c) SDL_HitTestResult;

pub const Symbols = struct {
    SDL_Init: *const fn (flags: SDL_InitFlags) callconv(.c) bool,
    SDL_Quit: *const fn () callconv(.c) void,
    SDL_SetHint: *const fn (name: [*:0]const u8, value: ?[*:0]const u8) callconv(.c) bool,
    SDL_GetHint: *const fn (name: [*:0]const u8) callconv(.c) ?[*:0]const u8,
    SDL_ResetHint: *const fn (name: [*:0]const u8) callconv(.c) bool,
    SDL_GetError: *const fn () callconv(.c) [*:0]const u8,
    SDL_GetTicks: *const fn () callconv(.c) u64,
    SDL_Delay: *const fn (ms: u32) callconv(.c) void,
    SDL_CreateWindow: *const fn (title: [*:0]const u8, w: c_int, h: c_int, flags: SDL_WindowFlags) callconv(.c) ?*SDL_Window,
    SDL_DestroyWindow: *const fn (window: *SDL_Window) callconv(.c) void,
    SDL_GetWindowID: *const fn (window: *SDL_Window) callconv(.c) SDL_WindowID,
    SDL_GetWindowFlags: *const fn (window: *SDL_Window) callconv(.c) SDL_WindowFlags,
    SDL_SetWindowTitle: *const fn (window: *SDL_Window, title: [*:0]const u8) callconv(.c) bool,
    SDL_SetWindowPosition: *const fn (window: *SDL_Window, x: c_int, y: c_int) callconv(.c) bool,
    SDL_GetWindowPosition: *const fn (window: *SDL_Window, x: ?*c_int, y: ?*c_int) callconv(.c) bool,
    SDL_SetWindowSize: *const fn (window: *SDL_Window, w: c_int, h: c_int) callconv(.c) bool,
    SDL_GetWindowSize: *const fn (window: *SDL_Window, w: ?*c_int, h: ?*c_int) callconv(.c) bool,
    SDL_SetWindowBordered: *const fn (window: *SDL_Window, bordered: bool) callconv(.c) bool,
    SDL_SetWindowAlwaysOnTop: *const fn (window: *SDL_Window, on_top: bool) callconv(.c) bool,
    SDL_SetWindowOpacity: *const fn (window: *SDL_Window, opacity: f32) callconv(.c) bool,
    SDL_SetWindowFocusable: *const fn (window: *SDL_Window, focusable: bool) callconv(.c) bool,
    SDL_GetWindowProperties: *const fn (window: *SDL_Window) callconv(.c) SDL_PropertiesID,
    SDL_GetPointerProperty: *const fn (props: SDL_PropertiesID, name: [*:0]const u8, default_value: ?*anyopaque) callconv(.c) ?*anyopaque,
    SDL_GetNumberProperty: *const fn (props: SDL_PropertiesID, name: [*:0]const u8, default_value: i64) callconv(.c) i64,
    SDL_ShowWindow: *const fn (window: *SDL_Window) callconv(.c) bool,
    SDL_HideWindow: *const fn (window: *SDL_Window) callconv(.c) bool,
    SDL_RaiseWindow: *const fn (window: *SDL_Window) callconv(.c) bool,
    SDL_SetWindowHitTest: *const fn (window: *SDL_Window, callback: ?SDL_HitTest, callback_data: ?*anyopaque) callconv(.c) bool,
    SDL_SetWindowShape: *const fn (window: *SDL_Window, shape: ?*SDL_Surface) callconv(.c) bool,
    SDL_CreateSurface: *const fn (width: c_int, height: c_int, format: SDL_PixelFormat) callconv(.c) ?*SDL_Surface,
    SDL_DestroySurface: *const fn (surface: *SDL_Surface) callconv(.c) void,
    SDL_ClearSurface: *const fn (surface: *SDL_Surface, r: f32, g: f32, b: f32, a: f32) callconv(.c) bool,
    SDL_GetCurrentVideoDriver: *const fn () callconv(.c) ?[*:0]const u8,
    SDL_PollEvent: *const fn (event: ?*SDL_Event) callconv(.c) bool,
    SDL_WaitEventTimeout: *const fn (event: ?*SDL_Event, timeoutMS: i32) callconv(.c) bool,
    SDL_StartTextInput: *const fn (window: *SDL_Window) callconv(.c) bool,
    SDL_StopTextInput: *const fn (window: *SDL_Window) callconv(.c) bool,
    SDL_CreateRenderer: *const fn (window: *SDL_Window, name: ?[*:0]const u8) callconv(.c) ?*SDL_Renderer,
    SDL_DestroyRenderer: *const fn (renderer: *SDL_Renderer) callconv(.c) void,
    SDL_GetRendererName: *const fn (renderer: *SDL_Renderer) callconv(.c) ?[*:0]const u8,
    SDL_GetRenderOutputSize: *const fn (renderer: *SDL_Renderer, w: *c_int, h: *c_int) callconv(.c) bool,
    SDL_SetRenderDrawColor: *const fn (renderer: *SDL_Renderer, r: u8, g: u8, b: u8, a: u8) callconv(.c) bool,
    SDL_SetRenderDrawBlendMode: *const fn (renderer: *SDL_Renderer, blendMode: SDL_BlendMode) callconv(.c) bool,
    SDL_RenderClear: *const fn (renderer: *SDL_Renderer) callconv(.c) bool,
    SDL_RenderPoint: *const fn (renderer: *SDL_Renderer, x: f32, y: f32) callconv(.c) bool,
    SDL_RenderLine: *const fn (renderer: *SDL_Renderer, x1: f32, y1: f32, x2: f32, y2: f32) callconv(.c) bool,
    SDL_RenderRect: *const fn (renderer: *SDL_Renderer, rect: ?*const SDL_FRect) callconv(.c) bool,
    SDL_RenderFillRect: *const fn (renderer: *SDL_Renderer, rect: ?*const SDL_FRect) callconv(.c) bool,
    SDL_RenderGeometry: *const fn (renderer: *SDL_Renderer, texture: ?*SDL_Texture, vertices: [*]const SDL_Vertex, num_vertices: c_int, indices: ?[*]const c_int, num_indices: c_int) callconv(.c) bool,
    SDL_RenderDebugText: *const fn (renderer: *SDL_Renderer, x: f32, y: f32, str: [*:0]const u8) callconv(.c) bool,
    SDL_SetRenderVSync: *const fn (renderer: *SDL_Renderer, vsync: c_int) callconv(.c) bool,
    SDL_RenderPresent: *const fn (renderer: *SDL_Renderer) callconv(.c) bool,
    SDL_CreateTexture: *const fn (renderer: *SDL_Renderer, format: SDL_PixelFormat, access: SDL_TextureAccess, w: c_int, h: c_int) callconv(.c) ?*SDL_Texture,
    SDL_DestroyTexture: *const fn (texture: *SDL_Texture) callconv(.c) void,
    SDL_UpdateTexture: *const fn (texture: *SDL_Texture, rect: ?*const SDL_Rect, pixels: *const anyopaque, pitch: c_int) callconv(.c) bool,
    SDL_SetTextureBlendMode: *const fn (texture: *SDL_Texture, blendMode: SDL_BlendMode) callconv(.c) bool,
    SDL_SetTextureScaleMode: *const fn (texture: *SDL_Texture, scaleMode: SDL_ScaleMode) callconv(.c) bool,
    SDL_SetTextureColorModFloat: *const fn (texture: *SDL_Texture, r: f32, g: f32, b: f32) callconv(.c) bool,
    SDL_SetTextureAlphaModFloat: *const fn (texture: *SDL_Texture, alpha: f32) callconv(.c) bool,
    SDL_SetRenderTarget: *const fn (renderer: *SDL_Renderer, texture: ?*SDL_Texture) callconv(.c) bool,
    SDL_SetRenderClipRect: *const fn (renderer: *SDL_Renderer, rect: ?*const SDL_Rect) callconv(.c) bool,
    SDL_RenderTexture: *const fn (renderer: *SDL_Renderer, texture: *SDL_Texture, srcrect: ?*const SDL_FRect, dstrect: ?*const SDL_FRect) callconv(.c) bool,
    SDL_ComposeCustomBlendMode: *const fn (
        srcColorFactor: SDL_BlendFactor,
        dstColorFactor: SDL_BlendFactor,
        colorOperation: SDL_BlendOperation,
        srcAlphaFactor: SDL_BlendFactor,
        dstAlphaFactor: SDL_BlendFactor,
        alphaOperation: SDL_BlendOperation,
    ) callconv(.c) SDL_BlendMode,
    SDL_GetPrimaryDisplay: *const fn () callconv(.c) SDL_DisplayID,
    SDL_GetDisplayForWindow: *const fn (window: *SDL_Window) callconv(.c) SDL_DisplayID,
    SDL_GetDisplayUsableBounds: *const fn (displayID: SDL_DisplayID, rect: *SDL_Rect) callconv(.c) bool,
    SDL_GetWindowDisplayScale: *const fn (window: *SDL_Window) callconv(.c) f32,
    SDL_GetWindowPixelDensity: *const fn (window: *SDL_Window) callconv(.c) f32,
    SDL_GetMouseState: *const fn (x: ?*f32, y: ?*f32) callconv(.c) SDL_MouseButtonFlags,
    SDL_GetGlobalMouseState: *const fn (x: ?*f32, y: ?*f32) callconv(.c) SDL_MouseButtonFlags,
    SDL_CaptureMouse: *const fn (enabled: bool) callconv(.c) bool,
};

pub const OptionalSymbols = struct {
    SDL_SetWindowMousePassthrough: ?*const fn (window: *SDL_Window, passthrough: bool) callconv(.c) bool = null,
};

pub const GpuSymbols = struct {
    SDL_GPUSupportsShaderFormats: ?*const fn (format_flags: SDL_GPUShaderFormat, name: ?[*:0]const u8) callconv(.c) bool = null,
    SDL_CreateGPUDevice: ?*const fn (format_flags: SDL_GPUShaderFormat, debug_mode: bool, name: ?[*:0]const u8) callconv(.c) ?*SDL_GPUDevice = null,
    SDL_DestroyGPUDevice: ?*const fn (device: *SDL_GPUDevice) callconv(.c) void = null,
    SDL_GetGPUDeviceDriver: ?*const fn (device: *SDL_GPUDevice) callconv(.c) ?[*:0]const u8 = null,
};

pub const AudioSymbols = struct {
    SDL_InitSubSystem: ?*const fn (flags: SDL_InitFlags) callconv(.c) bool = null,
    SDL_OpenAudioDeviceStream: ?*const fn (
        devid: SDL_AudioDeviceID,
        spec: ?*const SDL_AudioSpec,
        callback: ?SDL_AudioStreamCallback,
        userdata: ?*anyopaque,
    ) callconv(.c) ?*SDL_AudioStream = null,
    SDL_DestroyAudioStream: ?*const fn (stream: *SDL_AudioStream) callconv(.c) void = null,
    SDL_SetAudioStreamFormat: ?*const fn (
        stream: *SDL_AudioStream,
        src_spec: ?*const SDL_AudioSpec,
        dst_spec: ?*const SDL_AudioSpec,
    ) callconv(.c) bool = null,
    SDL_SetAudioStreamGain: ?*const fn (stream: *SDL_AudioStream, gain: f32) callconv(.c) bool = null,
    SDL_PutAudioStreamData: ?*const fn (stream: *SDL_AudioStream, buf: *const anyopaque, len: c_int) callconv(.c) bool = null,
    SDL_FlushAudioStream: ?*const fn (stream: *SDL_AudioStream) callconv(.c) bool = null,
    SDL_GetAudioStreamQueued: ?*const fn (stream: *SDL_AudioStream) callconv(.c) c_int = null,
    SDL_ClearAudioStream: ?*const fn (stream: *SDL_AudioStream) callconv(.c) bool = null,
    SDL_ResumeAudioStreamDevice: ?*const fn (stream: *SDL_AudioStream) callconv(.c) bool = null,
    SDL_PauseAudioStreamDevice: ?*const fn (stream: *SDL_AudioStream) callconv(.c) bool = null,
};

pub const default_candidates = core_dynlib.sharedLibraryCandidates(
    builtin.os.tag,
    builtin.abi,
    "SDL3",
    "0",
);

pub const OpenError = error{
    LibraryNotFound,
    MissingSymbol,
};

pub const OpenOptions = struct {
    custom_path: ?[]const u8 = null,
    gpa: ?std.mem.Allocator = null,
    io: ?std.Io = null,
    environ_map: ?*const std.process.Environ.Map = null,
};

pub const Library = struct {
    dyn: DynLib,
    syms: Symbols,
    opt: OptionalSymbols,
    gpu: GpuSymbols,
    audio: AudioSymbols,

    pub fn open() OpenError!Library {
        return openOptions(.{});
    }

    pub fn openWithEnviron(environ_map: ?*const std.process.Environ.Map) OpenError!Library {
        return openOptions(.{ .environ_map = environ_map });
    }

    pub fn openWithPath(custom_path: ?[]const u8) OpenError!Library {
        return openOptions(.{ .custom_path = custom_path });
    }

    pub fn openOptions(options: OpenOptions) OpenError!Library {
        return core_dynlib.loadSystemLibrary(
            Library,
            OpenError,
            default_candidates,
            .{
                .explicit_path = options.custom_path,
                .env_override_var = "PUPPET_SDL3_PATH",
                .pkg_config_name = "sdl3",
                .brew_formula = "sdl3",
                .gpa = options.gpa,
                .io = options.io,
                .environ_map = options.environ_map,
            },
            tryOpenPath,
        );
    }

    pub fn close(self: *Library) void {
        self.dyn.close();
    }
};

fn tryOpenPath(path: []const u8) OpenError!Library {
    var dyn = DynLib.open(path) catch return error.LibraryNotFound;
    errdefer dyn.close();

    var syms: Symbols = undefined;
    const sym_info = @typeInfo(Symbols).@"struct";
    inline for (sym_info.field_names, sym_info.field_types) |field_name, field_type| {
        @field(syms, field_name) = dyn.lookup(field_type, field_name) orelse return error.MissingSymbol;
    }

    var opt: OptionalSymbols = .{};
    opt.SDL_SetWindowMousePassthrough = dyn.lookup(
        *const fn (*SDL_Window, bool) callconv(.c) bool,
        "SDL_SetWindowMousePassthrough",
    );

    var gpu: GpuSymbols = .{};
    gpu.SDL_GPUSupportsShaderFormats = dyn.lookup(
        *const fn (SDL_GPUShaderFormat, ?[*:0]const u8) callconv(.c) bool,
        "SDL_GPUSupportsShaderFormats",
    );
    gpu.SDL_CreateGPUDevice = dyn.lookup(
        *const fn (SDL_GPUShaderFormat, bool, ?[*:0]const u8) callconv(.c) ?*SDL_GPUDevice,
        "SDL_CreateGPUDevice",
    );
    gpu.SDL_DestroyGPUDevice = dyn.lookup(
        *const fn (*SDL_GPUDevice) callconv(.c) void,
        "SDL_DestroyGPUDevice",
    );
    gpu.SDL_GetGPUDeviceDriver = dyn.lookup(
        *const fn (*SDL_GPUDevice) callconv(.c) ?[*:0]const u8,
        "SDL_GetGPUDeviceDriver",
    );

    var audio: AudioSymbols = .{};
    const audio_info = @typeInfo(AudioSymbols).@"struct";
    inline for (audio_info.field_names, audio_info.field_types) |field_name, field_type| {
        const inner_fn_type = @typeInfo(field_type).optional.child;
        @field(audio, field_name) = dyn.lookup(inner_fn_type, field_name);
    }

    return .{
        .dyn = dyn,
        .syms = syms,
        .opt = opt,
        .gpu = gpu,
        .audio = audio,
    };
}

test "sdl3 abi structs constants and host dynamic library symbol resolution match sdl 3.4.20" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            _ = smith.value(u8);
            try std.testing.expectEqual(@as(usize, 128), @sizeOf(SDL_Event));
            try std.testing.expectEqual(@as(usize, 8), @alignOf(SDL_Event));
            try std.testing.expectEqual(@as(usize, 16), @sizeOf(SDL_CommonEvent));
            try std.testing.expectEqual(@as(usize, 32), @sizeOf(SDL_WindowEvent));
            try std.testing.expectEqual(@as(usize, 16), @offsetOf(SDL_WindowEvent, "windowID"));
            try std.testing.expectEqual(@as(usize, 20), @offsetOf(SDL_WindowEvent, "data1"));
            try std.testing.expectEqual(@as(usize, 24), @offsetOf(SDL_WindowEvent, "data2"));
            try std.testing.expectEqual(@as(usize, 40), @sizeOf(SDL_KeyboardEvent));
            try std.testing.expectEqual(@as(usize, 24), @offsetOf(SDL_KeyboardEvent, "scancode"));
            try std.testing.expectEqual(@as(usize, 28), @offsetOf(SDL_KeyboardEvent, "key"));
            try std.testing.expectEqual(@as(usize, 36), @offsetOf(SDL_KeyboardEvent, "down"));
            try std.testing.expectEqual(@as(usize, 37), @offsetOf(SDL_KeyboardEvent, "repeat"));
            try std.testing.expectEqual(@as(usize, 48), @sizeOf(SDL_MouseMotionEvent));
            try std.testing.expectEqual(@as(usize, 28), @offsetOf(SDL_MouseMotionEvent, "x"));
            try std.testing.expectEqual(@as(usize, 40), @sizeOf(SDL_MouseButtonEvent));
            try std.testing.expectEqual(@as(usize, 24), @offsetOf(SDL_MouseButtonEvent, "button"));
            try std.testing.expectEqual(@as(usize, 28), @offsetOf(SDL_MouseButtonEvent, "x"));
            try std.testing.expectEqual(@as(usize, 56), @sizeOf(SDL_MouseWheelEvent));
            try std.testing.expectEqual(@as(usize, 32), @sizeOf(SDL_TextInputEvent));
            try std.testing.expectEqual(@as(usize, 24), @offsetOf(SDL_TextInputEvent, "text"));
            try std.testing.expectEqual(@as(usize, 8), @sizeOf(SDL_Point));
            try std.testing.expectEqual(@as(usize, 16), @sizeOf(SDL_Rect));
            try std.testing.expectEqual(@as(usize, 16), @sizeOf(SDL_FRect));
            try std.testing.expectEqual(@as(usize, 16), @sizeOf(SDL_FColor));
            try std.testing.expectEqual(@as(usize, 32), @sizeOf(SDL_Vertex));
            try std.testing.expectEqual(@as(usize, 12), @sizeOf(SDL_AudioSpec));
            try std.testing.expectEqual(@as(usize, 0), @offsetOf(SDL_Vertex, "position"));
            try std.testing.expectEqual(@as(usize, 8), @offsetOf(SDL_Vertex, "color"));
            try std.testing.expectEqual(@as(usize, 24), @offsetOf(SDL_Vertex, "tex_coord"));

            try std.testing.expect(default_candidates.len >= 1);
            for (default_candidates) |cand| {
                try std.testing.expect(!std.fs.path.isAbsolute(cand));
            }
            try std.testing.expectError(
                error.LibraryNotFound,
                Library.openWithPath("puppet_nonexistent_sdl3_library"),
            );

            if (Library.openOptions(.{
                .gpa = std.testing.allocator,
                .io = std.testing.io,
            })) |opened| {
                var lib = opened;
                defer lib.close();
                try std.testing.expect(@intFromPtr(lib.syms.SDL_Init) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_CreateWindow) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_RenderGeometry) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_CreateTexture) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_UpdateTexture) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_SetRenderTarget) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_SetRenderClipRect) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_ComposeCustomBlendMode) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetPrimaryDisplay) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetDisplayForWindow) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetDisplayUsableBounds) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetWindowDisplayScale) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetWindowPixelDensity) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetMouseState) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetGlobalMouseState) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_CaptureMouse) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_SetHint) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetHint) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_ResetHint) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_SetWindowHitTest) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_SetWindowFocusable) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetWindowProperties) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetPointerProperty) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_GetNumberProperty) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_SetWindowShape) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_CreateSurface) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_DestroySurface) != 0);
                try std.testing.expect(@intFromPtr(lib.syms.SDL_ClearSurface) != 0);
                try std.testing.expect(lib.audio.SDL_OpenAudioDeviceStream != null);
                try std.testing.expect(lib.audio.SDL_PutAudioStreamData != null);
                try std.testing.expect(lib.audio.SDL_ResumeAudioStreamDevice != null);
                try std.testing.expect(lib.audio.SDL_DestroyAudioStream != null);
            } else |err| switch (err) {
                error.MissingSymbol => return err,
                error.LibraryNotFound => {},
            }
        }
    }.property, .{ .trials = 1 });
}
