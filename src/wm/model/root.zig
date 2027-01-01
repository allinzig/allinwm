const std = @import("std");

pub const Rect = struct {
    x: i16 = 0,
    y: i16 = 0,
    w: u16 = 0,
    h: u16 = 0,

    pub fn contains(self: Rect, px: i16, py: i16) bool {
        const x0: i32 = self.x;
        const y0: i32 = self.y;
        const x1: i32 = x0 + @as(i32, self.w);
        const y1: i32 = y0 + @as(i32, self.h);
        return @as(i32, px) >= x0 and @as(i32, py) >= y0 and
            @as(i32, px) < x1 and @as(i32, py) < y1;
    }
};

pub const StateFlags = struct {
    maximized_h: bool = false,
    maximized_v: bool = false,
    fullscreen: bool = false,
    hidden: bool = false,
    above: bool = false,
    below: bool = false,
    modal: bool = false,
    sticky: bool = false,
    skip_taskbar: bool = false,
    skip_pager: bool = false,
    shaded: bool = false,
    urgent: bool = false,
    // Generation counter for expected synthetic UnmapNotify events.
    ignore_unmap: u8 = 0,
    /// Not eligible for keyboard/MRU focus (e.g. dock/desktop windows).
    skip_focus: bool = false,
    /// First close request sent WM_DELETE_WINDOW; second escalates to kill.
    close_requested: bool = false,
    /// Monotonic seconds when close was first requested (0 = none).
    close_requested_sec: u32 = 0,
};

/// `_NET_WM_STRUT_PARTIAL` data. `partial=false` represents plain 4-value
/// `_NET_WM_STRUT`, where every nonzero edge applies to every monitor.
pub const PartialStrut = struct {
    left: u32 = 0,
    right: u32 = 0,
    top: u32 = 0,
    bottom: u32 = 0,
    left_start_y: u32 = 0,
    left_end_y: u32 = 0,
    right_start_y: u32 = 0,
    right_end_y: u32 = 0,
    top_start_x: u32 = 0,
    top_end_x: u32 = 0,
    bottom_start_x: u32 = 0,
    bottom_end_x: u32 = 0,
    partial: bool = false,
};

