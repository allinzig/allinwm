const std = @import("std");

pub const Win = struct {
    id: u32 = 0,
    pixmap: u32 = 0,
    damage: u32 = 0,
    child_dmg: [8]u32 = [_]u32{0} ** 8,
    child_dmg_len: u8 = 0,
    tex: u32 = 0,
    x: i16 = 0,
    y: i16 = 0,
    w: u16 = 0,
    h: u16 = 0,
    border_w: u16 = 0,
    mapped: bool = false,
    override_redirect: bool = false,
    damaged: bool = true,
    argb: bool = false,
    opacity: u32 = 0xFFFFFFFF, // _NET_WM_WINDOW_OPACITY
    // hints / kind
    corner_radius: f32 = 8.0,
    blur: bool = false,
    is_dock: bool = false,
    is_desktop: bool = false,
    is_fullscreen: bool = false,
    unredirected: bool = false,
    // animation
    anim_alpha: f32 = 0.0,
    anim_scale: f32 = 0.92,
    anim_alpha_vel: f32 = 0.0,
    anim_scale_vel: f32 = 0.0,
    anim_closing: bool = false,
};

pub const Stack = struct {
    items: []Win = &.{},
    len: usize = 0,
    allocator: std.mem.Allocator = std.heap.page_allocator,

    pub fn deinit(self: *Stack) void {
        if (self.items.len > 0) self.allocator.free(self.items);
        self.items = &.{};
        self.len = 0;
    }

    fn ensureCapacity(self: *Stack, needed: usize) !void {
        if (self.items.len >= needed) return;
        const new_cap: usize = @max(needed, @max(@as(usize, 16), self.items.len * 2));
        const new_items = try self.allocator.alloc(Win, new_cap);
        if (self.len > 0) @memcpy(new_items[0..self.len], self.items[0..self.len]);
        if (self.items.len > 0) self.allocator.free(self.items);
        self.items = new_items;
    }

    pub fn indexOf(self: *const Stack, id: u32) ?usize {
        for (self.items[0..self.len], 0..) |w, i| {
            if (w.id == id) return i;
        }
        return null;
    }

    pub fn get(self: *const Stack, id: u32) ?*const Win {
        const i = self.indexOf(id) orelse return null;
        return &self.items[i];
    }

    pub fn getMut(self: *Stack, id: u32) ?*Win {
        const i = self.indexOf(id) orelse return null;
        return &self.items[i];
    }

    pub fn add(self: *Stack, w: Win) bool {
        if (self.indexOf(w.id) != null) return false;
        self.ensureCapacity(self.len + 1) catch return false;
        self.items[self.len] = w;
        self.len += 1;
        return true;
    }

    pub fn remove(self: *Stack, id: u32) ?Win {
        const i = self.indexOf(id) orelse return null;
        const removed = self.items[i];
        var j: usize = i;
        while (j + 1 < self.len) : (j += 1) {
            self.items[j] = self.items[j + 1];
        }
        self.len -= 1;
        return removed;
    }

    pub fn moveToTop(self: *Stack, id: u32) void {
        const i = self.indexOf(id) orelse return;
        const w = self.items[i];
        var j: usize = i;
        while (j + 1 < self.len) : (j += 1) {
            self.items[j] = self.items[j + 1];
        }
        self.items[self.len - 1] = w;
    }

    pub fn moveToBottom(self: *Stack, id: u32) void {
        const i = self.indexOf(id) orelse return;
        const w = self.items[i];
        var j: usize = i;
        while (j > 0) : (j -= 1) {
            self.items[j] = self.items[j - 1];
        }
        self.items[0] = w;
    }

    pub fn moveAbove(self: *Stack, id: u32, above: u32) void {
        if (above == id) return;
        const i = self.indexOf(id) orelse return;
        const w = self.items[i];
        var j: usize = i;
        while (j + 1 < self.len) : (j += 1) {
            self.items[j] = self.items[j + 1];
        }
        self.len -= 1;
        // above == 0 (XCB_NONE): place at bottom of stack.
        if (above == 0) {
            self.ensureCapacity(self.len + 1) catch {
                // Restore at original position on OOM.
                var r: usize = self.len;
                while (r > i) : (r -= 1) {
                    self.items[r] = self.items[r - 1];
                }
                const restore_at = @min(i, self.len);
                self.items[restore_at] = w;
                self.len += 1;
                return;
            };
            var k: usize = self.len;
            while (k > 0) : (k -= 1) {
                self.items[k] = self.items[k - 1];
            }
            self.items[0] = w;
            self.len += 1;
            return;
        }
        const pos = self.indexOf(above);
        if (pos == null) {
            // Missing sibling: no-op, restore original order.
            var r: usize = self.len;
            while (r > i) : (r -= 1) {
                self.items[r] = self.items[r - 1];
            }
            const restore_at = @min(i, self.len);
            self.items[restore_at] = w;
            self.len += 1;
            return;
        }
        const insert_at = @min(pos.? + 1, self.len);
        self.ensureCapacity(self.len + 1) catch {
            // Restore at original position on OOM.
            var r: usize = self.len;
            while (r > i) : (r -= 1) {
                self.items[r] = self.items[r - 1];
            }
            const restore_at = @min(i, self.len);
            self.items[restore_at] = w;
            self.len += 1;
            return;
        };
        var k: usize = self.len;
        while (k > insert_at) : (k -= 1) {
            self.items[k] = self.items[k - 1];
        }
        self.items[insert_at] = w;
        self.len += 1;
    }

    pub fn markAllDamaged(self: *Stack) void {
        for (self.items[0..self.len]) |*w| w.damaged = true;
    }

    pub fn anyAnimating(self: *const Stack) bool {
        for (self.items[0..self.len]) |w| {
            if (!w.mapped and !w.anim_closing) continue;
            if (w.anim_closing) return true;
            if (@abs(w.anim_alpha - 1.0) > 0.001) return true;
            if (@abs(w.anim_scale - 1.0) > 0.001) return true;
            if (@abs(w.anim_alpha_vel) > 0.01) return true;
            if (@abs(w.anim_scale_vel) > 0.01) return true;
        }
        return false;
    }
};

