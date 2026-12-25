//! A single canvas surface, driven by the JavaScript event loop. This does
//! not implement App/Window or the rest of the desktop platform interface.
const std = @import("std");
const ui = @import("../ui/ui.zig");
const gpu = @import("../ui/gpu.zig");
const text = @import("../ui/text.zig");
const frames = @import("../ui/frame.zig");
const webgpu = @import("../ui/webgpu.zig");
const file_bridge = @import("file_bridge.zig");
const glyph_fallback = @import("../ui/glyph_fallback.zig");
pub const Renderer = webgpu.Renderer;
pub const Target = webgpu.Target;
pub const js = @import("js.zig");
pub const rpc = @import("rpc.zig");

const host = if (@import("builtin").is_test) struct {
    pub fn cpu_backend() bool {
        return false;
    }
    pub fn present_cpu(_: [*]const u8, _: u32, _: u32) void {}
    pub fn prefers_dark() bool {
        return false;
    }
    pub fn page_theme(_: bool, _: f32, _: f32, _: f32, _: f32) void {}
    pub fn glyph_measure(_: [*]const u8, _: usize, _: f32) f32 {
        return 0;
    }
    pub fn glyph_box(_: [*]const u8, _: usize, _: f32, _: *[4]f32) bool {
        return false;
    }
    pub fn glyph_draw(_: [*]const u8, _: usize, _: f32, _: [*]u8, _: u32, _: u32, _: f32, _: f32) bool {
        return false;
    }
    pub fn request_frame() void {}
    pub fn request_after(_: f64) void {}
    pub fn now_ms() f64 {
        return 0;
    }
    pub fn clipboard_write(_: [*]const u8, _: usize) void {}
    pub fn run_forever() noreturn {
        unreachable;
    }
} else struct {
    pub extern "nanoui_web" fn cpu_backend() bool;
    pub extern "nanoui_web" fn present_cpu(ptr: [*]const u8, width: u32, height: u32) void;
    pub extern "nanoui_web" fn prefers_dark() bool;
    pub extern "nanoui_web" fn page_theme(dark: bool, r: f32, g: f32, b: f32, alpha: f32) void;
    pub extern "nanoui_web" fn glyph_measure(text_bytes: [*]const u8, len: usize, size: f32) f32;
    pub extern "nanoui_web" fn glyph_box(text_bytes: [*]const u8, len: usize, px: f32, out: *[4]f32) bool;
    pub extern "nanoui_web" fn glyph_draw(text_bytes: [*]const u8, len: usize, px: f32, ptr: [*]u8, width: u32, height: u32, ascent: f32, left: f32) bool;
    pub extern "nanoui_web" fn request_frame() void;
    pub extern "nanoui_web" fn request_after(ms: f64) void;
    pub extern "nanoui_web" fn now_ms() f64;
    pub extern "nanoui_web" fn clipboard_write(ptr: [*]const u8, len: usize) void;
    pub extern "nanoui_web" fn run_forever() noreturn;
};

const cpu_backend = host.cpu_backend;
const present_cpu = host.present_cpu;
const prefers_dark = host.prefers_dark;
const page_theme = host.page_theme;
const glyph_measure = host.glyph_measure;
const glyph_box = host.glyph_box;
const glyph_draw = host.glyph_draw;
pub const request_frame = host.request_frame;
pub const request_after = host.request_after;
pub const now_ms = host.now_ms;
pub const clipboard_write = host.clipboard_write;
const run_forever = host.run_forever;

const image_cache_host = @import("image_cache_host.zig");
pub const image_cache = @import("image_cache.zig");
pub const ImageCache = image_cache.ImageCache;

pub var active: ?*Surface = null;

/// Optional fallback fonts shipped with the web examples. Applications may
/// instead register their own embedded fonts with ui.registerFont.
pub fn registerBundledFonts() bool {
    return ui.registerFont(@embedFile("../ui/web_fonts/DejaVuSans.ttf")) and
        ui.registerFont(@embedFile("../ui/web_fonts/DejaVuSans-Bold.ttf"));
}

