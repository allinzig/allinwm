const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const version = b.option([]const u8, "version", "Version string (defaults to git tag/describe)") orelse gitVersion(b);

    const args_dep = b.dependency("args", .{ .target = target, .optimize = optimize });
    const args_mod = args_dep.module("args");

    const options = b.addOptions();
    options.addOption([]const u8, "version", version);

    const shared = b.addModule("shared", .{
        .root_source_file = b.path("src/shared/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "build_options", .module = options.createModule() },
        },
    });

    // --- wm modules (no GPU, no comp imports) ---
    const wm_model = b.addModule("wm_model", .{
        .root_source_file = b.path("src/wm/model/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const wm_logic = b.addModule("wm_logic", .{
        .root_source_file = b.path("src/wm/logic/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "shared", .module = shared },
            .{ .name = "model", .module = wm_model },
        },
    });
    const wm_x11 = b.addModule("wm_x11", .{
        .root_source_file = b.path("src/wm/x11/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "shared", .module = shared },
            .{ .name = "model", .module = wm_model },
            .{ .name = "logic", .module = wm_logic },
        },
    });
    wm_x11.linkSystemLibrary("xcb", .{});
    wm_x11.linkSystemLibrary("xcb-keysyms", .{});
    wm_x11.linkSystemLibrary("xcb-randr", .{});
    wm_x11.linkSystemLibrary("xcb-xinput", .{});
    wm_x11.linkSystemLibrary("xkbcommon", .{});
    wm_x11.linkSystemLibrary("xkbcommon-x11", .{});

    // --- comp modules (no WM logic, no wm imports) ---
    const comp_model = b.addModule("comp_model", .{
        .root_source_file = b.path("src/comp/model/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const comp_logic = b.addModule("comp_logic", .{
        .root_source_file = b.path("src/comp/logic/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "shared", .module = shared },
        },
    });
    const comp_x11 = b.addModule("comp_x11", .{
        .root_source_file = b.path("src/comp/x11/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "shared", .module = shared },
            .{ .name = "model", .module = comp_model },
            .{ .name = "logic", .module = comp_logic },
        },
    });
    comp_x11.linkSystemLibrary("xcb", .{});
    comp_x11.linkSystemLibrary("xcb-composite", .{});
    comp_x11.linkSystemLibrary("xcb-damage", .{});
    comp_x11.linkSystemLibrary("xcb-xfixes", .{});
    comp_x11.linkSystemLibrary("xcb-render", .{});
    comp_x11.linkSystemLibrary("xcb-shape", .{});
    comp_x11.linkSystemLibrary("xcb-dri3", .{});
    comp_x11.linkSystemLibrary("xcb-present", .{});
    comp_x11.linkSystemLibrary("EGL", .{});
    comp_x11.linkSystemLibrary("GLESv2", .{});
    comp_x11.linkSystemLibrary("gbm", .{});
    comp_x11.linkSystemLibrary("drm", .{});

    // --- shell module (XCB-only, no WM/comp imports) ---
    const shell_x11 = b.addModule("shell_x11", .{
        .root_source_file = b.path("src/shell/x11/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "shared", .module = shared },
        },
    });
    shell_x11.linkSystemLibrary("xcb", .{});
    shell_x11.linkSystemLibrary("xcb-keysyms", .{});

    // --- single binary: allinwm (dispatches to wm or comp subcommand) ---
    const main_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .stack_check = false,
        .imports = &.{
            .{ .name = "shared", .module = shared },
            .{ .name = "args", .module = args_mod },
            .{ .name = "wm_x11", .module = wm_x11 },
            .{ .name = "comp_x11", .module = comp_x11 },
            .{ .name = "shell_x11", .module = shell_x11 },
        },
    });
    // link all libs used by wm+comp
    main_mod.linkSystemLibrary("xcb", .{});
    main_mod.linkSystemLibrary("xcb-keysyms", .{});
    main_mod.linkSystemLibrary("xcb-randr", .{});
    main_mod.linkSystemLibrary("xcb-xinput", .{});
    main_mod.linkSystemLibrary("xkbcommon", .{});
    main_mod.linkSystemLibrary("xkbcommon-x11", .{});
    main_mod.linkSystemLibrary("xcb-composite", .{});
    main_mod.linkSystemLibrary("xcb-damage", .{});
    main_mod.linkSystemLibrary("xcb-xfixes", .{});
    main_mod.linkSystemLibrary("xcb-render", .{});
    main_mod.linkSystemLibrary("xcb-shape", .{});
    main_mod.linkSystemLibrary("xcb-dri3", .{});
    main_mod.linkSystemLibrary("xcb-present", .{});
    main_mod.linkSystemLibrary("EGL", .{});
    main_mod.linkSystemLibrary("GLESv2", .{});
    main_mod.linkSystemLibrary("gbm", .{});
    main_mod.linkSystemLibrary("drm", .{});

    // shortcut: Zig 0.16 bundled lld rejects GCC 16 crt1 .sframe relocations on this system,
    // so we emit an object and link with system gcc; upgrade to normal addExecutable when toolchain is aligned.
    const obj = b.addObject(.{
        .name = "allinwm",
        .root_module = main_mod,
    });
    const cc = b.graph.environ_map.get("CC") orelse "gcc";
    const link = b.addSystemCommand(&.{ cc, "-o" });
    const bin = link.addOutputFileArg("allinwm");
    link.addFileArg(obj.getEmittedBin());
    link.addArgs(&.{
        "-lxcb",              "-lxcb-keysyms", "-lxcb-randr",
        "-lxcb-xinput",       "-lxkbcommon", "-lxkbcommon-x11",
        "-lxcb-composite",    "-lxcb-damage",
        "-lxcb-xfixes",       "-lxcb-render",
        "-lxcb-shape",        "-lxcb-dri3",
        "-lxcb-present",      "-lEGL",
        "-lGLESv2",           "-lgbm",
        "-ldrm",              "-lc",
    });
    const install_bin = b.addInstallBinFile(bin, "allinwm");
    b.getInstallStep().dependOn(&install_bin.step);
    const install_session = b.addInstallBinFile(b.path("session/allinwm-session"), "allinwm-session");
    b.getInstallStep().dependOn(&install_session.step);

    const run_step = b.step("run", "Run allinwm");
    const run_cmd = std.Build.Step.Run.create(b, "run allinwm");
    run_cmd.addFileArg(bin);
    if (b.args) |args| run_cmd.addArgs(args);
    run_step.dependOn(&run_cmd.step);

    const test_step = b.step("test", "Run unit tests");
    const shared_tests = b.addTest(.{ .root_module = shared });
    test_step.dependOn(&b.addRunArtifact(shared_tests).step);
    const wm_model_tests = b.addTest(.{ .root_module = wm_model });
    test_step.dependOn(&b.addRunArtifact(wm_model_tests).step);
    const wm_logic_tests = b.addTest(.{ .root_module = wm_logic });
    test_step.dependOn(&b.addRunArtifact(wm_logic_tests).step);
    const comp_model_tests = b.addTest(.{ .root_module = comp_model });
    test_step.dependOn(&b.addRunArtifact(comp_model_tests).step);
    const comp_logic_tests = b.addTest(.{ .root_module = comp_logic });
    test_step.dependOn(&b.addRunArtifact(comp_logic_tests).step);
}


fn gitVersion(b: *std.Build) []const u8 {
    var code: u8 = undefined;
    const out = b.runAllowFail(&.{ "git", "-C", b.pathFromRoot("."), "describe", "--tags", "--always", "--dirty" }, &code, .ignore) catch return "0.0.0-dev";
    const v = std.mem.trim(u8, out, " \n\r\t");
    if (v.len == 0) return "0.0.0-dev";
    const trimmed = if (v[0] == 'v') v[1..] else v;
    return b.dupe(trimmed);
}
