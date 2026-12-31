const std = @import("std");
const model = @import("model");

pub const LayoutMode = enum {
    dwindle,
    monocle,
    floating,

    pub fn fromName(value: []const u8) ?LayoutMode {
        if (std.mem.eql(u8, value, "dwindle")) return .dwindle;
        if (std.mem.eql(u8, value, "monocle")) return .monocle;
        if (std.mem.eql(u8, value, "floating")) return .floating;
        return null;
    }

    pub fn name(self: LayoutMode) []const u8 {
        return switch (self) {
            .dwindle => "dwindle",
            .monocle => "monocle",
            .floating => "floating",
        };
    }

    pub fn next(self: LayoutMode) LayoutMode {
        return switch (self) {
            .dwindle => .monocle,
            .monocle => .floating,
            .floating => .dwindle,
        };
    }
};

pub const SplitAxis = enum {
    side_by_side, // left/right split (splits width along X)
    stacked, // top/bottom split (splits height along Y)

    pub fn flip(self: SplitAxis) SplitAxis {
        return switch (self) {
            .side_by_side => .stacked,
            .stacked => .side_by_side,
        };
    }
};

pub const NodeIdx = u32;
pub const no_node: NodeIdx = std.math.maxInt(NodeIdx);

pub const Split = struct {
    axis: SplitAxis,
    ratio: f32 = 0.5,
    first: NodeIdx,
    second: NodeIdx,
};

pub const NodeKind = union(enum) {
    leaf: u32,
    split: Split,
};

pub const Node = struct {
    parent: ?NodeIdx = null,
    kind: NodeKind,
};

pub const NodeSlot = struct {
    node: Node = undefined,
    used: bool = false,
    next_free: ?NodeIdx = null,
};