pub const ClientList = struct {
    pub const max_title_len: usize = 256;

    items: []u32 = &.{}, // client windows
    frames: []u32 = &.{}, // frame windows (0 = no frame)
    btn_close: []u32 = &.{},
    btn_min: []u32 = &.{},
    btn_max: []u32 = &.{},
    desktops: []u32 = &.{},
    saved: []Rect = &.{},
    states: []StateFlags = &.{},
    transients: []u32 = &.{},
    struts: []PartialStrut = &.{},
    title_buf: [][max_title_len]u8 = &.{},
    title_len: []u16 = &.{},
    border_widths: []u16 = &.{},
    is_floating: []bool = &.{},
    float_rects: []Rect = &.{},
    len: usize = 0,
    allocator: std.mem.Allocator = std.heap.page_allocator,

    pub fn deinit(self: *ClientList) void {
        const alloc = self.allocator;
        if (self.items.len > 0) {
            alloc.free(self.items);
            alloc.free(self.frames);
            alloc.free(self.btn_close);
            alloc.free(self.btn_min);
            alloc.free(self.btn_max);
            alloc.free(self.desktops);
            alloc.free(self.saved);
            alloc.free(self.states);
            alloc.free(self.transients);
            alloc.free(self.struts);
            alloc.free(self.title_buf);
            alloc.free(self.title_len);
            alloc.free(self.border_widths);
            alloc.free(self.is_floating);
            alloc.free(self.float_rects);
        }
        self.* = .{ .allocator = alloc };
    }

    fn ensureCapacity(self: *ClientList, needed: usize) !void {
        if (self.items.len >= needed) return;
        const new_cap: usize = @max(needed, @max(@as(usize, 16), self.items.len * 2));
        const alloc = self.allocator;
        const items = try alloc.alloc(u32, new_cap);
        errdefer alloc.free(items);
        const frames = try alloc.alloc(u32, new_cap);
        errdefer alloc.free(frames);
        const btn_close = try alloc.alloc(u32, new_cap);
        errdefer alloc.free(btn_close);
        const btn_min = try alloc.alloc(u32, new_cap);
        errdefer alloc.free(btn_min);
        const btn_max = try alloc.alloc(u32, new_cap);
        errdefer alloc.free(btn_max);
        const desktops = try alloc.alloc(u32, new_cap);
        errdefer alloc.free(desktops);
        const saved = try alloc.alloc(Rect, new_cap);
        errdefer alloc.free(saved);
        const states = try alloc.alloc(StateFlags, new_cap);
        errdefer alloc.free(states);
        const transients = try alloc.alloc(u32, new_cap);
        errdefer alloc.free(transients);
        const struts = try alloc.alloc(PartialStrut, new_cap);
        errdefer alloc.free(struts);
        const title_buf = try alloc.alloc([max_title_len]u8, new_cap);
        errdefer alloc.free(title_buf);
        const title_len_arr = try alloc.alloc(u16, new_cap);
        errdefer alloc.free(title_len_arr);
        const border_widths = try alloc.alloc(u16, new_cap);
        errdefer alloc.free(border_widths);
        const is_floating = try alloc.alloc(bool, new_cap);
        errdefer alloc.free(is_floating);
        const float_rects = try alloc.alloc(Rect, new_cap);
        errdefer alloc.free(float_rects);

        if (self.len > 0) {
            @memcpy(items[0..self.len], self.items[0..self.len]);
            @memcpy(frames[0..self.len], self.frames[0..self.len]);
            @memcpy(btn_close[0..self.len], self.btn_close[0..self.len]);
            @memcpy(btn_min[0..self.len], self.btn_min[0..self.len]);
            @memcpy(btn_max[0..self.len], self.btn_max[0..self.len]);
            @memcpy(desktops[0..self.len], self.desktops[0..self.len]);
            @memcpy(saved[0..self.len], self.saved[0..self.len]);
            @memcpy(states[0..self.len], self.states[0..self.len]);
            @memcpy(transients[0..self.len], self.transients[0..self.len]);
            @memcpy(struts[0..self.len], self.struts[0..self.len]);
            @memcpy(title_buf[0..self.len], self.title_buf[0..self.len]);
            @memcpy(title_len_arr[0..self.len], self.title_len[0..self.len]);
            @memcpy(border_widths[0..self.len], self.border_widths[0..self.len]);
            @memcpy(is_floating[0..self.len], self.is_floating[0..self.len]);
            @memcpy(float_rects[0..self.len], self.float_rects[0..self.len]);
        }

        if (self.items.len > 0) {
            alloc.free(self.items);
            alloc.free(self.frames);
            alloc.free(self.btn_close);
            alloc.free(self.btn_min);
            alloc.free(self.btn_max);
            alloc.free(self.desktops);
            alloc.free(self.saved);
            alloc.free(self.states);
            alloc.free(self.transients);
            alloc.free(self.struts);
            alloc.free(self.title_buf);
            alloc.free(self.title_len);
            alloc.free(self.border_widths);
            alloc.free(self.is_floating);
            alloc.free(self.float_rects);
        }

        self.items = items;
        self.frames = frames;
        self.btn_close = btn_close;
        self.btn_min = btn_min;
        self.btn_max = btn_max;
        self.desktops = desktops;
        self.saved = saved;
        self.states = states;
        self.transients = transients;
        self.struts = struts;
        self.title_buf = title_buf;
        self.title_len = title_len_arr;
        self.border_widths = border_widths;
        self.is_floating = is_floating;
        self.float_rects = float_rects;
    }

    pub fn add(self: *ClientList, win: u32, frame: u32, desktop: u32) bool {
        if (self.contains(win)) return false;
        self.ensureCapacity(self.len + 1) catch return false;
        self.items[self.len] = win;
        self.frames[self.len] = frame;
        self.btn_close[self.len] = 0;
        self.btn_min[self.len] = 0;
        self.btn_max[self.len] = 0;
        self.desktops[self.len] = desktop;
        self.saved[self.len] = .{};
        self.states[self.len] = .{};
        self.transients[self.len] = 0;
        self.struts[self.len] = .{};
        self.title_buf[self.len] = [_]u8{0} ** max_title_len;
        self.title_len[self.len] = 0;
        self.border_widths[self.len] = 0;
        self.is_floating[self.len] = false;
        self.float_rects[self.len] = .{};
        self.len += 1;
        return true;
    }

    pub fn remove(self: *ClientList, win: u32) void {
        var i: usize = 0;
        while (i < self.len) {
            if (self.items[i] == win) {
                var j = i;
                while (j + 1 < self.len) : (j += 1) {
                    self.items[j] = self.items[j + 1];
                    self.frames[j] = self.frames[j + 1];
                    self.btn_close[j] = self.btn_close[j + 1];
                    self.btn_min[j] = self.btn_min[j + 1];
                    self.btn_max[j] = self.btn_max[j + 1];
                    self.desktops[j] = self.desktops[j + 1];
                    self.saved[j] = self.saved[j + 1];
                    self.states[j] = self.states[j + 1];
                    self.transients[j] = self.transients[j + 1];
                    self.struts[j] = self.struts[j + 1];
                    self.title_buf[j] = self.title_buf[j + 1];
                    self.title_len[j] = self.title_len[j + 1];
                    self.border_widths[j] = self.border_widths[j + 1];
                    self.is_floating[j] = self.is_floating[j + 1];
                    self.float_rects[j] = self.float_rects[j + 1];
                }
                self.len -= 1;
                for (self.transients[0..self.len]) |*parent| {
                    if (parent.* == win) parent.* = 0;
                }
                return;
            }
            i += 1;
        }
    }

    pub fn contains(self: *const ClientList, win: u32) bool {
        return self.indexOf(win) != null;
    }

    pub fn indexOf(self: *const ClientList, win: u32) ?usize {
        for (self.items[0..self.len], 0..) |w, i| {
            if (w == win) return i;
        }
        return null;
    }

    pub fn desktopOf(self: *const ClientList, win: u32) ?u32 {
        const i = self.indexOf(win) orelse return null;
        return self.desktops[i];
    }

    pub fn setDesktop(self: *ClientList, win: u32, desktop: u32) void {
        const i = self.indexOf(win) orelse return;
        self.desktops[i] = desktop;
    }

    pub fn state(self: *const ClientList, win: u32) ?StateFlags {
        const i = self.indexOf(win) orelse return null;
        return self.states[i];
    }

    pub fn setState(self: *ClientList, win: u32, s: StateFlags) void {
        const i = self.indexOf(win) orelse return;
        self.states[i] = s;
    }

    pub fn savedRect(self: *const ClientList, win: u32) ?Rect {
        const i = self.indexOf(win) orelse return null;
        return self.saved[i];
    }

    pub fn setSavedRect(self: *ClientList, win: u32, r: Rect) void {
        const i = self.indexOf(win) orelse return;
        self.saved[i] = r;
    }

    pub fn transientFor(self: *const ClientList, win: u32) ?u32 {
        const i = self.indexOf(win) orelse return null;
        const t = self.transients[i];
        return if (t == 0) null else t;
    }

    pub fn setTransientFor(self: *ClientList, win: u32, parent: u32) void {
        const i = self.indexOf(win) orelse return;
        if (parent == win) return;
        if (parent != 0) {
            var cur = parent;
            var steps: usize = 0;
            while (steps <= self.len) : (steps += 1) {
                if (cur == win) return;
                const idx = self.indexOf(cur) orelse break;
                cur = self.transients[idx];
                if (cur == 0) break;
            }
            if (cur == win) return;
        }
        self.transients[i] = parent;
    }

    pub fn strutOf(self: *const ClientList, win: u32) ?PartialStrut {
        const i = self.indexOf(win) orelse return null;
        return self.struts[i];
    }

    pub fn setStrut(self: *ClientList, win: u32, strut: PartialStrut) void {
        const i = self.indexOf(win) orelse return;
        self.struts[i] = strut;
    }

    pub fn titleOf(self: *const ClientList, win: u32) []const u8 {
        const i = self.indexOf(win) orelse return "";
        const n: usize = @intCast(self.title_len[i]);
        return self.title_buf[i][0..@min(n, max_title_len)];
    }

    pub fn setTitle(self: *ClientList, win: u32, title: []const u8) void {
        const i = self.indexOf(win) orelse return;
        var n: usize = 0;
        var it: usize = 0;
        while (it < title.len) {
            const seq_len = std.unicode.utf8ByteSequenceLength(title[it]) catch 1;
            if (it + seq_len > title.len) break;
            if (n + seq_len > max_title_len) break;
            @memcpy(self.title_buf[i][n .. n + seq_len], title[it .. it + seq_len]);
            n += seq_len;
            it += seq_len;
        }
        self.title_len[i] = @intCast(n);
    }

    pub fn borderWidthOf(self: *const ClientList, win: u32) u16 {
        const i = self.indexOf(win) orelse return 0;
        return self.border_widths[i];
    }

    pub fn setBorderWidth(self: *ClientList, win: u32, bw: u16) void {
        const i = self.indexOf(win) orelse return;
        self.border_widths[i] = bw;
    }

    pub fn isFloating(self: *const ClientList, win: u32) bool {
        const i = self.indexOf(win) orelse return false;
        return self.is_floating[i];
    }

    pub fn setFloating(self: *ClientList, win: u32, floating: bool) void {
        const i = self.indexOf(win) orelse return;
        self.is_floating[i] = floating;
    }

    pub fn floatRect(self: *const ClientList, win: u32) ?Rect {
        const i = self.indexOf(win) orelse return null;
        return self.float_rects[i];
    }

    pub fn setFloatRect(self: *ClientList, win: u32, r: Rect) void {
        const i = self.indexOf(win) orelse return;
        self.float_rects[i] = r;
    }

    pub fn frameOf(self: *const ClientList, win: u32) ?u32 {
        const i = self.indexOf(win) orelse return null;
        return self.frames[i];
    }

    pub fn setFrame(self: *ClientList, win: u32, frame: u32) void {
        const i = self.indexOf(win) orelse return;
        self.frames[i] = frame;
    }

    pub fn findByFrame(self: *const ClientList, frame: u32) ?u32 {
        for (self.frames[0..self.len], 0..) |f, i| {
            if (f == frame and f != 0) return self.items[i];
        }
        return null;
    }

    pub fn setButtons(self: *ClientList, win: u32, close: u32, min: u32, max: u32) void {
        const i = self.indexOf(win) orelse return;
        self.btn_close[i] = close;
        self.btn_min[i] = min;
        self.btn_max[i] = max;
    }

    pub fn findByButton(self: *const ClientList, btn: u32) ?struct { win: u32, action: enum { close, min, max } } {
        for (0..self.len) |i| {
            if (self.btn_close[i] == btn and btn != 0) return .{ .win = self.items[i], .action = .close };
            if (self.btn_min[i] == btn and btn != 0) return .{ .win = self.items[i], .action = .min };
            if (self.btn_max[i] == btn and btn != 0) return .{ .win = self.items[i], .action = .max };
        }
        return null;
    }

    pub fn mruBump(self: *ClientList, win: u32) void {
        const i = self.indexOf(win) orelse return;
        const w = self.items[i];
        const f = self.frames[i];
        const bc = self.btn_close[i];
        const bm = self.btn_min[i];
        const bx = self.btn_max[i];
        const d = self.desktops[i];
        const s = self.saved[i];
        const st = self.states[i];
        const tr = self.transients[i];
        const sr = self.struts[i];
        const tl = self.title_len[i];
        const bw = self.border_widths[i];
        const fl = self.is_floating[i];
        const fr = self.float_rects[i];
        var tb: [max_title_len]u8 = undefined;
        @memcpy(&tb, &self.title_buf[i]);
        var j: usize = i;
        while (j + 1 < self.len) : (j += 1) {
            self.items[j] = self.items[j + 1];
            self.frames[j] = self.frames[j + 1];
            self.btn_close[j] = self.btn_close[j + 1];
            self.btn_min[j] = self.btn_min[j + 1];
            self.btn_max[j] = self.btn_max[j + 1];
            self.desktops[j] = self.desktops[j + 1];
            self.saved[j] = self.saved[j + 1];
            self.states[j] = self.states[j + 1];
            self.transients[j] = self.transients[j + 1];
            self.struts[j] = self.struts[j + 1];
            self.title_buf[j] = self.title_buf[j + 1];
            self.title_len[j] = self.title_len[j + 1];
            self.border_widths[j] = self.border_widths[j + 1];
            self.is_floating[j] = self.is_floating[j + 1];
            self.float_rects[j] = self.float_rects[j + 1];
        }
        self.items[self.len - 1] = w;
        self.frames[self.len - 1] = f;
        self.btn_close[self.len - 1] = bc;
        self.btn_min[self.len - 1] = bm;
        self.btn_max[self.len - 1] = bx;
        self.desktops[self.len - 1] = d;
        self.saved[self.len - 1] = s;
        self.states[self.len - 1] = st;
        self.transients[self.len - 1] = tr;
        self.struts[self.len - 1] = sr;
        self.title_buf[self.len - 1] = tb;
        self.title_len[self.len - 1] = tl;
        self.border_widths[self.len - 1] = bw;
        self.is_floating[self.len - 1] = fl;
        self.float_rects[self.len - 1] = fr;
    }

    fn isFocusableCandidate(self: *const ClientList, idx: usize, current_desktop: u32) bool {
        const d = self.desktops[idx];
        const st = self.states[idx];
        return (d == current_desktop or d == 0xFFFFFFFF or st.sticky) and !st.hidden and !st.skip_focus;
    }

    pub fn mruNext(self: *const ClientList, focused: u32, current_desktop: u32) ?u32 {
        if (self.len == 0) return null;
        // MRU is end of list. Find focused, then walk backward for next on same desktop.
        const idx = self.indexOf(focused) orelse return self.mruTop(current_desktop);
        var i: usize = idx;
        while (i > 0) {
            i -= 1;
            if (self.isFocusableCandidate(i, current_desktop)) return self.items[i];
        }
        // wrap
        i = self.len;
        while (i > idx + 1) {
            i -= 1;
            if (self.isFocusableCandidate(i, current_desktop)) return self.items[i];
        }
        return null;
    }

    pub fn mruPrev(self: *const ClientList, focused: u32, current_desktop: u32) ?u32 {
        if (self.len == 0) return null;
        const idx = self.indexOf(focused) orelse return self.mruTop(current_desktop);
        var i: usize = idx + 1;
        while (i < self.len) : (i += 1) {
            if (self.isFocusableCandidate(i, current_desktop)) return self.items[i];
        }
        i = 0;
        while (i < idx) : (i += 1) {
            if (self.isFocusableCandidate(i, current_desktop)) return self.items[i];
        }
        return null;
    }

    pub fn mruTop(self: *const ClientList, current_desktop: u32) ?u32 {
        var i: usize = self.len;
        while (i > 0) {
            i -= 1;
            if (self.isFocusableCandidate(i, current_desktop)) return self.items[i];
        }
        return null;
    }

    pub fn mruTopOnDesktop(self: *const ClientList, desktop: u32) ?u32 {
        return self.mruTopOnDesktopExcept(desktop, 0);
    }

    pub fn mruTopOnDesktopExcept(self: *const ClientList, desktop: u32, except: u32) ?u32 {
        var i: usize = self.len;
        while (i > 0) {
            i -= 1;
            if (except != 0 and self.items[i] == except) continue;
            if (self.isFocusableCandidate(i, desktop)) return self.items[i];
        }
        return null;
    }
};