pub const FrameStats = struct {
    frames_painted: u64 = 0,
    anim_frames: u64 = 0,
    idle_no_paint_wakes: u64 = 0,

    frame_ms_total: f64 = 0,
    frame_ms_min: f64 = 0,
    frame_ms_max: f64 = 0,
    paint_ms_total: f64 = 0,
    paint_ms_min: f64 = 0,
    paint_ms_max: f64 = 0,
    latency_ms_total: f64 = 0,
    latency_ms_min: f64 = 0,
    latency_ms_max: f64 = 0,
    latency_samples: u64 = 0,

    pub fn reset(self: *FrameStats) void {
        self.* = .{};
    }

    pub fn recordPaint(self: *FrameStats, frame_ms: f64, paint_ms: f64, animating: bool) void {
        self.frames_painted += 1;
        if (animating) self.anim_frames += 1;
        recordSample(&self.frame_ms_total, &self.frame_ms_min, &self.frame_ms_max, self.frames_painted, frame_ms);
        recordSample(&self.paint_ms_total, &self.paint_ms_min, &self.paint_ms_max, self.frames_painted, paint_ms);
    }

    pub fn recordLatency(self: *FrameStats, latency_ms: f64) void {
        self.latency_samples += 1;
        recordSample(&self.latency_ms_total, &self.latency_ms_min, &self.latency_ms_max, self.latency_samples, latency_ms);
    }

    pub fn recordIdleNoPaintWake(self: *FrameStats) void {
        self.idle_no_paint_wakes += 1;
    }

    pub fn avg(total: f64, count: u64) f64 {
        if (count == 0) return 0;
        return total / @as(f64, @floatFromInt(count));
    }
};

fn recordSample(total: *f64, min_v: *f64, max_v: *f64, count: u64, value: f64) void {
    total.* += value;
    if (count == 1 or value < min_v.*) min_v.* = value;
    if (count == 1 or value > max_v.*) max_v.* = value;
}

test "Stack add/remove/move" {
    var s: Stack = .{};
    try std.testing.expect(s.add(.{ .id = 1 }));
    try std.testing.expect(s.add(.{ .id = 2 }));
    try std.testing.expect(s.add(.{ .id = 3 }));
    try std.testing.expectEqual(@as(usize, 3), s.len);
    s.moveToTop(1);
    try std.testing.expectEqual(@as(u32, 2), s.items[0].id);
    try std.testing.expectEqual(@as(u32, 1), s.items[2].id);
    s.moveAbove(2, 1); // 3,1,2
    try std.testing.expectEqual(@as(u32, 3), s.items[0].id);
    try std.testing.expectEqual(@as(u32, 1), s.items[1].id);
    try std.testing.expectEqual(@as(u32, 2), s.items[2].id);
    const r = s.remove(1).?;
    try std.testing.expectEqual(@as(u32, 1), r.id);
    try std.testing.expectEqual(@as(usize, 2), s.len);
}