pub const Tree = struct {
    slots: []NodeSlot = &.{},
    len: usize = 0,
    free_head: ?NodeIdx = null,
    root: ?NodeIdx = null,
    last_leaf: ?NodeIdx = null,
    allocator: std.mem.Allocator = std.heap.page_allocator,

    pub fn deinit(self: *Tree) void {
        if (self.slots.len > 0) self.allocator.free(self.slots);
        self.* = .{ .allocator = self.allocator };
    }

    pub fn clear(self: *Tree) void {
        // Keep capacity but reset contents.
        for (self.slots[0..self.len]) |*s| s.* = .{ .used = false, .next_free = null };
        // rebuild free list
        self.free_head = null;
        var i: usize = self.len;
        while (i > 0) {
            i -= 1;
            self.slots[i].next_free = self.free_head;
            self.free_head = @intCast(i);
        }
        self.root = null;
        self.last_leaf = null;
    }

    fn ensureSlot(self: *Tree) !NodeIdx {
        if (self.free_head) |idx| {
            self.free_head = self.slots[idx].next_free;
            self.slots[idx] = .{ .used = true, .next_free = null, .node = undefined };
            return idx;
        }
        const needed = self.len + 1;
        if (needed <= self.slots.len) {
            const idx: NodeIdx = @intCast(self.len);
            self.len += 1;
            self.slots[idx] = .{ .used = true, .next_free = null, .node = undefined };
            return idx;
        }
        const new_cap: usize = @max(needed, @max(@as(usize, 16), self.slots.len * 2));
        const new_slots = try self.allocator.alloc(NodeSlot, new_cap);
        if (self.slots.len > 0) {
            @memcpy(new_slots[0..self.len], self.slots[0..self.len]);
            self.allocator.free(self.slots);
        }
        for (new_slots[self.len..new_cap]) |*s| s.* = .{};
        self.slots = new_slots;
        const idx: NodeIdx = @intCast(self.len);
        self.len += 1;
        self.slots[idx] = .{ .used = true, .next_free = null, .node = undefined };
        return idx;
    }

    fn freeSlot(self: *Tree, idx: NodeIdx) void {
        if (idx >= self.len) return;
        self.slots[idx] = .{ .used = false, .next_free = self.free_head, .node = undefined };
        self.free_head = idx;
    }

    pub fn get(self: *const Tree, idx: NodeIdx) ?*const Node {
        if (idx >= self.len) return null;
        if (!self.slots[idx].used) return null;
        return &self.slots[idx].node;
    }

    fn getMut(self: *Tree, idx: NodeIdx) ?*Node {
        if (idx >= self.len) return null;
        if (!self.slots[idx].used) return null;
        return &self.slots[idx].node;
    }

    pub fn isUsed(self: *const Tree, idx: NodeIdx) bool {
        return idx < self.len and self.slots[idx].used;
    }

    fn allocLeaf(self: *Tree, win: u32, parent: ?NodeIdx) !NodeIdx {
        const idx = try self.ensureSlot();
        self.slots[idx].node = .{ .parent = parent, .kind = .{ .leaf = win } };
        return idx;
    }

    fn allocSplit(self: *Tree, axis: SplitAxis, ratio: f32, first: NodeIdx, second: NodeIdx, parent: ?NodeIdx) !NodeIdx {
        const idx = try self.ensureSlot();
        self.slots[idx].node = .{ .parent = parent, .kind = .{ .split = .{ .axis = axis, .ratio = clampRatio(ratio), .first = first, .second = second } } };
        return idx;
    }

pub fn findLeaf(self: *const Tree, win: u32) ?NodeIdx {
    var i: usize = 0;
    while (i < self.len) : (i += 1) {
        const idx: NodeIdx = @intCast(i);
        if (!self.slots[i].used) continue;
        switch (self.slots[i].node.kind) {
            .leaf => |w| if (w == win) return idx,
            .split => {},
        }
    }
    return null;
}

pub fn containsWindow(self: *const Tree, win: u32) bool {
    return self.findLeaf(win) != null;
}

fn lastUsedLeaf(self: *const Tree) ?NodeIdx {
    var i: usize = self.len;
    while (i > 0) {
        i -= 1;
        if (!self.slots[i].used) continue;
        switch (self.slots[i].node.kind) {
            .leaf => return @intCast(i),
            .split => {},
        }
    }
    return null;
}

pub fn anchorLeaf(self: *const Tree, focused: ?u32) ?NodeIdx {
    if (focused) |w| {
        if (self.findLeaf(w)) |idx| return idx;
    }
    if (self.last_leaf) |idx| {
        if (self.isUsed(idx)) {
            switch (self.slots[idx].node.kind) {
                .leaf => return idx,
                .split => {},
            }
        }
    }
    return self.lastUsedLeaf();
}

/// Insert `win` into the tree. Anchor is focused tiled leaf on workspace, else last leaf.
/// `work_area` is used for smart-split axis decision (outer-gap already applied by caller if desired).
pub fn insertWindow(self: *Tree, win: u32, focused: ?u32, work_area: model.Rect, inner_gap: u32, ratio: f32, smart_split: bool) !void {
    if (self.findLeaf(win) != null) return;

    const r = clampRatio(ratio);
    if (self.root == null) {
        const leaf = try self.allocLeaf(win, null);
        self.root = leaf;
        self.last_leaf = leaf;
        return;
    }

    const anchor = self.anchorLeaf(focused) orelse {
        // Should not happen when root exists, but recover safely.
        const leaf = try self.allocLeaf(win, null);
        self.root = leaf;
        self.last_leaf = leaf;
        return;
    };

    const anchor_parent = self.slots[anchor].node.parent;
    const anchor_rect = self.leafRectWithGaps(anchor, work_area, inner_gap);
    const axis: SplitAxis = if (smart_split) smartAxis(anchor_rect) else .side_by_side;

    // new structure: split(parent=anchor_parent, first=anchor, second=new_leaf)
    const split_idx = try self.allocSplit(axis, r, anchor, no_node, anchor_parent);
    const new_leaf = self.allocLeaf(win, split_idx) catch |err| {
        // rollback split slot
        self.freeSlot(split_idx);
        return err;
    };
    // patch split.second
    if (self.getMut(split_idx)) |sn| {
        switch (sn.kind) {
            .split => |*sp| sp.second = new_leaf,
            .leaf => {},
        }
    }
    // rewire anchor
    if (self.getMut(anchor)) |an| an.parent = split_idx;

    if (anchor_parent) |pidx| {
        if (self.getMut(pidx)) |pn| {
            switch (pn.kind) {
                .split => |*sp| {
                    if (sp.first == anchor) sp.first = split_idx else if (sp.second == anchor) sp.second = split_idx;
                },
                .leaf => {},
            }
        }
    } else {
        self.root = split_idx;
    }
    self.last_leaf = new_leaf;
}

pub fn removeWindow(self: *Tree, win: u32) bool {
    const leaf_idx = self.findLeaf(win) orelse return false;
    const parent_idx = self.slots[leaf_idx].node.parent;

    if (parent_idx == null) {
        // root leaf
        self.freeSlot(leaf_idx);
        self.root = null;
        if (self.last_leaf == leaf_idx) self.last_leaf = null;
        return true;
    }

    const pidx = parent_idx.?;
    const pnode = self.slots[pidx].node;
    const ps = switch (pnode.kind) {
        .split => |s| s,
        .leaf => {
            // corrupted state; just remove leaf
            self.freeSlot(leaf_idx);
            if (self.last_leaf == leaf_idx) self.last_leaf = self.lastUsedLeaf();
            return true;
        },
    };
    const sibling: NodeIdx = if (ps.first == leaf_idx) ps.second else ps.first;
    const grandparent = pnode.parent;

    // promote sibling into parent's slot in grandparent
    if (grandparent) |gidx| {
        if (self.getMut(sibling)) |sn| sn.parent = gidx;
        if (self.getMut(gidx)) |gn| {
            switch (gn.kind) {
                .split => |*gs| {
                    if (gs.first == pidx) gs.first = sibling else if (gs.second == pidx) gs.second = sibling;
                },
                .leaf => {},
            }
        }
    } else {
        // parent was root
        if (self.getMut(sibling)) |sn| sn.parent = null;
        self.root = sibling;
    }

    // free removed leaf and old parent
    self.freeSlot(leaf_idx);
    self.freeSlot(pidx);

    if (self.last_leaf == leaf_idx or self.last_leaf == pidx) {
        // Prefer a surviving leaf near sibling
        if (self.isUsed(sibling)) {
            switch (self.slots[sibling].node.kind) {
                .leaf => self.last_leaf = sibling,
                .split => self.last_leaf = self.lastLeafInSubtree(sibling) orelse self.lastUsedLeaf(),
            }
        } else {
            self.last_leaf = self.lastUsedLeaf();
        }
    }
    return true;
}

fn lastLeafInSubtree(self: *const Tree, idx: NodeIdx) ?NodeIdx {
    if (!self.isUsed(idx)) return null;
    return switch (self.slots[idx].node.kind) {
        .leaf => idx,
        .split => |s| self.lastLeafInSubtree(s.second) orelse self.lastLeafInSubtree(s.first),
    };
}

fn splitRect(rect: model.Rect, axis: SplitAxis, ratio: f32, inner_gap: u32) struct { first: model.Rect, second: model.Rect } {
    switch (axis) {
        .side_by_side => {
            const s = splitSpan(rect.w, ratio, inner_gap);
            const x0: i32 = rect.x;
            const x1: i32 = @as(i32, rect.x) + @as(i32, @intCast(s.first)) + @as(i32, @intCast(s.gap));
            return .{
                .first = rectFromXYWH(x0, rect.y, @intCast(s.first), rect.h),
                .second = rectFromXYWH(x1, rect.y, @intCast(s.second), rect.h),
            };
        },
        .stacked => {
            const s = splitSpan(rect.h, ratio, inner_gap);
            const y0: i32 = rect.y;
            const y1: i32 = @as(i32, rect.y) + @as(i32, @intCast(s.first)) + @as(i32, @intCast(s.gap));
            return .{
                .first = rectFromXYWH(rect.x, y0, rect.w, @intCast(s.first)),
                .second = rectFromXYWH(rect.x, y1, rect.w, @intCast(s.second)),
            };
        },
    }
}

/// Compute the outer rect for a specific leaf within `area` (area should already include outer-gap policy).
pub fn leafRect(self: *const Tree, leaf: NodeIdx, area: model.Rect) model.Rect {
    // Walk up to root collecting path, then walk down.
    var path: [128]NodeIdx = undefined;
    var n: usize = 0;
    var cur: ?NodeIdx = leaf;
    while (cur) |idx| {
        if (n < path.len) {
            path[n] = idx;
            n += 1;
        }
        if (idx >= self.len or !self.slots[idx].used) break;
        cur = self.slots[idx].node.parent;
        if (n >= path.len) break;
    }
    // Walk down from root (end of path) to leaf.
    var r = area;
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        const idx = path[i];
        if (!self.isUsed(idx)) break;
        switch (self.slots[idx].node.kind) {
            .leaf => return r,
            .split => |s| {
                // determine which child is next on path
                const child = if (i > 0) path[i - 1] else leaf;
                const sr = splitRect(r, s.axis, s.ratio, 0); // inner gap unknown here
                if (child == s.first) r = sr.first else r = sr.second;
            },
        }
    }
    return r;
}