/// Characters no registered font has, drawn with the browser's own fonts.
const browser_glyphs: glyph_fallback.Hooks = .{
    .measure = struct {
        fn f(_: ?*anyopaque, chars: []const u8, size: f32) f32 {
            return glyph_measure(chars.ptr, chars.len, size);
        }
    }.f,
    .box = struct {
        fn f(_: ?*anyopaque, chars: []const u8, px: f32) ?glyph_fallback.Raster {
            var out: [4]f32 = undefined;
            if (!glyph_box(chars.ptr, chars.len, px, &out)) return null;
            if (!(out[0] >= 1 and out[0] <= 512 and out[1] >= 1 and out[1] <= 512)) return null;
            return .{ .width = @intFromFloat(out[0]), .height = @intFromFloat(out[1]), .ascent = out[2], .left = out[3] };
        }
    }.f,
    .draw = struct {
        fn f(_: ?*anyopaque, chars: []const u8, px: f32, box: glyph_fallback.Raster, rgba: []u8) bool {
            return glyph_draw(chars.ptr, chars.len, px, rgba.ptr, box.width, box.height, box.ascent, box.left);
        }
    }.f,
};

pub const Options = struct {
    allocator: std.mem.Allocator = std.heap.wasm_allocator,
    width: f32 = 420,
    height: f32 = 300,
    scale: f32 = 1,
    /// A fixed theme. When null, the view's choice or browser's
    /// prefers-color-scheme applies.
    theme: ?ui.Theme = null,
    /// Draw characters no registered font has with the browser's fonts.
    browser_glyphs: bool = true,
};

