const std = @import("std");
const shared = @import("shared");
const args = @import("args");
const wm_x11 = @import("wm_x11");
const comp_x11 = @import("comp_x11");
const shell_x11 = @import("shell_x11");

fn runWm(ctx: *args.Context) !u8 {
    const replace = ctx.flagBool("replace");
    std.log.info("{s} wm {s} - {s}", .{ shared.brand.name, shared.brand.version, shared.brand.tagline });
    wm_x11.run(replace) catch |err| {
        const hint: []const u8 = switch (err) {
            error.ConnectFailed => "cannot reach the X server; check DISPLAY and that the X server is running",
            error.NoScreen => "the X display has no usable screen",
            error.WmAlreadyRunning => "another window manager owns the screen; stop it or pass --replace",
            error.ConnectionLost => "the X connection was lost; check the X server and rerun allinwm",
        };
        std.log.err("wm exiting: {s}: {s}", .{ @errorName(err), hint });
        return 1;
    };
    return 0;
}

fn runComp(ctx: *args.Context) !u8 {
    const replace = ctx.flagBool("replace");
    const reduced_effects = ctx.flagBool("reduced-effects");
    const no_blur = ctx.flagBool("no-blur") or reduced_effects;
    const no_unredirect = ctx.flagBool("no-unredirect");
    const no_shadow = ctx.flagBool("no-shadow") or reduced_effects;
    const no_animations = ctx.flagBool("no-animations") or reduced_effects;
    const no_round_corners = ctx.flagBool("no-round-corners") or reduced_effects;
    std.log.info("{s} comp {s} - {s}", .{ shared.brand.name, shared.brand.version, shared.brand.tagline });
    comp_x11.run(replace, no_blur, no_unredirect, no_shadow, no_animations, no_round_corners) catch |err| {
        const hint: []const u8 = switch (err) {
            error.ConnectFailed => "cannot reach the X server; check DISPLAY and that the X server is running",
            error.NoScreen => "the X display has no usable screen",
            error.CompositeMissing => "the X server does not provide XComposite; enable the Composite extension",
            error.DamageMissing => "the X server does not provide XDamage; enable the XDamage extension",
            error.FixesMissing => "the X server does not provide XFixes; check DISPLAY and X server extensions",
            error.RenderMissing => "the X server does not provide XRender; check DISPLAY and X server extensions",
            error.Dri3Missing => "DRI3 is unavailable on this X server/GPU; check DISPLAY and graphics drivers",
            error.AnotherCompositorRunning => "another compositor owns _NET_WM_CM_S0; stop it or pass --replace",
            error.SelectionFailed => "could not claim _NET_WM_CM_S0; stop the existing compositor or pass --replace",
            error.EglInitFailed => "failed to initialize EGL; check DISPLAY and graphics drivers",
            error.GlProgramFailed => "failed to build GL shaders; check the graphics driver and EGL support",
        };
        std.log.err("comp exiting: {s}: {s}", .{ @errorName(err), hint });
        return 1;
    };
    return 0;
}

fn runShellMode(mode: ?[]const u8) !u8 {
    shell_x11.run(mode) catch |err| {
        const hint: []const u8 = switch (err) {
            error.ConnectFailed => "cannot reach the X server; check DISPLAY and that the X server is running",
            error.NoScreen => "the X display has no usable screen",
            error.WindowCreationFailed => "could not create the shell overlay window",
        };
        std.log.err("shell exiting: {s}: {s}", .{ @errorName(err), hint });
        return 1;
    };
    return 0;
}

const comp_cmd = args.Command{
    .name = "comp",
    .about = "Run the X11 compositor",
    .flags = &.{
        .{ .name = "replace", .kind = .bool, .about = "Replace existing compositor on _NET_WM_CM_S0" },
        .{ .name = "no-blur", .kind = .bool, .about = "Disable blur effect" },
        .{ .name = "no-unredirect", .kind = .bool, .about = "Disable fullscreen unredirect" },
        .{ .name = "no-shadow", .kind = .bool, .about = "Disable window shadows" },
        .{ .name = "no-animations", .kind = .bool, .about = "Disable window animations" },
        .{ .name = "no-round-corners", .kind = .bool, .about = "Disable rounded corners" },
        .{ .name = "reduced-effects", .kind = .bool, .about = "Disable blur/shadows/animations/rounded corners (keeps unredirect unless --no-unredirect)" },
    },
    .run = runComp,
};