/// Compute leaf rect with inner gap knowledge.
fn leafRectWithGaps(self: *const Tree, leaf: NodeIdx, area: model.Rect, inner_gap: u32) model.Rect {
    var path: [128]NodeIdx = undefined;
    var n: usize = 0;
    var cur: ?NodeIdx = leaf;
    while (cur) |idx| {
        if (n < path.len) {
            path[n] = idx;
            n += 1;
        }
        if (!self.isUsed(idx)) break;
        cur = self.slots[idx].node.parent;
        if (n >= path.len) break;
    }
    var r = area;
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        const idx = path[i];
        if (!self.isUsed(idx)) break;
        switch (self.slots[idx].node.kind) {
            .leaf => return r,
            .split => |s| {
                const child = if (i > 0) path[i - 1] else leaf;
                const sr = splitRect(r, s.axis, s.ratio, inner_gap);
                if (child == s.first) r = sr.first else r = sr.second;
            },
        }
    }
    return r;
}

fn slotToOuterRect(slot: model.Rect, border_width: u16) model.Rect {
    const bw: i32 = @intCast(border_width);
    const w = @as(i32, slot.w) - bw * 2;
    const h = @as(i32, slot.h) - bw * 2;
    return rectFromXYWH(slot.x, slot.y, @max(1, w), @max(1, h));
}

