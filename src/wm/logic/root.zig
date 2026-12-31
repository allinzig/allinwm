const std = @import("std");
const model = @import("model");

pub const config = @import("config.zig");
pub const toml = @import("toml.zig");
pub const restart = @import("restart.zig");
pub const layout = @import("layout.zig");


pub fn clampSize(value: u16, min: u16) u16 {
    return if (value < min) min else value;
}

pub const SpawnPos = struct { x: i16, y: i16 };

pub fn centeredPlacement(wa: model.Rect, outer_w: u16, outer_h: u16) SpawnPos {
    const w: i32 = @intCast(outer_w);
    const h: i32 = @intCast(outer_h);
    const x = @as(i32, wa.x) + @divTrunc(@max(0, @as(i32, wa.w) - w), 2);
    const y = @as(i32, wa.y) + @divTrunc(@max(0, @as(i32, wa.h) - h), 2);
    return .{
        .x = @intCast(std.math.clamp(x, std.math.minInt(i16), std.math.maxInt(i16))),
        .y = @intCast(std.math.clamp(y, std.math.minInt(i16), std.math.maxInt(i16))),
    };
}

pub fn cascadedPlacement(base: SpawnPos, index: usize, step: i16, wa: model.Rect, outer_w: u16, outer_h: u16) SpawnPos {
    const off: i32 = @as(i32, @intCast(step)) * @as(i32, @intCast(@min(index, 32)));
    const max_x = @as(i32, wa.x) + @max(0, @as(i32, wa.w) - @as(i32, @intCast(outer_w)));
    const max_y = @as(i32, wa.y) + @max(0, @as(i32, wa.h) - @as(i32, @intCast(outer_h)));
    const x = std.math.clamp(@as(i32, base.x) + off, @as(i32, wa.x), max_x);
    const y = std.math.clamp(@as(i32, base.y) + off, @as(i32, wa.y), max_y);
    return .{
        .x = @intCast(std.math.clamp(x, std.math.minInt(i16), std.math.maxInt(i16))),
        .y = @intCast(std.math.clamp(y, std.math.minInt(i16), std.math.maxInt(i16))),
    };
}

