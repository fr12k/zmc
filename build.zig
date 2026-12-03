const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "zmc",
        .root_module = root_module,
    });
    b.installArtifact(exe);

    const test_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    const test_step = b.addTest(.{
        .root_module = test_module,
    });
    const run_tests = b.addRunArtifact(test_step);
    b.step("test", "Run tests").dependOn(&run_tests.step);

    // Add check-docs step
    const check_docs_module = b.createModule(.{
        .root_source_file = b.path("src/check_docs.zig"),
        .target = target,
        .optimize = optimize,
    });
    const check_docs_step = b.addExecutable(.{
        .name = "check-docs",
        .root_module = check_docs_module,
    });
    b.installArtifact(check_docs_step);

    const run_check_docs = b.addSystemCommand(&.{
        "zig",
        "run",
        "src/check_docs.zig",
        "--",
        "src/main.zig",
        "src/sample.zig",
    });
    b.step("check-docs", "Check documentation comments").dependOn(&run_check_docs.step);

    // Add dataflow step
    const dataflow_module = b.createModule(.{
        .root_source_file = b.path("src/dataflow.zig"),
        .target = target,
        .optimize = optimize,
    });
    const dataflow_step = b.addExecutable(.{
        .name = "dataflow",
        .root_module = dataflow_module,
    });
    b.installArtifact(dataflow_step);

    const run_dataflow = b.addSystemCommand(&.{
        "zig",
        "run",
        "src/dataflow.zig",
        "--",
        "src/main.zig",
        "src/sample.zig",
    });
    b.step("dataflow", "Analyze data flow").dependOn(&run_dataflow.step);
}