const PlacementList = struct {
    items: []Placement = &.{},
    len: usize = 0,
    allocator: std.mem.Allocator = std.heap.page_allocator,

    pub fn append(self: *PlacementList, item: Placement) !void {
        if (self.len >= self.items.len) {
            const new_cap: usize = @max(self.len + 1, @max(@as(usize, 8), self.items.len * 2));
            const new_items = try self.allocator.alloc(Placement, new_cap);
            if (self.items.len > 0) {
                @memcpy(new_items[0..self.len], self.items[0..self.len]);
                self.allocator.free(self.items);
            }
            self.items = new_items;
        }
        self.items[self.len] = item;
        self.len += 1;
    }

    pub fn deinit(self: *PlacementList) void {
        if (self.items.len > 0) self.allocator.free(self.items);
        self.* = .{ .allocator = self.allocator };
    }

    pub fn slice(self: *const PlacementList) []const Placement {
        return self.items[0..self.len];
    }
};

fn collectNode(self: *const Tree, idx: NodeIdx, area: model.Rect, inner_gap: u32, border_width: u16, out: *PlacementList) !void {
    if (!self.isUsed(idx)) return;
    switch (self.slots[idx].node.kind) {
        .leaf => |win| {
            const outer = slotToOuterRect(area, border_width);
            try out.append(.{ .window = win, .rect = outer, .border_width = border_width, .layer = .tiled });
        },
        .split => |s| {
            const sr = splitRect(area, s.axis, s.ratio, inner_gap);
            try self.collectNode(s.first, sr.first, inner_gap, border_width, out);
            try self.collectNode(s.second, sr.second, inner_gap, border_width, out);
        },
    }
}

pub fn collectDwindlePlacements(self: *const Tree, work_area: model.Rect, gaps: Gaps, border_width: u16, allocator: std.mem.Allocator) !PlacementList {
    var out: PlacementList = .{ .allocator = allocator };
    errdefer out.deinit();
    const root = self.root orelse return out;
    const area = applyOuterGap(work_area, gaps.outer);
    try self.collectNode(root, area, gaps.inner, border_width, &out);
    return out;
}

pub fn toggleSplit(self: *Tree, win: u32) bool {
    const leaf = self.findLeaf(win) orelse return false;
    const pidx = self.slots[leaf].node.parent orelse return false;
    if (!self.isUsed(pidx)) return false;
    switch (self.slots[pidx].node.kind) {
        .split => |*s| {
            s.axis = s.axis.flip();
            return true;
        },
        .leaf => return false,
    }
}