pub const MonitorList = struct {
    items: []Rect = &.{},
    len: usize = 0,
    primary_index: usize = 0,
    allocator: std.mem.Allocator = std.heap.page_allocator,

    pub fn deinit(self: *MonitorList) void {
        if (self.items.len > 0) self.allocator.free(self.items);
        self.items = &.{};
        self.len = 0;
        self.primary_index = 0;
    }

    pub fn set(self: *MonitorList, monitors: []const Rect) bool {
        if (monitors.len == 0) {
            if (self.items.len > 0) self.allocator.free(self.items);
            self.items = &.{};
            self.len = 0;
            self.primary_index = 0;
            return true;
        }
        const old_primary: ?Rect = if (self.len > 0 and self.primary_index < self.len) self.items[self.primary_index] else null;
        if (self.items.len < monitors.len) {
            const new_items = self.allocator.alloc(Rect, monitors.len) catch return false;
            if (self.items.len > 0) self.allocator.free(self.items);
            self.items = new_items;
        }
        std.mem.copyForwards(Rect, self.items[0..monitors.len], monitors);
        self.len = monitors.len;
        self.primary_index = 0;
        if (old_primary) |old| {
            for (monitors[0..monitors.len], 0..) |m, idx| {
                if (m.x == old.x and m.y == old.y and m.w == old.w and m.h == old.h) {
                    self.primary_index = idx;
                    break;
                }
            }
        }
        return true;
    }

    pub fn setPrimary(self: *MonitorList, index: usize) void {
        self.primary_index = if (self.len == 0) 0 else @min(index, self.len - 1);
    }

    pub fn primary(self: *const MonitorList) ?Rect {
        if (self.len == 0) return null;
        return self.items[@min(self.primary_index, self.len - 1)];
    }
};

