//! wazig 1.0.0-beta.2's own x86_64 backend, the default for Debug on Linux,
//! compiles some float code wrong: with `a` 20 and `b` 10, `a == 0 or b == 0`
//! is true. Its LLVM backend is right, and so is Zig's own backend. Remove
//! this, and its calls, when CI's wazig has the fix.
const std = @import("std");
const Step = std.Build.Step;

/// Builds every x86_64 program and library of `b` with LLVM if the compiler
/// is wazig, unless its `use_llvm` was set. Call it once the steps are made:
/// `defer useLlvm(b);` first thing in `build`.
pub fn useLlvm(b: *std.Build) void {
    if (!@hasDecl(@import("builtin"), "wazig_version")) return;
    var seen: std.array_hash_map.Auto(*Step, void) = .empty;
    for (b.top_level_steps.values()) |top| visit(b, &seen, &top.step);
}

fn visit(b: *std.Build, seen: *std.array_hash_map.Auto(*Step, void), step: *Step) void {
    if ((seen.getOrPut(b.allocator, step) catch @panic("OOM")).found_existing) return;
    if (step.cast(Step.Compile)) |compile| {
        const target = compile.root_module.resolved_target orelse b.graph.host;
        if (compile.use_llvm == null and target.result.cpu.arch == .x86_64) compile.use_llvm = true;
    }
    for (step.dependencies.items) |dependency| visit(b, seen, dependency);
}
