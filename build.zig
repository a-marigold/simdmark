const std = @import("std");
const Build = std.Build;

pub fn build(b: *Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const root_mod = b.addModule("simdmark", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const test_exe = b.addTest(.{
        .root_module = root_mod,
        .use_llvm = true, // LLVM is required for some `asm` instructions
    });

    const test_step = b.step("test", "Run tests");
    const run_test = b.addRunArtifact(test_exe);
    test_step.dependOn(&run_test.step);

    const check_step = b.step("check", "Build on save");
    check_step.dependOn(&test_exe.step);
}