test "Rect.contains" {
    const r: Rect = .{ .x = 10, .y = 20, .w = 100, .h = 50 };
    try std.testing.expect(r.contains(10, 20));
    try std.testing.expect(r.contains(109, 69));
    try std.testing.expect(!r.contains(9, 20));
    try std.testing.expect(!r.contains(110, 20));
}

test "MonitorList.set keeps old monitors when allocation fails" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 1 });
    var list = MonitorList{ .allocator = failing.allocator() };
    defer list.deinit();
    const first = [_]Rect{.{ .x = 1, .y = 2, .w = 30, .h = 40 }};
    try std.testing.expect(list.set(&first));
    try std.testing.expectEqual(@as(usize, 1), list.len);
    const second = [_]Rect{
        .{ .x = 10, .y = 20, .w = 300, .h = 400 },
        .{ .x = 50, .y = 60, .w = 70, .h = 80 },
    };
    try std.testing.expect(!list.set(&second));
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expectEqual(@as(i16, 1), list.items[0].x);
}

test "ClientList add/remove/contains" {
    var c: ClientList = .{};
    try std.testing.expect(c.add(10, 100, 0));
    try std.testing.expect(c.add(20, 200, 1));
    try std.testing.expect(!c.add(10, 100, 0)); // dup
    try std.testing.expect(c.len == 2);
    try std.testing.expect(c.contains(10));
    try std.testing.expectEqual(@as(?u32, 1), c.desktopOf(20));
    c.setDesktop(20, 2);
    try std.testing.expectEqual(@as(?u32, 2), c.desktopOf(20));
    c.setSavedRect(20, .{ .x = 1, .y = 2, .w = 3, .h = 4 });
    try std.testing.expectEqual(@as(?Rect, .{ .x = 1, .y = 2, .w = 3, .h = 4 }), c.savedRect(20));
    c.remove(10);
    try std.testing.expect(!c.contains(10));
    try std.testing.expect(c.contains(20));
}

