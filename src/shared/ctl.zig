const std = @import("std");

pub const Cmd = enum(u32) {
    reload = 1,
    close_active = 2,
    switch_desktop = 3,
    toggle_fullscreen = 4,
    focus_window = 5,
    ws_next = 6,
    ws_prev = 7,
    restart = 8,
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
    restart,
    close_active,
    switch_desktop: u32,
    toggle_fullscreen,
    focus_window: u32,
    ws_next,
    ws_prev,
};

fn allAsciiDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| {
        if (ch < '0' or ch > '9') return false;
    }
    return true;
}

fn allHexDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| {
        if (!((ch >= '0' and ch <= '9') or (ch >= 'a' and ch <= 'f') or (ch >= 'A' and ch <= 'F'))) return false;
    }
    return true;
}

pub fn parse(args: []const []const u8) ParseError!Action {
    if (args.len == 0) return error.UnknownCommand;
    const cmd = args[0];
    if (std.mem.eql(u8, cmd, "status")) {
        if (args.len != 1) return error.InvalidArg;
        return .status;
    }
    if (std.mem.eql(u8, cmd, "reload")) {
        if (args.len != 1) return error.InvalidArg;
        return .reload;
    }
    if (std.mem.eql(u8, cmd, "restart")) {
        if (args.len != 1) return error.InvalidArg;
        return .restart;
    }
    if (std.mem.eql(u8, cmd, "close")) {
        if (args.len != 1) return error.InvalidArg;
        return .close_active;
    }
    if (std.mem.eql(u8, cmd, "toggle-fullscreen")) {
        if (args.len != 1) return error.InvalidArg;
        return .toggle_fullscreen;
    }
    if (std.mem.eql(u8, cmd, "ws-next")) {
        if (args.len != 1) return error.InvalidArg;
        return .ws_next;
    }
    if (std.mem.eql(u8, cmd, "ws-prev")) {
        if (args.len != 1) return error.InvalidArg;
        return .ws_prev;
    }
    if (std.mem.eql(u8, cmd, "switch-desktop")) {
        if (args.len < 2) return error.MissingArg;
        if (args.len != 2 or !allAsciiDigits(args[1])) return error.InvalidArg;
        const n = std.fmt.parseInt(u32, args[1], 10) catch return error.InvalidArg;
        if (n == 0 or n > 9) return error.InvalidArg;
        return .{ .switch_desktop = n };
    }
    if (std.mem.eql(u8, cmd, "focus")) {
        if (args.len < 2) return error.MissingArg;
        if (args.len != 2) return error.InvalidArg;
        const n = parseWindowId(args[1]) catch return error.InvalidArg;
        return .{ .focus_window = n };
    }
    return error.UnknownCommand;
}

pub fn parseWindowId(s: []const u8) !u32 {
    var n: u32 = undefined;
    if (s.len > 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'X')) {
        if (!allHexDigits(s[2..])) return error.InvalidCharacter;
        n = std.fmt.parseInt(u32, s[2..], 16) catch return error.Overflow;
    } else {
        if (!allAsciiDigits(s)) return error.InvalidCharacter;
        n = std.fmt.parseInt(u32, s, 10) catch return error.Overflow;
    }
    if (n == 0) return error.InvalidCharacter;
    return n;
}

pub fn toWire(action: Action) ?struct { cmd: Cmd, arg: u32 } {
    return switch (action) {
        .status => null,
        .reload => .{ .cmd = .reload, .arg = 0 },
        .restart => .{ .cmd = .restart, .arg = 0 },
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
    try std.testing.expectEqual(Action.restart, try parse(&.{"restart"}));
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
    try std.testing.expectError(error.InvalidArg, parse(&.{ "status", "extra" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "reload", "extra" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "restart", "extra" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "ws-next", "extra" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "switch-desktop", "2", "extra" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "focus", "0x1234", "extra" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "switch-desktop", "0" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "switch-desktop", "10" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "switch-desktop", "+2" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "switch-desktop", "2_0" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "focus", "0" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "focus", "0x0" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "focus", "+0x1" }));
    try std.testing.expectError(error.InvalidArg, parse(&.{ "focus", "0x" }));
}

test "toWire maps actions" {
    try std.testing.expect(toWire(.status) == null);
    const r = toWire(.reload).?;
    try std.testing.expectEqual(Cmd.reload, r.cmd);
    const rs = toWire(.restart).?;
    try std.testing.expectEqual(Cmd.restart, rs.cmd);
    const s = toWire(.{ .switch_desktop = 3 }).?;
    try std.testing.expectEqual(Cmd.switch_desktop, s.cmd);
    try std.testing.expectEqual(@as(u32, 3), s.arg);
    const n = toWire(.ws_next).?;
    try std.testing.expectEqual(Cmd.ws_next, n.cmd);
    const p = toWire(.ws_prev).?;
    try std.testing.expectEqual(Cmd.ws_prev, p.cmd);
}
