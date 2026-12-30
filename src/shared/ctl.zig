const std = @import("std");

pub const Cmd = enum(u32) {
    reload = 1,
    close_active = 2,
    switch_desktop = 3,
    toggle_fullscreen = 4,
    focus_window = 5,
    ws_next = 6,
    ws_prev = 7,
    _,
};

pub const ParseError = error{
    UnknownCommand,
    MissingArg,
    InvalidArg,
};

pub const Action = union(enum) {
    status,
    reload,
    close_active,
    switch_desktop: u32,
    toggle_fullscreen,
    focus_window: u32,
    ws_next,
    ws_prev,
};

pub fn parse(args: []const []const u8) ParseError!Action {
    if (args.len == 0) return error.UnknownCommand;
    const cmd = args[0];
    if (std.mem.eql(u8, cmd, "status")) return .status;
    if (std.mem.eql(u8, cmd, "reload")) return .reload;
    if (std.mem.eql(u8, cmd, "close")) return .close_active;
    if (std.mem.eql(u8, cmd, "toggle-fullscreen")) return .toggle_fullscreen;
    if (std.mem.eql(u8, cmd, "ws-next")) return .ws_next;
    if (std.mem.eql(u8, cmd, "ws-prev")) return .ws_prev;
    if (std.mem.eql(u8, cmd, "switch-desktop")) {
        if (args.len < 2) return error.MissingArg;
        const n = std.fmt.parseInt(u32, args[1], 10) catch return error.InvalidArg;
        return .{ .switch_desktop = n };
    }
    if (std.mem.eql(u8, cmd, "focus")) {
        if (args.len < 2) return error.MissingArg;
        const n = parseWindowId(args[1]) catch return error.InvalidArg;
        return .{ .focus_window = n };
    }
    return error.UnknownCommand;
}

pub fn parseWindowId(s: []const u8) !u32 {
    if (s.len > 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'X')) {
        return std.fmt.parseInt(u32, s[2..], 16);
    }
    return std.fmt.parseInt(u32, s, 10);
}

pub fn toWire(action: Action) ?struct { cmd: Cmd, arg: u32 } {
    return switch (action) {
        .status => null,
        .reload => .{ .cmd = .reload, .arg = 0 },
        .close_active => .{ .cmd = .close_active, .arg = 0 },
        .switch_desktop => |n| .{ .cmd = .switch_desktop, .arg = n },
        .toggle_fullscreen => .{ .cmd = .toggle_fullscreen, .arg = 0 },
        .focus_window => |w| .{ .cmd = .focus_window, .arg = w },
        .ws_next => .{ .cmd = .ws_next, .arg = 0 },
        .ws_prev => .{ .cmd = .ws_prev, .arg = 0 },
    };
}

test "parse status and actions" {
    try std.testing.expectEqual(Action.status, try parse(&.{"status"}));
    try std.testing.expectEqual(Action.reload, try parse(&.{"reload"}));
    try std.testing.expectEqual(Action.close_active, try parse(&.{"close"}));
    try std.testing.expectEqual(Action.toggle_fullscreen, try parse(&.{"toggle-fullscreen"}));
    try std.testing.expectEqual(Action.ws_next, try parse(&.{"ws-next"}));
    try std.testing.expectEqual(Action.ws_prev, try parse(&.{"ws-prev"}));
    try std.testing.expectEqual(Action{ .switch_desktop = 2 }, try parse(&.{ "switch-desktop", "2" }));
    try std.testing.expectEqual(Action{ .focus_window = 0x1234 }, try parse(&.{ "focus", "0x1234" }));
}

test "parse rejects malformed input" {
    try std.testing.expectError(error.UnknownCommand, parse(&.{}));
    try std.testing.expectError(error.UnknownCommand, parse(&.{"nope"}));
    try std.testing.expectError(error.MissingArg, parse(&.{"switch-desktop"}));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "switch-desktop", "x" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "focus", "notawin" }));
}

test "toWire maps actions" {
    try std.testing.expect(toWire(.status) == null);
    const r = toWire(.reload).?;
    try std.testing.expectEqual(Cmd.reload, r.cmd);
    const s = toWire(.{ .switch_desktop = 3 }).?;
    try std.testing.expectEqual(Cmd.switch_desktop, s.cmd);
    try std.testing.expectEqual(@as(u32, 3), s.arg);
    const n = toWire(.ws_next).?;
    try std.testing.expectEqual(Cmd.ws_next, n.cmd);
    const p = toWire(.ws_prev).?;
    try std.testing.expectEqual(Cmd.ws_prev, p.cmd);
}
