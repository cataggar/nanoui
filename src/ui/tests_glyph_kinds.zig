//! Color glyphs, host glyphs and vector outlines in one line of text: each
//! character is drawn by the one renderer that has it (`paint_slug.zig`).
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");
const gpu = @import("gpu.zig");
const raster = @import("raster.zig");
const portable = @import("text.zig").portable;

const Line = struct {
    str: []const u8,
    vector: bool,
    fn view(s: *@This(), c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull().p(8).bg(.white);
        defer root.end();
        ui.text(c, s.str, .{ .size = 32, .vector = s.vector, .color = .hex(0x101010) });
    }
};

fn count(items: []const gpu.Instance, kind: f32) usize {
    var n: usize = 0;
    for (items) |i| n += @intFromBool(i.kind == kind);
    return n;
}

test "the two glyph kinds added apart keep numbers of their own" {
    try testing.expect(gpu.Kind.color_text != gpu.Kind.vector_text);
    for ([_]f32{ gpu.Kind.text, gpu.Kind.color_text, gpu.Kind.vector_text }) |k| try testing.expect(gpu.isText(k));
    for ([_]f32{ gpu.Kind.quad, gpu.Kind.image, gpu.Kind.shadow, gpu.Kind.hole }) |k| try testing.expect(!gpu.isText(k));
}

test "an emoji among vector letters stays a color picture, on the CPU as on Metal" {
    if (portable) return error.SkipZigTest;
    var s: Line = .{ .str = "A\u{1f600}B", .vector = true };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Line.view), .{ .width = 160, .height = 56 });
    defer t.deinit();
    t.settle(0.5);
    try testing.expectEqual(@as(usize, 2), count(t.instances.items, gpu.Kind.vector_text));
    try testing.expectEqual(@as(usize, 1), count(t.instances.items, gpu.Kind.color_text));
    try testing.expectEqual(@as(usize, 0), count(t.instances.items, gpu.Kind.text));

    const metal = try t.render(testing.allocator);
    defer metal.deinit(testing.allocator);
    const bytes = try testing.allocator.alloc(u8, metal.bytes.len);
    defer testing.allocator.free(bytes);
    const cpu: gpu.Pixels = .{ .bytes = bytes, .width = metal.width, .height = metal.height };
    const sv = t.text.slugView();
    raster.draw(cpu, t.instances.items, .{ .pixels = &.{}, .size = 0, .slug_words = sv.words, .slug_height = sv.height, .slug_generation = sv.generation }, t.text.images.pictures(), t.scale, t.theme.background);

    var total: u64 = 0;
    var ink: [2]usize = .{ 0, 0 };
    var colored: [2]usize = .{ 0, 0 };
    for ([_][]const u8{ metal.bytes, cpu.bytes }, 0..) |px, k| {
        var at: usize = 0;
        while (at < px.len) : (at += 4) {
            const lo = @min(px[at], px[at + 1], px[at + 2]);
            const hi = @max(px[at], px[at + 1], px[at + 2]);
            if (hi < 64) ink[k] += 1;
            if (hi - lo > 80) colored[k] += 1;
        }
    }
    for (metal.bytes, cpu.bytes) |a, b| total += if (a > b) a - b else b - a;
    // Both letters and the face are there, in each renderer.
    for (0..2) |k| {
        try testing.expect(ink[k] > 50);
        try testing.expect(colored[k] > 200);
    }
    try testing.expect(@as(f64, @floatFromInt(total)) / @as(f64, @floatFromInt(metal.bytes.len)) < 0.5);
}

test "a character the host draws is a picture among vector letters, not an empty outline" {
    if (!portable or @import("../backend.zig").is_embed) return error.SkipZigTest;
    const Host = struct {
        const fallback = @import("glyph_fallback.zig");
        fn measure(_: ?*anyopaque, _: []const u8, _: f32) f32 {
            return 9;
        }
        fn box(_: ?*anyopaque, _: []const u8, _: f32) ?fallback.Raster {
            return .{ .width = 6, .height = 8, .ascent = 6, .left = 0 };
        }
        fn draw(_: ?*anyopaque, _: []const u8, _: f32, _: fallback.Raster, rgba: []u8) bool {
            @memset(rgba, 255);
            return true;
        }
    };
    // A noncharacter's neighbor in the last private plane: in no font.
    var s: Line = .{ .str = "A\u{10fffd}B", .vector = true };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Line.view), .{ .width = 160, .height = 56 });
    defer t.deinit();
    t.text.fallback_glyphs = .{ .ctx = null, .measure = Host.measure, .box = Host.box, .draw = Host.draw };
    t.text.dropCaches();
    for ([_]bool{ false, true }) |vector| {
        s.vector = vector;
        t.frame();
        try testing.expectEqual(@as(usize, 1), count(t.instances.items, gpu.Kind.image));
        try testing.expectEqual(@as(usize, 2), count(t.instances.items, if (vector) gpu.Kind.vector_text else gpu.Kind.text));
    }
}