test "Stack moveToBottom and moveAbove edge cases" {
    var s: Stack = .{};
    try std.testing.expect(s.add(.{ .id = 10 }));
    try std.testing.expect(s.add(.{ .id = 20 }));
    try std.testing.expect(s.add(.{ .id = 30 }));

    s.moveToBottom(30);
    try std.testing.expectEqual(@as(u32, 30), s.items[0].id);
    try std.testing.expectEqual(@as(u32, 10), s.items[1].id);
    try std.testing.expectEqual(@as(u32, 20), s.items[2].id);

    // above == 0 means bottom (XCB sibling None).
    s.moveAbove(20, 0);
    try std.testing.expectEqual(@as(u32, 20), s.items[0].id);
    try std.testing.expectEqual(@as(u32, 30), s.items[1].id);
    try std.testing.expectEqual(@as(u32, 10), s.items[2].id);

    // missing sibling: no-op, preserve order.
    s.moveAbove(30, 999);
    try std.testing.expectEqual(@as(u32, 20), s.items[0].id);
    try std.testing.expectEqual(@as(u32, 30), s.items[1].id);
    try std.testing.expectEqual(@as(u32, 10), s.items[2].id);

    // self sibling: no-op.
    s.moveAbove(30, 30);
    try std.testing.expectEqual(@as(u32, 20), s.items[0].id);
    try std.testing.expectEqual(@as(u32, 30), s.items[1].id);
    try std.testing.expectEqual(@as(u32, 10), s.items[2].id);
}

test "anyAnimating skips unmapped non-closing and respects velocity" {
    var s: Stack = .{};
    // unmapped, non-closing, not settled -> should not animate
    try std.testing.expect(s.add(.{ .id = 1, .mapped = false, .anim_closing = false, .anim_alpha = 0.5, .anim_scale = 0.8 }));
    try std.testing.expect(!s.anyAnimating());

    // closing (even if unmapped) -> animate
    var s2: Stack = .{};
    try std.testing.expect(s2.add(.{ .id = 2, .mapped = false, .anim_closing = true, .anim_alpha = 0.0, .anim_scale = 1.0 }));
    try std.testing.expect(s2.anyAnimating());

    // mapped, settled values but residual velocity -> animate
    var s3: Stack = .{};
    try std.testing.expect(s3.add(.{ .id = 3, .mapped = true, .anim_closing = false, .anim_alpha = 1.0, .anim_scale = 1.0, .anim_alpha_vel = 0.02, .anim_scale_vel = 0.0 }));
    try std.testing.expect(s3.anyAnimating());

    // mapped, fully settled -> not animating
    var s4: Stack = .{};
    try std.testing.expect(s4.add(.{ .id = 4, .mapped = true, .anim_closing = false, .anim_alpha = 1.0, .anim_scale = 1.0, .anim_alpha_vel = 0.0, .anim_scale_vel = 0.0 }));
    try std.testing.expect(!s4.anyAnimating());
}

test "FrameStats records paint/latency/idle" {
    var st: FrameStats = .{};
    st.recordPaint(16.0, 2.0, true);
    st.recordPaint(8.0, 4.0, false);
    st.recordLatency(5.0);
    st.recordLatency(1.0);
    st.recordIdleNoPaintWake();
    try std.testing.expectEqual(@as(u64, 2), st.frames_painted);
    try std.testing.expectEqual(@as(u64, 1), st.anim_frames);
    try std.testing.expectEqual(@as(u64, 1), st.idle_no_paint_wakes);
    try std.testing.expectEqual(@as(u64, 2), st.latency_samples);
    try std.testing.expect(@abs(st.frame_ms_min - 8.0) < 0.001);
    try std.testing.expect(@abs(st.frame_ms_max - 16.0) < 0.001);
    try std.testing.expect(@abs(FrameStats.avg(st.paint_ms_total, st.frames_painted) - 3.0) < 0.001);
    try std.testing.expect(@abs(FrameStats.avg(st.latency_ms_total, st.latency_samples) - 3.0) < 0.001);
    st.reset();
    try std.testing.expectEqual(@as(u64, 0), st.frames_painted);
    try std.testing.expectEqual(@as(u64, 0), st.latency_samples);
}
