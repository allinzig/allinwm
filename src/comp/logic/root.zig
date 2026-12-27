const std = @import("std");

pub const Spring = struct {
    value: f32 = 0,
    velocity: f32 = 0,
    target: f32 = 1,

    // stiffness/damping tuned for ~60fps feel; dt in seconds.
    pub fn step(self: *Spring, dt: f32) void {
        const stiffness: f32 = 200.0;
        const damping: f32 = 26.0;
        const displacement = self.value - self.target;
        const spring_force = -stiffness * displacement;
        const damp_force = -damping * self.velocity;
        const accel = spring_force + damp_force;
        self.velocity += accel * dt;
        self.value += self.velocity * dt;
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

test "spring settles to target" {
    var s: Spring = .{ .value = 0, .velocity = 0, .target = 1 };
    var i: usize = 0;
    while (i < 240) : (i += 1) s.step(1.0 / 60.0);
    try std.testing.expect(s.done());
    try std.testing.expect(@abs(s.value - 1.0) < 0.01);
}

test "clamp01" {
    try std.testing.expectEqual(@as(f32, 0), clamp01(-1));
    try std.testing.expectEqual(@as(f32, 1), clamp01(2));
    try std.testing.expectEqual(@as(f32, 0.5), clamp01(0.5));
}
