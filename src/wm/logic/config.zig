const std = @import("std");

pub const max_cmd_len: usize = 256;
pub const min_desktops: u32 = 1;
pub const max_desktops: u32 = 9;
pub const max_border_width: u32 = 32;

pub fn parseHexColor(s: []const u8) ?u32 {
    var v = s;
    if (v.len > 0 and v[0] == '#') v = v[1..];
    if (v.len > 2 and v[0] == '0' and (v[1] == 'x' or v[1] == 'X')) v = v[2..];
    if (v.len != 6) return null;
    return std.fmt.parseInt(u32, v, 16) catch null;
}

/// Strict bool parser matching WM config behavior (case-sensitive).
pub fn parseBoolStrict(s: []const u8) ?bool {
    if (std.mem.eql(u8, s, "1") or std.mem.eql(u8, s, "true") or std.mem.eql(u8, s, "yes")) return true;
    if (std.mem.eql(u8, s, "0") or std.mem.eql(u8, s, "false") or std.mem.eql(u8, s, "no")) return false;
    return null;
}

pub fn parseDesktops(s: []const u8) ?u32 {
    const n = std.fmt.parseInt(u32, s, 10) catch return null;
    if (n < min_desktops or n > max_desktops) return null;
    return n;
}

pub fn parseBorderWidth(s: []const u8) ?u32 {
    const n = std.fmt.parseInt(u32, s, 10) catch return null;
    if (n > max_border_width) return null;
    return n;
}

pub const TerminalCommandLenDecision = enum {
    /// Empty value: keep/reset to default terminal command.
    use_default,
    /// Non-empty value fits.
    use_value,
    /// Non-empty value exceeds max and must be truncated.
    truncate,
};

pub fn terminalCommandLenDecision(value_len: usize, max_len: usize) TerminalCommandLenDecision {
    if (value_len == 0) return .use_default;
    if (value_len > max_len) return .truncate;
    return .use_value;
}

pub const ManagedCommandLenDecision = enum {
    ok,
    too_long,
};

pub fn managedCommandLenDecision(value_len: usize, max_len: usize) ManagedCommandLenDecision {
    if (value_len > max_len) return .too_long;
    return .ok;
}

/// Binding-key conflict check (same decision as WM bind_ parsing): same
/// relevant-mod mask and same key name (case-insensitive).
pub fn bindingConflicts(
    mods_a: u16,
    key_a: []const u8,
    mods_b: u16,
    key_b: []const u8,
    mod_mask: u16,
) bool {
    return (mods_a & mod_mask) == (mods_b & mod_mask) and std.ascii.eqlIgnoreCase(key_a, key_b);
}

test "parseHexColor accepts supported forms" {
    try std.testing.expectEqual(@as(?u32, 0x4a90d9), parseHexColor("4a90d9"));
    try std.testing.expectEqual(@as(?u32, 0x4a90d9), parseHexColor("#4a90d9"));
    try std.testing.expectEqual(@as(?u32, 0x2d2d2d), parseHexColor("0x2d2d2d"));
    try std.testing.expectEqual(@as(?u32, 0x2d2d2d), parseHexColor("0X2D2D2D"));
}

test "parseHexColor rejects invalid values" {
    try std.testing.expectEqual(@as(?u32, null), parseHexColor(""));
    try std.testing.expectEqual(@as(?u32, null), parseHexColor("#fff"));
    try std.testing.expectEqual(@as(?u32, null), parseHexColor("4a90d9ff"));
    try std.testing.expectEqual(@as(?u32, null), parseHexColor("zzzzzz"));
    try std.testing.expectEqual(@as(?u32, null), parseHexColor("0x"));
}

test "parseBoolStrict matches WM config accepted values" {
    try std.testing.expectEqual(@as(?bool, true), parseBoolStrict("1"));
    try std.testing.expectEqual(@as(?bool, true), parseBoolStrict("true"));
    try std.testing.expectEqual(@as(?bool, true), parseBoolStrict("yes"));
    try std.testing.expectEqual(@as(?bool, false), parseBoolStrict("0"));
    try std.testing.expectEqual(@as(?bool, false), parseBoolStrict("false"));
    try std.testing.expectEqual(@as(?bool, false), parseBoolStrict("no"));
}

test "parseBoolStrict rejects non-contract forms" {
    try std.testing.expectEqual(@as(?bool, null), parseBoolStrict(""));
    try std.testing.expectEqual(@as(?bool, null), parseBoolStrict("TRUE"));
    try std.testing.expectEqual(@as(?bool, null), parseBoolStrict("False"));
    try std.testing.expectEqual(@as(?bool, null), parseBoolStrict("on"));
    try std.testing.expectEqual(@as(?bool, null), parseBoolStrict("off"));
    try std.testing.expectEqual(@as(?bool, null), parseBoolStrict("2"));
}

test "parseDesktops validates 1-9 range" {
    try std.testing.expectEqual(@as(?u32, 1), parseDesktops("1"));
    try std.testing.expectEqual(@as(?u32, 4), parseDesktops("4"));
    try std.testing.expectEqual(@as(?u32, 9), parseDesktops("9"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("0"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("10"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("-1"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("abc"));
}

test "parseBorderWidth validates 0-32 range" {
    try std.testing.expectEqual(@as(?u32, 0), parseBorderWidth("0"));
    try std.testing.expectEqual(@as(?u32, 1), parseBorderWidth("1"));
    try std.testing.expectEqual(@as(?u32, 32), parseBorderWidth("32"));
    try std.testing.expectEqual(@as(?u32, null), parseBorderWidth("33"));
    try std.testing.expectEqual(@as(?u32, null), parseBorderWidth("-1"));
    try std.testing.expectEqual(@as(?u32, null), parseBorderWidth("nope"));
}

test "terminalCommandLenDecision matches terminal semantics" {
    try std.testing.expectEqual(TerminalCommandLenDecision.use_default, terminalCommandLenDecision(0, 8));
    try std.testing.expectEqual(TerminalCommandLenDecision.use_value, terminalCommandLenDecision(1, 8));
    try std.testing.expectEqual(TerminalCommandLenDecision.use_value, terminalCommandLenDecision(8, 8));
    try std.testing.expectEqual(TerminalCommandLenDecision.truncate, terminalCommandLenDecision(9, 8));
}

test "managedCommandLenDecision rejects oversized values" {
    try std.testing.expectEqual(ManagedCommandLenDecision.ok, managedCommandLenDecision(0, 8));
    try std.testing.expectEqual(ManagedCommandLenDecision.ok, managedCommandLenDecision(8, 8));
    try std.testing.expectEqual(ManagedCommandLenDecision.too_long, managedCommandLenDecision(9, 8));
}

test "bindingConflicts compares relevant mods and key case-insensitively" {
    const mod_mod4: u16 = 1 << 6;
    const mod_shift: u16 = 1 << 0;
    const mod_lock: u16 = 1 << 1;
    const mask: u16 = mod_shift | (1 << 2) | (1 << 3) | mod_mod4 | (1 << 7);

    try std.testing.expect(bindingConflicts(mod_mod4, "Return", mod_mod4 | mod_lock, "return", mask));
    try std.testing.expect(!bindingConflicts(mod_mod4, "Return", mod_mod4 | mod_shift, "Return", mask));
    try std.testing.expect(!bindingConflicts(mod_mod4, "Return", mod_mod4, "t", mask));
}
