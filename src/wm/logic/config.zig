const std = @import("std");
const toml = @import("toml.zig");
const shared = @import("shared");

pub const max_cmd_len: usize = 256;
pub const min_desktops: u32 = 1;
pub const max_desktops: u32 = 9;
pub const max_border_width: u32 = 32;
pub const max_gap: u32 = 64;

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

pub fn parseHexColor(s: []const u8) ?u32 {
    var v = s;
    if (v.len > 0 and v[0] == '#') v = v[1..];
    if (v.len > 2 and v[0] == '0' and (v[1] == 'x' or v[1] == 'X')) v = v[2..];
    if (v.len != 6 or !allHexDigits(v)) return null;
    return std.fmt.parseInt(u32, v, 16) catch null;
}

/// Case-insensitive bool parser shared across WM/compositor config.
pub fn parseBool(s: []const u8) ?bool {
    return shared.config.parseBool(s);
}

pub fn parseDesktops(s: []const u8) ?u32 {
    if (!allAsciiDigits(s)) return null;
    const n = std.fmt.parseInt(u32, s, 10) catch return null;
    if (n < min_desktops or n > max_desktops) return null;
    return n;
}

pub fn parseBorderWidth(s: []const u8) ?u32 {
    if (!allAsciiDigits(s)) return null;
    const n = std.fmt.parseInt(u32, s, 10) catch return null;
    if (n > max_border_width) return null;
    return n;
}

pub fn parseGap(s: []const u8) ?u32 {
    if (!allAsciiDigits(s)) return null;
    const n = std.fmt.parseInt(u32, s, 10) catch return null;
    if (n > max_gap) return null;
    return n;
}

pub const min_dwindle_ratio: f32 = 0.15;
pub const max_dwindle_ratio: f32 = 0.85;
pub const default_dwindle_ratio: f32 = 0.5;

pub fn parseDwindleRatio(s: []const u8) ?f32 {
    if (s.len == 0) return null;
    if (s[0] == '+' or s[0] == '-') return null;
    for (s) |ch| {
        if (ch == '_') return null;
        if (!((ch >= '0' and ch <= '9') or ch == '.')) return null;
    }
    // reject multiple dots
    var dots: usize = 0;
    for (s) |ch| if (ch == '.') { dots += 1; };
    if (dots > 1) return null;
    const v = std.fmt.parseFloat(f32, s) catch return null;
    if (!std.math.isFinite(v)) return null;
    if (v < min_dwindle_ratio or v > max_dwindle_ratio) return null;
    return v;
}

pub fn parseLayoutModeName(s: []const u8) ?@import("layout.zig").LayoutMode {
    return @import("layout.zig").LayoutMode.fromName(s);
}


pub const TerminalCommandLenDecision = enum {
    /// Empty value: keep/reset to default terminal command.
    use_default,
    /// Non-empty value fits.
    use_value,
    /// Non-empty value exceeds max and must be rejected.
    too_long,
};

