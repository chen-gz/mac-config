const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const args_dep = b.dependency("args", .{
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "bootstrap",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bootstrap.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.addImport("args", args_dep.module("args"));

    b.installArtifact(exe);

    const backup_exe = b.addExecutable(.{
        .name = "backup",
        .root_module = b.createModule(.{
            .root_source_file = b.path("backup/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    backup_exe.root_module.addImport("args", args_dep.module("args"));
    b.installArtifact(backup_exe);

    const backup_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("backup/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    backup_tests.root_module.addImport("args", args_dep.module("args"));

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(backup_tests).step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}
