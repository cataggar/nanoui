//! Additional `ImageCache` widget identity and allocation-failure tests.
const std = @import("std");
const testing = std.testing;
const ui = @import("../ui/ui.zig");
const ic = @import("image_cache.zig");
const ImageCache = ic.ImageCache;

test "widget UI key stays sibling-scoped while cache_key controls global deduplication, and OOM rolls back cleanly" {
    const gpa = testing.allocator;

    // Multiple rows sharing a UI key fetch distinct URLs, while cache_key deduplicates.
    {
        var cache = ImageCache.initMock(gpa, .{});
        defer cache.deinit();
        const RowView = struct {
            cache: *ImageCache,
            s0: ic.State = .loading,
            s1: ic.State = .loading,
            s2: ic.State = .loading,
            pub fn build(s: *@This(), c: *ui.Context) void {
                ui.key(c, "row-0");
                ui.row(c, .{});
                s.s0 = s.cache.image(c, "https://ex/u0.png", .{ .key = "avatar", .fade_duration = 0 });
                ui.end(c);
                ui.key(c, "row-1");
                ui.row(c, .{});
                s.s1 = s.cache.image(c, "https://ex/u1.png", .{ .key = "avatar", .fade_duration = 0 });
                ui.end(c);
                ui.key(c, "row-2");
                ui.row(c, .{});
                s.s2 = s.cache.image(c, "https://ex/u0.png?token=2", .{ .key = "avatar", .cache_key = "https://ex/u0.png", .fade_duration = 0 });
                ui.end(c);
            }
        };
        var app: RowView = .{ .cache = &cache };
        var t: ui.Tester = undefined;
        try t.init(gpa, ui.View.init(&app, RowView.build), .{ .width = 128, .height = 128 });
        defer t.deinit();

        try testing.expectEqual(@as(usize, 2), cache.mockStats().request_count);
        try testing.expect(cache.mockResolve("https://ex/u0.png", .{ .width = 12, .height = 12 }));
        try testing.expect(cache.mockResolve("https://ex/u1.png", .{ .width = 24, .height = 24 }));
        t.frame();
        try testing.expect(app.s0 == .ready and app.s1 == .ready and app.s2 == .ready);
        try testing.expect(app.s0.ready.web_texture != app.s1.ready.web_texture);
        try testing.expectEqual(app.s0.ready.web_texture, app.s2.ready.web_texture);
    }

    var t_ctx: ui.Tester = undefined;
    const Dummy = struct {
        pub fn build(_: *@This(), _: *ui.Context) void {}
    };
    var dummy: Dummy = .{};
    try t_ctx.init(gpa, ui.View.init(&dummy, Dummy.build), .{ .width = 64, .height = 64 });
    defer t_ctx.deinit();

    for (0..8) |fail_idx| {
        var failing = testing.FailingAllocator.init(gpa, .{ .fail_index = fail_idx });
        var cache = ImageCache.initMock(failing.allocator(), .{});
        defer cache.deinit();
        const state = cache.get(&t_ctx.ctx, "https://ex/oom.png");
        if (failing.has_induced_failure) {
            try testing.expect(state == .failed);
            try testing.expect(cache.entryCount() == 0 and cache.map.count() == 0 and cache.by_req.count() == 0);
        } else {
            try testing.expect(state == .loading and cache.entryCount() == 1);
            break;
        }
    }
}