pub fn terminalCommandLenDecision(value_len: usize, max_len: usize) TerminalCommandLenDecision {
    if (value_len == 0) return .use_default;
    if (value_len > max_len) return .too_long;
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

pub fn keysymFromName(name: []const u8) ?u32 {
    if (name.len == 1) {
        const ch = name[0];
        if (ch >= 'a' and ch <= 'z') return @as(u32, ch);
        if (ch >= 'A' and ch <= 'Z') return @as(u32, ch - 'A' + 'a');
        if (ch >= '0' and ch <= '9') return @as(u32, ch);
        return switch (ch) {
            '-' => @as(u32, 0x002d),
            '=' => @as(u32, 0x003d),
            ',' => @as(u32, 0x002c),
            '.' => @as(u32, 0x002e),
            '/' => @as(u32, 0x002f),
            ';' => @as(u32, 0x003b),
            '\'' => @as(u32, 0x0027),
            '[' => @as(u32, 0x005b),
            ']' => @as(u32, 0x005d),
            '\\' => @as(u32, 0x005c),
            '`' => @as(u32, 0x0060),
            else => null,
        };
    }
    if (std.ascii.eqlIgnoreCase(name, "Return") or std.ascii.eqlIgnoreCase(name, "Enter")) return 0xff0d;
    if (std.ascii.eqlIgnoreCase(name, "Tab")) return 0xff09;
    if (std.ascii.eqlIgnoreCase(name, "Escape") or std.ascii.eqlIgnoreCase(name, "Esc")) return 0xff1b;
    if (std.ascii.eqlIgnoreCase(name, "Space")) return 0x0020;
    if (std.ascii.eqlIgnoreCase(name, "BackSpace")) return 0xff08;
    if (std.ascii.eqlIgnoreCase(name, "Delete")) return 0xffff;
    if (std.ascii.eqlIgnoreCase(name, "Left")) return 0xff51;
    if (std.ascii.eqlIgnoreCase(name, "Up")) return 0xff52;
    if (std.ascii.eqlIgnoreCase(name, "Right")) return 0xff53;
    if (std.ascii.eqlIgnoreCase(name, "Down")) return 0xff54;
    if (std.ascii.eqlIgnoreCase(name, "Home")) return 0xff50;
    if (std.ascii.eqlIgnoreCase(name, "End")) return 0xff57;
    if (std.ascii.eqlIgnoreCase(name, "Page_Up") or std.ascii.eqlIgnoreCase(name, "Prior")) return 0xff55;
    if (std.ascii.eqlIgnoreCase(name, "Page_Down") or std.ascii.eqlIgnoreCase(name, "Next")) return 0xff56;
    if (name.len >= 2 and (name[0] == 'F' or name[0] == 'f')) {
        const n = std.fmt.parseInt(u8, name[1..], 10) catch return null;
        if (n >= 1 and n <= 35) return 0xffbe + @as(u32, n - 1);
    }
    return null;
}

/// Binding-key conflict check (same decision as WM bind_ parsing): same
/// relevant-mod mask and same normalized keysym.
pub fn bindingConflicts(
    mods_a: u16,
    key_a: []const u8,
    mods_b: u16,
    key_b: []const u8,
    mod_mask: u16,
) bool {
    if ((mods_a & mod_mask) != (mods_b & mod_mask)) return false;
    const ka = keysymFromName(key_a);
    const kb = keysymFromName(key_b);
    if (ka != null and kb != null) return ka.? == kb.?;
    return std.ascii.eqlIgnoreCase(key_a, key_b);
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
    try std.testing.expectEqual(@as(?u32, null), parseHexColor("+4a90d9"));
    try std.testing.expectEqual(@as(?u32, null), parseHexColor("4a9_0d9"));
}

test "parseBool matches accepted values case-insensitively" {
    try std.testing.expectEqual(@as(?bool, true), parseBool("1"));
    try std.testing.expectEqual(@as(?bool, true), parseBool("true"));
    try std.testing.expectEqual(@as(?bool, true), parseBool("TRUE"));
    try std.testing.expectEqual(@as(?bool, true), parseBool("yes"));
    try std.testing.expectEqual(@as(?bool, true), parseBool("on"));
    try std.testing.expectEqual(@as(?bool, false), parseBool("0"));
    try std.testing.expectEqual(@as(?bool, false), parseBool("false"));
    try std.testing.expectEqual(@as(?bool, false), parseBool("FALSE"));
    try std.testing.expectEqual(@as(?bool, false), parseBool("no"));
    try std.testing.expectEqual(@as(?bool, false), parseBool("off"));
}

test "parseBool rejects invalid values" {
    try std.testing.expectEqual(@as(?bool, null), parseBool(""));
    try std.testing.expectEqual(@as(?bool, null), parseBool("2"));
    try std.testing.expectEqual(@as(?bool, null), parseBool("maybe"));
}

test "parseDesktops validates 1-9 range" {
    try std.testing.expectEqual(@as(?u32, 1), parseDesktops("1"));
    try std.testing.expectEqual(@as(?u32, 4), parseDesktops("4"));
    try std.testing.expectEqual(@as(?u32, 9), parseDesktops("9"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("0"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("10"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("-1"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("abc"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("+2"));
    try std.testing.expectEqual(@as(?u32, null), parseDesktops("1_0"));
}

test "parseBorderWidth validates 0-32 range" {
    try std.testing.expectEqual(@as(?u32, 0), parseBorderWidth("0"));
    try std.testing.expectEqual(@as(?u32, 1), parseBorderWidth("1"));
    try std.testing.expectEqual(@as(?u32, 32), parseBorderWidth("32"));
    try std.testing.expectEqual(@as(?u32, null), parseBorderWidth("33"));
    try std.testing.expectEqual(@as(?u32, null), parseBorderWidth("-1"));
    try std.testing.expectEqual(@as(?u32, null), parseBorderWidth("nope"));
    try std.testing.expectEqual(@as(?u32, null), parseBorderWidth("+2"));
    try std.testing.expectEqual(@as(?u32, null), parseBorderWidth("1_0"));
}

test "parseGap validates 0-64 range" {
    try std.testing.expectEqual(@as(?u32, 0), parseGap("0"));
    try std.testing.expectEqual(@as(?u32, 8), parseGap("8"));
    try std.testing.expectEqual(@as(?u32, 64), parseGap("64"));
    try std.testing.expectEqual(@as(?u32, null), parseGap("65"));
    try std.testing.expectEqual(@as(?u32, null), parseGap("-1"));
    try std.testing.expectEqual(@as(?u32, null), parseGap("nope"));
    try std.testing.expectEqual(@as(?u32, null), parseGap("+2"));
    try std.testing.expectEqual(@as(?u32, null), parseGap("1_0"));
}

test "terminalCommandLenDecision matches terminal semantics" {
    try std.testing.expectEqual(TerminalCommandLenDecision.use_default, terminalCommandLenDecision(0, 8));
    try std.testing.expectEqual(TerminalCommandLenDecision.use_value, terminalCommandLenDecision(1, 8));
    try std.testing.expectEqual(TerminalCommandLenDecision.use_value, terminalCommandLenDecision(8, 8));
    try std.testing.expectEqual(TerminalCommandLenDecision.too_long, terminalCommandLenDecision(9, 8));
}

test "managedCommandLenDecision rejects oversized values" {
    try std.testing.expectEqual(ManagedCommandLenDecision.ok, managedCommandLenDecision(0, 8));
    try std.testing.expectEqual(ManagedCommandLenDecision.ok, managedCommandLenDecision(8, 8));
    try std.testing.expectEqual(ManagedCommandLenDecision.too_long, managedCommandLenDecision(9, 8));
}

test "bindingConflicts compares relevant mods and key case-insensitively" {
    const lock: u16 = mod_lock;
    const mask: u16 = mod_relevant;

    try std.testing.expect(bindingConflicts(mod_mod4, "Return", mod_mod4 | lock, "return", mask));
    try std.testing.expect(!bindingConflicts(mod_mod4, "Return", mod_mod4 | mod_shift, "Return", mask));
    try std.testing.expect(!bindingConflicts(mod_mod4, "Return", mod_mod4, "t", mask));
    try std.testing.expect(bindingConflicts(mod_mod4, "Enter", mod_mod4, "return", mask));
    try std.testing.expect(bindingConflicts(mod_mod4, "Escape", mod_mod4, "Esc", mask));
    try std.testing.expect(bindingConflicts(mod_mod4, "A", mod_mod4, "a", mask));
    try std.testing.expect(!bindingConflicts(mod_mod4, "F1", mod_mod4, "F2", mask));
}

pub const max_rule_match_len: usize = 256;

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
        std.mem.eql(u8, s, "dialog") or
        std.mem.eql(u8, s, "toolbar") or
        std.mem.eql(u8, s, "menu") or
        std.mem.eql(u8, s, "utility") or
        std.mem.eql(u8, s, "dropdown_menu") or
        std.mem.eql(u8, s, "popup_menu") or
        std.mem.eql(u8, s, "tooltip");
}

pub fn parseRuleLine(line: []const u8) RuleParseError!Rule {
    var rule: Rule = .{};
    var i: usize = 0;
    var saw_any = false;
    var seen_keys: u32 = 0;
    while (i < line.len) {
        while (i < line.len and std.ascii.isWhitespace(line[i])) i += 1;
        if (i >= line.len) break;

        const key_start = i;
        while (i < line.len and line[i] != '=' and !std.ascii.isWhitespace(line[i])) i += 1;
        if (i >= line.len or line[i] != '=') return error.InvalidToken;
        const key = line[key_start..i];
        if (key.len == 0) return error.InvalidToken;
        i += 1; // '='

        const key_bit: u32 = if (std.mem.eql(u8, key, "class"))
            1
        else if (std.mem.eql(u8, key, "instance"))
            2
        else if (std.mem.eql(u8, key, "name"))
            4
        else if (std.mem.eql(u8, key, "type"))
            8
        else if (std.mem.eql(u8, key, "desktop"))
            16
        else if (std.mem.eql(u8, key, "floating"))
            32
        else if (std.mem.eql(u8, key, "fullscreen"))
            64
        else if (std.mem.eql(u8, key, "borderless"))
            128
        else if (std.mem.eql(u8, key, "skip_focus"))
            256
        else if (std.mem.eql(u8, key, "sticky"))
            512
        else if (std.mem.eql(u8, key, "opacity"))
            1024
        else
            return error.InvalidToken;
        if ((seen_keys & key_bit) != 0) return error.InvalidToken;
        seen_keys |= key_bit;

        var val_buf: [max_rule_match_len]u8 = undefined;
        var val: []const u8 = undefined;
        if (i < line.len and line[i] == '"') {
            i += 1;
            var vlen: usize = 0;
            var closed = false;
            while (i < line.len) {
                const ch = line[i];
                if (ch == '"') {
                    i += 1;
                    closed = true;
                    break;
                }
                if (ch == '\\') {
                    if (i + 1 >= line.len) return error.InvalidValue;
                    const esc = line[i + 1];
                    if (esc != '"' and esc != '\\') return error.InvalidValue;
                    if (vlen >= val_buf.len) return error.ValueTooLong;
                    val_buf[vlen] = esc;
                    vlen += 1;
                    i += 2;
                    continue;
                }
                if (vlen >= val_buf.len) return error.ValueTooLong;
                val_buf[vlen] = ch;
                vlen += 1;
                i += 1;
            }
            if (!closed) return error.InvalidValue;
            if (i < line.len and !std.ascii.isWhitespace(line[i])) return error.InvalidValue;
            val = val_buf[0..vlen];
        } else {
            const val_start = i;
            while (i < line.len and !std.ascii.isWhitespace(line[i])) i += 1;
            val = line[val_start..i];
        }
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
            if (!allAsciiDigits(val)) return error.InvalidValue;
            const n = std.fmt.parseInt(u32, val, 10) catch return error.InvalidValue;
            if (n < min_desktops or n > max_desktops) return error.InvalidValue;
            rule.desktop = n;
        } else if (std.mem.eql(u8, key, "floating")) {
            rule.floating = parseBool(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "fullscreen")) {
            rule.fullscreen = parseBool(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "borderless")) {
            rule.borderless = parseBool(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "skip_focus")) {
            rule.skip_focus = parseBool(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "sticky")) {
            rule.sticky = parseBool(val) orelse return error.InvalidValue;
        } else if (std.mem.eql(u8, key, "opacity")) {
            if (!allAsciiDigits(val)) return error.InvalidValue;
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

test "parseRuleLine validates window types" {
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=X type=bogus"));
    const t = try parseRuleLine("type=tooltip");
    try std.testing.expectEqualStrings("tooltip", t.typeSlice());
    const r = try parseRuleLine("class=X type=tooltip");
    try std.testing.expectEqualStrings("tooltip", r.typeSlice());
    _ = try parseRuleLine("class=X type=toolbar");
    _ = try parseRuleLine("class=X type=menu");
    _ = try parseRuleLine("class=X type=utility");
    _ = try parseRuleLine("class=X type=dropdown_menu");
    _ = try parseRuleLine("class=X type=popup_menu");
}

test "parseRuleLine supports quoted escapes and rejects malformed quotes" {
    const r = try parseRuleLine("class=\"Foo \\\"Bar\\\" \\\\ Baz\" desktop=2");
    try std.testing.expectEqualStrings("Foo \"Bar\" \\ Baz", r.classSlice());
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=\"unterminated"));
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=\"no-separator\"desktop=2"));
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=\"bad\\escape\""));
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=\"\""));
    try std.testing.expectError(error.ValueTooLong, parseRuleLine("class=\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\""));
}

