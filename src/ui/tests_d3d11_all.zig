//! Every Direct3D 11 test and module with tests of its own (Windows).
test {
    _ = @import("tests_d3d11.zig");
    _ = @import("tests_d3d11_texture.zig");
    // An app's D3D11 textures: the shared device, the colour stage, the slots.
    _ = @import("tests_d3d11_video.zig");
    _ = @import("d3d11_device.zig");
    _ = @import("d3d11_video.zig");
    _ = @import("d3d11_texture.zig");
    // An extended (scRGB) frame: the compose and the plane (Windows only).
    _ = @import("tests_d3d11_hdr.zig");
    _ = @import("d3d11_hdr.zig");
}
