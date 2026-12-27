const std = @import("std");
const shared = @import("shared");
const args = @import("args");
const wm_x11 = @import("wm_x11");
const comp_x11 = @import("comp_x11");

fn runWm(ctx: *args.Context) !u8 {
    const replace = ctx.flagBool("replace");
    std.log.info("{s} wm {s} - {s}", .{ shared.brand.name, shared.brand.version, shared.brand.tagline });
    wm_x11.run(replace) catch |err| {
        std.log.err("wm exiting: {s}", .{@errorName(err)});
        return 1;
    };
    return 0;
}

fn runComp(ctx: *args.Context) !u8 {
    const replace = ctx.flagBool("replace");
    std.log.info("{s} comp {s} - {s}", .{ shared.brand.name, shared.brand.version, shared.brand.tagline });
    comp_x11.run(replace) catch |err| {
        std.log.err("comp exiting: {s}", .{@errorName(err)});
        return 1;
    };
    return 0;
}

const wm_cmd = args.Command{
    .name = "wm",
    .about = "Run the X11 window manager",
    .flags = &.{
        .{ .name = "replace", .kind = .bool, .about = "Replace existing WM on WM_S0" },
    },
    .run = runWm,
};

const comp_cmd = args.Command{
    .name = "comp",
    .about = "Run the X11 compositor",
    .flags = &.{
        .{ .name = "replace", .kind = .bool, .about = "Replace existing compositor on _NET_WM_CM_S0" },
    },
    .run = runComp,
};

const root = args.Command{
    .name = "allinwm",
    .about = "AllinWM - X11 window manager & compositor",
    .commands = &.{ &wm_cmd, &comp_cmd },
};

pub fn main(init: std.process.Init) !void {
    const argv = init.minimal.args.toSlice(init.arena.allocator()) catch &.{};
    const raw = if (argv.len > 0) argv[1..] else &.{};
    // workaround: climux/args treats -h/--help as bool flag but doesn't trigger help for commands with run().
    var buf: [16][]const u8 = undefined;
    var n: usize = 0;
    var help = false;
    var cmd: ?[]const u8 = null;
    for (raw) |a| {
        const s: []const u8 = a;
        if (std.mem.eql(u8, s, "--help") or std.mem.eql(u8, s, "-h")) {
            help = true;
            continue;
        }
        if (cmd == null and (std.mem.eql(u8, s, "wm") or std.mem.eql(u8, s, "comp"))) cmd = s;
        if (n < buf.len) {
            buf[n] = s;
            n += 1;
        }
    }
    if (help) {
        if (cmd) |c| {
            const h = [_][]const u8{ "help", c };
            _ = root.execute(init.arena.allocator(), &h) catch {};
        } else {
            const h = [_][]const u8{"help"};
            _ = root.execute(init.arena.allocator(), &h) catch {};
        }
        return;
    }

    const code = root.execute(init.arena.allocator(), buf[0..n]) catch |err| {
        std.log.err("{s}", .{@errorName(err)});
        std.process.exit(1);
    };
    if (code != 0) std.process.exit(code);
}