/// Adjust ratio on the nearest ancestor split matching `axis`.
/// If focused leaf is in the `second` branch of that split, sign is flipped so
/// "grow right/down" feels natural from the user's perspective.
pub fn resizeSplit(self: *Tree, win: u32, dir: Dir, delta: f32) bool {
    const leaf = self.findLeaf(win) orelse return false;
    const axis = axisForDir(dir);
    const step = delta * signForDir(dir);
    var cur: NodeIdx = leaf;
    var child: NodeIdx = leaf;
    while (true) {
        const pidx = self.slots[cur].node.parent orelse return false;
        if (!self.isUsed(pidx)) return false;
        switch (self.slots[pidx].node.kind) {
            .split => |*s| {
                if (s.axis == axis) {
                    const in_second = (s.second == child);
                    const signed = if (in_second) -step else step;
                    s.ratio = clampRatio(s.ratio + signed);
                    return true;
                }
            },
            .leaf => return false,
        }
        child = pidx;
        cur = pidx;
    }
}

pub fn swapWindows(self: *Tree, a: u32, b: u32) bool {
    if (a == b) return false;
    const ia = self.findLeaf(a) orelse return false;
    const ib = self.findLeaf(b) orelse return false;
    if (ia == ib) return false;
    const na = &self.slots[ia].node;
    const nb = &self.slots[ib].node;
    switch (na.kind) {
        .leaf => |*wa| switch (nb.kind) {
            .leaf => |*wb| {
                const tmp = wa.*;
                wa.* = wb.*;
                wb.* = tmp;
                return true;
            },
            .split => return false,
        },
        .split => return false,
    }
}

};


pub fn clampRatio(ratio: f32) f32 {
    if (!std.math.isFinite(ratio)) return 0.5;
    return std.math.clamp(ratio, 0.15, 0.85);
}

pub const Gaps = struct {
    inner: u32 = 0,
    outer: u32 = 0,
};

pub const PlacementLayer = enum { tiled, floating, fullscreen };

pub const Placement = struct {
    window: u32,
    rect: model.Rect, // outer rect (including border space reservation already applied by caller contract)
    border_width: u16,
    layer: PlacementLayer,
};

pub const WorkspaceLayout = struct {
    mode: LayoutMode = .dwindle,
    tree: Tree = .{},

    pub fn deinit(self: *WorkspaceLayout) void {
        self.tree.deinit();
    }
};

pub const Dir = enum { left, right, up, down };

pub fn axisForDir(dir: Dir) SplitAxis {
    return switch (dir) {
        .left, .right => .side_by_side,
        .up, .down => .stacked,
    };
}

pub fn signForDir(dir: Dir) f32 {
    return switch (dir) {
        .left, .up => -1.0,
        .right, .down => 1.0,
    };
}

pub fn smartAxis(rect: model.Rect) SplitAxis {
    return if (rect.w >= rect.h) .side_by_side else .stacked;
}

fn isReasonableSize(w: u32, h: u32) bool {
    return w >= 1 and h >= 1 and w <= std.math.maxInt(u16) and h <= std.math.maxInt(u16);
}

fn clampU16(v: i32) u16 {
    return @intCast(std.math.clamp(v, 0, @as(i32, std.math.maxInt(u16))));
}

fn clampI16(v: i32) i16 {
    return @intCast(std.math.clamp(v, @as(i32, std.math.minInt(i16)), @as(i32, std.math.maxInt(i16))));
}

pub fn rectFromXYWH(x: i32, y: i32, w: i32, h: i32) model.Rect {
    return .{
        .x = clampI16(x),
        .y = clampI16(y),
        .w = clampU16(@max(1, w)),
        .h = clampU16(@max(1, h)),
    };
}

/// Apply outer gap once to a work area. If the area is too small, gap becomes 0.
pub fn applyOuterGap(area: model.Rect, outer_gap: u32) model.Rect {
    const ow: i32 = @intCast(area.w);
    const oh: i32 = @intCast(area.h);
    const gap: i32 = @intCast(outer_gap);
    if (gap <= 0) return area;
    if (ow <= gap * 2 or oh <= gap * 2) return area;
    return rectFromXYWH(@as(i32, area.x) + gap, @as(i32, area.y) + gap, ow - gap * 2, oh - gap * 2);
}

/// Split one span into [first, second] with an inner gap, no 1px drift.
pub fn splitSpan(span: u16, ratio: f32, inner_gap: u32) struct { first: u16, second: u16, gap: u16 } {
    const s: u32 = span;
    const gap: u32 = if (s > inner_gap + 2) inner_gap else 0;
    const avail: u32 = if (s > gap) s - gap else s;
    if (avail < 2) {
        const a: u16 = @intCast(@max(@as(u32, 1), avail));
        return .{ .first = a, .second = a, .gap = @intCast(gap) };
    }
    const avail_i: i32 = @intCast(avail);
    const raw = @as(f32, @floatFromInt(avail_i)) * clampRatio(ratio);
    const rounded: i32 = @intFromFloat(@round(raw));
    const first_i: i32 = std.math.clamp(rounded, 1, avail_i - 1);
    const second_i: i32 = avail_i - first_i;
    return .{
        .first = @intCast(@max(1, first_i)),
        .second = @intCast(@max(1, second_i)),
        .gap = @intCast(gap),
    };
}

