const builtin = @import("builtin");
const std = @import("std");
const manifest = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{
        .default_target = .{
            .abi = if (builtin.os.tag == .linux) .gnu else null,
        },
    });
    const optimize = b.standardOptimizeOption(.{});

    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", manifest.version);

    const prop_mod = b.addModule("prop", .{
        .root_source_file = b.path("src/prop.zig"),
        .target = target,
        .optimize = optimize,
    });

    const toml_dep = b.dependency("toml", .{
        .target = target,
        .optimize = optimize,
    });
    const toml_mod = toml_dep.module("toml");

    const core_mod = b.addModule("core", .{
        .root_source_file = b.path("src/core/mod.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "prop", .module = prop_mod },
            .{ .name = "toml", .module = toml_mod },
        },
    });

    const mod = b.addModule("puppet", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "prop", .module = prop_mod },
            .{ .name = "core", .module = core_mod },
            .{ .name = "toml", .module = toml_mod },
        },
    });
    mod.addOptions("build_options", build_options);

    const exe = b.addExecutable(.{
        .name = "puppet",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "puppet", .module = mod },
                .{ .name = "prop", .module = prop_mod },
            },
        }),
    });

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the puppet executable");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const lint_exe = b.addExecutable(.{
        .name = "puppet-lint",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/lint.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "prop", .module = prop_mod },
            },
        }),
    });

    const lint_step = b.step("lint", "Run repository policy lints");
    const run_lint = b.addRunArtifact(lint_exe);
    run_lint.addPassthruArgs();
    lint_step.dependOn(&run_lint.step);

    const zwanzig_step = b.step("zwanzig", "Run Zwanzig static analysis");
    const host_target = b.resolveTargetQuery(.{
        .abi = if (builtin.os.tag == .linux) .gnu else null,
    });
    if (b.lazyDependency("zwanzig", .{
        .target = host_target,
        .optimize = .ReleaseFast,
    })) |zwanzig_dep| {
        const run_zwanzig = b.addRunArtifact(zwanzig_dep.artifact("zwanzig"));
        run_zwanzig.addPassthruArgs();
        run_zwanzig.addArgs(&.{ "src", "tools", "build.zig" });
        zwanzig_step.dependOn(&run_zwanzig.step);
    }

    const fetch_live2d_exe = b.addExecutable(.{
        .name = "puppet-fetch-live2d",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/fetch_live2d.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "prop", .module = prop_mod },
            },
        }),
    });

    const fetch_live2d_step = b.step("fetch-live2d", "Download CubismCore and Hiyori Live2D sample model into assets/live2d");
    const run_fetch_live2d = b.addRunArtifact(fetch_live2d_exe);
    run_fetch_live2d.addPassthruArgs();
    fetch_live2d_step.dependOn(&run_fetch_live2d.step);

    const prop_tests = b.addTest(.{ .root_module = prop_mod });
    const core_tests = b.addTest(.{ .root_module = core_mod });
    const mod_tests = b.addTest(.{ .root_module = mod });
    const exe_tests = b.addTest(.{ .root_module = exe.root_module });
    const lint_tests = b.addTest(.{ .root_module = lint_exe.root_module });
    const fetch_live2d_tests = b.addTest(.{ .root_module = fetch_live2d_exe.root_module });

    const test_step = b.step("test", "Run all property tests");
    test_step.dependOn(&b.addRunArtifact(prop_tests).step);
    test_step.dependOn(&b.addRunArtifact(core_tests).step);
    test_step.dependOn(&b.addRunArtifact(mod_tests).step);
    test_step.dependOn(&b.addRunArtifact(exe_tests).step);
    test_step.dependOn(&b.addRunArtifact(lint_tests).step);
    test_step.dependOn(&b.addRunArtifact(fetch_live2d_tests).step);
}
