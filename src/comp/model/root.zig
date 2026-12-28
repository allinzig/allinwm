const std = @import("std");

pub const Win = struct {
    id: u32 = 0,
    pixmap: u32 = 0,
    damage: u32 = 0,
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
    // shortcut: fixed cap; upgrade to dynamic list if >256 windows is a real case.
    items: [256]Win = undefined,
    len: usize = 0,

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
        if (self.len >= self.items.len) return false;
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

    pub fn moveAbove(self: *Stack, id: u32, above: u32) void {
        const i = self.indexOf(id) orelse return;
        const w = self.items[i];
        var j: usize = i;
        while (j + 1 < self.len) : (j += 1) {
            self.items[j] = self.items[j + 1];
        }
        self.len -= 1;
        if (above == 0) {
            if (self.len < self.items.len) {
                self.items[self.len] = w;
                self.len += 1;
            }
            return;
        }
        const pos = self.indexOf(above);
        const insert_at = if (pos) |p| @min(p + 1, self.len) else self.len;
        if (self.len >= self.items.len) return;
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
            if (w.anim_closing) return true;
            if (@abs(w.anim_alpha - 1.0) > 0.01) return true;
            if (@abs(w.anim_scale - 1.0) > 0.01) return true;
        }
        return false;
    }
};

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
