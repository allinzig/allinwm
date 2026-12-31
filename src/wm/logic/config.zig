const std = @import("std");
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
    const mod_mod4: u16 = 1 << 6;
    const mod_shift: u16 = 1 << 0;
    const mod_lock: u16 = 1 << 1;
    const mask: u16 = mod_shift | (1 << 2) | (1 << 3) | mod_mod4 | (1 << 7);

    try std.testing.expect(bindingConflicts(mod_mod4, "Return", mod_mod4 | mod_lock, "return", mask));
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