test "MonitorList stores rects" {
    var m: MonitorList = .{};
    try std.testing.expect(m.set(&.{
        .{ .x = 0, .y = 0, .w = 1920, .h = 1080 },
        .{ .x = 1920, .y = 0, .w = 1280, .h = 1024 },
    }));
    try std.testing.expectEqual(@as(usize, 2), m.len);
    try std.testing.expectEqual(@as(i16, 1920), m.items[1].x);
    try std.testing.expect(m.primary() != null);
    m.setPrimary(1);
    try std.testing.expectEqual(@as(i16, 1920), m.primary().?.x);
    // Reordering monitors keeps the same primary monitor rect.
    try std.testing.expect(m.set(&.{
        .{ .x = 1920, .y = 0, .w = 1280, .h = 1024 },
        .{ .x = 0, .y = 0, .w = 1920, .h = 1080 },
    }));
    try std.testing.expectEqual(@as(usize, 0), m.primary_index);
    try std.testing.expectEqual(@as(i16, 1920), m.primary().?.x);
    // Shrinking away the old primary falls back to the first monitor.
    try std.testing.expect(m.set(&.{
        .{ .x = 0, .y = 0, .w = 1920, .h = 1080 },
    }));
    try std.testing.expectEqual(@as(usize, 0), m.primary_index);
    try std.testing.expectEqual(@as(i16, 0), m.primary().?.x);
}

