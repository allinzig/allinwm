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

fn axisIntersects(a_start: u32, a_end: u32, b_start: i64, b_end: i64) bool {
    if (a_end < a_start) return false;
    const s: i64 = @intCast(a_start);
    const e: i64 = @intCast(a_end);
    return s <= b_end and e >= b_start;
}

/// Merge struts from docks that apply to `screen`. Plain `_NET_WM_STRUT`
/// applies to every monitor; partial struts apply only when their edge span
/// intersects this monitor's corresponding axis.
pub fn workAreaPartial(screen: model.Rect, docks: []const model.PartialStrut) model.Rect {
    var merged: Strut = .{};
    if (screen.w == 0 or screen.h == 0) return workArea(screen, merged);
    const sx: i64 = screen.x;
    const sy: i64 = screen.y;
    const ex: i64 = sx + @as(i64, screen.w) - 1;
    const ey: i64 = sy + @as(i64, screen.h) - 1;
    for (docks) |d| {
        if (!d.partial) {
            merged = merged.max(.{ .left = d.left, .right = d.right, .top = d.top, .bottom = d.bottom });
            continue;
        }
        if (d.left > 0 and axisIntersects(d.left_start_y, d.left_end_y, sy, ey)) merged.left = @max(merged.left, d.left);
        if (d.right > 0 and axisIntersects(d.right_start_y, d.right_end_y, sy, ey)) merged.right = @max(merged.right, d.right);
        if (d.top > 0 and axisIntersects(d.top_start_x, d.top_end_x, sx, ex)) merged.top = @max(merged.top, d.top);
        if (d.bottom > 0 and axisIntersects(d.bottom_start_x, d.bottom_end_x, sx, ex)) merged.bottom = @max(merged.bottom, d.bottom);
    }
    return workArea(screen, merged);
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
    has_aspect: bool = false,
    aspect_min_x: i32 = 0,
    aspect_min_y: i32 = 0,
    aspect_max_x: i32 = 0,
    aspect_max_y: i32 = 0,
    win_gravity: u32 = 1, // X11 NorthWest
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
    if (h.has_aspect and nw > 0 and nh > 0) {
        if (h.aspect_min_x > 0 and h.aspect_min_y > 0) {
            const num: i64 = @as(i64, nw) * h.aspect_min_y;
            const den: i64 = @as(i64, nh) * h.aspect_min_x;
            if (num < den) {
                const min_w = @divTrunc(den + h.aspect_min_y - 1, h.aspect_min_y);
                if (min_w <= std.math.maxInt(i32)) nw = @intCast(min_w);
            }
        }
        if (h.aspect_max_x > 0 and h.aspect_max_y > 0) {
            const num: i64 = @as(i64, nw) * h.aspect_max_y;
            const den: i64 = @as(i64, nh) * h.aspect_max_x;
            if (num > den) {
                const max_w = @divTrunc(den, h.aspect_max_y);
                if (max_w >= 1) nw = @intCast(@min(max_w, std.math.maxInt(i32)));
            }
        }
    }
    if (h.has_max) {
        if (h.max_w > 0 and nw > h.max_w) nw = @max(h.min_w, h.max_w);
        if (h.max_h > 0 and nh > h.max_h) nh = @max(h.min_h, h.max_h);
    }
    const max_u16: i32 = @intCast(std.math.maxInt(u16));
    return .{
        .w = @intCast(@min(nw, max_u16)),
        .h = @intCast(@min(nh, max_u16)),
    };
}

/// Apply X11 WM_NORMAL_HINTS win_gravity when resizing `current` to the new
/// outer dimensions. The gravity names the anchor that should stay fixed.
/// Unknown and Static values behave like NorthWest (position unchanged).
pub fn applyGravity(current: model.Rect, new_w: u16, new_h: u16, win_gravity: u32) model.Rect {
    const dw: i32 = @as(i32, current.w) - @as(i32, new_w);
    const dh: i32 = @as(i32, current.h) - @as(i32, new_h);
    var x: i32 = current.x;
    var y: i32 = current.y;
    switch (win_gravity) {
        2, 5, 8 => x += @divTrunc(dw, 2), // North, Center, South
        3, 6, 9 => x += dw, // NorthEast, East, SouthEast
        else => {},
    }
    switch (win_gravity) {
        4, 5, 6 => y += @divTrunc(dh, 2), // West, Center, East
        7, 8, 9 => y += dh, // SouthWest, South, SouthEast
        else => {},
    }
    return .{
        .x = @intCast(std.math.clamp(x, std.math.minInt(i16), std.math.maxInt(i16))),
        .y = @intCast(std.math.clamp(y, std.math.minInt(i16), std.math.maxInt(i16))),
        .w = new_w,
        .h = new_h,
    };
}