test "parseRuleLine rejects duplicate keys" {
    try std.testing.expectError(error.InvalidToken, parseRuleLine("class=A class=B"));
    try std.testing.expectError(error.InvalidToken, parseRuleLine("class=A desktop=1 desktop=2"));
}

test "parseRuleLine rejects non-digit numeric values" {
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=A desktop=+2"));
    try std.testing.expectError(error.InvalidValue, parseRuleLine("class=A opacity=1_0"));
}

test "keysymFromName maps common keys and aliases" {
    try std.testing.expectEqual(@as(?u32, 'a'), keysymFromName("A"));
    try std.testing.expectEqual(@as(?u32, 0xff0d), keysymFromName("Enter"));
    try std.testing.expectEqual(@as(?u32, 0xff0d), keysymFromName("Return"));
    try std.testing.expectEqual(@as(?u32, 0xff1b), keysymFromName("Esc"));
    try std.testing.expectEqual(@as(?u32, 0xffbe), keysymFromName("F1"));
    try std.testing.expectEqual(@as(?u32, 0xffe0), keysymFromName("F35"));
    try std.testing.expectEqual(@as(?u32, null), keysymFromName("F36"));
}

test "parseDwindleRatio validates range and format" {
    try std.testing.expect(parseDwindleRatio("0.5") != null);
    try std.testing.expect(parseDwindleRatio("0.15") != null);
    try std.testing.expect(parseDwindleRatio("0.85") != null);
    try std.testing.expect(parseDwindleRatio("+0.5") == null);
    try std.testing.expect(parseDwindleRatio("-0.5") == null);
    try std.testing.expect(parseDwindleRatio("0_5") == null);
    try std.testing.expect(parseDwindleRatio("0.14") == null);
    try std.testing.expect(parseDwindleRatio("0.86") == null);
    try std.testing.expect(parseDwindleRatio("abc") == null);
    try std.testing.expect(parseDwindleRatio("") == null);
    try std.testing.expect(parseDwindleRatio("1") == null);
}

test "parseLayoutModeName accepts known modes" {
    try std.testing.expect(parseLayoutModeName("dwindle") != null);
    try std.testing.expect(parseLayoutModeName("monocle") != null);
    try std.testing.expect(parseLayoutModeName("floating") != null);
    try std.testing.expect(parseLayoutModeName("next") == null);
    try std.testing.expect(parseLayoutModeName("Dwindle") == null);
}

pub const max_bindings: usize = 96;
pub const max_rules: usize = 64;
pub const max_modes: usize = 8;
pub const max_mode_name_len: usize = 32;
pub const max_command_len: usize = 256;
pub const max_includes: usize = 32;
pub const max_include_depth: usize = 8;

pub const Color = struct { value: u32 };

pub const Command = struct {
    buf: [max_command_len]u8 = [_]u8{0} ** max_command_len,
    len: usize = 0,

    pub fn slice(self: *const Command) []const u8 {
        return self.buf[0..self.len];
    }
    pub fn set(self: *Command, s: []const u8) !void {
        if (s.len > max_command_len) return error.TooLong;
        @memcpy(self.buf[0..s.len], s);
        self.len = s.len;
    }
};

pub const ModeName = struct {
    buf: [max_mode_name_len]u8 = [_]u8{0} ** max_mode_name_len,
    len: u8 = 0,

    pub fn slice(self: *const ModeName) []const u8 {
        return self.buf[0..self.len];
    }
    pub fn eql(self: *const ModeName, other: []const u8) bool {
        return std.mem.eql(u8, self.slice(), other);
    }
};

pub const BindDef = struct {
    action_name: [48]u8 = [_]u8{0} ** 48,
    action_len: u8 = 0,
    spec: [64]u8 = [_]u8{0} ** 64,
    spec_len: u8 = 0,
    /// For ws/move_to_ws actions; 0 means not set.
    ws: u4 = 0,

    pub fn actionSlice(self: *const BindDef) []const u8 {
        return self.action_name[0..self.action_len];
    }
    pub fn specSlice(self: *const BindDef) []const u8 {
        return self.spec[0..self.spec_len];
    }
};

pub const ModeDef = struct {
    name: ModeName = .{},
    bindings: [max_bindings]BindDef = [_]BindDef{.{}} ** max_bindings,
    binding_count: usize = 0,
    has_exit: bool = false,
};

pub const IncludeEntry = struct {
    buf: [std.fs.max_path_bytes]u8 = [_]u8{0} ** std.fs.max_path_bytes,
    len: usize = 0,
    pub fn slice(self: *const IncludeEntry) []const u8 {
        return self.buf[0..self.len];
    }
};

pub const ParsedConfig = struct {
    terminal: Command = .{},
    launcher: Command = .{},
    volume_up: Command = .{},
    volume_down: Command = .{},
    volume_mute: Command = .{},
    brightness_up: Command = .{},
    brightness_down: Command = .{},

    desktops: u8 = 4,
    focus_color: u32 = 0x4a90d9,
    normal_color: u32 = 0x2d2d2d,
    focus_follows_mouse: bool = false,
    mouse_wheel_desktop_switch: bool = false,
    border_width: u16 = 0,
    gap: u16 = 0,
    outer_gap: u16 = 0,
    snap_gap: u16 = 0,
    default_layout: @import("layout.zig").LayoutMode = .dwindle,
    dwindle_ratio: f32 = 0.5,
    dwindle_smart_split: bool = true,
    monocle_gaps: bool = true,
    monocle_borders: bool = true,

    rules: [max_rules]Rule = [_]Rule{.{}} ** max_rules,
    rule_count: usize = 0,

    modes: [max_modes]ModeDef = [_]ModeDef{.{}} ** max_modes,
    mode_count: usize = 0,

    includes: [max_includes]IncludeEntry = [_]IncludeEntry{.{}} ** max_includes,
    include_count: usize = 0,

    // track which general/layout scalars were set for duplicate detection across includes
    seen_general: std.StaticBitSet(64) = std.StaticBitSet(64).initEmpty(),
    seen_layout_dwindle: u8 = 0,
    seen_layout_monocle: u8 = 0,

    pub fn default() ParsedConfig {
        var c: ParsedConfig = .{};
        c.terminal.set("xterm -fa Monospace -fs 10") catch unreachable;
        c.launcher.set("allinwm-menu") catch unreachable;
        c.volume_up.set("pamixer -i 5") catch unreachable;
        c.volume_down.set("pamixer -d 5") catch unreachable;
        c.volume_mute.set("pamixer -t") catch unreachable;
        c.brightness_up.set("brightnessctl set +5%") catch unreachable;
        c.brightness_down.set("brightnessctl set 5%-") catch unreachable;
        // default mode with no explicit bindings means "use built-in defaults" (handled by x11 apply)
        c.modes[0] = .{};
        c.modes[0].name.len = 7;
        @memcpy(c.modes[0].name.buf[0..7], "default");
        c.mode_count = 1;
        return c;
    }

    pub fn findMode(self: *ParsedConfig, name: []const u8) ?*ModeDef {
        for (self.modes[0..self.mode_count]) |*m| {
            if (m.name.eql(name)) return m;
        }
        return null;
    }
    pub fn findModeConst(self: *const ParsedConfig, name: []const u8) ?*const ModeDef {
        for (self.modes[0..self.mode_count]) |*m| {
            if (m.name.eql(name)) return m;
        }
        return null;
    }
    pub fn getOrCreateMode(self: *ParsedConfig, name: []const u8) !*ModeDef {
        if (self.findMode(name)) |m| return m;
        if (name.len == 0 or name.len > max_mode_name_len) return error.InvalidModeName;
        if (self.mode_count >= max_modes) return error.TooManyModes;
        var m = &self.modes[self.mode_count];
        m.* = .{};
        @memcpy(m.name.buf[0..name.len], name);
        m.name.len = @intCast(name.len);
        self.mode_count += 1;
        return m;
    }
};

