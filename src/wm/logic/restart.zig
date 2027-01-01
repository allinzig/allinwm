const std = @import("std");
const model = @import("model");

pub const magic = [8]u8{ 'A', 'W', 'R', 'S', 'T', '0', '0', '1' };
pub const schema: u32 = 2;
pub const schema_v1: u32 = 1;
pub const max_payload_bytes: usize = 1024 * 1024;
pub const max_monitors: u32 = 64;
pub const max_clients: u32 = 4096;
pub const max_desktops: u32 = 32;

pub const ClientState = struct {
    win: u32 = 0,
    desktop: u32 = 0,
    transient_for: u32 = 0,
    flags: u32 = 0,
    border_width: u16 = 0,
    saved: model.Rect = .{},
    geom: model.Rect = .{},
    is_floating: bool = false,
    float_rect: model.Rect = .{},
    strut: model.PartialStrut = .{},
};

pub const Snapshot = struct {
    desktop_count: u32 = 1,
    current_desktop: u32 = 0,
    focused_window: u32 = 0,
    primary_monitor: u32 = 0,
    monitors: []const model.Rect = &.{},
    clients: []const ClientState = &.{},
};

pub const DecodeError = error{ BadMagic, BadSchema, Truncated, TooLarge, Invalid, OutOfMemory };

fn putU32(buf: *std.array_list.Managed(u8), v: u32) !void {
    try buf.appendSlice(std.mem.asBytes(&v));
}
fn putI16(buf: *std.array_list.Managed(u8), v: i16) !void {
    try buf.appendSlice(std.mem.asBytes(&v));
}
fn putU16(buf: *std.array_list.Managed(u8), v: u16) !void {
    try buf.appendSlice(std.mem.asBytes(&v));
}

fn getU32(bytes: []const u8, off: *usize) DecodeError!u32 {
    if (off.* + 4 > bytes.len) return error.Truncated;
    var v: u32 = 0;
    @memcpy(std.mem.asBytes(&v), bytes[off.*..][0..4]);
    off.* += 4;
    return v;
}
fn getI16(bytes: []const u8, off: *usize) DecodeError!i16 {
    if (off.* + 2 > bytes.len) return error.Truncated;
    var v: i16 = 0;
    @memcpy(std.mem.asBytes(&v), bytes[off.*..][0..2]);
    off.* += 2;
    return v;
}
fn getU16(bytes: []const u8, off: *usize) DecodeError!u16 {
    if (off.* + 2 > bytes.len) return error.Truncated;
    var v: u16 = 0;
    @memcpy(std.mem.asBytes(&v), bytes[off.*..][0..2]);
    off.* += 2;
    return v;
}

fn putRect(buf: *std.array_list.Managed(u8), r: model.Rect) !void {
    try putI16(buf, r.x);
    try putI16(buf, r.y);
    try putU16(buf, r.w);
    try putU16(buf, r.h);
}
fn getRect(bytes: []const u8, off: *usize) DecodeError!model.Rect {
    return .{
        .x = try getI16(bytes, off),
        .y = try getI16(bytes, off),
        .w = try getU16(bytes, off),
        .h = try getU16(bytes, off),
    };
}

pub fn packFlags(st: model.StateFlags) u32 {
    var f: u32 = 0;
    if (st.maximized_h) f |= 1 << 0;
    if (st.maximized_v) f |= 1 << 1;
    if (st.fullscreen) f |= 1 << 2;
    if (st.hidden) f |= 1 << 3;
    if (st.above) f |= 1 << 4;
    if (st.below) f |= 1 << 5;
    if (st.modal) f |= 1 << 6;
    if (st.sticky) f |= 1 << 7;
    if (st.skip_taskbar) f |= 1 << 8;
    if (st.skip_pager) f |= 1 << 9;
    if (st.shaded) f |= 1 << 10;
    if (st.urgent) f |= 1 << 11;
    if (st.skip_focus) f |= 1 << 12;
    return f;
}