test "applyGravity keeps requested anchor fixed on resize" {
    const cur: model.Rect = .{ .x = 100, .y = 100, .w = 400, .h = 300 };
    const nw = applyGravity(cur, 200, 100, 1);
    try std.testing.expectEqual(model.Rect{ .x = 100, .y = 100, .w = 200, .h = 100 }, nw);
    const ne = applyGravity(cur, 200, 100, 3);
    try std.testing.expectEqual(model.Rect{ .x = 300, .y = 100, .w = 200, .h = 100 }, ne);
    const center = applyGravity(cur, 200, 100, 5);
    try std.testing.expectEqual(model.Rect{ .x = 200, .y = 200, .w = 200, .h = 100 }, center);
    const se = applyGravity(cur, 200, 100, 9);
    try std.testing.expectEqual(model.Rect{ .x = 300, .y = 300, .w = 200, .h = 100 }, se);
    const sw = applyGravity(cur, 200, 100, 7);
    try std.testing.expectEqual(model.Rect{ .x = 100, .y = 300, .w = 200, .h = 100 }, sw);
    const south = applyGravity(cur, 200, 100, 8);
    try std.testing.expectEqual(model.Rect{ .x = 200, .y = 300, .w = 200, .h = 100 }, south);
    const static_grav = applyGravity(cur, 200, 100, 10);
    try std.testing.expectEqual(model.Rect{ .x = 100, .y = 100, .w = 200, .h = 100 }, static_grav);
    const unknown = applyGravity(cur, 200, 100, 0);
    try std.testing.expectEqual(model.Rect{ .x = 100, .y = 100, .w = 200, .h = 100 }, unknown);
}

/// Return a rectangle fully inside `bounds` when possible: oversized windows
/// are shrunk to the work area, otherwise off-screen windows are shifted in.
pub fn rescuesRect(bounds: model.Rect, r: model.Rect) model.Rect {
    var w: u32 = @min(r.w, bounds.w);
    var h: u32 = @min(r.h, bounds.h);
    if (w == 0 and bounds.w > 0) w = @min(@as(u32, 1), bounds.w);
    if (h == 0 and bounds.h > 0) h = @min(@as(u32, 1), bounds.h);
    const bx: i32 = bounds.x;
    const by: i32 = bounds.y;
    const bw: i32 = bounds.w;
    const bh: i32 = bounds.h;
    const ww: i32 = @intCast(w);
    const hh: i32 = @intCast(h);
    var x: i32 = r.x;
    var y: i32 = r.y;
    x = if (ww >= bw) bx else std.math.clamp(x, bx, bx + bw - ww);
    y = if (hh >= bh) by else std.math.clamp(y, by, by + bh - hh);
    return .{
        .x = @intCast(std.math.clamp(x, std.math.minInt(i16), std.math.maxInt(i16))),
        .y = @intCast(std.math.clamp(y, std.math.minInt(i16), std.math.maxInt(i16))),
        .w = @intCast(w),
        .h = @intCast(h),
    };
}

/// Focus-stealing prevention. `_NET_ACTIVE_WINDOW` source 2 (pager) is
/// trusted, source 1 (application) needs a user-caused timestamp, and
/// source 0 (old clients) is accepted only when no window has focus.
pub fn allowActivate(source: u32, has_focus: bool, timestamp_user_caused: bool) bool {
    if (!has_focus) return true;
    return switch (source) {
        2 => true,
        1 => timestamp_user_caused,
        else => false,
    };
}

pub const FocusInputMode = enum { input, take_focus, none };