pub fn insetBorder(rect: model.Rect, border_width: u16) model.Rect {
    const bw: i32 = @intCast(border_width);
    const w: i32 = @intCast(rect.w);
    const h: i32 = @intCast(rect.h);
    const inner_w = w - bw * 2;
    const inner_h = h - bw * 2;
    // Never underflow; clamp to >=1x1 for X11 safety.
    return rectFromXYWH(@as(i32, rect.x) + bw, @as(i32, rect.y) + bw, @max(1, inner_w), @max(1, inner_h));
}

pub fn clampMinSize(rect: model.Rect) model.Rect {
    return rectFromXYWH(rect.x, rect.y, @max(@as(i32, 1), @as(i32, rect.w)), @max(@as(i32, 1), @as(i32, rect.h)));
}

pub const RectEntry = struct {
    window: u32,
    rect: model.Rect,
};

fn centerX(r: model.Rect) i32 {
    return @as(i32, r.x) + @divTrunc(@as(i32, @intCast(r.w)), 2);
}

fn centerY(r: model.Rect) i32 {
    return @as(i32, r.y) + @divTrunc(@as(i32, @intCast(r.h)), 2);
}

fn overlap1d(a0: i32, a1: i32, b0: i32, b1: i32) i32 {
    const lo = @max(a0, b0);
    const hi = @min(a1, b1);
    return hi - lo;
}

/// Pick best directional neighbor from tiled rects.
/// Uses perpendicular overlap as primary filter, then nearest center distance.
pub fn directionalNeighbor(entries: []const RectEntry, from: u32, dir: Dir) ?u32 {
    var from_rect: ?model.Rect = null;
    for (entries) |e| {
        if (e.window == from) {
            from_rect = e.rect;
            break;
        }
    }
    const fr = from_rect orelse return null;
    const fx = centerX(fr);
    const fy = centerY(fr);
    const fl: i32 = fr.x;
    const frg: i32 = @as(i32, fr.x) + @as(i32, @intCast(fr.w));
    const ft: i32 = fr.y;
    const fb: i32 = @as(i32, fr.y) + @as(i32, @intCast(fr.h));

    var best: ?u32 = null;
    var best_overlap: i32 = std.math.minInt(i32);
    var best_dist: i64 = std.math.maxInt(i64);

    for (entries) |e| {
        if (e.window == from) continue;
        const r = e.rect;
        const cx = centerX(r);
        const cy = centerY(r);
        const l: i32 = r.x;
        const rg: i32 = @as(i32, r.x) + @as(i32, @intCast(r.w));
        const t: i32 = r.y;
        const b: i32 = @as(i32, r.y) + @as(i32, @intCast(r.h));

        const in_dir = switch (dir) {
            .left => cx < fx,
            .right => cx > fx,
            .up => cy < fy,
            .down => cy > fy,
        };
        if (!in_dir) continue;

        const perp_overlap: i32 = switch (dir) {
            .left, .right => overlap1d(ft, fb, t, b),
            .up, .down => overlap1d(fl, frg, l, rg),
        };
        // allow edge-touching (>=0) and also negative overlap as fallback score
        const dx: i64 = @as(i64, cx) - @as(i64, fx);
        const dy: i64 = @as(i64, cy) - @as(i64, fy);
        const dist: i64 = dx * dx + dy * dy;

        const better = if (best == null)
            true
        else if (perp_overlap > 0 and best_overlap <= 0)
            true
        else if (perp_overlap > 0 and best_overlap > 0)
            (perp_overlap > best_overlap or (perp_overlap == best_overlap and dist < best_dist))
        else if (perp_overlap <= 0 and best_overlap <= 0)
            (perp_overlap > best_overlap or (perp_overlap == best_overlap and dist < best_dist))
        else
            false;

        if (better) {
            best = e.window;
            best_overlap = perp_overlap;
            best_dist = dist;
        }
    }
    return best;
}

