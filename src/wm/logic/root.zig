const std = @import("std");
const model = @import("model");

pub fn clampSize(value: u16, min: u16) u16 {
    return if (value < min) min else value;
}

pub const Strut = struct {
    left: u32 = 0,
    right: u32 = 0,
    top: u32 = 0,
    bottom: u32 = 0,

    pub fn max(self: Strut, other: Strut) Strut {
        return .{
            .left = @max(self.left, other.left),
            .right = @max(self.right, other.right),
            .top = @max(self.top, other.top),
            .bottom = @max(self.bottom, other.bottom),
        };
    }
};

/// Parse _NET_WM_STRUT_PARTIAL (12 cardinals) or _NET_WM_STRUT (4 cardinals).
/// Values are [left, right, top, bottom, ...]; extra partial fields ignored for basic workarea.
pub fn strutFromValues(vals: []align(1) const u32) Strut {
    if (vals.len < 4) return .{};
    return .{
        .left = vals[0],
        .right = vals[1],
        .top = vals[2],
        .bottom = vals[3],
    };
}

pub fn workArea(screen: model.Rect, strut: Strut) model.Rect {
    const sw: i32 = screen.w;
    const sh: i32 = screen.h;
    const left: i32 = @intCast(@min(strut.left, @as(u32, screen.w)));
    const right: i32 = @intCast(@min(strut.right, @as(u32, @max(0, sw - left))));
    const top: i32 = @intCast(@min(strut.top, @as(u32, screen.h)));
    const bottom: i32 = @intCast(@min(strut.bottom, @as(u32, @max(0, sh - top))));
    const w: i32 = @max(0, sw - left - right);
    const h: i32 = @max(0, sh - top - bottom);
    const x: i32 = std.math.clamp(@as(i32, screen.x) + left, std.math.minInt(i16), std.math.maxInt(i16));
    const y: i32 = std.math.clamp(@as(i32, screen.y) + top, std.math.minInt(i16), std.math.maxInt(i16));
    return .{
        .x = @intCast(x),
        .y = @intCast(y),
        .w = @intCast(@min(w, std.math.maxInt(u16))),
        .h = @intCast(@min(h, std.math.maxInt(u16))),
    };
}

pub const SizeHints = struct {
    min_w: i32 = 1,
    min_h: i32 = 1,
    max_w: i32 = 0,
    max_h: i32 = 0,
    base_w: i32 = 0,
    base_h: i32 = 0,
    inc_w: i32 = 1,
    inc_h: i32 = 1,
    has_max: bool = false,
    has_base: bool = false,
};

pub fn applySizeHints(h: SizeHints, w: i32, ht: i32) struct { w: u16, h: u16 } {
    var nw = w;
    var nh = ht;
    if (h.has_max) {
        if (h.max_w > 0 and nw > h.max_w) nw = h.max_w;
        if (h.max_h > 0 and nh > h.max_h) nh = h.max_h;
    }
    if (nw < h.min_w) nw = h.min_w;
    if (nh < h.min_h) nh = h.min_h;
    if (h.inc_w > 1) nw = h.base_w + @divTrunc(nw - h.base_w, h.inc_w) * h.inc_w;
    if (h.inc_h > 1) nh = h.base_h + @divTrunc(nh - h.base_h, h.inc_h) * h.inc_h;
    if (nw < h.min_w) nw = h.min_w;
    if (nh < h.min_h) nh = h.min_h;
    if (h.has_max) {
        if (h.max_w > 0 and nw > h.max_w) nw = @max(h.min_w, h.max_w);
        if (h.max_h > 0 and nh > h.max_h) nh = @max(h.min_h, h.max_h);
    }
    if (nw < 1) nw = 1;
    if (nh < 1) nh = 1;
    const max_u16: i32 = @intCast(std.math.maxInt(u16));
    return .{
        .w = @intCast(@min(nw, max_u16)),
        .h = @intCast(@min(nh, max_u16)),
    };
}

test "clampSize enforces minimum" {
    try std.testing.expectEqual(@as(u16, 200), clampSize(100, 200));
    try std.testing.expectEqual(@as(u16, 300), clampSize(300, 200));
}

test "model import wired" {
    const r: model.Rect = .{ .w = 1, .h = 1 };
    try std.testing.expect(r.contains(0, 0));
}

test "workArea subtracts struts" {
    const screen: model.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    const wa = workArea(screen, .{ .top = 24, .bottom = 48 });
    try std.testing.expectEqual(@as(i16, 0), wa.x);
    try std.testing.expectEqual(@as(i16, 24), wa.y);
    try std.testing.expectEqual(@as(u16, 1920), wa.w);
    try std.testing.expectEqual(@as(u16, 1008), wa.h);
}

test "strutFromValues handles partial and short" {
    const partial = [_]u32{ 0, 0, 24, 48, 0, 1919, 0, 0, 0, 0, 0, 1919 };
    const s = strutFromValues(&partial);
    try std.testing.expectEqual(@as(u32, 24), s.top);
    try std.testing.expectEqual(@as(u32, 48), s.bottom);
    try std.testing.expectEqual(Strut{}, strutFromValues(&[_]u32{ 1, 2 }));
}

test "workArea clamps oversized struts" {
    const screen: model.Rect = .{ .x = 0, .y = 0, .w = 800, .h = 600 };
    const wa = workArea(screen, .{ .left = 900, .top = 700 });
    try std.testing.expectEqual(@as(u16, 0), wa.w);
    try std.testing.expectEqual(@as(u16, 0), wa.h);
}

test "workArea clamps per monitor" {
    const left: model.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    const right: model.Rect = .{ .x = 1920, .y = 0, .w = 1920, .h = 1080 };
    const strut: Strut = .{ .top = 24 }; // e.g. top panel spans full width
    const wa_l = workArea(left, strut);
    const wa_r = workArea(right, strut);
    try std.testing.expectEqual(@as(i16, 0), wa_l.x);
    try std.testing.expectEqual(@as(i16, 24), wa_l.y);
    try std.testing.expectEqual(@as(u16, 1056), wa_l.h);
    try std.testing.expectEqual(@as(i16, 1920), wa_r.x);
    try std.testing.expectEqual(@as(i16, 24), wa_r.y);
    try std.testing.expectEqual(@as(u16, 1056), wa_r.h);
}

test "applySizeHints respects resize increments" {
    const h: SizeHints = .{ .base_w = 4, .base_h = 8, .inc_w = 7, .inc_h = 14, .min_w = 11, .min_h = 22, .has_base = true };
    const r = applySizeHints(h, 800, 600);
    try std.testing.expectEqual(@as(u16, 795), r.w);
    try std.testing.expectEqual(@as(u16, 596), r.h);
}

test "applySizeHints enforces max after rounding and per axis" {
    const h: SizeHints = .{ .base_w = 4, .base_h = 8, .inc_w = 7, .inc_h = 14, .max_w = 100, .max_h = 0, .has_max = true };
    const r = applySizeHints(h, 500, 500);
    try std.testing.expectEqual(@as(u16, 95), r.w);
    try std.testing.expectEqual(@as(u16, 498), r.h);
}