fn setDiag(diag: *toml.Diagnostic, file_path: []const u8, msg: []const u8) toml.ParseError {
    diag.* = .{ .file_path = file_path, .message = msg };
    return error.InvalidToml;
}

fn setDiagKey(diag: *toml.Diagnostic, file_path: []const u8, comptime prefix: []const u8, key: []const u8) toml.ParseError {
    // Build a small static-ish message; fall back to generic.
    _ = key;
    diag.* = .{ .file_path = file_path, .message = prefix };
    return error.InvalidToml;
}

fn expectString(val: toml.Value, file_path: []const u8, diag: *toml.Diagnostic, msg: []const u8) toml.ParseError![]const u8 {
    return val.asString() orelse return setDiag(diag, file_path, msg);
}

fn expectBool(val: toml.Value, file_path: []const u8, diag: *toml.Diagnostic, msg: []const u8) toml.ParseError!bool {
    return val.asBool() orelse return setDiag(diag, file_path, msg);
}

fn expectInt(val: toml.Value, file_path: []const u8, diag: *toml.Diagnostic, msg: []const u8) toml.ParseError!i64 {
    return val.asInt() orelse return setDiag(diag, file_path, msg);
}

fn expectFloat(val: toml.Value, file_path: []const u8, diag: *toml.Diagnostic, msg: []const u8) toml.ParseError!f64 {
    return val.asFloat() orelse return setDiag(diag, file_path, msg);
}

pub fn isKnownActionName(name: []const u8) bool {
    if (std.mem.eql(u8, name, "terminal")) return true;
    if (std.mem.eql(u8, name, "close")) return true;
    if (std.mem.eql(u8, name, "minimize")) return true;
    if (std.mem.eql(u8, name, "toggle_maximize")) return true;
    if (std.mem.eql(u8, name, "fullscreen")) return true;
    if (std.mem.eql(u8, name, "cycle_next")) return true;
    if (std.mem.eql(u8, name, "cycle_prev")) return true;
    if (std.mem.eql(u8, name, "quit")) return true;
    if (std.mem.eql(u8, name, "show_shortcuts")) return true;
    if (std.mem.eql(u8, name, "reload_config")) return true;
    if (std.mem.eql(u8, name, "move_left")) return true;
    if (std.mem.eql(u8, name, "move_right")) return true;
    if (std.mem.eql(u8, name, "move_up")) return true;
    if (std.mem.eql(u8, name, "move_down")) return true;
    if (std.mem.eql(u8, name, "resize_left")) return true;
    if (std.mem.eql(u8, name, "resize_right")) return true;
    if (std.mem.eql(u8, name, "resize_up")) return true;
    if (std.mem.eql(u8, name, "resize_down")) return true;
    if (std.mem.eql(u8, name, "launcher")) return true;
    if (std.mem.eql(u8, name, "open_actions")) return true;
    if (std.mem.eql(u8, name, "open_switcher")) return true;
    if (std.mem.eql(u8, name, "switcher")) return true;
    if (std.mem.eql(u8, name, "overview")) return true;
    if (std.mem.eql(u8, name, "volume_up")) return true;
    if (std.mem.eql(u8, name, "volume_down")) return true;
    if (std.mem.eql(u8, name, "volume_mute")) return true;
    if (std.mem.eql(u8, name, "brightness_up")) return true;
    if (std.mem.eql(u8, name, "brightness_down")) return true;
    if (std.mem.eql(u8, name, "scratchpad_toggle")) return true;
    if (std.mem.eql(u8, name, "scratchpad")) return true;
    if (std.mem.eql(u8, name, "snap_left")) return true;
    if (std.mem.eql(u8, name, "snap_right")) return true;
    if (std.mem.eql(u8, name, "snap_top")) return true;
    if (std.mem.eql(u8, name, "snap_bottom")) return true;
    if (std.mem.eql(u8, name, "snap_max")) return true;
    if (std.mem.eql(u8, name, "snap_cycle")) return true;
    if (std.mem.eql(u8, name, "layout_dwindle")) return true;
    if (std.mem.eql(u8, name, "layout_monocle")) return true;
    if (std.mem.eql(u8, name, "layout_floating")) return true;
    if (std.mem.eql(u8, name, "layout_next")) return true;
    if (std.mem.eql(u8, name, "toggle_floating")) return true;
    if (std.mem.eql(u8, name, "toggle_split")) return true;
    if (std.mem.eql(u8, name, "swap_left")) return true;
    if (std.mem.eql(u8, name, "swap_right")) return true;
    if (std.mem.eql(u8, name, "swap_up")) return true;
    if (std.mem.eql(u8, name, "swap_down")) return true;
    if (std.mem.eql(u8, name, "resize_split_left")) return true;
    if (std.mem.eql(u8, name, "resize_split_right")) return true;
    if (std.mem.eql(u8, name, "resize_split_up")) return true;
    if (std.mem.eql(u8, name, "resize_split_down")) return true;
    if (std.mem.eql(u8, name, "ws_next")) return true;
    if (std.mem.eql(u8, name, "ws_prev")) return true;
    if (std.mem.eql(u8, name, "move_to_ws_next")) return true;
    if (std.mem.eql(u8, name, "move_to_ws_prev")) return true;
    if (std.mem.eql(u8, name, "monitor_next")) return true;
    if (std.mem.eql(u8, name, "monitor_prev")) return true;
    if (std.mem.eql(u8, name, "move_to_monitor_next")) return true;
    if (std.mem.eql(u8, name, "move_to_monitor_prev")) return true;
    if (std.mem.startsWith(u8, name, "ws_")) return parseWsIndexSimple(name["ws_".len..]);
    if (std.mem.startsWith(u8, name, "move_to_ws_")) return parseWsIndexSimple(name["move_to_ws_".len..]);
    return false;
}

fn parseWsIndexSimple(s: []const u8) bool {
    return s.len == 1 and s[0] >= '1' and s[0] <= '9';
}