pub const Surface = struct {
    // Exported with the first Surface, so a module that only uses `web.js` or
    // `web.rpc` imports nothing of the canvas.
    comptime {
        _ = @import("exports.zig");
        _ = @import("exports_input.zig");
        _ = @import("interaction.zig");
        _ = &image_cache_host.exports.nanoui_web_image_complete;
    }

    gpa: std.mem.Allocator,
    ctx: ui.Context,
    text: text.TextSystem,
    view: ui.View,
    renderer: ?webgpu.Renderer,
    pixels: std.ArrayList(u8) = .empty,
    files: file_bridge.State = .{},
    instances: std.ArrayList(gpu.Instance) = .empty,
    size: ui.Size,
    scale: f32,
    theme: ui.Theme,
    theme_override: ?ui.Theme,
    last_page_theme: ?PageTheme = null,
    dirty: bool = true,
    lost: bool = false,
    last_time: f64 = 0,
    start_time: f64 = 0,
    before_encode: ?gpu.BeforeEncode = null,
    after_frame_ctx: ?*anyopaque = null,
    after_frame: ?*const fn (?*anyopaque, *Surface) bool = null,
    frame_count: u32 = 0,
    pending_chars: std.ArrayList(u8) = .empty,
    pending_ops: std.ArrayList(ui.TextOp) = .empty,
    op_strings: std.ArrayList([]u8) = .empty,
    scratch: std.ArrayList(u8) = .empty,
    pending_text: std.ArrayList(u8) = .empty,
    pending_caret: usize = 0,
    pending_anchor: usize = 0,
    pending_marked: ?[2]usize = null,
    pending_text_valid: bool = false,
    clipboard_wrote: bool = false,
    ime_state: [8]f32 = @splat(0),
    frame_log: ?ui.FrameLog = null,
    last_record: u32 = 0xffffffff,

    pub fn clearPendingInput(s: *Surface) void {
        for (s.op_strings.items) |str| s.gpa.free(str);
        s.op_strings.clearRetainingCapacity();
        s.pending_ops.clearRetainingCapacity();
        s.pending_chars.clearRetainingCapacity();
        s.pending_text.clearRetainingCapacity();
        s.pending_marked = null;
        s.pending_text_valid = false;
    }

    pub fn recordFrames(s: *Surface, allocator: std.mem.Allocator) !*ui.FrameLog {
        if (s.frame_log == null) s.frame_log = try ui.FrameLog.init(allocator, null);
        return &s.frame_log.?;
    }

    /// Called when the browser's color scheme changes.
    pub fn refreshTheme(s: *Surface) void {
        if (s.theme_override != null) return;
        const next = systemTheme();
        if (std.meta.eql(next, s.theme)) return;
        s.theme = next;
        // A wheel event in the same frame must not retain the old palette.
        s.ctx.retain.scroll_scene_ok = false;
        s.requestFrame();
    }

    pub fn requestFrame(s: *Surface) void {
        s.dirty = true;
        if (!s.lost) request_frame();
    }

    pub fn frame(s: *Surface, milliseconds: f64) bool {
        if (s.lost or s.size.w <= 0 or s.size.h <= 0) return false;
        const time = milliseconds / 1000;
        const dt: f32 = if (s.last_time > 0) @floatCast(std.math.clamp(time - s.last_time, 0, 0.5)) else 1.0 / 60.0;
        s.last_time = time;
        s.text.setScale(s.scale);
        s.dirty = false;
        s.ctx.frame_time = dt;
        s.ctx.renderer = if (s.renderer == null) "Canvas 2D" else if (webgpu.api.backend() == 1) "WebGL2" else "WebGPU";
        if (s.pending_chars.items.len > 0 and s.ctx.input.chars.len == 0) s.ctx.input.chars = s.pending_chars.items;
        if (s.pending_ops.items.len > 0) {
            s.ctx.input.ops = s.pending_ops.items;
            if (s.ctx.focused_text) |field| s.ctx.input.ops_field = field.id;
        }
        const theme = s.currentTheme();
        const wrapped_view: ui.View = .{ .ptr = s, .build = build, .after_frame = afterBuild };
        const result = frames.run(&s.ctx, wrapped_view, &s.text, &s.instances, s.size, s.scale, theme, dt, time - s.start_time);
        s.clearPendingInput();
        if (!std.meta.eql(theme, s.currentTheme())) s.dirty = true;
        const look: PageTheme = .{
            .dark = s.ctx.theme.dark,
            .background = pageBackground(&s.ctx),
        };
        if (!std.meta.eql(s.last_page_theme, @as(?PageTheme, look))) {
            s.last_page_theme = look;
            const color = look.background;
            page_theme(look.dark, color.r, color.g, color.b, color.a);
        }
        const after_start = now_ms();
        if (s.after_frame) |f| if (f(s.after_frame_ctx, s)) {
            s.dirty = true;
        };
        const after_ms = now_ms() - after_start;
        const width: u32 = @intFromFloat(@round(s.size.w * s.scale));
        const height: u32 = @intFromFloat(@round(s.size.h * s.scale));
        const encode_start = now_ms();
        if (s.renderer) |*renderer| {
            renderer.before_encode = s.before_encode;
            renderer.gradients = s.ctx.gradients.items;
            renderer.textures = s.ctx.textures.items;
            renderer.sync(s.text.mask(), s.text.atlas.generation, s.text.images.pictures(), s.text.images.generation);
            renderer.drawCanvas(s.instances.items, s.size, s.scale, canvasBackdrop(s.ctx.theme.background), width, height, time - s.start_time);
        } else {
            s.drawCpu(width, height);
        }
        if (s.frame_log) |*log| s.last_record = @intCast(log.append(.{
            .t = time,
            .kind = .input,
            .interval_ms = dt * 1000,
            .duration = dt,
            .dt = dt,
            .build_ms = s.ctx.stats.build_ms,
            .layout_ms = s.ctx.stats.layout_ms,
            .paint_ms = s.ctx.stats.paint_ms,
            .after_frame_ms = after_ms,
            .drawable_wait_ms = 0,
            .encode_ms = now_ms() - encode_start,
            .sync = false,
            .nodes = s.ctx.stats.nodes,
            .instances = s.ctx.stats.instances,
            .atlas_reset = s.text.atlas.reset_during_frame,
            .animating = s.ctx.animating,
        }));
        @import("interaction.zig").publish(s);
        s.frame_count +%= 1;
        // A hidden tab's animation frames stop of themselves.
        const next = @import("../ui/next_frame.zig").after(s.dirty or s.ctx.animating or result.hot_changed, s.ctx.frame_in, s.ctx.time_driven, true);
        if (next != .beat) s.last_time = 0;
        if (next == .later) request_after(next.later * 1000);
        return next == .beat;
    }

    const PageTheme = struct { dark: bool, background: ui.Color };

    fn canvasBackdrop(background: ui.Color) ui.Color {
        // The browser presents an opaque canvas. Both backends treat a
        // nonzero clear alpha as opaque and a transparent clear as black.
        if (background.a == 0) return .black;
        var opaque_color = background;
        opaque_color.a = 1;
        return opaque_color;
    }

    fn pageBackground(c: *const ui.Context) ui.Color {
        const backdrop = canvasBackdrop(c.theme.background);
        if (c.nodes.items.len == 0) return backdrop;
        const root = c.nodes.items[0].style.background orelse return backdrop;
        var color = backdrop.mix(root, root.a);
        color.a = 1;
        return color;
    }

    fn currentTheme(s: *const Surface) ui.Theme {
        return s.theme_override orelse s.ctx.theme_chosen orelse s.theme;
    }

    fn build(ptr: *anyopaque, c: *ui.Context) void {
        const s: *Surface = @ptrCast(@alignCast(ptr));
        s.files.buttons.clearRetainingCapacity();
        s.view.build(s.view.ptr, c);
    }

    fn afterBuild(ptr: *anyopaque, c: *ui.Context) void {
        const s: *Surface = @ptrCast(@alignCast(ptr));
        if (s.view.after_frame) |after| after(s.view.ptr, c);
    }

    fn drawCpu(s: *Surface, width: u32, height: u32) void {
        const count = @as(u64, width) * height;
        if (count == 0 or count > 4096 * 4096) return;
        s.pixels.resize(s.gpa, @as(usize, @intCast(count)) * 4) catch return;
        var pictures = s.text.images.pictures();
        pictures.textures = s.ctx.textures.items;
        pictures.gradients = s.ctx.gradients.items;
        const raster = @import("../ui/raster.zig");
        raster.time = @floatCast(s.ctx.time);
        raster.draw(.{
            .bytes = s.pixels.items,
            .width = width,
            .height = height,
        }, s.instances.items, s.text.mask(), pictures, s.scale, canvasBackdrop(s.ctx.theme.background));
        // Canvas 2D takes RGBA; swapping here is far cheaper than in JS.
        const px = s.pixels.items;
        var i: usize = 0;
        while (i < px.len) : (i += 4) {
            std.mem.swap(u8, &px[i], &px[i + 2]);
            px[i + 3] = 255;
        }
        present_cpu(s.pixels.items.ptr, width, height);
    }

    pub fn setDevice(s: *Surface) !void {
        const next = try webgpu.Renderer.init();
        if (s.renderer) |*renderer| renderer.deinit();
        s.renderer = next;
        if (s.renderer) |*renderer| s.text.images.sink = .{ .ctx = renderer, .upload = webgpu.Renderer.uploadImage };
        s.text.images.invalidateAtlas();
        s.lost = false;
        s.requestFrame();
    }

    pub fn useCpu(s: *Surface) void {
        s.text.images.sink = null;
        if (s.renderer) |*renderer| renderer.deinit();
        s.renderer = null;
        s.text.images.invalidateAtlas();
        s.ctx.retain.scroll_scene_ok = false;
        s.last_time = 0;
        s.lost = false;
        s.requestFrame();
    }

    pub fn deinit(s: *Surface) void {
        if (active == s) active = null;
        if (active == null) {
            js.wake_hook = null;
            if (rpc.deinit_hook) |f| f();
        }
        if (s.frame_log) |*log| log.deinit();
        s.clearPendingInput();
        s.op_strings.deinit(s.gpa);
        s.pending_ops.deinit(s.gpa);
        s.pending_chars.deinit(s.gpa);
        s.pending_text.deinit(s.gpa);
        s.scratch.deinit(s.gpa);
        if (s.renderer) |*renderer| renderer.deinit();
        s.pixels.deinit(s.gpa);
        s.files.deinit(s.gpa);
        s.instances.deinit(s.gpa);
        s.ctx.deinit();
        s.text.deinit();
        s.gpa.destroy(s);
    }
};

