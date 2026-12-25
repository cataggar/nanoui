//! What opens over the page, on a layer: tooltips after the pointer rests
//! on something, and popovers anchored to what opened them (placed where
//! they fit, closed by Escape or a click elsewhere). Menus are in
//! `menu.zig`, made of these. Each comes and goes with `ui.motion` presence.
const std = @import("std");
const ui = @import("../ui/ui.zig");
const popover_mod = @import("../ui/popover.zig");
const kit = @import("kit.zig");
const motion = ui.motion;

/// Layers: popovers and menus, then tooltips over them.
pub const layer_popover = 20;
pub const layer_tooltip = 30;

pub const Placement = ui.Placement;

/// Where a panel `size` goes beside `anchor` at `placement`, turned to the
/// other side and kept in the window when it would leave it.
pub fn place(c: *ui.Context, anchor: ui.Rect, size: ui.Size, placement: Placement, gap: f32) ui.Point {
    return ui.placeBounds(.{ .x = 0, .y = 0, .w = c.size.w, .h = c.size.h }, anchor, size, placement, gap, 6);
}

/// A label that appears over `trigger` once the pointer has rested on it
/// for half a second, and goes when it leaves.
pub fn tooltip(c: *ui.Context, trigger: ui.Interaction, text: []const u8, opts: struct { placement: Placement = .top, delay: f32 = 0.5 }) void {
    const t = kit.tokens(c);
    const key = c.print("tip-{x}", .{trigger.id});
    // How long the pointer has rested, as a number climbing to 1.
    const rested = motion.number(c, key, if (trigger.hovered and !trigger.pressed) 1 else 0, if (trigger.hovered) .{ .tween = .{ .duration = opts.delay, .ease = .linear } } else .instant);
    const anchor = trigger.rect orelse return;
    const show = trigger.hovered and rested >= 0.999;
    const f = motion.present(c, key, show, .{ .initial = .{ .opacity = 0, .scale = 0.96 }, .exit = .{ .opacity = 0 }, .transition = .{ .tween = .{ .duration = 0.12 } } }) orelse return;
    const id = c.peekId(null);
    const size = if (c.rects.get(id)) |r| ui.Size{ .w = r.w, .h = r.h } else ui.Size{ .w = 8 * @as(f32, @floatFromInt(text.len)), .h = 24 };
    const at = place(c, anchor, size, opts.placement, 6);
    const d = ui.div(c).fixed().offset(at.x, at.y).layer(layer_tooltip).px(8).py(4).rounded(6).bg(t.foreground).shadow(.{ .color = t.shadow.alpha(0.5), .blur = 8, .y = 2 }).motion(f);
    defer d.end();
    ui.text(c, text, .{ .size = 11.5, .color = t.background });
}

pub const PopoverOptions = struct {
    placement: Placement = .bottom_start,
    width: ?f32 = null,
    /// Space around what's in it.
    padding: f32 = 12,
    gap: f32 = 6,
    /// A click outside closes it.
    dismissable: bool = true,
    /// A pane of Liquid Glass, as macOS 26's menus are.
    glass: bool = false,
};

/// An open popover: draw what's in it, then `end`.
pub const Popover = struct {
    div: ui.Div,
    pub fn end(p: Popover) void {
        p.div.end();
    }
};

/// A panel by `anchor` while `open.*`: Escape or a click outside it sets
/// `open.*` false; it fades out from there.
pub fn popover(c: *ui.Context, id: []const u8, open: *bool, anchor: ?ui.Rect, opts: PopoverOptions) ?Popover {
    const t = kit.tokens(c);
    c.next_key = id;
    const panel_id = c.peekId(null);
    c.next_key = null;
    if (c.overlay.takeDismissed(panel_id)) {
        open.* = false;
        c.changed = true;
    }
    if (open.* and opts.dismissable) {
        c.overlay.offerEscape(panel_id, layer_popover);
        _ = popover_mod.outsideScrim(c, c.print("kit:scrim:{s}", .{id}), popover_mod.layer_popover_scrim, open);
    }
    const f = motion.present(c, id, open.*, .{
        .initial = .{ .opacity = 0, .scale = 0.97, .y = -4 },
        .exit = .{ .opacity = 0, .scale = 0.98 },
        .transition = .{ .spring = motion.Spring.snappy },
    }) orelse return null;
    const bounds = popover_mod.viewportBounds(c);
    const max_h = @max(48, bounds.h - 12);
    c.next_key = id;
    var d = ui.div(c).fixed().offset(0, 0).layer(layer_popover).column().gap(2).p(opts.padding).maxH(max_h).scrollY().rounded(t.radius + 2).shadow(.{ .color = t.shadow.alpha(0.9), .blur = 24, .y = 8 });
    d = if (opts.glass) d.rounded(t.radius + 8).glass(.{}) else d.bg(t.popover).border(t.border);
    if (opts.width) |w| d = d.w(w);
    if (open.*) {
        d = d.occlude();
        c.overlay.noteLayer(c.gpa, panel_id, layer_popover);
    }
    const anc: ui.Anchor = if (anchor) |r| ui.Anchor.fromRect(r) else ui.Anchor.fromPoint(.{ .x = c.size.w / 2, .y = c.size.h / 2 });
    c.overlay.deferArrange(c.gpa, .{
        .node_index = d.index,
        .anchor = anc,
        .placement = opts.placement,
        .gap = opts.gap,
        .margin = 6,
    });
    return .{ .div = d.motion(f) };
}

test "a panel goes where it fits" {
    var ctx: ui.Context = undefined;
    ctx.size = .{ .w = 400, .h = 300 };
    const below = place(&ctx, .{ .x = 10, .y = 10, .w = 80, .h = 30 }, .{ .w = 120, .h = 100 }, .bottom_start, 6);
    try std.testing.expectEqual(ui.Point{ .x = 10, .y = 46 }, below);
    // Near the bottom: above instead.
    const above = place(&ctx, .{ .x = 10, .y = 250, .w = 80, .h = 30 }, .{ .w = 120, .h = 100 }, .bottom_start, 6);
    try std.testing.expectEqual(@as(f32, 144), above.y);
    // Near the right edge: kept in the window.
    const kept = place(&ctx, .{ .x = 380, .y = 10, .w = 20, .h = 20 }, .{ .w = 120, .h = 40 }, .bottom_start, 6);
    try std.testing.expectEqual(@as(f32, 274), kept.x);
}
