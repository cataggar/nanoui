//! What a test run covers of the embeddable host (`embed.zig`) and what came
//! with it: the render packet, vector text, the grid, popovers and menus,
//! and the web's image cache.
test {
    _ = @import("contract.zig");
    _ = @import("embed.zig");
    _ = @import("tests_embed.zig");
    _ = @import("slug_store.zig");
    _ = @import("tests_slug.zig");
    _ = @import("tests_glyph_kinds.zig");
    _ = @import("layout_grid.zig");
    _ = @import("tests_grid.zig");
    _ = @import("popover.zig");
    _ = @import("tests_popover.zig");
    _ = @import("menu_popup.zig");
    _ = @import("tests_menu_popup.zig");
    _ = @import("../web/image_cache.zig");
}