/// ICCCM `WM_HINTS.input` and `WM_TAKE_FOCUS` decide how focus is delivered.
pub fn focusInputMode(input_hint: bool, supports_take_focus: bool) FocusInputMode {
    if (input_hint) return .input;
    if (supports_take_focus) return .take_focus;
    return .none;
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

test "workAreaPartial filters struts by monitor axis span" {
    const left: model.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    const right: model.Rect = .{ .x = 1920, .y = 0, .w = 1920, .h = 1080 };
    const docks = [_]model.PartialStrut{.{ .top = 30, .top_start_x = 0, .top_end_x = 1919, .partial = true }};
    const wl = workAreaPartial(left, &docks);
    const wr = workAreaPartial(right, &docks);
    try std.testing.expectEqual(@as(i16, 30), wl.y);
    try std.testing.expectEqual(@as(u16, 1050), wl.h);
    try std.testing.expectEqual(@as(i16, 0), wr.y);
    try std.testing.expectEqual(@as(u16, 1080), wr.h);
}

test "workAreaPartial applies vertical span only on matching monitor" {
    const top: model.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    const bottom: model.Rect = .{ .x = 0, .y = 1080, .w = 1920, .h = 1080 };
    const docks = [_]model.PartialStrut{.{ .left = 60, .left_start_y = 1080, .left_end_y = 2159, .partial = true }};
    const wt = workAreaPartial(top, &docks);
    const wb = workAreaPartial(bottom, &docks);
    try std.testing.expectEqual(@as(i16, 60), wb.x);
    try std.testing.expectEqual(@as(u16, 1860), wb.w);
    try std.testing.expectEqual(@as(i16, 0), wt.x);
    try std.testing.expectEqual(@as(u16, 1920), wt.w);
}

test "workAreaPartial merges multiple docks and legacy struts" {
    const mon: model.Rect = .{ .x = 0, .y = 0, .w = 1000, .h = 800 };
    const docks = [_]model.PartialStrut{
        .{ .top = 24, .top_start_x = 0, .top_end_x = 499, .partial = true },
        .{ .top = 40, .top_start_x = 400, .top_end_x = 999, .partial = true },
        .{ .left = 20, .partial = false },
    };
    const wa = workAreaPartial(mon, &docks);
    try std.testing.expectEqual(@as(i16, 20), wa.x);
    try std.testing.expectEqual(@as(i16, 40), wa.y);
    try std.testing.expectEqual(@as(u16, 980), wa.w);
    try std.testing.expectEqual(@as(u16, 760), wa.h);
}

test "applySizeHints enforces aspect ratio" {
    const h: SizeHints = .{ .has_aspect = true, .aspect_min_x = 1, .aspect_min_y = 1, .aspect_max_x = 2, .aspect_max_y = 1 };
    const too_wide = applySizeHints(h, 800, 200);
    try std.testing.expectEqual(@as(u16, 400), too_wide.w);
    try std.testing.expectEqual(@as(u16, 200), too_wide.h);
    const too_narrow = applySizeHints(h, 100, 300);
    try std.testing.expectEqual(@as(u16, 300), too_narrow.w);
    try std.testing.expectEqual(@as(u16, 300), too_narrow.h);
}

test "applySizeHints enforces non-unit minimum aspect ratio" {
    const h: SizeHints = .{ .has_aspect = true, .aspect_min_x = 4, .aspect_min_y = 3 };
    const r = applySizeHints(h, 100, 300);
    try std.testing.expectEqual(@as(u16, 400), r.w);
    try std.testing.expectEqual(@as(u16, 300), r.h);
}

test "applySizeHints ignores malformed aspect and re-applies max" {
    const malformed: SizeHints = .{ .has_aspect = true, .aspect_min_x = 1, .aspect_min_y = 0 };
    const unchanged = applySizeHints(malformed, 300, 200);
    try std.testing.expectEqual(@as(u16, 300), unchanged.w);
    try std.testing.expectEqual(@as(u16, 200), unchanged.h);
    const limited: SizeHints = .{ .has_aspect = true, .aspect_min_x = 1, .aspect_min_y = 1, .max_w = 150, .max_h = 150, .has_max = true };
    const r = applySizeHints(limited, 100, 400);
    try std.testing.expectEqual(@as(u16, 150), r.w);
    try std.testing.expectEqual(@as(u16, 150), r.h);
}

test "rescuesRect shifts offscreen and shrinks oversized windows" {
    const bounds: model.Rect = .{ .x = 0, .y = 24, .w = 1024, .h = 576 };
    const off = rescuesRect(bounds, .{ .x = 1100, .y = 700, .w = 300, .h = 200 });
    try std.testing.expectEqual(model.Rect{ .x = 724, .y = 400, .w = 300, .h = 200 }, off);
    const huge = rescuesRect(bounds, .{ .x = -50, .y = 0, .w = 2000, .h = 900 });
    try std.testing.expectEqual(model.Rect{ .x = 0, .y = 24, .w = 1024, .h = 576 }, huge);
    const inside = rescuesRect(bounds, .{ .x = 10, .y = 50, .w = 100, .h = 100 });
    try std.testing.expectEqual(model.Rect{ .x = 10, .y = 50, .w = 100, .h = 100 }, inside);
}

test "allowActivate focus stealing policy" {
    try std.testing.expect(allowActivate(0, false, false));
    try std.testing.expect(!allowActivate(0, true, true));
    try std.testing.expect(allowActivate(2, true, false));
    try std.testing.expect(allowActivate(1, true, true));
    try std.testing.expect(!allowActivate(1, true, false));
}

test "focusInputMode follows WM_HINTS and WM_TAKE_FOCUS" {
    try std.testing.expectEqual(FocusInputMode.input, focusInputMode(true, false));
    try std.testing.expectEqual(FocusInputMode.take_focus, focusInputMode(false, true));
    try std.testing.expectEqual(FocusInputMode.none, focusInputMode(false, false));
}

pub const Placement = struct {
    frame: model.Rect,
    client_rel: model.Rect,
    client_root: model.Rect,
};

/// Convert a canonical outer window rectangle into frame and client geometry.
/// For framed windows, `outer` is the outer frame rectangle (including titlebar).
/// For unframed windows, `outer` is the client rectangle.
/// A fullscreen framed window fills the full outer rectangle with the client, hiding decorations.
pub fn placement(outer: model.Rect, framed: bool, fullscreen: bool, title_h: u16) Placement {
    if (!framed) {
        return .{ .frame = outer, .client_rel = outer, .client_root = outer };
    }
    if (fullscreen) {
        return .{
            .frame = outer,
            .client_rel = .{ .x = 0, .y = 0, .w = outer.w, .h = outer.h },
            .client_root = outer,
        };
    }
    const min_h: u32 = @as(u32, title_h) + 1;
    const wanted_h: u32 = @max(@as(u32, outer.h), min_h);
    const frame_h: u16 = @intCast(@min(wanted_h, std.math.maxInt(u16)));
    const title: u16 = @min(title_h, frame_h - 1);
    const client_h: u16 = frame_h - title;
    const client_y: i32 = @as(i32, outer.y) + @as(i32, title);
    const client_y_i16: i16 = @intCast(std.math.clamp(client_y, std.math.minInt(i16), std.math.maxInt(i16)));
    return .{
        .frame = .{ .x = outer.x, .y = outer.y, .w = outer.w, .h = frame_h },
        .client_rel = .{ .x = 0, .y = @intCast(title), .w = outer.w, .h = client_h },
        .client_root = .{ .x = outer.x, .y = client_y_i16, .w = outer.w, .h = client_h },
    };
}

test "placement normal framed uses outer frame rect" {
    const outer: model.Rect = .{ .x = 10, .y = 20, .w = 400, .h = 300 };
    const p = placement(outer, true, false, 20);
    try std.testing.expectEqual(outer, p.frame);
    try std.testing.expectEqual(model.Rect{ .x = 0, .y = 20, .w = 400, .h = 280 }, p.client_rel);
    try std.testing.expectEqual(model.Rect{ .x = 10, .y = 40, .w = 400, .h = 280 }, p.client_root);
}

test "placement unframed uses client rect" {
    const outer: model.Rect = .{ .x = 10, .y = 20, .w = 400, .h = 300 };
    const p = placement(outer, false, false, 20);
    try std.testing.expectEqual(outer, p.frame);
    try std.testing.expectEqual(outer, p.client_root);
}

test "placement maximize frame fits work area exactly" {
    const wa: model.Rect = .{ .x = 0, .y = 24, .w = 1280, .h = 696 };
    const framed = placement(wa, true, false, 20);
    try std.testing.expectEqual(wa, framed.frame);
    try std.testing.expectEqual(@as(u16, 696 - 20), framed.client_rel.h);
    const unframed = placement(wa, false, false, 20);
    try std.testing.expectEqual(wa, unframed.frame);
    try std.testing.expectEqual(wa, unframed.client_root);
}

test "placement fullscreen frame fits monitor and client fills it" {
    const mon: model.Rect = .{ .x = 0, .y = 0, .w = 1280, .h = 720 };
    const p = placement(mon, true, true, 20);
    try std.testing.expectEqual(mon, p.frame);
    try std.testing.expectEqual(model.Rect{ .x = 0, .y = 0, .w = 1280, .h = 720 }, p.client_rel);
}

test "placement restore round-trips outer rect" {
    const outer: model.Rect = .{ .x = 50, .y = 60, .w = 800, .h = 600 };
    const normal = placement(outer, true, false, 20);
    const restored = placement(normal.frame, true, false, 20);
    try std.testing.expectEqual(outer, restored.frame);
    try std.testing.expectEqual(normal.client_rel, restored.client_rel);
}

test "placement clamps tiny framed height safely" {
    const outer: model.Rect = .{ .x = 0, .y = 0, .w = 100, .h = 10 };
    const p = placement(outer, true, false, 20);
    try std.testing.expectEqual(@as(u16, 21), p.frame.h);
    try std.testing.expectEqual(@as(u16, 1), p.client_rel.h);
    try std.testing.expectEqual(@as(i16, 20), p.client_rel.y);
}

pub const WindowPos = struct {
    x: i16,
    y: i16,
};

/// Place a transient window centered over `anchor` when known, otherwise
/// centered in `bounds`, then clamp the whole window inside `bounds`.
pub fn dialogPosition(anchor: ?model.Rect, win_w: u16, win_h: u16, bounds: model.Rect) WindowPos {
    const w: i32 = win_w;
    const h: i32 = win_h;
    const bx: i32 = bounds.x;
    const by: i32 = bounds.y;
    const bw: i32 = bounds.w;
    const bh: i32 = bounds.h;
    const ref = anchor orelse bounds;
    var x: i32 = @as(i32, ref.x) + @divTrunc(@as(i32, ref.w) - w, 2);
    var y: i32 = @as(i32, ref.y) + @divTrunc(@as(i32, ref.h) - h, 2);
    x = if (w >= bw) bx else std.math.clamp(x, bx, bx + bw - w);
    y = if (h >= bh) by else std.math.clamp(y, by, by + bh - h);
    return .{
        .x = @intCast(std.math.clamp(x, std.math.minInt(i16), std.math.maxInt(i16))),
        .y = @intCast(std.math.clamp(y, std.math.minInt(i16), std.math.maxInt(i16))),
    };
}

test "dialogPosition centers over parent" {
    const parent: model.Rect = .{ .x = 100, .y = 100, .w = 400, .h = 300 };
    const bounds: model.Rect = .{ .x = 0, .y = 24, .w = 1024, .h = 576 };
    const p = dialogPosition(parent, 200, 120, bounds);
    try std.testing.expectEqual(@as(i16, 200), p.x);
    try std.testing.expectEqual(@as(i16, 190), p.y);
}

test "dialogPosition clamps to work area edges" {
    const bounds: model.Rect = .{ .x = 0, .y = 24, .w = 1024, .h = 576 };
    const left = dialogPosition(.{ .x = 0, .y = 0, .w = 100, .h = 100 }, 300, 200, bounds);
    try std.testing.expectEqual(@as(i16, 0), left.x);
    try std.testing.expectEqual(@as(i16, 24), left.y);
    const right = dialogPosition(.{ .x = 924, .y = 500, .w = 100, .h = 100 }, 300, 200, bounds);
    try std.testing.expectEqual(@as(i16, 724), right.x);
    try std.testing.expectEqual(@as(i16, 400), right.y);
}

test "dialogPosition centers missing parent in work area" {
    const bounds: model.Rect = .{ .x = 0, .y = 24, .w = 1024, .h = 576 };
    const p = dialogPosition(null, 200, 100, bounds);
    try std.testing.expectEqual(@as(i16, 412), p.x);
    try std.testing.expectEqual(@as(i16, 262), p.y);
}

test "dialogPosition aligns oversized window to work area origin" {
    const bounds: model.Rect = .{ .x = 10, .y = 30, .w = 800, .h = 500 };
    const p = dialogPosition(.{ .x = 100, .y = 100, .w = 300, .h = 200 }, 900, 600, bounds);
    try std.testing.expectEqual(@as(i16, 10), p.x);
    try std.testing.expectEqual(@as(i16, 30), p.y);
}