fn isKnownGeneralKey(key: []const u8) bool {
    return std.mem.eql(u8, key, "terminal") or
        std.mem.eql(u8, key, "launcher_cmd") or
        std.mem.eql(u8, key, "volume_up_cmd") or
        std.mem.eql(u8, key, "volume_down_cmd") or
        std.mem.eql(u8, key, "volume_mute_cmd") or
        std.mem.eql(u8, key, "brightness_up_cmd") or
        std.mem.eql(u8, key, "brightness_down_cmd") or
        std.mem.eql(u8, key, "desktops") or
        std.mem.eql(u8, key, "focus_color") or
        std.mem.eql(u8, key, "normal_color") or
        std.mem.eql(u8, key, "focus_follows_mouse") or
        std.mem.eql(u8, key, "mouse_wheel_desktop_switch") or
        std.mem.eql(u8, key, "border_width") or
        std.mem.eql(u8, key, "gap") or
        std.mem.eql(u8, key, "inner_gap") or
        std.mem.eql(u8, key, "outer_gap") or
        std.mem.eql(u8, key, "snap_gap") or
        std.mem.eql(u8, key, "default_layout");
}

pub fn applyTomlDocument(doc: *const toml.Document, cfg: *ParsedConfig, file_path: []const u8, diag: *toml.Diagnostic) toml.ParseError!void {
    // includes
    if (doc.root.get("includes")) |inc_val| {
        const arr = inc_val.asArray() orelse return setDiag(diag, file_path, "includes must be an array of strings");
        for (arr.items) |it| {
            const s = it.asString() orelse return setDiag(diag, file_path, "includes entries must be strings");
            if (s.len == 0) return setDiag(diag, file_path, "include path must not be empty");
            if (s.len >= std.fs.max_path_bytes) return setDiag(diag, file_path, "include path is too long");
            if (cfg.include_count >= max_includes) return setDiag(diag, file_path, "too many includes");
            var entry = &cfg.includes[cfg.include_count];
            entry.* = .{};
            @memcpy(entry.buf[0..s.len], s);
            entry.len = s.len;
            cfg.include_count += 1;
        }
    }

    // top-level unknown keys
    var it = doc.root.entries.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (std.mem.eql(u8, key, "includes")) continue;
        if (std.mem.eql(u8, key, "general")) continue;
        if (std.mem.eql(u8, key, "layout")) continue;
        if (std.mem.eql(u8, key, "binds")) continue;
        if (std.mem.eql(u8, key, "modes")) continue;
        if (std.mem.eql(u8, key, "rule")) continue;
        // unknown top-level key
        diag.* = .{ .file_path = file_path, .message = "unknown top-level key" };
        return error.InvalidToml;
    }

    if (doc.root.get("general")) |gv| {
        const g = gv.asTable() orelse return setDiag(diag, file_path, "[general] must be a table");
        try applyGeneralTable(g, cfg, file_path, diag);
    }
    if (doc.root.get("layout")) |lv| {
        const l = lv.asTable() orelse return setDiag(diag, file_path, "[layout] must be a table");
        try applyLayoutTable(l, cfg, file_path, diag);
    }

    if (doc.root.get("rule")) |rv| {
        const arr = rv.asArray() orelse return setDiag(diag, file_path, "rule must be an array of tables ([[rule]])");
        for (arr.items) |item| {
            const t = item.asTable() orelse return setDiag(diag, file_path, "rule entry must be a table");
            try applyRuleTable(t, cfg, file_path, diag);
        }
    }

    if (doc.root.get("binds")) |bv| {
        const b = bv.asTable() orelse return setDiag(diag, file_path, "[binds] must be a table");
        try applyBindsTable(b, "default", cfg, file_path, diag);
    }

    if (doc.root.get("modes")) |mv| {
        const modes = mv.asTable() orelse return setDiag(diag, file_path, "[modes] must be a table");
        var mit = modes.entries.iterator();
        while (mit.next()) |me| {
            const mode_name = me.key_ptr.*;
            if (mode_name.len == 0 or mode_name.len > max_mode_name_len) return setDiag(diag, file_path, "invalid mode name");
            // reject unsafe mode names
            for (mode_name) |ch| {
                if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-')) return setDiag(diag, file_path, "invalid mode name");
            }
            const mt = me.value_ptr.*.asTable() orelse return setDiag(diag, file_path, "mode must be a table");
            try applyBindsTable(mt, mode_name, cfg, file_path, diag);
        }
    }
}

const GeneralKey = enum(u8) {
    terminal,
    launcher_cmd,
    volume_up_cmd,
    volume_down_cmd,
    volume_mute_cmd,
    brightness_up_cmd,
    brightness_down_cmd,
    desktops,
    focus_color,
    normal_color,
    focus_follows_mouse,
    mouse_wheel_desktop_switch,
    border_width,
    gap,
    inner_gap,
    outer_gap,
    snap_gap,
    default_layout,
};

fn generalKeyIndex(key: []const u8) ?GeneralKey {
    if (std.mem.eql(u8, key, "terminal")) return .terminal;
    if (std.mem.eql(u8, key, "launcher_cmd")) return .launcher_cmd;
    if (std.mem.eql(u8, key, "volume_up_cmd")) return .volume_up_cmd;
    if (std.mem.eql(u8, key, "volume_down_cmd")) return .volume_down_cmd;
    if (std.mem.eql(u8, key, "volume_mute_cmd")) return .volume_mute_cmd;
    if (std.mem.eql(u8, key, "brightness_up_cmd")) return .brightness_up_cmd;
    if (std.mem.eql(u8, key, "brightness_down_cmd")) return .brightness_down_cmd;
    if (std.mem.eql(u8, key, "desktops")) return .desktops;
    if (std.mem.eql(u8, key, "focus_color")) return .focus_color;
    if (std.mem.eql(u8, key, "normal_color")) return .normal_color;
    if (std.mem.eql(u8, key, "focus_follows_mouse")) return .focus_follows_mouse;
    if (std.mem.eql(u8, key, "mouse_wheel_desktop_switch")) return .mouse_wheel_desktop_switch;
    if (std.mem.eql(u8, key, "border_width")) return .border_width;
    if (std.mem.eql(u8, key, "gap")) return .gap;
    if (std.mem.eql(u8, key, "inner_gap")) return .inner_gap;
    if (std.mem.eql(u8, key, "outer_gap")) return .outer_gap;
    if (std.mem.eql(u8, key, "snap_gap")) return .snap_gap;
    if (std.mem.eql(u8, key, "default_layout")) return .default_layout;
    return null;
}

fn markGeneralSeen(cfg: *ParsedConfig, gk: GeneralKey, file_path: []const u8, diag: *toml.Diagnostic) toml.ParseError!void {
    const bit: usize = @intFromEnum(gk);
    if (cfg.seen_general.isSet(bit)) {
        diag.* = .{ .file_path = file_path, .message = "duplicate config key across files/sections" };
        return error.InvalidToml;
    }
    cfg.seen_general.set(bit);
}