pub fn shouldCascade(existing: SpawnPos, candidate: SpawnPos) bool {
    return existing.x == candidate.x and existing.y == candidate.y;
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

/// Parse `_NET_WM_STRUT_PARTIAL` (12 cardinals) or legacy `_NET_WM_STRUT` (4).
/// Short/malformed values return an empty strut instead of reading out of bounds.
pub fn partialStrutFromValues(vals: []align(1) const u32) model.PartialStrut {
    if (vals.len < 4) return .{};
    if (vals.len < 12) {
        return .{ .left = vals[0], .right = vals[1], .top = vals[2], .bottom = vals[3], .partial = false };
    }
    return .{
        .left = vals[0],
        .right = vals[1],
        .top = vals[2],
        .bottom = vals[3],
        .left_start_y = vals[4],
        .left_end_y = vals[5],
        .right_start_y = vals[6],
        .right_end_y = vals[7],
        .top_start_x = vals[8],
        .top_end_x = vals[9],
        .bottom_start_x = vals[10],
        .bottom_end_x = vals[11],
        .partial = true,
    };
}

fn axisIntersects(a_start: u32, a_end: u32, b_start: i64, b_end: i64) bool {
    if (a_end < a_start) return false;
    const s: i64 = @intCast(a_start);
    const e: i64 = @intCast(a_end);
    return s <= b_end and e >= b_start;
}

fn overlapStart(edge: u32, root_start: i64, screen_start: i64, screen_end: i64) u32 {
    if (edge == 0) return 0;
    const reserve_end: i64 = root_start + @as(i64, edge);
    const lo = @max(root_start, screen_start);
    const hi = @min(reserve_end, screen_end);
    if (hi <= lo) return 0;
    const ov = hi - lo;
    return @intCast(@min(ov, @as(i64, std.math.maxInt(u32))));
}

fn overlapEnd(edge: u32, root_end: i64, screen_start: i64, screen_end: i64) u32 {
    if (edge == 0) return 0;
    const reserve_start: i64 = root_end - @as(i64, edge);
    const lo = @max(reserve_start, screen_start);
    const hi = @min(root_end, screen_end);
    if (hi <= lo) return 0;
    const ov = hi - lo;
    return @intCast(@min(ov, @as(i64, std.math.maxInt(u32))));
}

/// Merge struts from docks that apply to `screen`. Plain `_NET_WM_STRUT`
/// applies to every monitor; partial struts apply only when their edge span
/// intersects this monitor's corresponding axis. Root-edge strut thickness is
/// intersected with the monitor so a strut on one monitor does not bleed into a
/// neighbor.
pub fn workAreaPartial(root: model.Rect, screen: model.Rect, docks: []const model.PartialStrut) model.Rect {
    var merged: Strut = .{};
    if (screen.w == 0 or screen.h == 0) return workArea(screen, merged);
    const ref = if (root.w == 0 or root.h == 0) screen else root;
    const sx: i64 = screen.x;
    const sy: i64 = screen.y;
    const sx_end: i64 = sx + @as(i64, screen.w);
    const sy_end: i64 = sy + @as(i64, screen.h);
    const rx: i64 = ref.x;
    const ry: i64 = ref.y;
    const rx_end: i64 = rx + @as(i64, ref.w);
    const ry_end: i64 = ry + @as(i64, ref.h);
    for (docks) |d| {
        if (!d.partial) {
            merged.left = @max(merged.left, overlapStart(d.left, rx, sx, sx_end));
            merged.right = @max(merged.right, overlapEnd(d.right, rx_end, sx, sx_end));
            merged.top = @max(merged.top, overlapStart(d.top, ry, sy, sy_end));
            merged.bottom = @max(merged.bottom, overlapEnd(d.bottom, ry_end, sy, sy_end));
            continue;
        }
        if (d.left > 0 and axisIntersects(d.left_start_y, d.left_end_y, sy, sy_end - 1)) {
            merged.left = @max(merged.left, overlapStart(d.left, rx, sx, sx_end));
        }
        if (d.right > 0 and axisIntersects(d.right_start_y, d.right_end_y, sy, sy_end - 1)) {
            merged.right = @max(merged.right, overlapEnd(d.right, rx_end, sx, sx_end));
        }
        if (d.top > 0 and axisIntersects(d.top_start_x, d.top_end_x, sx, sx_end - 1)) {
            merged.top = @max(merged.top, overlapStart(d.top, ry, sy, sy_end));
        }
        if (d.bottom > 0 and axisIntersects(d.bottom_start_x, d.bottom_end_x, sx, sx_end - 1)) {
            merged.bottom = @max(merged.bottom, overlapEnd(d.bottom, ry_end, sy, sy_end));
        }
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
    has_min: bool = false,
    has_max: bool = false,
    has_base: bool = false,
    has_aspect: bool = false,
    aspect_min_x: i32 = 0,
    aspect_min_y: i32 = 0,
    aspect_max_x: i32 = 0,
    aspect_max_y: i32 = 0,
    win_gravity: u32 = 1, // X11 NorthWest
};

fn u32ToI32(v: u32) i32 {
    const max_u31: u32 = @bitCast(@as(i32, std.math.maxInt(i32)));
    const clamped: u32 = @min(v, max_u31);
    return @bitCast(clamped);
}

/// Decode raw `WM_NORMAL_HINTS` (ICCCM size hints) values.
/// Short/malformed payloads return defaults instead of reading out of bounds.
pub fn sizeHintsFromValues(vals: []align(1) const u32) SizeHints {
    var h: SizeHints = .{};
    if (vals.len < 1) return h;
    const flags = vals[0];
    if (flags & 0x10 != 0 and vals.len > 6) { // PMinSize
        h.min_w = u32ToI32(vals[5]);
        h.min_h = u32ToI32(vals[6]);
        h.has_min = true;
    }
    if (flags & 0x20 != 0 and vals.len > 8) { // PMaxSize
        h.max_w = u32ToI32(vals[7]);
        h.max_h = u32ToI32(vals[8]);
        h.has_max = h.max_w > 0 or h.max_h > 0;
    }
    if (flags & 0x100 != 0 and vals.len > 16) { // PBaseSize
        h.base_w = u32ToI32(vals[15]);
        h.base_h = u32ToI32(vals[16]);
        h.has_base = true;
    }
    if (flags & 0x200 != 0 and vals.len > 17) { // PWinGravity
        h.win_gravity = vals[17];
    }
    if (flags & 0x40 != 0 and vals.len > 10) { // PResizeInc
        h.inc_w = u32ToI32(vals[9]);
        h.inc_h = u32ToI32(vals[10]);
        if (h.inc_w <= 0) h.inc_w = 1;
        if (h.inc_h <= 0) h.inc_h = 1;
    }
    if (flags & 0x80 != 0 and vals.len > 14) { // PAspect
        const min_x = u32ToI32(vals[11]);
        const min_y = u32ToI32(vals[12]);
        const max_x = u32ToI32(vals[13]);
        const max_y = u32ToI32(vals[14]);
        if (min_x > 0 and min_y > 0) {
            h.has_aspect = true;
            h.aspect_min_x = min_x;
            h.aspect_min_y = min_y;
        }
        if (max_x > 0 and max_y > 0) {
            h.has_aspect = true;
            h.aspect_max_x = max_x;
            h.aspect_max_y = max_y;
        }
    }
    return h;
}

fn alignIncrement(value: i32, base: i32, inc: i32, min: i32, max: i32, has_max: bool) i32 {
    var v = value;
    if (v < min) v = min;
    if (has_max and max > 0 and v > max) v = @max(min, max);
    if (inc <= 1) return v;
    if (v < base) v = base;
    const k: i64 = @divFloor(@as(i64, v) - @as(i64, base), @as(i64, inc));
    var r: i64 = @as(i64, base) + k * @as(i64, inc);
    if (r < min) {
        const diff = @max(@as(i64, min) - @as(i64, base), 0);
        const k_ceil = @divFloor(diff + @as(i64, inc) - 1, @as(i64, inc));
        r = @as(i64, base) + k_ceil * @as(i64, inc);
    }
    if (has_max and max > 0 and r > max) {
        const k_max = @divFloor(@as(i64, max) - @as(i64, base), @as(i64, inc));
        const r_down = @as(i64, base) + k_max * @as(i64, inc);
        if (r_down >= min and r_down <= max and r_down >= 1) {
            r = r_down;
        } else {
            r = @max(min, max);
        }
    }
    const clamped: i64 = @min(@max(r, std.math.minInt(i32)), std.math.maxInt(i32));
    return @intCast(clamped);
}

fn alignIncrementCeil(value: i32, base: i32, inc: i32, min: i32, max: i32, has_max: bool) i32 {
    var v = value;
    if (v < min) v = min;
    if (inc <= 1) {
        if (has_max and max > 0 and v > max) v = @max(min, max);
        return v;
    }
    if (v < base) v = base;
    const diff = @max(@as(i64, v) - @as(i64, base), 0);
    const k = @divFloor(diff + @as(i64, inc) - 1, @as(i64, inc));
    var r: i64 = @as(i64, base) + k * @as(i64, inc);
    if (r < min) {
        const mindiff = @max(@as(i64, min) - @as(i64, base), 0);
        const k2 = @divFloor(mindiff + @as(i64, inc) - 1, @as(i64, inc));
        r = @as(i64, base) + k2 * @as(i64, inc);
    }
    if (has_max and max > 0 and r > max) {
        // Prefer the largest increment-aligned value that fits.
        const k_max = @divFloor(@as(i64, max) - @as(i64, base), @as(i64, inc));
        const r_down = @as(i64, base) + k_max * @as(i64, inc);
        if (r_down >= min and r_down >= 1) return @intCast(@min(@max(r_down, std.math.minInt(i32)), std.math.maxInt(i32)));
        return @max(min, @min(max, std.math.maxInt(i32)));
    }
    return @intCast(@min(@max(r, std.math.minInt(i32)), std.math.maxInt(i32)));
}

fn effectiveBase(has_base: bool, has_min: bool, base: i32, min: i32) i32 {
    if (has_base) return base;
    if (has_min) return min;
    return 0;
}

pub fn applySizeHints(h: SizeHints, w: i32, ht: i32) struct { w: u16, h: u16 } {
    const bw = effectiveBase(h.has_base, h.has_min, h.base_w, h.min_w);
    const bh = effectiveBase(h.has_base, h.has_min, h.base_h, h.min_h);
    const min_w = if (h.min_w > 0) h.min_w else 1;
    const min_h = if (h.min_h > 0) h.min_h else 1;

    var nw = w;
    var nh = ht;
    if (h.has_max) {
        if (h.max_w > 0 and nw > h.max_w) nw = h.max_w;
        if (h.max_h > 0 and nh > h.max_h) nh = h.max_h;
    }
    nw = alignIncrement(nw, bw, h.inc_w, min_w, h.max_w, h.has_max);
    nh = alignIncrement(nh, bh, h.inc_h, min_h, h.max_h, h.has_max);
    if (nw < 1) nw = 1;
    if (nh < 1) nh = 1;

    if (h.has_aspect and nw > 0 and nh > 0) {
        const rel_w: i64 = @as(i64, nw) - @as(i64, bw);
        const rel_h: i64 = @as(i64, nh) - @as(i64, bh);
        if (rel_w > 0 and rel_h > 0) {
            if (h.aspect_min_x > 0 and h.aspect_min_y > 0) {
                const num = rel_w * h.aspect_min_y;
                const den = rel_h * h.aspect_min_x;
                if (num < den) {
                    // Too narrow: widen width (ceil) first.
                    const min_rel_w = @divTrunc(den + h.aspect_min_y - 1, h.aspect_min_y);
                    var target_w: i32 = @intCast(@min(min_rel_w + @as(i64, bw), std.math.maxInt(i32)));
                    target_w = alignIncrementCeil(target_w, bw, h.inc_w, min_w, h.max_w, h.has_max);
                    const can_widen = !h.has_max or h.max_w <= 0 or target_w <= h.max_w;
                    const target_rel_w: i64 = @as(i64, target_w) - @as(i64, bw);
                    if (can_widen and target_rel_w * h.aspect_min_y >= rel_h * h.aspect_min_x) {
                        nw = target_w;
                    } else {
                        // Can't widen width: reduce height to satisfy min aspect.
                        const max_rel_h = @divTrunc(target_rel_w * h.aspect_min_y, h.aspect_min_x);
                        const target_h: i32 = @intCast(@max(@as(i64, min_h), max_rel_h + @as(i64, bh)));
                        nh = alignIncrement(target_h, bh, h.inc_h, min_h, h.max_h, h.has_max);
                    }
                }
            }
            const rel_w2: i64 = @as(i64, nw) - @as(i64, bw);
            const rel_h2: i64 = @as(i64, nh) - @as(i64, bh);
            if (rel_w2 > 0 and rel_h2 > 0 and h.aspect_max_x > 0 and h.aspect_max_y > 0) {
                const num2 = rel_w2 * h.aspect_max_y;
                const den2 = rel_h2 * h.aspect_max_x;
                if (num2 > den2) {
                    // Too wide: shrink width.
                    const max_rel_w = @divTrunc(den2, h.aspect_max_y);
                    var target_w: i32 = @intCast(@max(@as(i64, min_w), max_rel_w + @as(i64, bw)));
                    target_w = alignIncrement(target_w, bw, h.inc_w, min_w, h.max_w, h.has_max);
                    const target_rel_w2: i64 = @as(i64, target_w) - @as(i64, bw);
                    if (target_rel_w2 > 0 and target_rel_w2 * h.aspect_max_y <= rel_h2 * h.aspect_max_x) {
                        nw = target_w;
                    } else {
                        // Can't shrink width enough: grow height.
                        const min_rel_h = @divTrunc(target_rel_w2 * h.aspect_max_y + h.aspect_max_x - 1, h.aspect_max_x);
                        var target_h: i32 = @intCast(@min(min_rel_h + @as(i64, bh), std.math.maxInt(i32)));
                        target_h = alignIncrementCeil(target_h, bh, h.inc_h, min_h, h.max_h, h.has_max);
                        nh = target_h;
                    }
                }
            }
        }
    }

    nw = alignIncrement(nw, bw, h.inc_w, min_w, h.max_w, h.has_max);
    nh = alignIncrement(nh, bh, h.inc_h, min_h, h.max_h, h.has_max);
    if (nw < 1) nw = 1;
    if (nh < 1) nh = 1;

    // Final aspect safety pass (increment rounding may have nudged us off).
    if (h.has_aspect) {
        const rel_w: i64 = @as(i64, nw) - @as(i64, bw);
        const rel_h: i64 = @as(i64, nh) - @as(i64, bh);
        if (rel_w > 0 and rel_h > 0 and h.aspect_min_x > 0 and h.aspect_min_y > 0) {
            if (rel_w * h.aspect_min_y < rel_h * h.aspect_min_x) {
                // Prefer shrinking height when possible; else widen width.
                const max_rel_h = @divTrunc(rel_w * h.aspect_min_y, h.aspect_min_x);
                const target_h: i32 = @intCast(@max(@as(i64, min_h), max_rel_h + @as(i64, bh)));
                const adj_h = alignIncrement(target_h, bh, h.inc_h, min_h, h.max_h, h.has_max);
                const adj_rel_h: i64 = @as(i64, adj_h) - @as(i64, bh);
                if (adj_rel_h > 0 and rel_w * h.aspect_min_y >= adj_rel_h * h.aspect_min_x) {
                    nh = adj_h;
                } else {
                    const min_rel_w = @divTrunc(rel_h * h.aspect_min_x + h.aspect_min_y - 1, h.aspect_min_y);
                    nw = alignIncrementCeil(@intCast(@min(min_rel_w + @as(i64, bw), std.math.maxInt(i32))), bw, h.inc_w, min_w, h.max_w, h.has_max);
                }
            }
        }
        const rel_w2: i64 = @as(i64, nw) - @as(i64, bw);
        const rel_h2: i64 = @as(i64, nh) - @as(i64, bh);
        if (rel_w2 > 0 and rel_h2 > 0 and h.aspect_max_x > 0 and h.aspect_max_y > 0) {
            if (rel_w2 * h.aspect_max_y > rel_h2 * h.aspect_max_x) {
                const max_rel_w = @divTrunc(rel_h2 * h.aspect_max_x, h.aspect_max_y);
                const target_w: i32 = @intCast(@max(@as(i64, min_w), max_rel_w + @as(i64, bw)));
                const adj_w = alignIncrement(target_w, bw, h.inc_w, min_w, h.max_w, h.has_max);
                const adj_rel_w: i64 = @as(i64, adj_w) - @as(i64, bw);
                if (adj_rel_w > 0 and adj_rel_w * h.aspect_max_y <= rel_h2 * h.aspect_max_x) {
                    nw = adj_w;
                } else {
                    const min_rel_h = @divTrunc(rel_w2 * h.aspect_max_y + h.aspect_max_x - 1, h.aspect_max_x);
                    nh = alignIncrementCeil(@intCast(@min(min_rel_h + @as(i64, bh), std.math.maxInt(i32))), bh, h.inc_h, min_h, h.max_h, h.has_max);
                }
            }
        }
    }

    const max_u16: i32 = @intCast(std.math.maxInt(u16));
    return .{
        .w = @intCast(@min(@max(nw, 1), max_u16)),
        .h = @intCast(@min(@max(nh, 1), max_u16)),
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
    const bw: i32 = @intCast(bounds.w);
    const bh: i32 = @intCast(bounds.h);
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

/// X11 CurrentTime (0) means "no timestamp".
pub const current_time: u32 = 0;

pub fn timestampAfter(a: u32, b: u32) bool {
    if (a == current_time) return false;
    if (b == current_time) return true;
    const diff: i32 = @bitCast(a -% b);
    return diff > 0;
}

/// Focus-stealing prevention. `_NET_ACTIVE_WINDOW` source 2 (pager) is
/// trusted, source 1 (application) needs a timestamp not older than the last
/// user-input time, and source 0 (old clients) is accepted only when no window
/// has focus.
pub fn allowActivate(source: u32, has_focus: bool, request_time: u32, last_user_time: u32) bool {
    if (!has_focus) return true;
    return switch (source) {
        2 => true,
        1 => request_time != current_time and last_user_time != current_time and (request_time == last_user_time or timestampAfter(request_time, last_user_time)),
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

test "partialStrutFromValues handles partial, legacy, and malformed short" {
    const partial = [_]u32{ 0, 0, 24, 48, 0, 1919, 0, 0, 0, 0, 0, 1919 };
    const p = partialStrutFromValues(std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&partial)));
    try std.testing.expect(p.partial);
    try std.testing.expectEqual(@as(u32, 24), p.top);
    try std.testing.expectEqual(@as(u32, 1919), p.bottom_end_x);
    const legacy = [_]u32{ 10, 20, 30, 40 };
    const l = partialStrutFromValues(std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&legacy)));
    try std.testing.expect(!l.partial);
    try std.testing.expectEqual(@as(u32, 10), l.left);
    try std.testing.expectEqual(@as(u32, 40), l.bottom);
    const short = [_]u32{ 1, 2, 3 };
    try std.testing.expectEqual(model.PartialStrut{}, partialStrutFromValues(std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&short))));
    const empty: [0]u32 = .{};
    try std.testing.expectEqual(model.PartialStrut{}, partialStrutFromValues(std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&empty))));
}