test "MRU bump and next" {
    var c: ClientList = .{};
    _ = c.add(1, 10, 0);
    _ = c.add(2, 20, 0);
    _ = c.add(3, 30, 0);
    c.mruBump(2); // order becomes 1,3,2
    try std.testing.expectEqual(@as(?u32, 2), c.mruTop(0));
    try std.testing.expectEqual(@as(?u32, 3), c.mruNext(2, 0));
    try std.testing.expectEqual(@as(?u32, 1), c.mruNext(3, 0));
    try std.testing.expectEqual(@as(?u32, 2), c.mruNext(1, 0)); // wrap
}

test "MRU prev wraps" {
    var c: ClientList = .{};
    _ = c.add(1, 10, 0);
    _ = c.add(2, 20, 0);
    _ = c.add(3, 30, 0);
    c.mruBump(2); // order becomes 1,3,2
    try std.testing.expectEqual(@as(?u32, 1), c.mruPrev(2, 0));
    try std.testing.expectEqual(@as(?u32, 3), c.mruPrev(1, 0));
    try std.testing.expectEqual(@as(?u32, 2), c.mruPrev(3, 0)); // wrap
}

test "MRU skips hidden windows" {
    var c: ClientList = .{};
    _ = c.add(1, 10, 0);
    _ = c.add(2, 20, 0);
    _ = c.add(3, 30, 0);
    var st = c.state(3) orelse unreachable;
    st.hidden = true;
    c.setState(3, st);
    try std.testing.expectEqual(@as(?u32, 2), c.mruTop(0));
}