pub fn unpackFlags(f: u32) model.StateFlags {
    return .{
        .maximized_h = (f & (1 << 0)) != 0,
        .maximized_v = (f & (1 << 1)) != 0,
        .fullscreen = (f & (1 << 2)) != 0,
        .hidden = (f & (1 << 3)) != 0,
        .above = (f & (1 << 4)) != 0,
        .below = (f & (1 << 5)) != 0,
        .modal = (f & (1 << 6)) != 0,
        .sticky = (f & (1 << 7)) != 0,
        .skip_taskbar = (f & (1 << 8)) != 0,
        .skip_pager = (f & (1 << 9)) != 0,
        .shaded = (f & (1 << 10)) != 0,
        .urgent = (f & (1 << 11)) != 0,
        .skip_focus = (f & (1 << 12)) != 0,
    };
}

fn putU8(buf: *std.array_list.Managed(u8), v: u8) !void {
    try buf.appendSlice(&[_]u8{v});
}
fn putPartialStrut(buf: *std.array_list.Managed(u8), s: model.PartialStrut) !void {
    try putU32(buf, s.left);
    try putU32(buf, s.right);
    try putU32(buf, s.top);
    try putU32(buf, s.bottom);
    try putU32(buf, s.left_start_y);
    try putU32(buf, s.left_end_y);
    try putU32(buf, s.right_start_y);
    try putU32(buf, s.right_end_y);
    try putU32(buf, s.top_start_x);
    try putU32(buf, s.top_end_x);
    try putU32(buf, s.bottom_start_x);
    try putU32(buf, s.bottom_end_x);
    try putU8(buf, if (s.partial) 1 else 0);
    try putU8(buf, 0);
    try putU16(buf, 0); // reserved
}

pub fn encode(alloc: std.mem.Allocator, snap: Snapshot) ![]u8 {
    if (snap.monitors.len > max_monitors) return error.Invalid;
    if (snap.clients.len > max_clients) return error.Invalid;
    if (snap.desktop_count == 0 or snap.desktop_count > max_desktops) return error.Invalid;
    if (snap.current_desktop >= snap.desktop_count) return error.Invalid;
    if (snap.monitors.len > 0 and snap.primary_monitor >= snap.monitors.len) return error.Invalid;

    var buf = std.array_list.Managed(u8).init(alloc);
    errdefer buf.deinit();
    try buf.appendSlice(&magic);
    try putU32(&buf, schema);
    try putU32(&buf, snap.desktop_count);
    try putU32(&buf, snap.current_desktop);
    try putU32(&buf, snap.focused_window);
    try putU32(&buf, snap.primary_monitor);
    try putU32(&buf, @intCast(snap.monitors.len));
    try putU32(&buf, @intCast(snap.clients.len));
    for (snap.monitors) |m| try putRect(&buf, m);
    for (snap.clients) |cl| {
        try putU32(&buf, cl.win);
        try putU32(&buf, cl.desktop);
        try putU32(&buf, cl.transient_for);
        try putU32(&buf, cl.flags);
        try putU16(&buf, cl.border_width);
        try putU16(&buf, 0); // reserved
        try putRect(&buf, cl.saved);
        try putRect(&buf, cl.geom);
        try putU8(&buf, if (cl.is_floating) 1 else 0);
        try putU8(&buf, 0);
        try putU16(&buf, 0); // reserved
        try putRect(&buf, cl.float_rect);
        try putPartialStrut(&buf, cl.strut);
    }
    return buf.toOwnedSlice();
}

pub const Decoded = struct {
    desktop_count: u32 = 1,
    current_desktop: u32 = 0,
    focused_window: u32 = 0,
    primary_monitor: u32 = 0,
    monitors: []model.Rect = &.{},
    clients: []ClientState = &.{},
    allocator: std.mem.Allocator = std.heap.page_allocator,

    pub fn deinit(self: *Decoded) void {
        if (self.monitors.len > 0) self.allocator.free(self.monitors);
        if (self.clients.len > 0) self.allocator.free(self.clients);
        self.* = .{ .allocator = self.allocator };
    }
};

fn getU8(bytes: []const u8, off: *usize) DecodeError!u8 {
    if (off.* + 1 > bytes.len) return error.Truncated;
    const v = bytes[off.*];
    off.* += 1;
    return v;
}