test "sizeHintsFromValues clamps min/max/base/inc/aspect and ignores short payloads" {
    var vals = [_]u32{0} ** 18;
    // flags: PMinSize|PMaxSize|PResizeInc|PAspect|PBaseSize|PWinGravity
    vals[0] = 0x10 | 0x20 | 0x40 | 0x80 | 0x100 | 0x200;
    vals[5] = 100; // min_w
    vals[6] = 80;  // min_h
    vals[7] = 400; // max_w
    vals[8] = 300; // max_h
    vals[9] = 10;  // inc_w
    vals[10] = 20; // inc_h
    vals[11] = 4;  // min_aspect_x
    vals[12] = 3;  // min_aspect_y
    vals[13] = 16; // max_aspect_x
    vals[14] = 9;  // max_aspect_y
    vals[15] = 12; // base_w
    vals[16] = 8;  // base_h
    vals[17] = 5;  // gravity
    const h = sizeHintsFromValues(std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&vals)));
    try std.testing.expect(h.has_min);
    try std.testing.expect(h.has_max);
    try std.testing.expect(h.has_base);
    try std.testing.expect(h.has_aspect);
    try std.testing.expectEqual(@as(i32, 100), h.min_w);
    try std.testing.expectEqual(@as(i32, 300), h.max_h);
    try std.testing.expectEqual(@as(i32, 12), h.base_w);
    try std.testing.expectEqual(@as(i32, 10), h.inc_w);
    try std.testing.expectEqual(@as(i32, 4), h.aspect_min_x);
    try std.testing.expectEqual(@as(i32, 9), h.aspect_max_y);
    try std.testing.expectEqual(@as(u32, 5), h.win_gravity);

    const clamped = applySizeHints(h, 333, 222);
    try std.testing.expectEqual(@as(u16, 332), clamped.w); // base 12 + 32*inc 10
    try std.testing.expectEqual(@as(u16, 208), clamped.h); // base 8 + 10*inc 20

    const empty: [0]u32 = .{};
    try std.testing.expectEqual(SizeHints{}, sizeHintsFromValues(std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&empty))));
    const short = [_]u32{ 0x10, 0, 0, 0, 0 };
    try std.testing.expectEqual(SizeHints{}, sizeHintsFromValues(std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&short))));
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
    const h: SizeHints = .{ .base_w = 4, .base_h = 8, .inc_w = 7, .inc_h = 14, .max_w = 100, .max_h = 0, .has_max = true, .has_base = true };
    const r = applySizeHints(h, 500, 500);
    try std.testing.expectEqual(@as(u16, 95), r.w);
    try std.testing.expectEqual(@as(u16, 498), r.h);
}