fn applyGeneralTable(g: *const toml.Table, cfg: *ParsedConfig, file_path: []const u8, diag: *toml.Diagnostic) toml.ParseError!void {
    var it = g.entries.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const val = entry.value_ptr.*;
        const gk = generalKeyIndex(key) orelse {
            diag.* = .{ .file_path = file_path, .message = "unknown key in [general]" };
            return error.InvalidToml;
        };
        try markGeneralSeen(cfg, gk, file_path, diag);
        switch (gk) {
            .terminal => {
                const s = try expectString(val, file_path, diag, "general.terminal must be a string");
                if (s.len == 0) return setDiag(diag, file_path, "general.terminal must not be empty");
                cfg.terminal.set(s) catch return setDiag(diag, file_path, "general.terminal is too long (max 256)");
            },
            .launcher_cmd => {
                const s = try expectString(val, file_path, diag, "general.launcher_cmd must be a string");
                if (s.len == 0) return setDiag(diag, file_path, "general.launcher_cmd must not be empty");
                cfg.launcher.set(s) catch return setDiag(diag, file_path, "general.launcher_cmd is too long (max 256)");
            },
            .volume_up_cmd => {
                const s = try expectString(val, file_path, diag, "general.volume_up_cmd must be a string");
                if (s.len == 0) return setDiag(diag, file_path, "general.volume_up_cmd must not be empty");
                cfg.volume_up.set(s) catch return setDiag(diag, file_path, "general.volume_up_cmd is too long (max 256)");
            },
            .volume_down_cmd => {
                const s = try expectString(val, file_path, diag, "general.volume_down_cmd must be a string");
                if (s.len == 0) return setDiag(diag, file_path, "general.volume_down_cmd must not be empty");
                cfg.volume_down.set(s) catch return setDiag(diag, file_path, "general.volume_down_cmd is too long (max 256)");
            },
            .volume_mute_cmd => {
                const s = try expectString(val, file_path, diag, "general.volume_mute_cmd must be a string");
                if (s.len == 0) return setDiag(diag, file_path, "general.volume_mute_cmd must not be empty");
                cfg.volume_mute.set(s) catch return setDiag(diag, file_path, "general.volume_mute_cmd is too long (max 256)");
            },
            .brightness_up_cmd => {
                const s = try expectString(val, file_path, diag, "general.brightness_up_cmd must be a string");
                if (s.len == 0) return setDiag(diag, file_path, "general.brightness_up_cmd must not be empty");
                cfg.brightness_up.set(s) catch return setDiag(diag, file_path, "general.brightness_up_cmd is too long (max 256)");
            },
            .brightness_down_cmd => {
                const s = try expectString(val, file_path, diag, "general.brightness_down_cmd must be a string");
                if (s.len == 0) return setDiag(diag, file_path, "general.brightness_down_cmd must not be empty");
                cfg.brightness_down.set(s) catch return setDiag(diag, file_path, "general.brightness_down_cmd is too long (max 256)");
            },
            .desktops => {
                const n = try expectInt(val, file_path, diag, "general.desktops must be an integer");
                if (n < 1 or n > 9) return setDiag(diag, file_path, "general.desktops must be 1-9");
                cfg.desktops = @intCast(n);
            },
            .focus_color => {
                const s = try expectString(val, file_path, diag, "general.focus_color must be a string");
                cfg.focus_color = parseHexColor(s) orelse return setDiag(diag, file_path, "general.focus_color must be a hex color");
            },
            .normal_color => {
                const s = try expectString(val, file_path, diag, "general.normal_color must be a string");
                cfg.normal_color = parseHexColor(s) orelse return setDiag(diag, file_path, "general.normal_color must be a hex color");
            },
            .focus_follows_mouse => {
                cfg.focus_follows_mouse = try expectBool(val, file_path, diag, "general.focus_follows_mouse must be a boolean");
            },
            .mouse_wheel_desktop_switch => {
                cfg.mouse_wheel_desktop_switch = try expectBool(val, file_path, diag, "general.mouse_wheel_desktop_switch must be a boolean");
            },
            .border_width => {
                const n = try expectInt(val, file_path, diag, "general.border_width must be an integer");
                if (n < 0 or n > 32) return setDiag(diag, file_path, "general.border_width must be 0-32");
                cfg.border_width = @intCast(n);
            },
            .gap => {
                const n = try expectInt(val, file_path, diag, "general.gap must be an integer");
                if (n < 0 or n > 64) return setDiag(diag, file_path, "general.gap must be 0-64");
                cfg.gap = @intCast(n);
                cfg.outer_gap = @intCast(n);
            },
            .inner_gap => {
                const n = try expectInt(val, file_path, diag, "general.inner_gap must be an integer");
                if (n < 0 or n > 64) return setDiag(diag, file_path, "general.inner_gap must be 0-64");
                cfg.gap = @intCast(n);
            },
            .outer_gap => {
                const n = try expectInt(val, file_path, diag, "general.outer_gap must be an integer");
                if (n < 0 or n > 64) return setDiag(diag, file_path, "general.outer_gap must be 0-64");
                cfg.outer_gap = @intCast(n);
            },
            .snap_gap => {
                const n = try expectInt(val, file_path, diag, "general.snap_gap must be an integer");
                if (n < 0 or n > 64) return setDiag(diag, file_path, "general.snap_gap must be 0-64");
                cfg.snap_gap = @intCast(n);
            },
            .default_layout => {
                const s = try expectString(val, file_path, diag, "general.default_layout must be a string");
                cfg.default_layout = parseLayoutModeName(s) orelse return setDiag(diag, file_path, "general.default_layout must be dwindle|monocle|floating");
            },
        }
    }
}

fn applyLayoutTable(layout: *const toml.Table, cfg: *ParsedConfig, file_path: []const u8, diag: *toml.Diagnostic) toml.ParseError!void {
    var it = layout.entries.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (std.mem.eql(u8, key, "dwindle")) {
            const t = entry.value_ptr.*.asTable() orelse return setDiag(diag, file_path, "layout.dwindle must be a table");
            try applyLayoutDwindleTable(t, cfg, file_path, diag);
        } else if (std.mem.eql(u8, key, "monocle")) {
            const t = entry.value_ptr.*.asTable() orelse return setDiag(diag, file_path, "layout.monocle must be a table");
            try applyLayoutMonocleTable(t, cfg, file_path, diag);
        } else {
            return setDiag(diag, file_path, "unknown key in [layout]");
        }
    }
}

fn applyLayoutDwindleTable(t: *const toml.Table, cfg: *ParsedConfig, file_path: []const u8, diag: *toml.Diagnostic) toml.ParseError!void {
    var it = t.entries.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const val = entry.value_ptr.*;
        if (std.mem.eql(u8, key, "ratio")) {
            if ((cfg.seen_layout_dwindle & 0x1) != 0) return setDiag(diag, file_path, "duplicate config key: layout.dwindle.ratio");
            cfg.seen_layout_dwindle |= 0x1;
            const f = try expectFloat(val, file_path, diag, "layout.dwindle.ratio must be a number");
            if (f < 0.15 or f > 0.85) return setDiag(diag, file_path, "layout.dwindle.ratio must be 0.15-0.85");
            cfg.dwindle_ratio = @floatCast(f);
        } else if (std.mem.eql(u8, key, "smart_split")) {
            if ((cfg.seen_layout_dwindle & 0x2) != 0) return setDiag(diag, file_path, "duplicate config key: layout.dwindle.smart_split");
            cfg.seen_layout_dwindle |= 0x2;
            cfg.dwindle_smart_split = try expectBool(val, file_path, diag, "layout.dwindle.smart_split must be a boolean");
        } else {
            return setDiag(diag, file_path, "unknown key in [layout.dwindle]");
        }
    }
}

fn applyLayoutMonocleTable(t: *const toml.Table, cfg: *ParsedConfig, file_path: []const u8, diag: *toml.Diagnostic) toml.ParseError!void {
    var it = t.entries.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const val = entry.value_ptr.*;
        if (std.mem.eql(u8, key, "gaps")) {
            if ((cfg.seen_layout_monocle & 0x1) != 0) return setDiag(diag, file_path, "duplicate config key: layout.monocle.gaps");
            cfg.seen_layout_monocle |= 0x1;
            cfg.monocle_gaps = try expectBool(val, file_path, diag, "layout.monocle.gaps must be a boolean");
        } else if (std.mem.eql(u8, key, "borders")) {
            if ((cfg.seen_layout_monocle & 0x2) != 0) return setDiag(diag, file_path, "duplicate config key: layout.monocle.borders");
            cfg.seen_layout_monocle |= 0x2;
            cfg.monocle_borders = try expectBool(val, file_path, diag, "layout.monocle.borders must be a boolean");
        } else {
            return setDiag(diag, file_path, "unknown key in [layout.monocle]");
        }
    }
}

