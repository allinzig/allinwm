const std = @import("std");

pub const Spring = struct {
    value: f32 = 0,
    velocity: f32 = 0,
    target: f32 = 1,

    // stiffness/damping tuned for ~60fps feel; dt in seconds.
    pub fn step(self: *Spring, dt: f32) void {
        const step_dt = @min(@max(dt, 0.0), 0.05);
        const stiffness: f32 = 200.0;
        const damping: f32 = 26.0;
        const displacement = self.value - self.target;
        const spring_force = -stiffness * displacement;
        const damp_force = -damping * self.velocity;
        const accel = spring_force + damp_force;
        self.velocity += accel * step_dt;
        self.value += self.velocity * step_dt;
    }

    pub fn done(self: *const Spring) bool {
        return @abs(self.value - self.target) < 0.001 and @abs(self.velocity) < 0.01;
    }
};

pub fn clamp01(v: f32) f32 {
    if (v < 0) return 0;
    if (v > 1) return 1;
    return v;
}

pub const CompConfig = struct {
    blur: bool = true,
    shadow: bool = true,
    animations: bool = true,
    round_corners: bool = true,
    unredirect: bool = true,
    corner_radius: f32 = 8.0,
};

pub const ApplyResult = enum { applied, ignored, unknown_key, invalid_value };

pub fn parseBool(s: []const u8) ?bool {
    if (std.ascii.eqlIgnoreCase(s, "1") or std.ascii.eqlIgnoreCase(s, "true") or std.ascii.eqlIgnoreCase(s, "yes") or std.ascii.eqlIgnoreCase(s, "on")) return true;
    if (std.ascii.eqlIgnoreCase(s, "0") or std.ascii.eqlIgnoreCase(s, "false") or std.ascii.eqlIgnoreCase(s, "no") or std.ascii.eqlIgnoreCase(s, "off")) return false;
    return null;
}

pub fn parseCornerRadius(s: []const u8) ?f32 {
    const v = std.fmt.parseFloat(f32, s) catch return null;
    if (std.math.isNan(v) or std.math.isInf(v) or v < 0 or v > 64) return null;
    return v;
}

pub fn applyConfigLine(cfg: *CompConfig, raw_line: []const u8) ApplyResult {
    const line = std.mem.trim(u8, raw_line, " \t\r");
    if (line.len == 0 or line[0] == '#') return .ignored;

    const eq = std.mem.indexOfScalar(u8, line, '=') orelse return .unknown_key;
    const key = std.mem.trim(u8, line[0..eq], " \t");
    const val = std.mem.trim(u8, line[eq + 1 ..], " \t");

    if (std.mem.eql(u8, key, "blur")) {
        cfg.blur = parseBool(val) orelse return .invalid_value;
        return .applied;
    } else if (std.mem.eql(u8, key, "shadow")) {
        cfg.shadow = parseBool(val) orelse return .invalid_value;
        return .applied;
    } else if (std.mem.eql(u8, key, "animations")) {
        cfg.animations = parseBool(val) orelse return .invalid_value;
        return .applied;
    } else if (std.mem.eql(u8, key, "round_corners")) {
        cfg.round_corners = parseBool(val) orelse return .invalid_value;
        return .applied;
    } else if (std.mem.eql(u8, key, "unredirect")) {
        cfg.unredirect = parseBool(val) orelse return .invalid_value;
        return .applied;
    } else if (std.mem.eql(u8, key, "corner_radius")) {
        cfg.corner_radius = parseCornerRadius(val) orelse return .invalid_value;
        return .applied;
    }
    return .unknown_key;
}

test "spring settles to target" {
    var s: Spring = .{ .value = 0, .velocity = 0, .target = 1 };
    var i: usize = 0;
    while (i < 240) : (i += 1) s.step(1.0 / 60.0);
    try std.testing.expect(s.done());
    try std.testing.expect(@abs(s.value - 1.0) < 0.01);
}