test "ClientList MRU skips hidden and skip_focus candidates" {
    var c = ClientList{};
    _ = c.add(1, 0, 0); // hidden
    _ = c.add(2, 0, 0); // skip_focus (dock)
    _ = c.add(3, 0, 0);
    _ = c.add(4, 0, 0);
    c.mruBump(1);
    c.mruBump(2);
    c.mruBump(3);
    c.mruBump(4); // order 1,2,3,4 (4 is top)
    var st2 = c.state(2).?;
    st2.skip_focus = true;
    c.setState(2, st2);
    var st1 = c.state(1).?;
    st1.hidden = true;
    c.setState(1, st1);
    try std.testing.expectEqual(@as(?u32, 4), c.mruTopOnDesktop(0));
    try std.testing.expectEqual(@as(?u32, 3), c.mruNext(4, 0));
    try std.testing.expectEqual(@as(?u32, 4), c.mruNext(3, 0));
    try std.testing.expectEqual(@as(?u32, 3), c.mruPrev(4, 0));
    try std.testing.expectEqual(@as(?u32, 3), c.mruTopOnDesktopExcept(0, 4));
}

test "ClientList preserves transient and strut across remove and mruBump" {
    var c: ClientList = .{};
    _ = c.add(1, 10, 0);
    _ = c.add(2, 20, 0);
    _ = c.add(3, 30, 0);
    c.setTransientFor(2, 1);
    const strut: PartialStrut = .{ .top = 24, .top_start_x = 10, .top_end_x = 200, .partial = true };
    c.setStrut(2, strut);
    c.mruBump(2);
    try std.testing.expectEqual(@as(?u32, 1), c.transientFor(2));
    try std.testing.expectEqual(strut, c.strutOf(2).?);
    c.remove(1);
    try std.testing.expectEqual(@as(?u32, null), c.transientFor(2));
    try std.testing.expectEqual(strut, c.strutOf(2).?);
}

test "ClientList remove clears all dangling transient parents" {
    var c: ClientList = .{};
    _ = c.add(1, 10, 0);
    _ = c.add(2, 20, 1);
    _ = c.add(3, 30, 2);
    _ = c.add(4, 40, 2);
    c.setTransientFor(2, 1);
    c.setTransientFor(3, 1);
    c.setTransientFor(4, 2);
    c.remove(1);
    try std.testing.expectEqual(@as(?u32, null), c.transientFor(2));
    try std.testing.expectEqual(@as(?u32, null), c.transientFor(3));
    try std.testing.expectEqual(@as(?u32, 2), c.transientFor(4));
    try std.testing.expectEqual(@as(usize, 3), c.len);
    try std.testing.expectEqual(@as(u32, 2), c.items[0]);
    try std.testing.expectEqual(@as(u32, 3), c.items[1]);
    try std.testing.expectEqual(@as(u32, 4), c.items[2]);
}

test "StateFlags exposes extended EWMH states independently" {
    var st: StateFlags = .{};
    st.below = true;
    st.modal = true;
    st.sticky = true;
    st.skip_taskbar = true;
    st.skip_pager = true;
    st.shaded = true;
    try std.testing.expect(!st.maximized_h and st.below and st.modal and st.sticky);
}

test "ClientList title set/get and clear on add" {
    var cl = ClientList{};
    try std.testing.expect(cl.add(10, 100, 0));
    cl.setTitle(10, "hello");
    try std.testing.expectEqualStrings("hello", cl.titleOf(10));
    cl.setTitle(10, "world");
    try std.testing.expectEqualStrings("world", cl.titleOf(10));
    cl.remove(10);
    try std.testing.expect(cl.add(10, 100, 0));
    try std.testing.expectEqualStrings("", cl.titleOf(10));
}

