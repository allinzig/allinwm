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
            error.ConnectionLost => "the X connection was lost; check the X server and rerun allinwm comp",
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
            error.NoFont => "no usable text font found; install a core X font (e.g. misc-fixed / 6x13)",
            error.KeyboardGrabFailed => "could not grab keyboard for the overlay; try again after focus settles",
            error.ConnectionLost => "the X connection was lost; check the X server and rerun allinwm shell",
        };
        std.log.err("shell exiting: {s}: {s}", .{ @errorName(err), hint });
        return 1;
    };
    return 0;
}

fn runCtl(argv: []const []const u8) !u8 {
    return wm_x11.runCtl(argv) catch |err| {
        const hint: []const u8 = switch (err) {
            error.ConnectFailed => "cannot reach the X server; check DISPLAY and that the X server is running",
            error.NoScreen => "the X display has no usable screen",
            error.UnknownCommand => "unknown ctl command (try: status, reload, restart, close, switch-desktop <n>, ws-next, ws-prev, toggle-fullscreen, focus <winid>, layout <dwindle|monocle|floating|next>, toggle-floating, toggle-split, swap <dir>, resize-split <dir>)",
            error.MissingArg => "missing argument for ctl command",
            error.InvalidArg => "invalid argument for ctl command",
            error.WmNotRunning => "no running allinwm WM found on this display",
            error.CommandFailed => "WM did not accept the control command",
        };
        std.log.err("ctl: {s}: {s}", .{ @errorName(err), hint });
        return 1;
    };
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

fn runCtlCmd(ctx: *args.Context) !u8 {
    return runCtl(ctx.positionals);
}

const ctl_cmd = args.Command{
    .name = "ctl",
    .about = "Control/query a running allinwm instance",
    .run = runCtlCmd,
};

const root = args.Command{
    .name = "allinwm",
    .about = "AllinWM - X11 window manager & compositor (default: wm)",
    .flags = &.{
        .{ .name = "replace", .kind = .bool, .about = "Replace existing WM on WM_S0" },
    },
    .commands = &.{ &comp_cmd, &shell_cmd, &ctl_cmd },
    .run = runWm,
};

pub fn main(init: std.process.Init) !void {
    const argv = init.minimal.args.toSlice(init.arena.allocator()) catch {
        std.debug.print("allinwm: out of memory parsing arguments\n", .{});
        std.process.exit(1);
    };
    const raw = if (argv.len > 0) argv[1..] else &.{};
    // workaround: climux/args treats -h/--help as bool flag but doesn't trigger help for commands with run().
    const buf = init.arena.allocator().alloc([]const u8, raw.len) catch {
        std.debug.print("allinwm: out of memory parsing arguments\n", .{});
        std.process.exit(1);
    };
    var n: usize = 0;
    var help = false;
    var cmd: ?[]const u8 = null;
    var shell_mode: ?[]const u8 = null;
    var saw_shell = false;
    var saw_ctl = false;
    var saw_replace = false;
    var end_of_options = false;
    var unknown_top_flag: ?[]const u8 = null;
    var ctl_args: [8][]const u8 = undefined;
    var ctl_n: usize = 0;
    for (raw) |a| {
        const s: []const u8 = a;
        if (!end_of_options and std.mem.eql(u8, s, "--")) {
            end_of_options = true;
            buf[n] = s;
            n += 1;
            continue;
        }
        if (!end_of_options and cmd == null and (std.mem.eql(u8, s, "--version") or std.mem.eql(u8, s, "-V") or std.mem.eql(u8, s, "version"))) {
            if (unknown_top_flag) |f| {
                std.debug.print("allinwm: unknown option before version: {s}\n", .{f});
                std.process.exit(1);
            }
            // ensure no trailing args
            var seen_self = false;
            for (raw) |r2| {
                const ss: []const u8 = r2;
                if (!seen_self) {
                    if (std.mem.eql(u8, ss, s)) { seen_self = true; continue; }
                    continue;
                }
                std.debug.print("allinwm: unexpected argument after version: {s}\n", .{ss});
                std.process.exit(1);
            }
            std.debug.print("{s} {s}\n", .{ shared.brand.name, shared.brand.version });
            return;
        }
        if (!end_of_options and (std.mem.eql(u8, s, "--help") or std.mem.eql(u8, s, "-h"))) {
            help = true;
            continue;
        }
        if (!end_of_options and cmd == null and std.mem.eql(u8, s, "--replace")) {
            saw_replace = true;
            buf[n] = s;
            n += 1;
            continue;
        }
        if (!end_of_options and cmd == null and s.len > 0 and s[0] == '-' and
            !std.mem.eql(u8, s, "--help") and !std.mem.eql(u8, s, "-h") and
            !std.mem.eql(u8, s, "--version") and !std.mem.eql(u8, s, "-V"))
        {
            unknown_top_flag = s;
            buf[n] = s;
            n += 1;
            continue;
        }
        if (!end_of_options and cmd == null and std.mem.eql(u8, s, "help")) {
            cmd = "help";
            continue;
        }
        if (!end_of_options and cmd != null and !std.mem.eql(u8, cmd.?, "help") and (std.mem.eql(u8, s, "comp") or std.mem.eql(u8, s, "ctl") or std.mem.eql(u8, s, "shell"))) {
            std.debug.print("allinwm: multiple modes specified: {s}\n", .{s});
            std.process.exit(1);
        }
        if (!end_of_options and cmd == null and std.mem.eql(u8, s, "comp")) {
            cmd = "comp";
            if (saw_replace) {
                std.debug.print("allinwm: use 'allinwm comp --replace' (not '--replace comp')\n", .{});
                std.process.exit(1);
            }
        } else if (!end_of_options and cmd == null and std.mem.eql(u8, s, "ctl")) {
            cmd = "ctl";
            saw_ctl = true;
            if (saw_replace) {
                std.debug.print("allinwm: --replace is not valid with ctl\n", .{});
                std.process.exit(1);
            }
            if (unknown_top_flag) |f| {
                std.debug.print("allinwm: unknown option before ctl: {s}\n", .{f});
                std.process.exit(1);
            }
            buf[n] = s;
            n += 1;
            continue;
        } else if (!end_of_options and cmd == null and std.mem.eql(u8, s, "shell")) {
            cmd = "shell";
            saw_shell = true;
            if (saw_replace) {
                std.debug.print("allinwm: --replace is not valid with shell\n", .{});
                std.process.exit(1);
            }
            if (unknown_top_flag) |f| {
                std.debug.print("allinwm: unknown option before shell: {s}\n", .{f});
                std.process.exit(1);
            }
            buf[n] = s;
            n += 1;
            continue;
        }

        if (saw_ctl) {
            if (ctl_n >= ctl_args.len) {
                std.debug.print("allinwm: too many ctl arguments\n", .{});
                std.process.exit(1);
            }
            ctl_args[ctl_n] = s;
            ctl_n += 1;
        } else if (saw_shell) {
            const is_shell_mode = std.mem.eql(u8, s, "--actions") or std.mem.eql(u8, s, "actions") or
                std.mem.eql(u8, s, "--help-overlay") or std.mem.eql(u8, s, "help") or
                std.mem.eql(u8, s, "--switcher") or std.mem.eql(u8, s, "switcher") or
                std.mem.eql(u8, s, "--overview") or std.mem.eql(u8, s, "overview");
            if (!is_shell_mode) {
                std.debug.print("allinwm: unknown shell argument: {s}\n", .{s});
                std.process.exit(1);
            }
            if (shell_mode != null) {
                std.debug.print("allinwm: multiple shell modes specified\n", .{});
                std.process.exit(1);
            }
            shell_mode = s;
        }
        buf[n] = s;
        n += 1;
    }
    if (help or (cmd != null and std.mem.eql(u8, cmd.?, "help"))) {
        var topic: ?[]const u8 = null;
        if (saw_ctl) {
            topic = "ctl";
        } else if (saw_shell) {
            topic = "shell";
        } else if (cmd) |cname| {
            if (std.mem.eql(u8, cname, "comp")) {
                topic = "comp";
            } else if (std.mem.eql(u8, cname, "help")) {
                for (buf[0..n]) |x| {
                    if (std.mem.eql(u8, x, "ctl") or std.mem.eql(u8, x, "shell") or std.mem.eql(u8, x, "comp")) {
                        topic = x;
                        break;
                    }
                }
                if (topic == null) {
                    for (buf[0..n]) |x| {
                        if (std.mem.eql(u8, x, "help") or std.mem.eql(u8, x, "--help") or std.mem.eql(u8, x, "-h") or std.mem.eql(u8, x, "--")) continue;
                        std.debug.print("allinwm: unknown help topic: {s}\n", .{x});
                        std.process.exit(1);
                    }
                }
            }
        }
        // debug
        // std.debug.print("DBG topic={any} cmd={any} n={d}\n", .{topic, cmd, n});

        if (topic) |t| {
            if (std.mem.eql(u8, t, "ctl")) {
                std.debug.print(
                    \\{s} ctl - control/query a running allinwm instance
                    \\
                    \\Usage:
                    \\  allinwm ctl status
                    \\  allinwm ctl reload
                    \\  allinwm ctl restart
                    \\  allinwm ctl close
                    \\  allinwm ctl switch-desktop <n>
                    \\  allinwm ctl ws-next
                    \\  allinwm ctl ws-prev
                    \\  allinwm ctl toggle-fullscreen
                    \\  allinwm ctl focus <window-id>
                    \\  allinwm ctl layout <dwindle|monocle|floating|next>
                    \\  allinwm ctl toggle-floating
                    \\  allinwm ctl toggle-split
                    \\  allinwm ctl swap <left|right|up|down>
                    \\  allinwm ctl resize-split <left|right|up|down>
                    \\
                , .{shared.brand.name});
                return;
            }
            if (std.mem.eql(u8, t, "shell")) {
                std.debug.print(
                    \\{s} shell - discoverable shell overlay (independent process)
                    \\
                    \\Usage:
                    \\  allinwm shell [actions|help|switcher|overview]
                    \\
                    \\Options:
                    \\  --actions, actions        Show common actions overlay
                    \\  --help-overlay, help      Show shortcuts/help overlay
                    \\  --switcher, switcher      Show window switcher
                    \\  --overview, overview      Alias for switcher
                    \\  --help, -h                Show this CLI help
                    \\
                , .{shared.brand.name});
                return;
            }
            if (std.mem.eql(u8, t, "comp")) {
                const h = [_][]const u8{ "help", "comp" };
                _ = root.execute(init.arena.allocator(), &h) catch |err| {
                    std.log.err("{s}", .{@errorName(err)});
                    std.process.exit(1);
                };
                return;
            }
        }
        const h = [_][]const u8{"help"};
        _ = root.execute(init.arena.allocator(), &h) catch |err| {
            std.log.err("{s}", .{@errorName(err)});
            std.process.exit(1);
        };
        return;
    }
    if (saw_ctl) {
        const code = try runCtl(ctl_args[0..ctl_n]);
        if (code != 0) std.process.exit(code);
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