test "workAreaPartial filters struts by monitor axis span" {
    const root: model.Rect = .{ .x = 0, .y = 0, .w = 3840, .h = 1080 };
    const left: model.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    const right: model.Rect = .{ .x = 1920, .y = 0, .w = 1920, .h = 1080 };
    const docks = [_]model.PartialStrut{.{ .top = 30, .top_start_x = 0, .top_end_x = 1919, .partial = true }};
    const wl = workAreaPartial(root, left, &docks);
    const wr = workAreaPartial(root, right, &docks);
    try std.testing.expectEqual(@as(i16, 30), wl.y);
    try std.testing.expectEqual(@as(u16, 1050), wl.h);
    try std.testing.expectEqual(@as(i16, 0), wr.y);
    try std.testing.expectEqual(@as(u16, 1080), wr.h);
}

test "workAreaPartial applies vertical span only on matching monitor" {
    const root: model.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 2160 };
    const top: model.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    const bottom: model.Rect = .{ .x = 0, .y = 1080, .w = 1920, .h = 1080 };
    const docks = [_]model.PartialStrut{.{ .left = 60, .left_start_y = 1080, .left_end_y = 2159, .partial = true }};
    const wt = workAreaPartial(root, top, &docks);
    const wb = workAreaPartial(root, bottom, &docks);
    try std.testing.expectEqual(@as(i16, 60), wb.x);
    try std.testing.expectEqual(@as(u16, 1860), wb.w);
    try std.testing.expectEqual(@as(i16, 0), wt.x);
    try std.testing.expectEqual(@as(u16, 1920), wt.w);
}

test "workAreaPartial merges multiple docks and legacy struts" {
    const root: model.Rect = .{ .x = 0, .y = 0, .w = 1000, .h = 800 };
    const mon: model.Rect = .{ .x = 0, .y = 0, .w = 1000, .h = 800 };
    const docks = [_]model.PartialStrut{
        .{ .top = 24, .top_start_x = 0, .top_end_x = 499, .partial = true },
        .{ .top = 40, .top_start_x = 400, .top_end_x = 999, .partial = true },
        .{ .left = 20, .partial = false },
    };
    const wa = workAreaPartial(root, mon, &docks);
    try std.testing.expectEqual(@as(i16, 20), wa.x);
    try std.testing.expectEqual(@as(i16, 40), wa.y);
    try std.testing.expectEqual(@as(u16, 980), wa.w);
    try std.testing.expectEqual(@as(u16, 760), wa.h);
}

test "workAreaPartial does not bleed root-edge strut into neighbor monitor" {
    const root: model.Rect = .{ .x = 0, .y = 0, .w = 3840, .h = 1080 };
    const left: model.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    const right: model.Rect = .{ .x = 1920, .y = 0, .w = 1920, .h = 1080 };
    // Left panel on left monitor; perpendicular span overlaps both monitors.
    const docks = [_]model.PartialStrut{
        .{ .left = 64, .left_start_y = 0, .left_end_y = 1079, .partial = true },
        .{ .right = 48, .right_start_y = 0, .right_end_y = 1079, .partial = true },
    };
    const wl = workAreaPartial(root, left, &docks);
    const wr = workAreaPartial(root, right, &docks);
    try std.testing.expectEqual(@as(i16, 64), wl.x);
    try std.testing.expectEqual(@as(u16, 1856), wl.w);
    try std.testing.expectEqual(@as(i16, 1920), wr.x);
    try std.testing.expectEqual(@as(u16, 1872), wr.w);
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
    try std.testing.expect(allowActivate(0, false, 0, 0));
    try std.testing.expect(!allowActivate(0, true, 100, 100));
    try std.testing.expect(allowActivate(2, true, 0, 0));
    try std.testing.expect(allowActivate(1, true, 100, 100));
    try std.testing.expect(allowActivate(1, true, 200, 100));
    try std.testing.expect(!allowActivate(1, true, 0, 100));
    try std.testing.expect(!allowActivate(1, true, 12345, 50000));
    try std.testing.expect(!allowActivate(1, true, 100, 0));
}

