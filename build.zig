const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Common module for shared code
    const common_mod = b.createModule(.{
        .root_source_file = b.path("src/common.zig"),
        .target = target,
        .optimize = optimize,
    });

    // asudo - single binary for both requesting and approving
    const asudo = b.addExecutable(.{
        .name = "asudo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/asudo.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "common", .module = common_mod },
            },
        }),
    });
    b.installArtifact(asudo);

    // Run target
    const run_asudo = b.addRunArtifact(asudo);
    run_asudo.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_asudo.addArgs(args);
    }
    const run_step = b.step("run", "Run asudo");
    run_step.dependOn(&run_asudo.step);

    // Tests
    const common_tests = b.addTest(.{
        .root_module = common_mod,
    });
    const run_tests = b.addRunArtifact(common_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);
}