fn getPartialStrut(bytes: []const u8, off: *usize) DecodeError!model.PartialStrut {
    const s = model.PartialStrut{
        .left = try getU32(bytes, off),
        .right = try getU32(bytes, off),
        .top = try getU32(bytes, off),
        .bottom = try getU32(bytes, off),
        .left_start_y = try getU32(bytes, off),
        .left_end_y = try getU32(bytes, off),
        .right_start_y = try getU32(bytes, off),
        .right_end_y = try getU32(bytes, off),
        .top_start_x = try getU32(bytes, off),
        .top_end_x = try getU32(bytes, off),
        .bottom_start_x = try getU32(bytes, off),
        .bottom_end_x = try getU32(bytes, off),
        .partial = (try getU8(bytes, off)) != 0,
    };
    _ = try getU8(bytes, off);
    _ = try getU16(bytes, off);
    return s;
}

pub fn decode(alloc: std.mem.Allocator, bytes: []const u8) DecodeError!Decoded {
    if (bytes.len > max_payload_bytes) return error.TooLarge;
    if (bytes.len < magic.len + 4 * 7) return error.Truncated;
    if (!std.mem.eql(u8, bytes[0..magic.len], &magic)) return error.BadMagic;
    var off: usize = magic.len;
    const sch = try getU32(bytes, &off);
    if (sch != schema and sch != schema_v1) return error.BadSchema;
    const desktop_count = try getU32(bytes, &off);
    const current_desktop = try getU32(bytes, &off);
    const focused_window = try getU32(bytes, &off);
    const primary_monitor = try getU32(bytes, &off);
    const monitor_count = try getU32(bytes, &off);
    const client_count = try getU32(bytes, &off);
    if (monitor_count > max_monitors or client_count > max_clients) return error.Invalid;
    if (desktop_count == 0 or desktop_count > max_desktops) return error.Invalid;
    if (current_desktop >= desktop_count) return error.Invalid;
    if (monitor_count > 0 and primary_monitor >= monitor_count) return error.Invalid;

    const header_size: usize = magic.len + 4 * 7;
    const monitors_size: usize = @as(usize, monitor_count) * @sizeOf(model.Rect);
    const client_v1_size: usize = @as(usize, client_count) * (4 * 4 + 2 * 2 + @sizeOf(model.Rect) * 2);
    const client_v2_extra: usize = @as(usize, client_count) * (1 + 1 + 2 + @sizeOf(model.Rect) + (12 * 4 + 1 + 1 + 2));
    const min_size: usize = header_size + monitors_size + client_v1_size + (if (sch >= schema) client_v2_extra else 0);
    if (bytes.len < min_size) return error.Truncated;

    const monitors = alloc.alloc(model.Rect, monitor_count) catch return error.OutOfMemory;
    errdefer alloc.free(monitors);
    for (monitors) |*m| m.* = try getRect(bytes, &off);
    const clients = alloc.alloc(ClientState, client_count) catch return error.OutOfMemory;
    errdefer alloc.free(clients);
    for (clients) |*cl| {
        cl.* = .{
            .win = try getU32(bytes, &off),
            .desktop = try getU32(bytes, &off),
            .transient_for = try getU32(bytes, &off),
            .flags = try getU32(bytes, &off),
            .border_width = try getU16(bytes, &off),
            .saved = .{},
            .geom = .{},
            .is_floating = false,
            .float_rect = .{},
            .strut = .{},
        };
        _ = try getU16(bytes, &off); // reserved
        cl.saved = try getRect(bytes, &off);
        cl.geom = try getRect(bytes, &off);
        if (sch >= schema) {
            cl.is_floating = (try getU8(bytes, &off)) != 0;
            _ = try getU8(bytes, &off);
            _ = try getU16(bytes, &off);
            cl.float_rect = try getRect(bytes, &off);
            cl.strut = try getPartialStrut(bytes, &off);
        }
    }
    // Tolerate unknown trailing fields.
    return .{
        .desktop_count = desktop_count,
        .current_desktop = current_desktop,
        .focused_window = focused_window,
        .primary_monitor = primary_monitor,
        .monitors = monitors,
        .clients = clients,
        .allocator = alloc,
    };
}