test "timestampAfter is wrap-safe" {
    try std.testing.expect(timestampAfter(2, 1));
    try std.testing.expect(!timestampAfter(1, 2));
    try std.testing.expect(!timestampAfter(0, 1));
    try std.testing.expect(timestampAfter(1, 0));
    try std.testing.expect(timestampAfter(1, std.math.maxInt(u32)));
    try std.testing.expect(!timestampAfter(std.math.maxInt(u32), 1));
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

pub const mod_shift: u16 = 1 << 0;
pub const mod_lock: u16 = 1 << 1;
pub const mod_control: u16 = 1 << 2;
pub const mod_mod1: u16 = 1 << 3;
pub const mod_mod2: u16 = 1 << 4;
pub const mod_mod3: u16 = 1 << 5;
pub const mod_mod4: u16 = 1 << 6;
pub const mod_mod5: u16 = 1 << 7;
pub const mod_relevant: u16 = mod_shift | mod_control | mod_mod1 | mod_mod4 | mod_mod5;

pub const ActionKind = enum {
    terminal,
    close,
    minimize,
    toggle_maximize,
    fullscreen,
    cycle_next,
    cycle_prev,
    quit,
    show_shortcuts,
    reload_config,
    move_left,
    move_right,
    move_up,
    move_down,
    resize_left,
    resize_right,
    resize_up,
    resize_down,
    switch_ws,
    move_to_ws,
    ws_next,
    ws_prev,
    move_to_ws_next,
    move_to_ws_prev,
    monitor_next,
    monitor_prev,
    move_to_monitor_next,
    move_to_monitor_prev,
    launcher,
    open_actions,
    open_switcher,
    volume_up,
    volume_down,
    volume_mute,
    brightness_up,
    brightness_down,
    scratchpad_toggle,
    snap_left,
    snap_right,
    snap_top,
    snap_bottom,
    snap_max,
    snap_cycle,
    layout_dwindle,
    layout_monocle,
    layout_floating,
    layout_next,
    toggle_floating,
    toggle_split,
    swap_left,
    swap_right,
    swap_up,
    swap_down,
    resize_split_left,
    resize_split_right,
    resize_split_up,
    resize_split_down,
};

pub const Action = struct {
    kind: ActionKind,
    ws: u4 = 0,

    pub fn eql(self: Action, other: Action) bool {
        return self.kind == other.kind and self.ws == other.ws;
    }
};

pub const BindingSpec = struct {
    mods: u16 = 0,
    key: [32]u8 = [_]u8{0} ** 32,
    key_len: u8 = 0,

    pub fn keyName(self: *const BindingSpec) []const u8 {
        return self.key[0..self.key_len];
    }

    pub fn matches(self: *const BindingSpec, mods: u16, key_name: []const u8) bool {
        return (self.mods & mod_relevant) == (mods & mod_relevant) and std.ascii.eqlIgnoreCase(self.keyName(), key_name);
    }
};

pub const Binding = struct {
    action: Action,
    spec: BindingSpec,
};

pub const BindParseError = error{
    Empty,
    MissingKey,
    UnknownModifier,
    UnknownAction,
    InvalidWorkspaceIndex,
    DuplicateBinding,
};

pub fn actionName(kind: ActionKind) []const u8 {
    return switch (kind) {
        .terminal => "terminal",
        .close => "close",
        .minimize => "minimize",
        .toggle_maximize => "toggle_maximize",
        .fullscreen => "fullscreen",
        .cycle_next => "cycle_next",
        .cycle_prev => "cycle_prev",
        .quit => "quit",
        .show_shortcuts => "show_shortcuts",
        .reload_config => "reload_config",
        .move_left => "move_left",
        .move_right => "move_right",
        .move_up => "move_up",
        .move_down => "move_down",
        .resize_left => "resize_left",
        .resize_right => "resize_right",
        .resize_up => "resize_up",
        .resize_down => "resize_down",
        .switch_ws => "switch_ws",
        .move_to_ws => "move_to_ws",
        .ws_next => "ws_next",
        .ws_prev => "ws_prev",
        .move_to_ws_next => "move_to_ws_next",
        .move_to_ws_prev => "move_to_ws_prev",
        .monitor_next => "monitor_next",
        .monitor_prev => "monitor_prev",
        .move_to_monitor_next => "move_to_monitor_next",
        .move_to_monitor_prev => "move_to_monitor_prev",
        .launcher => "launcher",
        .open_actions => "open_actions",
        .open_switcher => "open_switcher",
        .volume_up => "volume_up",
        .volume_down => "volume_down",
        .volume_mute => "volume_mute",
        .brightness_up => "brightness_up",
        .brightness_down => "brightness_down",
        .scratchpad_toggle => "scratchpad_toggle",
        .snap_left => "snap_left",
        .snap_right => "snap_right",
        .snap_top => "snap_top",
        .snap_bottom => "snap_bottom",
        .snap_max => "snap_max",
        .snap_cycle => "snap_cycle",
        .layout_dwindle => "layout_dwindle",
        .layout_monocle => "layout_monocle",
        .layout_floating => "layout_floating",
        .layout_next => "layout_next",
        .toggle_floating => "toggle_floating",
        .toggle_split => "toggle_split",
        .swap_left => "swap_left",
        .swap_right => "swap_right",
        .swap_up => "swap_up",
        .swap_down => "swap_down",
        .resize_split_left => "resize_split_left",
        .resize_split_right => "resize_split_right",
        .resize_split_up => "resize_split_up",
        .resize_split_down => "resize_split_down",
    };
}

pub fn actionFromName(name: []const u8) ?Action {
    if (std.mem.eql(u8, name, "terminal")) return .{ .kind = .terminal };
    if (std.mem.eql(u8, name, "close")) return .{ .kind = .close };
    if (std.mem.eql(u8, name, "minimize")) return .{ .kind = .minimize };
    if (std.mem.eql(u8, name, "toggle_maximize")) return .{ .kind = .toggle_maximize };
    if (std.mem.eql(u8, name, "fullscreen")) return .{ .kind = .fullscreen };
    if (std.mem.eql(u8, name, "cycle_next")) return .{ .kind = .cycle_next };
    if (std.mem.eql(u8, name, "cycle_prev")) return .{ .kind = .cycle_prev };
    if (std.mem.eql(u8, name, "quit")) return .{ .kind = .quit };
    if (std.mem.eql(u8, name, "show_shortcuts")) return .{ .kind = .show_shortcuts };
    if (std.mem.eql(u8, name, "reload_config")) return .{ .kind = .reload_config };
    if (std.mem.eql(u8, name, "move_left")) return .{ .kind = .move_left };
    if (std.mem.eql(u8, name, "move_right")) return .{ .kind = .move_right };
    if (std.mem.eql(u8, name, "move_up")) return .{ .kind = .move_up };
    if (std.mem.eql(u8, name, "move_down")) return .{ .kind = .move_down };
    if (std.mem.eql(u8, name, "resize_left")) return .{ .kind = .resize_left };
    if (std.mem.eql(u8, name, "resize_right")) return .{ .kind = .resize_right };
    if (std.mem.eql(u8, name, "resize_up")) return .{ .kind = .resize_up };
    if (std.mem.eql(u8, name, "resize_down")) return .{ .kind = .resize_down };
    if (std.mem.eql(u8, name, "launcher")) return .{ .kind = .launcher };
    if (std.mem.eql(u8, name, "open_actions")) return .{ .kind = .open_actions };
    if (std.mem.eql(u8, name, "open_switcher")) return .{ .kind = .open_switcher };
    if (std.mem.eql(u8, name, "switcher")) return .{ .kind = .open_switcher };
    if (std.mem.eql(u8, name, "overview")) return .{ .kind = .open_switcher };
    if (std.mem.eql(u8, name, "volume_up")) return .{ .kind = .volume_up };
    if (std.mem.eql(u8, name, "volume_down")) return .{ .kind = .volume_down };
    if (std.mem.eql(u8, name, "volume_mute")) return .{ .kind = .volume_mute };
    if (std.mem.eql(u8, name, "brightness_up")) return .{ .kind = .brightness_up };
    if (std.mem.eql(u8, name, "brightness_down")) return .{ .kind = .brightness_down };
    if (std.mem.eql(u8, name, "scratchpad_toggle")) return .{ .kind = .scratchpad_toggle };
    if (std.mem.eql(u8, name, "snap_left")) return .{ .kind = .snap_left };
    if (std.mem.eql(u8, name, "snap_right")) return .{ .kind = .snap_right };
    if (std.mem.eql(u8, name, "snap_top")) return .{ .kind = .snap_top };
    if (std.mem.eql(u8, name, "snap_bottom")) return .{ .kind = .snap_bottom };
    if (std.mem.eql(u8, name, "snap_max")) return .{ .kind = .snap_max };
    if (std.mem.eql(u8, name, "snap_cycle")) return .{ .kind = .snap_cycle };
    if (std.mem.eql(u8, name, "layout_dwindle")) return .{ .kind = .layout_dwindle };
    if (std.mem.eql(u8, name, "layout_monocle")) return .{ .kind = .layout_monocle };
    if (std.mem.eql(u8, name, "layout_floating")) return .{ .kind = .layout_floating };
    if (std.mem.eql(u8, name, "layout_next")) return .{ .kind = .layout_next };
    if (std.mem.eql(u8, name, "toggle_floating")) return .{ .kind = .toggle_floating };
    if (std.mem.eql(u8, name, "toggle_split")) return .{ .kind = .toggle_split };
    if (std.mem.eql(u8, name, "swap_left")) return .{ .kind = .swap_left };
    if (std.mem.eql(u8, name, "swap_right")) return .{ .kind = .swap_right };
    if (std.mem.eql(u8, name, "swap_up")) return .{ .kind = .swap_up };
    if (std.mem.eql(u8, name, "swap_down")) return .{ .kind = .swap_down };
    if (std.mem.eql(u8, name, "resize_split_left")) return .{ .kind = .resize_split_left };
    if (std.mem.eql(u8, name, "resize_split_right")) return .{ .kind = .resize_split_right };
    if (std.mem.eql(u8, name, "resize_split_up")) return .{ .kind = .resize_split_up };
    if (std.mem.eql(u8, name, "resize_split_down")) return .{ .kind = .resize_split_down };
    if (std.mem.eql(u8, name, "scratchpad")) return .{ .kind = .scratchpad_toggle };
    if (std.mem.eql(u8, name, "ws_next")) return .{ .kind = .ws_next };
    if (std.mem.eql(u8, name, "ws_prev")) return .{ .kind = .ws_prev };
    if (std.mem.eql(u8, name, "move_to_ws_next")) return .{ .kind = .move_to_ws_next };
    if (std.mem.eql(u8, name, "move_to_ws_prev")) return .{ .kind = .move_to_ws_prev };
    if (std.mem.eql(u8, name, "monitor_next")) return .{ .kind = .monitor_next };
    if (std.mem.eql(u8, name, "monitor_prev")) return .{ .kind = .monitor_prev };
    if (std.mem.eql(u8, name, "move_to_monitor_next")) return .{ .kind = .move_to_monitor_next };
    if (std.mem.eql(u8, name, "move_to_monitor_prev")) return .{ .kind = .move_to_monitor_prev };
    if (std.mem.startsWith(u8, name, "ws_")) {
        const n = parseWsIndex(name["ws_".len..]) orelse return null;
        return .{ .kind = .switch_ws, .ws = n };
    }
    if (std.mem.startsWith(u8, name, "move_to_ws_")) {
        const n = parseWsIndex(name["move_to_ws_".len..]) orelse return null;
        return .{ .kind = .move_to_ws, .ws = n };
    }
    return null;
}

fn parseWsIndex(s: []const u8) ?u4 {
    if (s.len != 1) return null;
    if (s[0] < '1' or s[0] > '9') return null;
    return @intCast(s[0] - '0');
}

/// Wrap-around workspace index (0-based). `count` must be >= 1.
pub fn wrapWorkspace(current: u32, count: u32, delta: i32) u32 {
    std.debug.assert(count >= 1);
    const c_i: i64 = @intCast(count);
    const cur_i: i64 = @intCast(current % count);
    const d_i: i64 = @intCast(delta);
    return @intCast(@mod(cur_i + d_i, c_i));
}

pub fn parseBindingSpec(spec: []const u8) ?BindingSpec {
    const s = std.mem.trim(u8, spec, " \t");
    if (s.len == 0) return null;
    var out: BindingSpec = .{};
    var it = std.mem.splitScalar(u8, s, '+');
    var saw_key = false;
    var last: []const u8 = "";
    var count: usize = 0;
    // Count parts to identify the key (last token).
    var itc = std.mem.splitScalar(u8, s, '+');
    var n_parts: usize = 0;
    while (itc.next()) |p| {
        if (std.mem.trim(u8, p, " \t").len == 0) return null;
        n_parts += 1;
    }
    if (n_parts == 0) return null;
    while (it.next()) |part_raw| : (count += 1) {
        const part = std.mem.trim(u8, part_raw, " \t");
        if (part.len == 0) return null;
        last = part;
        const is_last = (count + 1 == n_parts);
        if (!is_last) {
            const mod = parseModifier(part) orelse return null;
            out.mods |= mod;
        } else {
            if (part.len > out.key.len) return null;
            @memcpy(out.key[0..part.len], part);
            out.key_len = @intCast(part.len);
            saw_key = true;
        }
    }
    if (!saw_key) return null;
    // Disallow modifier-only specs.
    if (out.key_len == 0) return null;
    // Disallow a modifier name used as key with no actual key? e.g. "Mod4+Shift"
    // If the last token is also a modifier name, reject.
    if (parseModifier(last) != null) return null;
    // Require at least one modifier for WM global bindings.
    if ((out.mods & mod_relevant) == 0) return null;
    return out;
}

fn parseModifier(name: []const u8) ?u16 {
    if (std.ascii.eqlIgnoreCase(name, "shift")) return mod_shift;
    if (std.ascii.eqlIgnoreCase(name, "control") or std.ascii.eqlIgnoreCase(name, "ctrl")) return mod_control;
    if (std.ascii.eqlIgnoreCase(name, "mod1") or std.ascii.eqlIgnoreCase(name, "alt")) return mod_mod1;
    if (std.ascii.eqlIgnoreCase(name, "mod4") or std.ascii.eqlIgnoreCase(name, "super") or std.ascii.eqlIgnoreCase(name, "win")) return mod_mod4;
    if (std.ascii.eqlIgnoreCase(name, "mod5")) return mod_mod5;
    return null;
}

pub fn bindingConflicts(bindings: []const Binding, candidate: Binding) ?usize {
    for (bindings, 0..) |b, i| {
        if (config.bindingConflicts(b.spec.mods, b.spec.keyName(), candidate.spec.mods, candidate.spec.keyName(), mod_relevant)) {
            return i;
        }
    }
    return null;
}

pub const DefaultBinding = struct {
    action: Action,
    spec: []const u8,
};

pub const default_bindings = [_]DefaultBinding{
    .{ .action = .{ .kind = .terminal }, .spec = "Mod4+Return" },
    .{ .action = .{ .kind = .close }, .spec = "Mod4+q" },
    .{ .action = .{ .kind = .quit }, .spec = "Mod4+Shift+q" },
    .{ .action = .{ .kind = .minimize }, .spec = "Mod4+m" },
    .{ .action = .{ .kind = .toggle_maximize }, .spec = "Mod4+Shift+m" },
    .{ .action = .{ .kind = .fullscreen }, .spec = "Mod4+f" },
    .{ .action = .{ .kind = .cycle_next }, .spec = "Mod4+Tab" },
    .{ .action = .{ .kind = .cycle_prev }, .spec = "Mod4+Shift+Tab" },
    .{ .action = .{ .kind = .show_shortcuts }, .spec = "Mod4+F1" },
    .{ .action = .{ .kind = .open_actions }, .spec = "Mod4+a" },
    .{ .action = .{ .kind = .open_switcher }, .spec = "Mod4+p" },
    .{ .action = .{ .kind = .launcher }, .spec = "Mod4+d" },
    .{ .action = .{ .kind = .reload_config }, .spec = "Mod4+Shift+c" },
    .{ .action = .{ .kind = .ws_next }, .spec = "Mod4+Control+Right" },
    .{ .action = .{ .kind = .ws_prev }, .spec = "Mod4+Control+Left" },
    .{ .action = .{ .kind = .move_to_ws_next }, .spec = "Mod4+Control+Shift+Right" },
    .{ .action = .{ .kind = .move_to_ws_prev }, .spec = "Mod4+Control+Shift+Left" },
    .{ .action = .{ .kind = .switch_ws, .ws = 1 }, .spec = "Mod4+1" },
    .{ .action = .{ .kind = .switch_ws, .ws = 2 }, .spec = "Mod4+2" },
    .{ .action = .{ .kind = .switch_ws, .ws = 3 }, .spec = "Mod4+3" },
    .{ .action = .{ .kind = .switch_ws, .ws = 4 }, .spec = "Mod4+4" },
    .{ .action = .{ .kind = .switch_ws, .ws = 5 }, .spec = "Mod4+5" },
    .{ .action = .{ .kind = .switch_ws, .ws = 6 }, .spec = "Mod4+6" },
    .{ .action = .{ .kind = .switch_ws, .ws = 7 }, .spec = "Mod4+7" },
    .{ .action = .{ .kind = .switch_ws, .ws = 8 }, .spec = "Mod4+8" },
    .{ .action = .{ .kind = .switch_ws, .ws = 9 }, .spec = "Mod4+9" },
    .{ .action = .{ .kind = .move_to_ws, .ws = 1 }, .spec = "Mod4+Shift+1" },
    .{ .action = .{ .kind = .move_to_ws, .ws = 2 }, .spec = "Mod4+Shift+2" },
    .{ .action = .{ .kind = .move_to_ws, .ws = 3 }, .spec = "Mod4+Shift+3" },
    .{ .action = .{ .kind = .move_to_ws, .ws = 4 }, .spec = "Mod4+Shift+4" },
    .{ .action = .{ .kind = .move_to_ws, .ws = 5 }, .spec = "Mod4+Shift+5" },
    .{ .action = .{ .kind = .move_to_ws, .ws = 6 }, .spec = "Mod4+Shift+6" },
    .{ .action = .{ .kind = .move_to_ws, .ws = 7 }, .spec = "Mod4+Shift+7" },
    .{ .action = .{ .kind = .move_to_ws, .ws = 8 }, .spec = "Mod4+Shift+8" },
    .{ .action = .{ .kind = .move_to_ws, .ws = 9 }, .spec = "Mod4+Shift+9" },
};

test "parseBindingSpec parses modifier+key" {
    const b = parseBindingSpec("Mod4+Return").?;
    try std.testing.expectEqual(mod_mod4, b.mods & mod_relevant);
    try std.testing.expect(std.ascii.eqlIgnoreCase(b.keyName(), "Return"));
}

test "parseBindingSpec parses multiple modifiers" {
    const b = parseBindingSpec("Mod4+Shift+q").?;
    try std.testing.expectEqual(mod_mod4 | mod_shift, b.mods & mod_relevant);
    try std.testing.expect(std.ascii.eqlIgnoreCase(b.keyName(), "q"));
}

test "parseBindingSpec rejects missing modifier" {
    try std.testing.expect(parseBindingSpec("Return") == null);
}

test "parseBindingSpec rejects unknown modifier" {
    try std.testing.expect(parseBindingSpec("Mod4+Bogus+Return") == null);
}

test "parseBindingSpec rejects empty key" {
    try std.testing.expect(parseBindingSpec("Mod4+") == null);
    try std.testing.expect(parseBindingSpec("") == null);
}

test "actionFromName parses workspace actions" {
    const a = actionFromName("ws_3").?;
    try std.testing.expectEqual(ActionKind.switch_ws, a.kind);
    try std.testing.expectEqual(@as(u4, 3), a.ws);
    const b = actionFromName("move_to_ws_9").?;
    try std.testing.expectEqual(ActionKind.move_to_ws, b.kind);
    try std.testing.expectEqual(@as(u4, 9), b.ws);
    try std.testing.expect(actionFromName("ws_0") == null);
    try std.testing.expect(actionFromName("ws_10") == null);
    try std.testing.expect(actionFromName("bogus") == null);
}

test "actionFromName parses shell/discoverability actions" {
    const launcher = actionFromName("launcher").?;
    try std.testing.expectEqual(ActionKind.launcher, launcher.kind);
    const actions = actionFromName("open_actions").?;
    try std.testing.expectEqual(ActionKind.open_actions, actions.kind);
    try std.testing.expectEqual(ActionKind.open_switcher, actionFromName("open_switcher").?.kind);
    try std.testing.expectEqual(ActionKind.open_switcher, actionFromName("switcher").?.kind);
    try std.testing.expectEqual(ActionKind.open_switcher, actionFromName("overview").?.kind);
    try std.testing.expectEqual(ActionKind.volume_up, actionFromName("volume_up").?.kind);
    try std.testing.expectEqual(ActionKind.volume_down, actionFromName("volume_down").?.kind);
    try std.testing.expectEqual(ActionKind.volume_mute, actionFromName("volume_mute").?.kind);
    try std.testing.expectEqual(ActionKind.brightness_up, actionFromName("brightness_up").?.kind);
    try std.testing.expectEqual(ActionKind.brightness_down, actionFromName("brightness_down").?.kind);
    try std.testing.expect(actionFromName("nope") == null);
}

test "actionName round-trips shell actions" {
    try std.testing.expectEqualStrings("launcher", actionName(.launcher));
    try std.testing.expectEqualStrings("open_actions", actionName(.open_actions));
    try std.testing.expectEqualStrings("open_switcher", actionName(.open_switcher));
    try std.testing.expectEqualStrings("volume_up", actionName(.volume_up));
    try std.testing.expectEqualStrings("brightness_down", actionName(.brightness_down));
}

test "actionFromName parses workspace next/prev" {
    const n = actionFromName("ws_next").?;
    try std.testing.expectEqual(ActionKind.ws_next, n.kind);
    const p = actionFromName("ws_prev").?;
    try std.testing.expectEqual(ActionKind.ws_prev, p.kind);
    const mn = actionFromName("move_to_ws_next").?;
    try std.testing.expectEqual(ActionKind.move_to_ws_next, mn.kind);
    const mp = actionFromName("move_to_ws_prev").?;
    try std.testing.expectEqual(ActionKind.move_to_ws_prev, mp.kind);
}

test "actionName round-trips workspace next/prev" {
    try std.testing.expectEqualStrings("ws_next", actionName(.ws_next));
    try std.testing.expectEqualStrings("ws_prev", actionName(.ws_prev));
    try std.testing.expectEqualStrings("move_to_ws_next", actionName(.move_to_ws_next));
    try std.testing.expectEqualStrings("move_to_ws_prev", actionName(.move_to_ws_prev));
}

test "actionFromName parses snap actions" {
    try std.testing.expectEqual(ActionKind.snap_left, actionFromName("snap_left").?.kind);
    try std.testing.expectEqual(ActionKind.snap_right, actionFromName("snap_right").?.kind);
    try std.testing.expectEqual(ActionKind.snap_top, actionFromName("snap_top").?.kind);
    try std.testing.expectEqual(ActionKind.snap_bottom, actionFromName("snap_bottom").?.kind);
    try std.testing.expectEqual(ActionKind.snap_max, actionFromName("snap_max").?.kind);
    try std.testing.expectEqual(ActionKind.snap_cycle, actionFromName("snap_cycle").?.kind);
}

test "actionName round-trips snap actions" {
    try std.testing.expectEqualStrings("snap_left", actionName(.snap_left));
    try std.testing.expectEqualStrings("snap_right", actionName(.snap_right));
    try std.testing.expectEqualStrings("snap_top", actionName(.snap_top));
    try std.testing.expectEqualStrings("snap_bottom", actionName(.snap_bottom));
    try std.testing.expectEqualStrings("snap_max", actionName(.snap_max));
    try std.testing.expectEqualStrings("snap_cycle", actionName(.snap_cycle));
}

test "wrapWorkspace wraps forward and backward" {
    try std.testing.expectEqual(@as(u32, 1), wrapWorkspace(0, 4, 1));
    try std.testing.expectEqual(@as(u32, 0), wrapWorkspace(3, 4, 1));
    try std.testing.expectEqual(@as(u32, 3), wrapWorkspace(0, 4, -1));
    try std.testing.expectEqual(@as(u32, 2), wrapWorkspace(3, 4, -1));
    try std.testing.expectEqual(@as(u32, 0), wrapWorkspace(0, 1, 1));
    try std.testing.expectEqual(@as(u32, 0), wrapWorkspace(0, 1, -1));
}

test "bindingConflicts detects duplicate mod+key" {
    const a = Binding{ .action = .{ .kind = .terminal }, .spec = parseBindingSpec("Mod4+Return").? };
    const b = Binding{ .action = .{ .kind = .close }, .spec = parseBindingSpec("Mod4+Return").? };
    var list = [_]Binding{a};
    try std.testing.expectEqual(@as(?usize, 0), bindingConflicts(&list, b));
}

test "bindingConflicts allows different key same mod" {
    const a = Binding{ .action = .{ .kind = .terminal }, .spec = parseBindingSpec("Mod4+Return").? };
    const b = Binding{ .action = .{ .kind = .close }, .spec = parseBindingSpec("Mod4+q").? };
    var list = [_]Binding{a};
    try std.testing.expectEqual(@as(?usize, null), bindingConflicts(&list, b));
}

test "bindingConflicts normalizes key aliases and case" {
    const a = Binding{ .action = .{ .kind = .terminal }, .spec = parseBindingSpec("Mod4+Return").? };
    const b = Binding{ .action = .{ .kind = .close }, .spec = parseBindingSpec("Mod4+Enter").? };
    var list = [_]Binding{a};
    try std.testing.expectEqual(@as(?usize, 0), bindingConflicts(&list, b));
    const c = Binding{ .action = .{ .kind = .close }, .spec = parseBindingSpec("Mod4+return").? };
    try std.testing.expectEqual(@as(?usize, 0), bindingConflicts(&list, c));
}

test "default bindings parse and have no conflicts" {
    var parsed: [default_bindings.len]Binding = undefined;
    var n: usize = 0;
    for (default_bindings) |d| {
        const spec = parseBindingSpec(d.spec).?;
        const b = Binding{ .action = d.action, .spec = spec };
        try std.testing.expectEqual(@as(?usize, null), bindingConflicts(parsed[0..n], b));
        parsed[n] = b;
        n += 1;
    }
    try std.testing.expectEqual(default_bindings.len, n);
}

pub fn formatWindowTitle(out: []u8, title: []const u8, st: model.StateFlags) []const u8 {
    var n: usize = 0;
    const prefix: []const u8 = if (st.fullscreen) "[Full] " else if (st.maximized_h or st.maximized_v) "[Max] " else "";
    if (prefix.len > 0 and n + prefix.len <= out.len) {
        @memcpy(out[n .. n + prefix.len], prefix);
        n += prefix.len;
    }
    const name = if (title.len == 0) "untitled" else title;
    const avail = if (out.len > n) out.len - n else 0;
    const take = @min(name.len, avail);
    if (take > 0) @memcpy(out[n .. n + take], name[0..take]);
    n += take;
    return out[0..n];
}

fn utf8PrefixLen(text: []const u8, max: usize) usize {
    if (max >= text.len) return text.len;
    var cut = max;
    while (cut > 0 and (text[cut] & 0xC0) == 0x80) : (cut -= 1) {}
    return cut;
}

pub fn ellipsizeTitle(out: []u8, text: []const u8, max_bytes: usize) []const u8 {
    const limit = @min(max_bytes, out.len);
    if (text.len <= limit) {
        const n = @min(text.len, out.len);
        if (n > 0) @memcpy(out[0..n], text[0..n]);
        return out[0..n];
    }
    if (limit <= 3) {
        const cut = utf8PrefixLen(text, limit);
        if (cut > 0) @memcpy(out[0..cut], text[0..cut]);
        return out[0..cut];
    }
    const cut = utf8PrefixLen(text, limit - 3);
    if (cut == 0) {
        @memcpy(out[0..3], "...");
        return out[0..3];
    }
    @memcpy(out[0..cut], text[0..cut]);
    @memcpy(out[cut .. cut + 3], "...");
    return out[0 .. cut + 3];
}

test "formatWindowTitle adds fullscreen marker" {
    var buf: [64]u8 = undefined;
    const got = formatWindowTitle(&buf, "Hello", .{ .fullscreen = true });
    try std.testing.expectEqualStrings("[Full] Hello", got);
}

test "formatWindowTitle adds maximized marker" {
    var buf: [64]u8 = undefined;
    const got = formatWindowTitle(&buf, "Hello", .{ .maximized_h = true, .maximized_v = true });
    try std.testing.expectEqualStrings("[Max] Hello", got);
}

test "formatWindowTitle uses untitled for empty name" {
    var buf: [64]u8 = undefined;
    const got = formatWindowTitle(&buf, "", .{});
    try std.testing.expectEqualStrings("untitled", got);
}

test "ellipsizeTitle keeps short text" {
    var buf: [32]u8 = undefined;
    const got = ellipsizeTitle(&buf, "short", 16);
    try std.testing.expectEqualStrings("short", got);
}

test "ellipsizeTitle truncates long text with ellipsis" {
    var buf: [32]u8 = undefined;
    const got = ellipsizeTitle(&buf, "very long window title", 10);
    try std.testing.expectEqualStrings("very lo...", got);
    try std.testing.expect(got.len <= 10);
}

test "ellipsizeTitle preserves UTF-8 boundaries" {
    var buf: [32]u8 = undefined;
    const got = ellipsizeTitle(&buf, "éééééé", 7);
    try std.testing.expectEqualStrings("éé...", got);
    const emoji = ellipsizeTitle(&buf, "😀abc", 4);
    try std.testing.expectEqualStrings("...", emoji);
    const tiny = ellipsizeTitle(&buf, "😀", 3);
    try std.testing.expectEqualStrings("", tiny);
}

test "applySizeHints aligns min onto increment grid" {
    const h: SizeHints = .{ .base_w = 0, .base_h = 0, .inc_w = 10, .inc_h = 10, .min_w = 15, .min_h = 15, .has_base = true, .has_min = true };
    const r = applySizeHints(h, 17, 17);
    try std.testing.expectEqual(@as(u16, 20), r.w);
    try std.testing.expectEqual(@as(u16, 20), r.h);
    const below: SizeHints = .{ .base_w = 5, .base_h = 5, .inc_w = 10, .inc_h = 10, .min_w = 0, .min_h = 0, .has_base = true };
    const r2 = applySizeHints(below, 2, 2);
    try std.testing.expectEqual(@as(u16, 5), r2.w);
    try std.testing.expectEqual(@as(u16, 5), r2.h);
}

test "applySizeHints aspect ratio uses base size (ICCCM)" {
    const h: SizeHints = .{
        .base_w = 100,
        .base_h = 100,
        .has_base = true,
        .has_aspect = true,
        .aspect_min_x = 1,
        .aspect_min_y = 1,
        .aspect_max_x = 1,
        .aspect_max_y = 1,
    };
    const r = applySizeHints(h, 300, 200);
    try std.testing.expectEqual(@as(u16, 200), r.w);
    try std.testing.expectEqual(@as(u16, 200), r.h);
}

test "applySizeHints keeps aspect min after increment rounding" {
    const h: SizeHints = .{
        .inc_w = 10,
        .inc_h = 10,
        .has_aspect = true,
        .aspect_min_x = 2,
        .aspect_min_y = 1,
        .aspect_max_x = 100,
        .aspect_max_y = 1,
    };
    const r = applySizeHints(h, 15, 10);
    try std.testing.expect(@as(i32, r.w) * 1 >= @as(i32, r.h) * 2);
    try std.testing.expectEqual(@as(i32, 0), @mod(@as(i32, r.w), 10));
}

test "applySizeHints ignores base when has_base is false" {
    const h: SizeHints = .{ .base_w = 7, .base_h = 9, .inc_w = 10, .inc_h = 10, .min_w = 1, .min_h = 1, .has_base = false, .has_min = false };
    const r = applySizeHints(h, 23, 23);
    try std.testing.expectEqual(@as(u16, 20), r.w);
    try std.testing.expectEqual(@as(u16, 20), r.h);
}

test {
    std.testing.refAllDecls(config);
    std.testing.refAllDecls(toml);
}

test "centeredPlacement centers window in workarea" {
    const wa = model.Rect{ .x = 100, .y = 50, .w = 1000, .h = 800 };
    const p = centeredPlacement(wa, 400, 300);
    try std.testing.expectEqual(@as(i16, 400), p.x);
    try std.testing.expectEqual(@as(i16, 300), p.y);
}

test "centeredPlacement clamps when window larger than workarea" {
    const wa = model.Rect{ .x = 0, .y = 0, .w = 200, .h = 100 };
    const p = centeredPlacement(wa, 400, 300);
    try std.testing.expectEqual(@as(i16, 0), p.x);
    try std.testing.expectEqual(@as(i16, 0), p.y);
}

test "cascadedPlacement offsets and clamps inside workarea" {
    const wa = model.Rect{ .x = 0, .y = 0, .w = 800, .h = 600 };
    const base = SpawnPos{ .x = 100, .y = 100 };
    const p1 = cascadedPlacement(base, 1, 24, wa, 200, 100);
    const p2 = cascadedPlacement(base, 2, 24, wa, 200, 100);
    try std.testing.expectEqual(@as(i16, 124), p1.x);
    try std.testing.expectEqual(@as(i16, 124), p1.y);
    try std.testing.expectEqual(@as(i16, 148), p2.x);
    try std.testing.expectEqual(@as(i16, 148), p2.y);
}

test "shouldCascade detects same-origin overlap" {
    try std.testing.expect(shouldCascade(.{ .x = 40, .y = 40 }, .{ .x = 40, .y = 40 }));
    try std.testing.expect(!shouldCascade(.{ .x = 40, .y = 40 }, .{ .x = 64, .y = 40 }));
}

test {
    std.testing.refAllDecls(@import("layout.zig"));
}