fn setRuleMatch(buf: *[max_rule_match_len]u8, len: *usize, s: []const u8, file_path: []const u8, diag: *toml.Diagnostic, field: []const u8) toml.ParseError!void {
    _ = field;
    if (s.len == 0) return setDiag(diag, file_path, "rule match value must not be empty");
    if (s.len > max_rule_match_len) return setDiag(diag, file_path, "rule match value is too long (max 256)");
    @memcpy(buf[0..s.len], s);
    len.* = s.len;
}

fn applyRuleTable(t: *const toml.Table, cfg: *ParsedConfig, file_path: []const u8, diag: *toml.Diagnostic) toml.ParseError!void {
    if (cfg.rule_count >= max_rules) return setDiag(diag, file_path, "too many [[rule]] entries");
    var rule: Rule = .{};
    var saw_any = false;
    var seen: std.StaticBitSet(16) = std.StaticBitSet(16).initEmpty();

    var it = t.entries.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const val = entry.value_ptr.*;
        saw_any = true;

        const bit: usize = if (std.mem.eql(u8, key, "class")) 0
        else if (std.mem.eql(u8, key, "instance")) 1
        else if (std.mem.eql(u8, key, "name")) 2
        else if (std.mem.eql(u8, key, "type")) 3
        else if (std.mem.eql(u8, key, "desktop")) 4
        else if (std.mem.eql(u8, key, "floating")) 5
        else if (std.mem.eql(u8, key, "fullscreen")) 6
        else if (std.mem.eql(u8, key, "borderless")) 7
        else if (std.mem.eql(u8, key, "skip_focus")) 8
        else if (std.mem.eql(u8, key, "sticky")) 9
        else if (std.mem.eql(u8, key, "opacity")) 10
        else return setDiag(diag, file_path, "unknown key in [[rule]]");

        if (seen.isSet(bit)) return setDiag(diag, file_path, "duplicate key in [[rule]]");
        seen.set(bit);

        if (std.mem.eql(u8, key, "class")) {
            const s = try expectString(val, file_path, diag, "rule.class must be a string");
            try setRuleMatch(&rule.class, &rule.class_len, s, file_path, diag, "class");
        } else if (std.mem.eql(u8, key, "instance")) {
            const s = try expectString(val, file_path, diag, "rule.instance must be a string");
            try setRuleMatch(&rule.instance, &rule.instance_len, s, file_path, diag, "instance");
        } else if (std.mem.eql(u8, key, "name")) {
            const s = try expectString(val, file_path, diag, "rule.name must be a string");
            try setRuleMatch(&rule.name, &rule.name_len, s, file_path, diag, "name");
        } else if (std.mem.eql(u8, key, "type")) {
            const s = try expectString(val, file_path, diag, "rule.type must be a string");
            if (!isValidWindowType(s)) return setDiag(diag, file_path, "rule.type is not a valid EWMH window type");
            try setRuleMatch(&rule.window_type, &rule.window_type_len, s, file_path, diag, "type");
        } else if (std.mem.eql(u8, key, "desktop")) {
            const n = try expectInt(val, file_path, diag, "rule.desktop must be an integer");
            if (n < 1 or n > 9) return setDiag(diag, file_path, "rule.desktop must be 1-9");
            rule.desktop = @intCast(n);
        } else if (std.mem.eql(u8, key, "floating")) {
            rule.floating = try expectBool(val, file_path, diag, "rule.floating must be a boolean");
        } else if (std.mem.eql(u8, key, "fullscreen")) {
            rule.fullscreen = try expectBool(val, file_path, diag, "rule.fullscreen must be a boolean");
        } else if (std.mem.eql(u8, key, "borderless")) {
            rule.borderless = try expectBool(val, file_path, diag, "rule.borderless must be a boolean");
        } else if (std.mem.eql(u8, key, "skip_focus")) {
            rule.skip_focus = try expectBool(val, file_path, diag, "rule.skip_focus must be a boolean");
        } else if (std.mem.eql(u8, key, "sticky")) {
            rule.sticky = try expectBool(val, file_path, diag, "rule.sticky must be a boolean");
        } else if (std.mem.eql(u8, key, "opacity")) {
            const n = try expectInt(val, file_path, diag, "rule.opacity must be an integer");
            if (n < 0 or n > 100) return setDiag(diag, file_path, "rule.opacity must be 0-100");
            rule.opacity = @intCast(n);
        }
    }

    if (!saw_any) return setDiag(diag, file_path, "rule must not be empty");
    if (!rule.hasMatch()) return setDiag(diag, file_path, "rule must have at least one match field (class/instance/name/type)");
    const has_action = rule.desktop != null or rule.floating != null or rule.fullscreen != null or
        rule.borderless != null or rule.opacity != null or rule.skip_focus != null or rule.sticky != null;
    if (!has_action) return setDiag(diag, file_path, "rule must have at least one action");

    cfg.rules[cfg.rule_count] = rule;
    cfg.rule_count += 1;
}

pub const ParsedBindingSpec = struct {
    mods: u16 = 0,
    key: [32]u8 = [_]u8{0} ** 32,
    key_len: u8 = 0,

    pub fn keyName(self: *const ParsedBindingSpec) []const u8 {
        return self.key[0..self.key_len];
    }
};

pub const mod_shift: u16 = 1 << 0;
pub const mod_lock: u16 = 1 << 1;
pub const mod_control: u16 = 1 << 2;
pub const mod_mod1: u16 = 1 << 3;
pub const mod_mod4: u16 = 1 << 6;
pub const mod_mod5: u16 = 1 << 7;
pub const mod_relevant: u16 = mod_shift | mod_control | mod_mod1 | mod_mod4 | mod_mod5;

fn parseModifierName(name: []const u8) ?u16 {
    if (std.ascii.eqlIgnoreCase(name, "shift")) return mod_shift;
    if (std.ascii.eqlIgnoreCase(name, "control") or std.ascii.eqlIgnoreCase(name, "ctrl")) return mod_control;
    if (std.ascii.eqlIgnoreCase(name, "mod1") or std.ascii.eqlIgnoreCase(name, "alt")) return mod_mod1;
    if (std.ascii.eqlIgnoreCase(name, "mod4") or std.ascii.eqlIgnoreCase(name, "super") or std.ascii.eqlIgnoreCase(name, "win")) return mod_mod4;
    if (std.ascii.eqlIgnoreCase(name, "mod5")) return mod_mod5;
    return null;
}

pub fn parseBindingSpecSimple(spec: []const u8) ?ParsedBindingSpec {
    const s = std.mem.trim(u8, spec, " \t");
    if (s.len == 0) return null;
    var out: ParsedBindingSpec = .{};
    var it = std.mem.splitScalar(u8, s, '+');
    var n_parts: usize = 0;
    var itc = std.mem.splitScalar(u8, s, '+');
    while (itc.next()) |p| {
        if (std.mem.trim(u8, p, " \t").len == 0) return null;
        n_parts += 1;
    }
    if (n_parts == 0) return null;
    var count: usize = 0;
    var last: []const u8 = "";
    while (it.next()) |part_raw| : (count += 1) {
        const part = std.mem.trim(u8, part_raw, " \t");
        if (part.len == 0) return null;
        last = part;
        const is_last = (count + 1 == n_parts);
        if (!is_last) {
            const mod = parseModifierName(part) orelse return null;
            out.mods |= mod;
        } else {
            if (part.len > out.key.len) return null;
            @memcpy(out.key[0..part.len], part);
            out.key_len = @intCast(part.len);
        }
    }
    if (out.key_len == 0) return null;
    if (parseModifierName(last) != null) return null;
    if ((out.mods & mod_relevant) == 0) return null;
    return out;
}