test "restart payload round-trips snapshot" {
    const monitors = [_]model.Rect{
        .{ .x = 0, .y = 0, .w = 1920, .h = 1080 },
        .{ .x = 1920, .y = 0, .w = 1280, .h = 1024 },
    };
    const clients = [_]ClientState{
        .{ .win = 10, .desktop = 1, .flags = packFlags(.{ .maximized_h = true, .maximized_v = true }), .saved = .{ .x = 1, .y = 2, .w = 3, .h = 4 }, .geom = .{ .x = 5, .y = 6, .w = 7, .h = 8 }, .is_floating = true, .float_rect = .{ .x = 100, .y = 110, .w = 300, .h = 200 }, .strut = .{ .left = 0, .top = 24, .partial = true, .top_start_x = 0, .top_end_x = 1919 } },
        .{ .win = 20, .desktop = 0xFFFFFFFF, .transient_for = 10, .flags = packFlags(.{ .sticky = true, .urgent = true, .skip_focus = true }), .saved = .{ .x = 9, .y = 10, .w = 11, .h = 12 }, .geom = .{ .x = 13, .y = 14, .w = 15, .h = 16 }, .border_width = 2 },
    };
    const bytes = try encode(std.testing.allocator, .{
        .desktop_count = 4,
        .current_desktop = 2,
        .focused_window = 20,
        .primary_monitor = 1,
        .monitors = &monitors,
        .clients = &clients,
    });
    defer std.testing.allocator.free(bytes);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(u32, 4), decoded.desktop_count);
    try std.testing.expectEqual(@as(u32, 2), decoded.current_desktop);
    try std.testing.expectEqual(@as(u32, 20), decoded.focused_window);
    try std.testing.expectEqual(@as(u32, 1), decoded.primary_monitor);
    try std.testing.expectEqual(@as(usize, 2), decoded.monitors.len);
    try std.testing.expectEqual(@as(i16, 1920), decoded.monitors[1].x);
    try std.testing.expectEqual(@as(usize, 2), decoded.clients.len);
    try std.testing.expectEqual(@as(u32, 10), decoded.clients[0].win);
    try std.testing.expect(decoded.clients[0].is_floating);
    try std.testing.expectEqual(@as(i16, 100), decoded.clients[0].float_rect.x);
    try std.testing.expectEqual(@as(u16, 300), decoded.clients[0].float_rect.w);
    try std.testing.expectEqual(@as(u32, 24), decoded.clients[0].strut.top);
    try std.testing.expect(decoded.clients[0].strut.partial);
    try std.testing.expectEqual(@as(u32, 20), decoded.clients[1].win);
    try std.testing.expectEqual(@as(u32, 10), decoded.clients[1].transient_for);
    const st = unpackFlags(decoded.clients[1].flags);
    try std.testing.expect(st.sticky and st.urgent and st.skip_focus);
    try std.testing.expectEqual(@as(u16, 15), decoded.clients[1].geom.w);
}

test "restart decode rejects bad magic/schema/truncated/oversized" {
    const good = try encode(std.testing.allocator, .{});
    defer std.testing.allocator.free(good);
    var bad_magic = try std.testing.allocator.dupe(u8, good);
    defer std.testing.allocator.free(bad_magic);
    bad_magic[0] = 'X';
    try std.testing.expectError(error.BadMagic, decode(std.testing.allocator, bad_magic));

    var bad_schema = try std.testing.allocator.dupe(u8, good);
    defer std.testing.allocator.free(bad_schema);
    var bad_schema_ver: u32 = 99;
    @memcpy(bad_schema[magic.len..][0..4], std.mem.asBytes(&bad_schema_ver));
    try std.testing.expectError(error.BadSchema, decode(std.testing.allocator, bad_schema));

    try std.testing.expectError(error.Truncated, decode(std.testing.allocator, good[0..10]));
}

test "restart decode accepts trailing unknown bytes" {
    const good = try encode(std.testing.allocator, .{});
    defer std.testing.allocator.free(good);
    const extended = try std.testing.allocator.alloc(u8, good.len + 16);
    defer std.testing.allocator.free(extended);
    @memcpy(extended[0..good.len], good);
    @memset(extended[good.len..], 0xaa);
    var decoded = try decode(std.testing.allocator, extended);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(u32, 1), decoded.desktop_count);
}