test "splitSpan has no 1px drift and clamps tiny areas" {
    const a = splitSpan(1366, 0.5, 7);
    try std.testing.expectEqual(@as(u16, @as(u16, a.first) + @as(u16, a.gap) + @as(u16, a.second)), 1366);
    try std.testing.expect(a.first >= 1);
    try std.testing.expect(a.second >= 1);

    const b = splitSpan(7, 0.5, 7); // gap would consume span
    try std.testing.expect(b.first >= 1);
    try std.testing.expect(b.second >= 1);

    const c = splitSpan(1, 0.5, 0);
    try std.testing.expectEqual(@as(u16, 1), c.first);
    try std.testing.expectEqual(@as(u16, 1), c.second);
}

test "applyOuterGap skips when area too small" {
    const r: model.Rect = .{ .x = 0, .y = 0, .w = 10, .h = 10 };
    try std.testing.expectEqual(r, applyOuterGap(r, 10));
    const g = applyOuterGap(.{ .x = 0, .y = 0, .w = 100, .h = 100 }, 8);
    try std.testing.expectEqual(@as(i16, 8), g.x);
    try std.testing.expectEqual(@as(u16, 84), g.w);
}

test "dwindle inserts 1-6 windows with smart split and no drift on odd dimensions" {
    var t: Tree = .{};
    defer t.deinit();
    const wa: model.Rect = .{ .x = 0, .y = 0, .w = 1366, .h = 768 };
    const gaps: Gaps = .{ .inner = 7, .outer = 0 };

    try t.insertWindow(1, null, wa, gaps.inner, 0.5, true);
    var p1 = try t.collectDwindlePlacements(wa, gaps, 0, std.testing.allocator);
    defer p1.deinit();
    try std.testing.expectEqual(@as(usize, 1), p1.len);
    try std.testing.expectEqual(@as(u16, 1366), p1.slice()[0].rect.w);
    try std.testing.expectEqual(@as(u16, 768), p1.slice()[0].rect.h);

    try t.insertWindow(2, 1, wa, gaps.inner, 0.5, true);
    var p2 = try t.collectDwindlePlacements(wa, gaps, 0, std.testing.allocator);
    defer p2.deinit();
    try std.testing.expectEqual(@as(usize, 2), p2.len);
    // 1366 wide > tall => side_by_side
    try std.testing.expectEqual(p2.slice()[0].rect.y, p2.slice()[1].rect.y);
    try std.testing.expect(p2.slice()[0].rect.w + 7 + p2.slice()[1].rect.w == 1366);

    // 3rd splits focused (2) which is now on the right side (likely portrait-ish or depends)
    try t.insertWindow(3, 2, wa, gaps.inner, 0.5, true);
    try t.insertWindow(4, 3, wa, gaps.inner, 0.5, true);
    try t.insertWindow(5, 4, wa, gaps.inner, 0.5, true);
    try t.insertWindow(6, 5, wa, gaps.inner, 0.5, true);

    var p6 = try t.collectDwindlePlacements(wa, gaps, 0, std.testing.allocator);
    defer p6.deinit();
    try std.testing.expectEqual(@as(usize, 6), p6.len);
    // No zero/overflowed sizes
    for (p6.slice()) |pl| {
        try std.testing.expect(pl.rect.w >= 1);
        try std.testing.expect(pl.rect.h >= 1);
    }
}

test "dwindle remove root, first, second and deep interior leaf leaves no orphan splits" {
    var t: Tree = .{};
    defer t.deinit();
    const wa: model.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    try t.insertWindow(10, null, wa, 0, 0.5, true);
    try std.testing.expect(t.removeWindow(10));
    try std.testing.expect(t.root == null);

    // rebuild
    try t.insertWindow(1, null, wa, 0, 0.5, true);
    try t.insertWindow(2, 1, wa, 0, 0.5, true);
    try t.insertWindow(3, 2, wa, 0, 0.5, true);
    try t.insertWindow(4, 3, wa, 0, 0.5, true);

    // remove first inserted leaf
    try std.testing.expect(t.removeWindow(1));
    try std.testing.expect(!t.containsWindow(1));
    try std.testing.expect(t.containsWindow(2));
    try std.testing.expect(t.containsWindow(3));
    try std.testing.expect(t.containsWindow(4));

    // remove deep/interior-ish (now remove 3)
    try std.testing.expect(t.removeWindow(3));
    try std.testing.expect(!t.containsWindow(3));

    // remove remaining
    try std.testing.expect(t.removeWindow(2));
    try std.testing.expect(t.removeWindow(4));
    try std.testing.expect(t.root == null);

    // no orphan used split nodes / no leaks in used slots (all freed)
    var used: usize = 0;
    for (t.slots[0..t.len]) |s| {
        if (s.used) used += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), used);

    // free list reuse: inserting again should not grow indefinitely
    const cap_before = t.slots.len;
    try t.insertWindow(100, null, wa, 0, 0.5, true);
    try t.insertWindow(200, 100, wa, 0, 0.5, true);
    try t.insertWindow(300, 200, wa, 0, 0.5, true);
    try std.testing.expect(t.slots.len <= cap_before);
}