test "ClientList remove preserves MRU order and titles" {
    var cl = ClientList{};
    try std.testing.expect(cl.add(1, 10, 0));
    try std.testing.expect(cl.add(2, 20, 0));
    try std.testing.expect(cl.add(3, 30, 0));
    cl.setTitle(1, "one");
    cl.setTitle(2, "two");
    cl.setTitle(3, "three");
    cl.remove(1);
    try std.testing.expectEqualStrings("three", cl.titleOf(3));
    try std.testing.expectEqualStrings("two", cl.titleOf(2));
    try std.testing.expect(!cl.contains(1));
    try std.testing.expectEqual(@as(usize, 2), cl.len);
    try std.testing.expectEqual(@as(u32, 2), cl.items[0]);
    try std.testing.expectEqual(@as(u32, 3), cl.items[1]);
    cl.remove(3);
    try std.testing.expectEqual(@as(usize, 1), cl.len);
    try std.testing.expectEqual(@as(u32, 2), cl.items[0]);
}

test "ClientList deinit preserves custom allocator" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var cl = ClientList{ .allocator = failing.allocator() };
    try std.testing.expect(cl.add(1, 10, 0));
    cl.deinit();
    try std.testing.expectEqual(@as(usize, 0), cl.len);
    try std.testing.expect(cl.allocator.ptr == failing.allocator().ptr);
}

test "ClientList transient cycles and self-parent are rejected" {
    var c = ClientList{};
    _ = c.add(1, 10, 0);
    _ = c.add(2, 20, 0);
    _ = c.add(3, 30, 0);
    c.setTransientFor(2, 1);
    c.setTransientFor(3, 2);
    c.setTransientFor(1, 3); // would create 1 -> 3 -> 2 -> 1
    try std.testing.expectEqual(@as(?u32, null), c.transientFor(1));
    c.setTransientFor(1, 1); // self-parent
    try std.testing.expectEqual(@as(?u32, null), c.transientFor(1));
    c.setTransientFor(1, 2); // direct cycle 1 -> 2 -> 1
    try std.testing.expectEqual(@as(?u32, null), c.transientFor(1));
}

test "ClientList sticky window stays focusable on another desktop" {
    var c = ClientList{};
    _ = c.add(1, 10, 0);
    _ = c.add(2, 20, 0);
    c.setDesktop(1, 2);
    c.setDesktop(2, 1);
    var st = c.state(1).?;
    st.sticky = true;
    c.setState(1, st);
    try std.testing.expectEqual(@as(?u32, 1), c.mruTop(0));
    try std.testing.expectEqual(@as(?u32, 2), c.mruTop(1));
}

test "ClientList mruBump preserves titles" {
    var cl = ClientList{};
    try std.testing.expect(cl.add(1, 10, 0));
    try std.testing.expect(cl.add(2, 20, 0));
    try std.testing.expect(cl.add(3, 30, 0));
    cl.setTitle(1, "one");
    cl.setTitle(2, "two");
    cl.setTitle(3, "three");
    cl.mruBump(1);
    try std.testing.expectEqualStrings("one", cl.titleOf(1));
    try std.testing.expectEqualStrings("two", cl.titleOf(2));
    try std.testing.expectEqualStrings("three", cl.titleOf(3));
    try std.testing.expectEqual(@as(u32, 2), cl.items[0]);
    try std.testing.expectEqual(@as(u32, 3), cl.items[1]);
    try std.testing.expectEqual(@as(u32, 1), cl.items[2]);
}

test "ClientList.setTitle truncates on UTF-8 boundary" {
    var cl: ClientList = .{};
    defer cl.deinit();
    try std.testing.expect(cl.add(1, 0, 0));
    // Fill with ASCII then a multibyte char that would cross max_title_len.
    var title: [ClientList.max_title_len + 4]u8 = [_]u8{'a'} ** (ClientList.max_title_len + 4);
    // Place a 2-byte UTF-8 sequence at the boundary (0xC3 0xA9 = é)
    title[ClientList.max_title_len - 1] = 0xC3;
    title[ClientList.max_title_len] = 0xA9;
    cl.setTitle(1, &title);
    const got = cl.titleOf(1);
    try std.testing.expect(got.len <= ClientList.max_title_len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(got));
}