fn runShellCmd(_: *args.Context) !u8 {
    return try runShellMode(null);
}

const shell_cmd = args.Command{
    .name = "shell",
    .about = "Show discoverable actions/help overlay (independent process)",
    .run = runShellCmd,
};

const root = args.Command{
    .name = "allinwm",
    .about = "AllinWM - X11 window manager & compositor (default: wm)",
    .flags = &.{
        .{ .name = "replace", .kind = .bool, .about = "Replace existing WM on WM_S0" },
    },
    .commands = &.{ &comp_cmd, &shell_cmd },
    .run = runWm,
};

pub fn main(init: std.process.Init) !void {
    const argv = init.minimal.args.toSlice(init.arena.allocator()) catch &.{};
    const raw = if (argv.len > 0) argv[1..] else &.{};
    // workaround: climux/args treats -h/--help as bool flag but doesn't trigger help for commands with run().
    var buf: [16][]const u8 = undefined;
    var n: usize = 0;
    var help = false;
    var cmd: ?[]const u8 = null;
    var shell_mode: ?[]const u8 = null;
    var saw_shell = false;
    for (raw) |a| {
        const s: []const u8 = a;
        if (std.mem.eql(u8, s, "--version") or std.mem.eql(u8, s, "-V")) {
            std.debug.print("{s} {s}\n", .{ shared.brand.name, shared.brand.version });
            return;
        }
        if (std.mem.eql(u8, s, "--help") or std.mem.eql(u8, s, "-h")) {
            if (saw_shell) {
                // `allinwm shell --help` => show help overlay (used by WM keybinding).
                shell_mode = "help";
            } else {
                help = true;
            }
            continue;
        }
        if (cmd == null and std.mem.eql(u8, s, "comp")) cmd = s;
        if (cmd == null and std.mem.eql(u8, s, "shell")) {
            cmd = s;
            saw_shell = true;
            if (n < buf.len) {
                buf[n] = s;
                n += 1;
            }
            continue;
        }
        if (saw_shell and shell_mode == null) {
            if (std.mem.eql(u8, s, "--actions") or std.mem.eql(u8, s, "actions") or
                std.mem.eql(u8, s, "--help-overlay") or std.mem.eql(u8, s, "help") or
                std.mem.eql(u8, s, "--switcher") or std.mem.eql(u8, s, "switcher") or
                std.mem.eql(u8, s, "--overview") or std.mem.eql(u8, s, "overview"))
            {
                shell_mode = s;
            }
        }
        if (n < buf.len) {
            buf[n] = s;
            n += 1;
        }
    }
    if (help) {
        if (saw_shell) {
            std.debug.print(
                \\{s} shell - discoverable shell overlay (independent process)
                \\
                \\Usage:
                \\  allinwm shell [--actions|--help|--switcher]
                \\
                \\Options:
                \\  --actions   Show common actions overlay
                \\  --help      Show shortcuts/help overlay (default)
                \\  --switcher  Show window switcher / overview (workspaces)
                \\
            , .{shared.brand.name});
            return;
        }
        if (cmd) |cname| {
            const h = [_][]const u8{ "help", cname };
            _ = root.execute(init.arena.allocator(), &h) catch {};
        } else {
            const h = [_][]const u8{"help"};
            _ = root.execute(init.arena.allocator(), &h) catch {};
        }
        return;
    }
    if (saw_shell) {
        const code = try runShellMode(shell_mode);
        if (code != 0) std.process.exit(code);
        return;
    }

    const code = root.execute(init.arena.allocator(), buf[0..n]) catch |err| {
        std.log.err("{s}", .{@errorName(err)});
        std.process.exit(1);
    };
    if (code != 0) std.process.exit(code);
}