/// The theme for the browser's `prefers-color-scheme`: dark or light.
fn systemTheme() ui.Theme {
    return if (prefers_dark()) ui.Theme.dark_theme else ui.Theme.light;
}

/// Mount one view. Its state must outlive the surface; `run` preserves main's
/// stack by unwinding to JavaScript without running Zig's deferred teardown.
pub fn mount(view: ui.View, options: Options) !*Surface {
    if (active != null) return error.AlreadyMounted;
    const s = try options.allocator.create(Surface);
    errdefer options.allocator.destroy(s);
    s.* = .{
        .gpa = options.allocator,
        .ctx = undefined,
        .text = .init(options.allocator),
        .view = view,
        .renderer = if (cpu_backend()) null else try webgpu.Renderer.init(),
        .size = .{ .w = options.width, .h = options.height },
        .scale = options.scale,
        .theme = options.theme orelse systemTheme(),
        .theme_override = options.theme,
        .start_time = now_ms() / 1000,
    };
    s.ctx = .init(s.gpa, &s.text);
    if (options.browser_glyphs) s.text.fallback_glyphs = browser_glyphs;
    if (s.renderer) |*renderer| s.text.images.sink = .{ .ctx = renderer, .upload = webgpu.Renderer.uploadImage };
    s.ctx.waker = .{ .ctx = s, .wake = wake };
    s.ctx.clipboard = .{ .ctx = s, .write = writeClipboard };
    active = s;
    js.wake_hook = wakeFromJs;
    s.requestFrame();
    return s;
}