test "toggle split and resize split ratio clamping/sign handling" {
    var t: Tree = .{};
    defer t.deinit();
    const wa: model.Rect = .{ .x = 0, .y = 0, .w = 1000, .h = 1000 };
    try t.insertWindow(1, null, wa, 0, 0.5, false);
    try t.insertWindow(2, 1, wa, 0, 0.5, false);
    // root split should be side_by_side
    const root = t.root.?;
    switch (t.slots[root].node.kind) {
        .split => |s| try std.testing.expectEqual(SplitAxis.side_by_side, s.axis),
        .leaf => return error.TestUnexpectedResult,
    }
    try std.testing.expect(t.toggleSplit(2));
    switch (t.slots[root].node.kind) {
        .split => |s| try std.testing.expectEqual(SplitAxis.stacked, s.axis),
        .leaf => return error.TestUnexpectedResult,
    }

    // ratio resize on matching axis
    try std.testing.expect(t.resizeSplit(1, .down, 0.1)); // stacked axis exists now
    switch (t.slots[root].node.kind) {
        .split => |s| try std.testing.expect(s.ratio > 0.55 and s.ratio < 0.65),
        .leaf => return error.TestUnexpectedResult,
    }
    // clamp to max
    _ = t.resizeSplit(1, .down, 10.0);
    switch (t.slots[root].node.kind) {
        .split => |s| try std.testing.expect(s.ratio <= 0.85 + 0.001),
        .leaf => return error.TestUnexpectedResult,
    }
}

test "tiny work areas do not underflow" {
    var t: Tree = .{};
    defer t.deinit();
    const wa: model.Rect = .{ .x = 0, .y = 0, .w = 5, .h = 5 };
    try t.insertWindow(1, null, wa, 10, 0.5, true);
    try t.insertWindow(2, 1, wa, 10, 0.5, true);
    var p = try t.collectDwindlePlacements(wa, .{ .inner = 10, .outer = 10 }, 2, std.testing.allocator);
    defer p.deinit();
    try std.testing.expectEqual(@as(usize, 2), p.len);
    for (p.slice()) |pl| {
        try std.testing.expect(pl.rect.w >= 1);
        try std.testing.expect(pl.rect.h >= 1);
    }
}

test "directionalNeighbor uses geometry overlap" {
    const entries = [_]RectEntry{
        .{ .window = 1, .rect = .{ .x = 0, .y = 0, .w = 100, .h = 100 } },
        .{ .window = 2, .rect = .{ .x = 110, .y = 0, .w = 100, .h = 100 } },
        .{ .window = 3, .rect = .{ .x = 0, .y = 110, .w = 100, .h = 100 } },
    };
    try std.testing.expectEqual(@as(?u32, 2), directionalNeighbor(&entries, 1, .right));
    try std.testing.expectEqual(@as(?u32, 3), directionalNeighbor(&entries, 1, .down));
    try std.testing.expectEqual(@as(?u32, 1), directionalNeighbor(&entries, 2, .left));
    try std.testing.expectEqual(@as(?u32, null), directionalNeighbor(&entries, 2, .up));
}

test "swapWindows swaps payloads only" {
    var t: Tree = .{};
    defer t.deinit();
    const wa: model.Rect = .{ .x = 0, .y = 0, .w = 1000, .h = 1000 };
    try t.insertWindow(1, null, wa, 0, 0.5, false);
    try t.insertWindow(2, 1, wa, 0, 0.5, false);
    const root_before = t.root;
    try std.testing.expect(t.swapWindows(1, 2));
    try std.testing.expectEqual(root_before, t.root);
    try std.testing.expect(t.containsWindow(1));
    try std.testing.expect(t.containsWindow(2));
}