const BindParseResult = struct {
    action_name: []const u8,
    spec: ParsedBindingSpec,
    mode_target: ?[]const u8 = null,
};

fn parseBindValue(
    key: []const u8,
    value: []const u8,
    is_default_binds: bool,
    file_path: []const u8,
    diag: *toml.Diagnostic,
) toml.ParseError!BindParseResult {
    if (is_default_binds) {
        // [binds]: action_name = "Mod+Key"
        if (!isKnownActionName(key)) return setDiag(diag, file_path, "unknown action name in [binds]");
        const spec = parseBindingSpecSimple(value) orelse return setDiag(diag, file_path, "invalid bind spec in [binds]");
        if (keysymFromName(spec.keyName()) == null) return setDiag(diag, file_path, "unknown key name in [binds]");
        return .{ .action_name = key, .spec = spec };
    } else {
        // [modes.<name>]: KeyName = "action" or KeyName = "mode <target>"
        // The key is the key spec (possibly no modifiers), value is the action.
        const spec = parseBindingSpecSimpleAllowNoMod(key) orelse return setDiag(diag, file_path, "invalid key spec in [modes.*]");
        if (keysymFromName(spec.keyName()) == null) return setDiag(diag, file_path, "unknown key name in [modes.*]");
        // parse action value
        const action_str = std.mem.trim(u8, value, " \t");
        if (std.mem.startsWith(u8, action_str, "mode ")) {
            const target = std.mem.trim(u8, action_str["mode ".len..], " \t");
            if (target.len == 0 or target.len > max_mode_name_len) return setDiag(diag, file_path, "invalid mode target");
            return .{ .action_name = "mode", .spec = spec, .mode_target = target };
        }
        // action with optional numeric arg? spec shows "resize_left 10" - but no arg support on HEAD.
        // Accept plain action name only.
        if (!isKnownActionName(action_str)) return setDiag(diag, file_path, "unknown action in [modes.*]");
        return .{ .action_name = action_str, .spec = spec };
    }
}

pub fn parseBindingSpecSimpleAllowNoMod(spec: []const u8) ?ParsedBindingSpec {
    const s = std.mem.trim(u8, spec, " \t");
    if (s.len == 0) return null;
    var out: ParsedBindingSpec = .{};
    var n_parts: usize = 0;
    var itc = std.mem.splitScalar(u8, s, '+');
    while (itc.next()) |p| {
        if (std.mem.trim(u8, p, " \t").len == 0) return null;
        n_parts += 1;
    }
    if (n_parts == 0) return null;
    var it = std.mem.splitScalar(u8, s, '+');
    var count: usize = 0;
    var last: []const u8 = "";
    while (it.next()) |part_raw| : (count += 1) {
        const part = std.mem.trim(u8, part_raw, " \t");
        if (part.len == 0) return null;
        last = part;
        const is_last = (count + 1 == n_parts);
        if (!is_last) {
            const mod = parseModifierName(part) orelse return null;
            out.mods |= mod;
        } else {
            if (part.len > out.key.len) return null;
            @memcpy(out.key[0..part.len], part);
            out.key_len = @intCast(part.len);
        }
    }
    if (out.key_len == 0) return null;
    if (parseModifierName(last) != null) return null;
    // no modifier required for mode bindings
    return out;
}

fn applyBindsTable(t: *const toml.Table, mode_name: []const u8, cfg: *ParsedConfig, file_path: []const u8, diag: *toml.Diagnostic) toml.ParseError!void {
    const mode = cfg.getOrCreateMode(mode_name) catch return setDiag(diag, file_path, "invalid or too many modes");
    const is_default = std.mem.eql(u8, mode_name, "default");

    var it = t.entries.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const val = entry.value_ptr.*;
        const value_str = try expectString(val, file_path, diag, "bind value must be a string");

        const parsed = try parseBindValue(key, value_str, is_default, file_path, diag);

        // conflict detection within this mode (keysym-aware)
        for (mode.bindings[0..mode.binding_count]) |*existing| {
            const ex_spec = parseBindingSpecSimpleAllowNoMod(existing.specSlice()) orelse continue;
            if (bindingConflicts(ex_spec.mods, ex_spec.keyName(), parsed.spec.mods, parsed.spec.keyName(), mod_relevant)) {
                return setDiag(diag, file_path, "duplicate/conflicting bind in same mode");
            }
        }

        if (mode.binding_count >= max_bindings) return setDiag(diag, file_path, "too many binds in mode");

        var bd: BindDef = .{};
        // store action name (or "mode")
        const aname = parsed.action_name;
        if (aname.len > bd.action_name.len) return setDiag(diag, file_path, "action name too long");
        @memcpy(bd.action_name[0..aname.len], aname);
        bd.action_len = @intCast(aname.len);

        // for default binds, spec is the value_str; for mode binds, spec is the key
        const spec_str = if (is_default) value_str else key;
        if (spec_str.len > bd.spec.len) return setDiag(diag, file_path, "bind spec too long");
        @memcpy(bd.spec[0..spec_str.len], spec_str);
        bd.spec_len = @intCast(spec_str.len);

        // mark if this is a mode-exit binding
        if (parsed.mode_target) |target| {
            if (std.mem.eql(u8, target, "default")) mode.has_exit = true;
            // also store target in action_name as "mode:<target>"? need to encode it
            // We'll store action as "mode" and stash target in a special way.
            // Simpler: store action_name as "mode:<target>".
            var full: [48]u8 = [_]u8{0} ** 48;
            const prefix = "mode:";
            if (prefix.len + target.len > full.len) return setDiag(diag, file_path, "mode target too long");
            @memcpy(full[0..prefix.len], prefix);
            @memcpy(full[prefix.len .. prefix.len + target.len], target);
            bd.action_name = full;
            bd.action_len = @intCast(prefix.len + target.len);
        }

        mode.bindings[mode.binding_count] = bd;
        mode.binding_count += 1;
    }

    // After loading a non-default mode, require an exit path.
    // (Spec: "reject unreachable submap")
    // We check at final validation, not here (mode may be filled across includes? no - duplicates across files rejected).
}

pub fn finalizeConfig(cfg: *ParsedConfig, file_path: []const u8, diag: *toml.Diagnostic) toml.ParseError!void {
    // Ensure default mode exists.
    if (cfg.findMode("default") == null) {
        _ = cfg.getOrCreateMode("default") catch return setDiag(diag, file_path, "could not create default mode");
    }

    // Validate mode targets and exit paths.
    for (cfg.modes[0..cfg.mode_count]) |*mode| {
        const is_default = std.mem.eql(u8, mode.name.slice(), "default");
        for (mode.bindings[0..mode.binding_count]) |*bd| {
            const aname = bd.actionSlice();
            if (std.mem.startsWith(u8, aname, "mode:")) {
                const target = aname["mode:".len..];
                if (std.mem.eql(u8, target, "default")) continue;
                if (cfg.findMode(target) == null) {
                    return setDiag(diag, file_path, "mode action references undeclared mode");
                }
            }
        }
        if (!is_default and mode.binding_count > 0 and !mode.has_exit) {
            return setDiag(diag, file_path, "non-default mode has no exit path to default");
        }
    }
}
