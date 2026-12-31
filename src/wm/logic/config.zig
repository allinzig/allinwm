const std = @import("std");

pub const max_cmd_len: usize = 256;
pub const min_desktops: u32 = 1;
pub const max_desktops: u32 = 9;
pub const max_border_width: u32 = 32;
pub const max_gap: u32 = 64;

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

pub fn parseGap(s: []const u8) ?u32 {
    const n = std.fmt.parseInt(u32, s, 10) catch return null;
    if (n > max_gap) return null;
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

test "parseGap validates 0-64 range" {
    try std.testing.expectEqual(@as(?u32, 0), parseGap("0"));
    try std.testing.expectEqual(@as(?u32, 8), parseGap("8"));
    try std.testing.expectEqual(@as(?u32, 64), parseGap("64"));
    try std.testing.expectEqual(@as(?u32, null), parseGap("65"));
    try std.testing.expectEqual(@as(?u32, null), parseGap("-1"));
    try std.testing.expectEqual(@as(?u32, null), parseGap("nope"));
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

pub const max_rule_match_len: usize = 64;

pub const Rule = struct {
    class: [max_rule_match_len]u8 = [_]u8{0} ** max_rule_match_len,
    class_len: usize = 0,
    instance: [max_rule_match_len]u8 = [_]u8{0} ** max_rule_match_len,
    instance_len: usize = 0,
    name: [max_rule_match_len]u8 = [_]u8{0} ** max_rule_match_len,
    name_len: usize = 0,
    window_type: [max_rule_match_len]u8 = [_]u8{0} ** max_rule_match_len,
    window_type_len: usize = 0,
    desktop: ?u32 = null,
    floating: ?bool = null,
    fullscreen: ?bool = null,
    borderless: ?bool = null,
    opacity: ?u8 = null,
    skip_focus: ?bool = null,
    sticky: ?bool = null,

    pub fn classSlice(self: *const Rule) []const u8 { return self.class[0..self.class_len]; }
    pub fn instanceSlice(self: *const Rule) []const u8 { return self.instance[0..self.instance_len]; }
    pub fn nameSlice(self: *const Rule) []const u8 { return self.name[0..self.name_len]; }
    pub fn typeSlice(self: *const Rule) []const u8 { return self.window_type[0..self.window_type_len]; }
    pub fn hasMatch(self: *const Rule) bool {
        return self.class_len > 0 or self.instance_len > 0 or self.name_len > 0 or self.window_type_len > 0;
    }
};

pub const RuleParseError = error{ MissingMatch, InvalidToken, ValueTooLong, InvalidValue };

fn copyRuleValue(dst: []u8, value: []const u8) RuleParseError!usize {
    if (value.len == 0 or value.len > dst.len) return error.ValueTooLong;
    @memcpy(dst[0..value.len], value);
    return value.len;
}

fn isValidWindowType(s: []const u8) bool {
    return std.mem.eql(u8, s, "normal") or
        std.mem.eql(u8, s, "dock") or
        std.mem.eql(u8, s, "desktop") or
        std.mem.eql(u8, s, "notification") or
        std.mem.eql(u8, s, "splash") or
        std.mem.eql(u8, s, "dialog");
}

pub fn parseRuleLine(line: []const u8) RuleParseError!Rule {
    var rule: Rule = .{};
    var i: usize = 0;
    var saw_any = false;
    while (i < line.len) {
        while (i < line.len and std.ascii.isWhitespace(line[i])) i += 1;
        if (i >= line.len) break;

        const key_start = i;
        while (i < line.len and line[i] != '=' and !std.ascii.isWhitespace(line[i])) i += 1;
        if (i >= line.len or line[i] != '=') return error.InvalidToken;
        const key = line[key_start..i];
        if (key.len == 0) return error.InvalidToken;
        i += 1; // '='

        const val: []const u8 = if (i < line.len and line[i] == '"') blk: {
            i += 1;
            const val_start = i;
            while (i < line.len and line[i] != '"') i += 1;
            if (i >= line.len) return error.InvalidValue;
            const v = line[val_start..i];
            i += 1; // closing quote
            break :blk v;
        } else blk: {
            const val_start = i;
            while (i < line.len and !std.ascii.isWhitespace(line[i])) i += 1;
            break :blk line[val_start..i];
        };
        if (val.len == 0) return error.InvalidValue;
        saw_any = true;

        if (std.mem.eql(u8, key, "class")) {
            rule.class_len = try copyRuleValue(&rule.class, val);
        } else if (std.mem.eql(u8, key, "instance")) {
            rule.instance_len = try copyRuleValue(&rule.instance, val);
        } else if (std.mem.eql(u8, key, "name")) {
            rule.name_len = try copyRuleValue(&rule.name, val);
        } else if (std.mem.eql(u8, key, "type")) {
            if (!isValidWindowType(val)) return error.InvalidValue;
            rule.window_type_len = try copyRuleValue(&rule.window_type, val);
        } else if (std.mem.eql(u8, key, "desktop")) {
            const n = std.fmt.parseInt(u32, val, 10) catch return error.InvalidValue;
            if (n < min_desktops or n > max_desktops) return error.InvalidValue;
            rule.desktop = n;
        } else if (std.mem.eql(u8, key, "floating")) {
            rule.floating = parseBoolStrict(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "fullscreen")) {
            rule.fullscreen = parseBoolStrict(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "borderless")) {
            rule.borderless = parseBoolStrict(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "skip_focus")) {
            rule.skip_focus = parseBoolStrict(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "sticky")) {
            rule.sticky = parseBoolStrict(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "opacity")) {
            const n = std.fmt.parseInt(u8, val, 10) catch return error.InvalidValue;
            if (n > 100) return error.InvalidValue;
            rule.opacity = n;
        } else {
            return error.InvalidToken;
        }
    }
    if (!saw_any or !rule.hasMatch()) return error.MissingMatch;
    return rule;
}

pub fn ruleMatches(rule: *const Rule, class: []const u8, instance: []const u8, name: []const u8, window_type: []const u8) bool {
    if (!rule.hasMatch()) return false;
    if (rule.class_len > 0 and !std.mem.eql(u8, rule.classSlice(), class)) return false;
    if (rule.instance_len > 0 and !std.mem.eql(u8, rule.instanceSlice(), instance)) return false;
    if (rule.name_len > 0 and !std.mem.eql(u8, rule.nameSlice(), name)) return false;
    if (rule.window_type_len > 0 and !std.mem.eql(u8, rule.typeSlice(), window_type)) return false;
    return true;
}

test "parseRuleLine parses match and actions" {
    const r = try parseRuleLine("class=Firefox desktop=2 floating=1 skip_focus=0 sticky=1");
    try std.testing.expectEqualStrings("Firefox", r.classSlice());
    try std.testing.expectEqual(@as(?u32, 2), r.desktop);
    try std.testing.expectEqual(@as(?bool, true), r.floating);
    try std.testing.expectEqual(@as(?bool, false), r.skip_focus);
    try std.testing.expectEqual(@as(?bool, true), r.sticky);
}

test "parseRuleLine rejects missing match or bad values" {
    try std.testing.expectError(error.MissingMatch, parseRuleLine("desktop=2"));
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=X desktop=99"));
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=X opacity=101"));
    try std.testing.expectError(error.InvalidToken, parseRuleLine("class=X nope=1"));
}

test "parseRuleLine accepts opacity 0-100" {
    const r = try parseRuleLine("class=Firefox opacity=100");
    try std.testing.expectEqual(@as(?u8, 100), r.opacity);
    const z = try parseRuleLine("class=Firefox opacity=0");
    try std.testing.expectEqual(@as(?u8, 0), z.opacity);
}

test "ruleMatches requires all specified fields" {
    const r = try parseRuleLine("class=Firefox type=dialog desktop=3");
    try std.testing.expect(ruleMatches(&r, "Firefox", "Navigator", "", "dialog"));
    try std.testing.expect(!ruleMatches(&r, "Firefox", "Navigator", "", "normal"));
    try std.testing.expect(!ruleMatches(&r, "Chromium", "Navigator", "", "dialog"));
}

test "parseRuleLine accepts quoted values with spaces and tab separators" {
    const r = try parseRuleLine("class=\"Firefox Browser\"\tname=\"My Window\" desktop=2");
    try std.testing.expectEqualStrings("Firefox Browser", r.classSlice());
    try std.testing.expectEqualStrings("My Window", r.nameSlice());
    try std.testing.expectEqual(@as(?u32, 2), r.desktop);
}

test "parseRuleLine rejects unknown window type" {
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=X type=bogus"));
    try std.testing.expectError(error.InvalidValue, parseRuleLine("type=tooltip"));
}