test "spring clamps large dt to remain stable" {
    var s: Spring = .{ .value = 0, .velocity = 0, .target = 1 };
    var i: usize = 0;
    while (i < 120) : (i += 1) s.step(1.0); // intentionally huge dt
    try std.testing.expect(std.math.isFinite(s.value));
    try std.testing.expect(std.math.isFinite(s.velocity));
    try std.testing.expect(@abs(s.value - 1.0) < 0.05);
    try std.testing.expect(@abs(s.velocity) < 1.0);
}

test "clamp01" {
    try std.testing.expectEqual(@as(f32, 0), clamp01(-1));
    try std.testing.expectEqual(@as(f32, 1), clamp01(2));
    try std.testing.expectEqual(@as(f32, 0.5), clamp01(0.5));
}

test "parseBool accepts common forms" {
    try std.testing.expectEqual(true, parseBool("1").?);
    try std.testing.expectEqual(true, parseBool("true").?);
    try std.testing.expectEqual(true, parseBool("YES").?);
    try std.testing.expectEqual(true, parseBool("on").?);
    try std.testing.expectEqual(false, parseBool("0").?);
    try std.testing.expectEqual(false, parseBool("false").?);
    try std.testing.expectEqual(false, parseBool("No").?);
    try std.testing.expectEqual(false, parseBool("OFF").?);
    try std.testing.expect(parseBool("maybe") == null);
}

test "parseCornerRadius validates range" {
    try std.testing.expectEqual(@as(f32, 0.0), parseCornerRadius("0").?);
    try std.testing.expectEqual(@as(f32, 8.0), parseCornerRadius("8").?);
    try std.testing.expectEqual(@as(f32, 12.5), parseCornerRadius("12.5").?);
    try std.testing.expect(parseCornerRadius("-1") == null);
    try std.testing.expect(parseCornerRadius("65") == null);
    try std.testing.expect(parseCornerRadius("nan") == null);
    try std.testing.expect(parseCornerRadius("abc") == null);
}

test "applyConfigLine parses valid keys and keeps invalid previous values" {
    var cfg: CompConfig = .{};
    try std.testing.expectEqual(ApplyResult.applied, applyConfigLine(&cfg, "blur=false"));
    try std.testing.expect(!cfg.blur);
    try std.testing.expectEqual(ApplyResult.applied, applyConfigLine(&cfg, "shadow=0"));
    try std.testing.expect(!cfg.shadow);
    try std.testing.expectEqual(ApplyResult.applied, applyConfigLine(&cfg, "animations=off"));
    try std.testing.expect(!cfg.animations);
    try std.testing.expectEqual(ApplyResult.applied, applyConfigLine(&cfg, "round_corners=no"));
    try std.testing.expect(!cfg.round_corners);
    try std.testing.expectEqual(ApplyResult.applied, applyConfigLine(&cfg, "unredirect=0"));
    try std.testing.expect(!cfg.unredirect);
    try std.testing.expectEqual(ApplyResult.applied, applyConfigLine(&cfg, "corner_radius=12"));
    try std.testing.expectEqual(@as(f32, 12.0), cfg.corner_radius);

    // invalid values keep previous
    try std.testing.expectEqual(ApplyResult.invalid_value, applyConfigLine(&cfg, "blur=maybe"));
    try std.testing.expect(!cfg.blur);
    try std.testing.expectEqual(ApplyResult.invalid_value, applyConfigLine(&cfg, "corner_radius=999"));
    try std.testing.expectEqual(@as(f32, 12.0), cfg.corner_radius);

    try std.testing.expectEqual(ApplyResult.unknown_key, applyConfigLine(&cfg, "bogus=1"));
    try std.testing.expectEqual(ApplyResult.ignored, applyConfigLine(&cfg, "# comment"));
    try std.testing.expectEqual(ApplyResult.ignored, applyConfigLine(&cfg, "   "));
}