fn wakeFromJs() void {
    if (active) |s| s.requestFrame();
}

fn writeClipboard(ctx: ?*anyopaque, text_bytes: []const u8) void {
    if (ctx) |p| {
        const s: *Surface = @ptrCast(@alignCast(p));
        s.clipboard_wrote = true;
    }
    clipboard_write(text_bytes.ptr, text_bytes.len);
}

fn wake(ctx: *anyopaque) void {
    const s: *Surface = @ptrCast(@alignCast(ctx));
    s.requestFrame();
}

pub fn run() noreturn {
    request_frame();
    run_forever();
}

test "web surface mounts, handles pointer and IME exports, and snapshots on WASI" {
    if (@import("builtin").os.tag != .wasi) return error.SkipZigTest;
    const ext = struct {
        extern fn nanoui_web_frame(time: f64) u32;
        extern fn nanoui_web_pointer(kind: u32, x: f32, y: f32, button: u32, mods: u32, clicks: u32) void;
        extern fn nanoui_web_input_ptr(len: usize) usize;
        extern fn nanoui_web_ime_set_marked(len: usize, sel_start_utf16: u32, sel_end_utf16: u32) void;
        extern fn nanoui_web_ime_commit(len: usize) void;
        extern fn nanoui_web_key(kind: u32, code: u32, mods: u32, typed: u32) u32;
        extern fn nanoui_web_text_buffer() [*]u8;
        extern fn nanoui_web_text(id: u64, len: usize, cut: bool) void;
        extern fn nanoui_web_ime_info(out_ptr: [*]u32) u32;
        extern fn nanoui_web_snapshot() usize;
        extern fn nanoui_web_frames() u32;
        extern fn nanoui_web_destroy() void;
    };
    const Demo = struct {
        buf: ui.TextBuffer = .{},
        clicks: u32 = 0,
        fn view(d: *@This(), c: *ui.Context) void {
            const col = ui.div(c).column().sizeFull().p(8).gap(6);
            defer col.end();
            _ = ui.textField(c, &d.buf, .{});
            if (ui.button(c, "Tap", .{}).clicked) d.clicks += 1;
        }
    };
    var demo: Demo = .{};
    defer demo.buf.deinit();
    demo.buf.focus();
    _ = try mount(.init(&demo, Demo.view), .{ .allocator = std.testing.allocator, .width = 200, .height = 120 });
    defer ext.nanoui_web_destroy();

    _ = ext.nanoui_web_frame(16);
    try std.testing.expectEqual(@as(u32, 1), ext.nanoui_web_frames());

    const composing = "かな";
    const scratch: [*]u8 = @ptrFromInt(ext.nanoui_web_input_ptr(composing.len));
    @memcpy(scratch[0..composing.len], composing);
    ext.nanoui_web_ime_set_marked(composing.len, 0, 2);
    _ = ext.nanoui_web_frame(32);
    var ime_out: [10]u32 = undefined;
    try std.testing.expectEqual(@as(u32, 1), ext.nanoui_web_ime_info(&ime_out));
    try std.testing.expect(ime_out[8] & 4 != 0);

    @memcpy(scratch[0..composing.len], composing);
    ext.nanoui_web_ime_commit(composing.len);
    _ = ext.nanoui_web_frame(48);
    try std.testing.expectEqualStrings("かな", demo.buf.text());

    // The focus moves from the canvas to a DOM editor between two letters,
    // and both reach one frame: they stay in order.
    _ = ext.nanoui_web_key(0, 'x', 0, 'x');
    ext.nanoui_web_text_buffer()[0] = 'y';
    ext.nanoui_web_text(active.?.ctx.focus, 1, false);
    _ = ext.nanoui_web_frame(56);
    try std.testing.expectEqualStrings("かなxy", demo.buf.text());
    ext.nanoui_web_pointer(0, 20, 60, 0, 0, 0);
    _ = ext.nanoui_web_frame(64);
    try std.testing.expect(ext.nanoui_web_snapshot() != 0);
}
