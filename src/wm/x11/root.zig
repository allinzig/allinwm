const std = @import("std");
const shared = @import("shared");
const model = @import("model");
const logic = @import("logic");

const c = @cImport({
    @cDefine("_FORTIFY_SOURCE", "0");
    @cInclude("xcb/xcb.h");
    @cInclude("xcb/xcb_keysyms.h");
    @cInclude("xcb/randr.h");
    @cInclude("xcb/xinput.h");
    @cInclude("xkbcommon/xkbcommon.h");
    @cInclude("xkbcommon/xkbcommon-x11.h");
    @cInclude("stdlib.h");
    @cInclude("stdio.h");
    @cInclude("unistd.h");
    @cInclude("sys/timerfd.h");
    @cInclude("poll.h");
});

extern var xcb_randr_id: c.xcb_extension_t;
extern var xcb_input_id: c.xcb_extension_t;

const XK_Return: c.xcb_keysym_t = 0xff0d;
const XK_Tab: c.xcb_keysym_t = 0xff09;
const XK_q: c.xcb_keysym_t = 0x0071;
const XK_m: c.xcb_keysym_t = 0x006d;
const XK_f: c.xcb_keysym_t = 0x0066;
const XK_1: c.xcb_keysym_t = 0x0031;
const XK_2: c.xcb_keysym_t = 0x0032;
const XK_3: c.xcb_keysym_t = 0x0033;
const XK_4: c.xcb_keysym_t = 0x0034;
const XK_5: c.xcb_keysym_t = 0x0035;
const XK_6: c.xcb_keysym_t = 0x0036;
const XK_7: c.xcb_keysym_t = 0x0037;
const XK_8: c.xcb_keysym_t = 0x0038;
const XK_9: c.xcb_keysym_t = 0x0039;
const XK_F1: c.xcb_keysym_t = 0xffbe;
const XK_c: c.xcb_keysym_t = 0x0063;

pub const Error = error{
    ConnectFailed,
    NoScreen,
    WmAlreadyRunning,
};

pub const RandrInfo = struct {
    base: u8 = 0,
    available: bool = false,
    has_monitors: bool = false,
};

pub fn run(replace: bool) Error!void {
    loadConfig();
    var preferred_screen: c_int = 0;
    const conn = c.xcb_connect(null, &preferred_screen) orelse return error.ConnectFailed;
    defer c.xcb_disconnect(conn);

    if (c.xcb_connection_has_error(conn) != 0) return error.ConnectFailed;

    const screen_info = rootScreen(conn, preferred_screen) orelse return error.NoScreen;
    const screen = screen_info.screen;
    const screen_num = screen_info.index;
    const root = screen.root;
    std.log.info("connected: screen={d} root=0x{x} {d}x{d}", .{ screen_num, root, screen.width_in_pixels, screen.height_in_pixels });

    const wm_s_atom = try becomeWm(conn, screen, screen_num, replace);

    const randr = setupRandr(conn, root);
    var monitors = queryMonitors(conn, root, screen, randr);
    std.log.info("monitors: {d}", .{monitors.len});

    const tfd = c.timerfd_create(c.CLOCK_MONOTONIC, 0);
    g_sync_tfd = tfd;
    defer if (tfd >= 0) {
        _ = c.close(tfd);
        g_sync_tfd = -1;
    };

    std.log.info("wm: claimed WM_S{d} and SubstructureRedirect, entering event loop", .{screen_num});
    eventLoop(conn, screen, screen_num, wm_s_atom, &monitors, randr, tfd);
}

fn rootScreen(conn: *c.xcb_connection_t, preferred: c_int) ?struct { screen: *c.xcb_screen_t, index: c_int } {
    const setup = c.xcb_get_setup(conn);
    var iter = c.xcb_setup_roots_iterator(setup);
    if (iter.rem < 1) return null;
    var index: c_int = 0;
    const want = if (preferred >= 0 and preferred < iter.rem) preferred else 0;
    while (iter.rem > 0 and index < want) : (index += 1) c.xcb_screen_next(&iter);
    if (iter.rem < 1) return null;
    return .{ .screen = iter.data, .index = index };
}

fn initXkb(conn: *c.xcb_connection_t) void {
    // shortcut: probe/init only; upgrade to full xkb state + keymap event handling for layout-aware grabs.
    const ctx = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS) orelse return;
    defer c.xkb_context_unref(ctx);
    const device_id = c.xkb_x11_get_core_keyboard_device_id(conn);
    if (device_id == -1) return;
    const keymap = c.xkb_x11_keymap_new_from_device(ctx, conn, device_id, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return;
    defer c.xkb_keymap_unref(keymap);
    std.log.info("xkbcommon-x11 keymap loaded (device {d})", .{device_id});
}

fn becomeWm(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, screen_num: c_int, replace: bool) Error!c.xcb_atom_t {
    // Claim WM_S{screen} selection (ICCCM).
    var name_buf: [32]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "WM_S{d}", .{screen_num}) catch unreachable;

    const atom_cookie = c.xcb_intern_atom(conn, 0, @intCast(name.len), name.ptr);
    const atom_reply = c.xcb_intern_atom_reply(conn, atom_cookie, null);
    if (atom_reply == null) return error.ConnectFailed;
    defer std.c.free(atom_reply);
    const wm_s_atom = atom_reply.*.atom;

    // If another WM owns WM_S{screen}, only replace when asked.
    const owner_cookie = c.xcb_get_selection_owner(conn, wm_s_atom);
    const owner_reply = c.xcb_get_selection_owner_reply(conn, owner_cookie, null);
    if (owner_reply == null) return error.ConnectFailed;
    const old_owner = owner_reply.*.owner;
    std.c.free(owner_reply);
    if (old_owner != c.XCB_NONE and !replace) {
        std.log.err("another WM owns {s} (use --replace)", .{name});
        return error.WmAlreadyRunning;
    }

    const sel_cookie = c.xcb_set_selection_owner_checked(conn, screen.root, wm_s_atom, c.XCB_CURRENT_TIME);
    if (c.xcb_request_check(conn, sel_cookie)) |err| {
        std.c.free(err);
        std.log.err("could not claim {s} selection", .{name});
        return error.WmAlreadyRunning;
    }
    _ = c.xcb_flush(conn);

    // Claim SubstructureRedirect on root; retry briefly when replacing.
    const mask: u32 = c.XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | c.XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY | c.XCB_EVENT_MASK_PROPERTY_CHANGE;
    const value = [_]u32{mask};
    var attempts: u8 = if (replace and old_owner != c.XCB_NONE) 50 else 1;
    while (attempts > 0) : (attempts -= 1) {
        const cw_cookie = c.xcb_change_window_attributes_checked(conn, screen.root, c.XCB_CW_EVENT_MASK, &value);
        const err = c.xcb_request_check(conn, cw_cookie);
        if (err == null) {
            setupEwmh(conn, screen);
            initXkb(conn);
            grabKeys(conn, screen.root);
            return wm_s_atom;
        }
        std.c.free(err);
        if (attempts == 1) break;
        _ = c.usleep(100_000);
    }

    _ = c.xcb_set_selection_owner(conn, c.XCB_NONE, wm_s_atom, c.XCB_CURRENT_TIME);
    _ = c.xcb_flush(conn);
    std.log.err("another WM is already running (SubstructureRedirect denied)", .{});
    return error.WmAlreadyRunning;
}

fn grabKeys(conn: *c.xcb_connection_t, root: c.xcb_window_t) void {
    const syms = c.xcb_key_symbols_alloc(conn) orelse return;
    defer c.xcb_key_symbols_free(syms);

    grabKeySym(conn, root, syms, XK_Return, c.XCB_MOD_MASK_4);
    grabKeySym(conn, root, syms, XK_q, c.XCB_MOD_MASK_4);
    grabKeySym(conn, root, syms, XK_q, c.XCB_MOD_MASK_4 | c.XCB_MOD_MASK_SHIFT);
    grabKeySym(conn, root, syms, XK_m, c.XCB_MOD_MASK_4);
    grabKeySym(conn, root, syms, XK_m, c.XCB_MOD_MASK_4 | c.XCB_MOD_MASK_SHIFT);
    grabKeySym(conn, root, syms, XK_f, c.XCB_MOD_MASK_4);
    grabKeySym(conn, root, syms, XK_Tab, c.XCB_MOD_MASK_4);
    grabKeySym(conn, root, syms, XK_Tab, c.XCB_MOD_MASK_4 | c.XCB_MOD_MASK_SHIFT);
    grabKeySym(conn, root, syms, XK_F1, c.XCB_MOD_MASK_4);
    grabKeySym(conn, root, syms, XK_c, c.XCB_MOD_MASK_4 | c.XCB_MOD_MASK_SHIFT);
    grabDesktopKeys(conn, root, syms, g_config.desktops);
}

fn grabDesktopKeys(conn: *c.xcb_connection_t, root: c.xcb_window_t, syms: *c.xcb_key_symbols_t, count: u32) void {
    const desktop_keys = [_]c.xcb_keysym_t{ XK_1, XK_2, XK_3, XK_4, XK_5, XK_6, XK_7, XK_8, XK_9 };
    for (desktop_keys[0..@min(count, 9)]) |k| {
        grabKeySym(conn, root, syms, k, c.XCB_MOD_MASK_4);
        grabKeySym(conn, root, syms, k, c.XCB_MOD_MASK_4 | c.XCB_MOD_MASK_SHIFT);
    }
}

fn ungrabDesktopKeys(conn: *c.xcb_connection_t, root: c.xcb_window_t, syms: *c.xcb_key_symbols_t) void {
    const desktop_keys = [_]c.xcb_keysym_t{ XK_1, XK_2, XK_3, XK_4, XK_5, XK_6, XK_7, XK_8, XK_9 };
    const masks = [_]u16{ c.XCB_MOD_MASK_4, c.XCB_MOD_MASK_4 | c.XCB_MOD_MASK_SHIFT };
    for (desktop_keys) |k| {
        const keycodes = c.xcb_key_symbols_get_keycode(syms, k) orelse continue;
        defer std.c.free(keycodes);
        var i: usize = 0;
        while (keycodes[i] != 0) : (i += 1) {
            for (masks) |m| _ = c.xcb_ungrab_key(conn, keycodes[i], root, m);
        }
    }
}

fn grabKeySym(
    conn: *c.xcb_connection_t,
    root: c.xcb_window_t,
    syms: *c.xcb_key_symbols_t,
    keysym: c.xcb_keysym_t,
    modifiers: u16,
) void {
    const keycodes = c.xcb_key_symbols_get_keycode(syms, keysym);
    if (keycodes == null) return;
    defer std.c.free(keycodes);
    var i: usize = 0;
    while (keycodes[i] != 0) : (i += 1) {
        _ = c.xcb_grab_key(conn, 0, root, modifiers, keycodes[i], c.XCB_GRAB_MODE_ASYNC, c.XCB_GRAB_MODE_ASYNC);
    }
}

const RawKeyState = struct {
    active: bool = false,
    major_opcode: u8 = 0,
    mod4: bool = false,
    shift: bool = false,
    mod4_count: u8 = 0,
    shift_count: u8 = 0,
    mod4_codes: [16]u8 = [_]u8{0} ** 16,
    shift_codes: [16]u8 = [_]u8{0} ** 16,

    fn isMod4(self: *const RawKeyState, keycode: u8) bool {
        for (self.mod4_codes[0..@as(usize, self.mod4_count)]) |kc| {
            if (kc == keycode) return true;
        }
        return false;
    }

    fn isShift(self: *const RawKeyState, keycode: u8) bool {
        for (self.shift_codes[0..@as(usize, self.shift_count)]) |kc| {
            if (kc == keycode) return true;
        }
        return false;
    }
};

fn setupRawKeys(conn: *c.xcb_connection_t, root: c.xcb_window_t) RawKeyState {
    var raw = RawKeyState{};
    const ext = c.xcb_get_extension_data(conn, &xcb_input_id);
    if (ext == null or ext.*.present == 0) return raw;

    const ver_cookie = c.xcb_input_xi_query_version(conn, 2, 2);
    const ver = c.xcb_input_xi_query_version_reply(conn, ver_cookie, null);
    if (ver == null) return raw;
    defer std.c.free(ver);
    if (ver.*.major_version < 2) return raw;

    const em = extern struct {
        header: c.xcb_input_event_mask_t,
        mask: u32,
    }{
        .header = .{
            .deviceid = c.XCB_INPUT_DEVICE_ALL_MASTER,
            .mask_len = 1,
        },
        .mask = @intCast(c.XCB_INPUT_XI_EVENT_MASK_RAW_KEY_PRESS | c.XCB_INPUT_XI_EVENT_MASK_RAW_KEY_RELEASE),
    };
    const sel_cookie = c.xcb_input_xi_select_events_checked(conn, root, 1, @ptrCast(&em));
    if (c.xcb_request_check(conn, sel_cookie)) |err| {
        std.c.free(err);
        return raw;
    }

    const mm_cookie = c.xcb_get_modifier_mapping(conn);
    const mm = c.xcb_get_modifier_mapping_reply(conn, mm_cookie, null);
    if (mm == null) return raw;
    defer std.c.free(mm);
    const per: usize = mm.*.keycodes_per_modifier;
    if (per == 0) return raw;
    const keycodes = c.xcb_get_modifier_mapping_keycodes(mm);
    for (0..per) |i| {
        const shift_kc = keycodes[i];
        if (shift_kc != 0 and raw.shift_count < raw.shift_codes.len) {
            raw.shift_codes[@as(usize, raw.shift_count)] = shift_kc;
            raw.shift_count += 1;
        }
        const mod4_kc = keycodes[6 * per + i];
        if (mod4_kc != 0 and raw.mod4_count < raw.mod4_codes.len) {
            raw.mod4_codes[@as(usize, raw.mod4_count)] = mod4_kc;
            raw.mod4_count += 1;
        }
    }
    if (raw.mod4_count == 0) return raw;

    const km_cookie = c.xcb_query_keymap(conn);
    const km = c.xcb_query_keymap_reply(conn, km_cookie, null);
    if (km == null) return raw;
    defer std.c.free(km);
    const keys = km.*.keys;
    for (raw.mod4_codes[0..@as(usize, raw.mod4_count)]) |kc| {
        const byte = keys[@as(usize, kc / 8)];
        if ((byte & (@as(u8, 1) << @intCast(kc % 8))) != 0) raw.mod4 = true;
    }
    for (raw.shift_codes[0..@as(usize, raw.shift_count)]) |kc| {
        const byte = keys[@as(usize, kc / 8)];
        if ((byte & (@as(u8, 1) << @intCast(kc % 8))) != 0) raw.shift = true;
    }

    raw.major_opcode = ext.*.major_opcode;
    raw.active = true;
    return raw;
}

fn handleRawKeyEvent(
    conn: *c.xcb_connection_t,
    screen: *c.xcb_screen_t,
    clients: *model.ClientList,
    monitors: *const model.MonitorList,
    focused: *c.xcb_window_t,
    current_desktop: *u32,
    desktop_count: *u32,
    raw: *RawKeyState,
    keycode: u32,
    press: bool,
) bool {
    if (keycode > 255) return false;
    const kc: u8 = @intCast(keycode);
    if (raw.isMod4(kc)) {
        raw.mod4 = press;
        return false;
    }
    if (raw.isShift(kc)) {
        raw.shift = press;
        return false;
    }
    if (!press) return false;
    var state: u16 = 0;
    if (raw.mod4) state |= c.XCB_MOD_MASK_4;
    if (raw.shift) state |= c.XCB_MOD_MASK_SHIFT;
    return handleKeyAction(conn, screen, clients, monitors, focused, current_desktop, desktop_count, kc, state);
}

fn getCardinalProperty(conn: *c.xcb_connection_t, win: c.xcb_window_t, prop: c.xcb_atom_t) ?u32 {
    const cookie = c.xcb_get_property(conn, 0, win, prop, c.XCB_ATOM_CARDINAL, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return null;
    defer std.c.free(reply);
    if (reply.*.type != c.XCB_ATOM_CARDINAL) return null;
    const len = c.xcb_get_property_value_length(reply);
    if (len < @sizeOf(u32)) return null;
    const ptr: *align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    return ptr.*;
}

fn internAtom(conn: *c.xcb_connection_t, name: [:0]const u8) ?c.xcb_atom_t {
    const cookie = c.xcb_intern_atom(conn, 0, @intCast(name.len), name.ptr);
    const reply = c.xcb_intern_atom_reply(conn, cookie, null);
    if (reply == null) return null;
    defer std.c.free(reply);
    return reply.*.atom;
}

fn setupRandr(conn: *c.xcb_connection_t, root: c.xcb_window_t) RandrInfo {
    const ext = c.xcb_get_extension_data(conn, &xcb_randr_id);
    if (ext == null or ext.*.present == 0) return .{};

    const ver_cookie = c.xcb_randr_query_version(conn, 1, 5);
    const ver = c.xcb_randr_query_version_reply(conn, ver_cookie, null) orelse return .{};
    defer std.c.free(ver);
    const has_monitors = ver.*.major_version > 1 or (ver.*.major_version == 1 and ver.*.minor_version >= 5);

    const sel_cookie = c.xcb_randr_select_input_checked(conn, root, c.XCB_RANDR_NOTIFY_MASK_SCREEN_CHANGE);
    if (c.xcb_request_check(conn, sel_cookie)) |err| {
        std.c.free(err);
        return .{ .available = true };
    }
    return .{ .base = ext.*.first_event, .available = true, .has_monitors = has_monitors };
}

fn screenRect(screen: *c.xcb_screen_t) model.Rect {
    return .{
        .x = 0,
        .y = 0,
        .w = @intCast(@min(@as(u32, screen.width_in_pixels), std.math.maxInt(u16))),
        .h = @intCast(@min(@as(u32, screen.height_in_pixels), std.math.maxInt(u16))),
    };
}

fn queryMonitors(conn: *c.xcb_connection_t, root: c.xcb_window_t, screen: *c.xcb_screen_t, randr: RandrInfo) model.MonitorList {
    var monitors: model.MonitorList = .{};
    monitors.set(&.{screenRect(screen)});
    if (!randr.available) return monitors;

    if (randr.has_monitors) {
        const cookie = c.xcb_randr_get_monitors(conn, root, 1);
        const reply = c.xcb_randr_get_monitors_reply(conn, cookie, null);
        if (reply != null) {
            defer std.c.free(reply);
            var iter = c.xcb_randr_get_monitors_monitors_iterator(reply);
            var tmp: [8]model.Rect = undefined;
            var n: usize = 0;
            var primary: usize = 0;
            while (iter.rem > 0 and n < tmp.len) : (c.xcb_randr_monitor_info_next(&iter)) {
                const m = iter.data.*;
                if (m.width == 0 or m.height == 0) continue;
                if (m.primary != 0) primary = n;
                tmp[n] = .{ .x = m.x, .y = m.y, .w = m.width, .h = m.height };
                n += 1;
            }
            if (n > 0) {
                monitors.set(tmp[0..n]);
                monitors.setPrimary(primary);
                return monitors;
            }
        }
    }

    const res_cookie = c.xcb_randr_get_screen_resources_current(conn, root);
    const res = c.xcb_randr_get_screen_resources_current_reply(conn, res_cookie, null) orelse return monitors;
    defer std.c.free(res);
    const crtcs = c.xcb_randr_get_screen_resources_current_crtcs(res);
    const n_crtcs: usize = @intCast(@max(0, c.xcb_randr_get_screen_resources_current_crtcs_length(res)));
    var tmp: [8]model.Rect = undefined;
    var n: usize = 0;
    for (0..n_crtcs) |i| {
        if (n >= tmp.len) break;
        const info_cookie = c.xcb_randr_get_crtc_info(conn, crtcs[i], c.XCB_CURRENT_TIME);
        const info = c.xcb_randr_get_crtc_info_reply(conn, info_cookie, null) orelse continue;
        defer std.c.free(info);
        if (info.*.status != c.XCB_RANDR_SET_CONFIG_SUCCESS or info.*.mode == 0) continue;
        if (info.*.width == 0 or info.*.height == 0) continue;
        tmp[n] = .{ .x = info.*.x, .y = info.*.y, .w = info.*.width, .h = info.*.height };
        n += 1;
    }
    if (n > 0) monitors.set(tmp[0..n]);
    return monitors;
}

fn setupEwmh(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t) void {
    const utf8 = internAtom(conn, shared.atoms.utf8_string) orelse return;
    const net_supporting = internAtom(conn, shared.atoms.net_supporting_wm_check) orelse return;
    const net_name = internAtom(conn, shared.atoms.net_wm_name) orelse return;
    const net_supported = internAtom(conn, shared.atoms.net_supported) orelse return;
    const net_wm_window_type = internAtom(conn, shared.atoms.net_wm_window_type) orelse return;
    const net_workarea = internAtom(conn, shared.atoms.net_workarea) orelse return;
    const net_wm_state = internAtom(conn, shared.atoms.net_wm_state) orelse return;
    const net_wm_state_max_v = internAtom(conn, shared.atoms.net_wm_state_maximized_vert) orelse return;
    const net_wm_state_max_h = internAtom(conn, shared.atoms.net_wm_state_maximized_horz) orelse return;
    const net_wm_state_fullscreen = internAtom(conn, shared.atoms.net_wm_state_fullscreen) orelse return;
    const net_wm_state_hidden = internAtom(conn, shared.atoms.net_wm_state_hidden) orelse return;
    const net_wm_state_above = internAtom(conn, shared.atoms.net_wm_state_above) orelse return;
    const net_num_desktops = internAtom(conn, shared.atoms.net_number_of_desktops) orelse return;
    const net_cur_desktop = internAtom(conn, shared.atoms.net_current_desktop) orelse return;
    const net_wm_desktop = internAtom(conn, shared.atoms.net_wm_desktop) orelse return;
    const net_client_list = internAtom(conn, shared.atoms.net_client_list) orelse return;
    const net_client_list_stacking = internAtom(conn, shared.atoms.net_client_list_stacking) orelse return;
    const net_active_window = internAtom(conn, shared.atoms.net_active_window) orelse return;
    const net_close_window = internAtom(conn, shared.atoms.net_close_window) orelse return;
    const net_wm_moveresize = internAtom(conn, shared.atoms.net_wm_moveresize) orelse return;
    const net_wm_sync_request = internAtom(conn, shared.atoms.net_wm_sync_request) orelse return;

    const check = c.xcb_generate_id(conn);
    g_check_window = check;
    _ = c.xcb_create_window(conn, c.XCB_COPY_FROM_PARENT, check, screen.root, -1, -1, 1, 1, 0, c.XCB_WINDOW_CLASS_INPUT_OUTPUT, screen.root_visual, 0, null);

    // _NET_SUPPORTING_WM_CHECK on root and on check window (EWMH requires both).
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_supporting, c.XCB_ATOM_WINDOW, 32, 1, &check);
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, check, net_supporting, c.XCB_ATOM_WINDOW, 32, 1, &check);

    // _NET_WM_NAME on check window.
    const name = shared.brand.name;
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, check, net_name, utf8, 8, @intCast(name.len), name.ptr);

    // _NET_SUPPORTED on root.
    const supported = [_]c.xcb_atom_t{
        net_supported,            net_supporting,      net_name,
        net_wm_window_type,       net_workarea,        net_wm_state,
        net_wm_state_max_v,       net_wm_state_max_h,  net_wm_state_fullscreen,
        net_wm_state_hidden,      net_wm_state_above,  net_num_desktops,
        net_cur_desktop,          net_wm_desktop,      net_client_list,
        net_client_list_stacking, net_active_window,   net_close_window,
        net_wm_moveresize,        net_wm_sync_request,
    };
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_supported, c.XCB_ATOM_ATOM, 32, supported.len, &supported);

    // Initial _NET_WORKAREA = full screen (no struts yet), one rectangle per desktop.
    publishWorkArea(conn, screen.root, net_workarea, screenRect(screen), g_config.desktops);

    const desktops: u32 = g_config.desktops;
    var current: u32 = 0;
    if (getCardinalProperty(conn, screen.root, net_cur_desktop)) |d| {
        if (d < desktops) current = d;
    }
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_num_desktops, c.XCB_ATOM_CARDINAL, 32, 1, &desktops);
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_cur_desktop, c.XCB_ATOM_CARDINAL, 32, 1, &current);

    _ = c.xcb_flush(conn);
}

fn nextEvent(conn: *c.xcb_connection_t, tfd: c_int) ?*c.xcb_generic_event_t {
    const ev = c.xcb_poll_for_event(conn);
    if (ev != null) return ev;
    _ = c.xcb_flush(conn);
    var fds = [_]c.struct_pollfd{
        .{ .fd = c.xcb_get_file_descriptor(conn), .events = c.POLLIN, .revents = 0 },
        .{ .fd = tfd, .events = c.POLLIN, .revents = 0 },
    };
    const nfds: c.nfds_t = if (tfd >= 0) 2 else 1;
    _ = c.poll(&fds, nfds, -1);
    if (tfd >= 0 and (fds[1].revents & c.POLLIN) != 0) {
        var expirations: u64 = 0;
        _ = c.read(tfd, &expirations, @sizeOf(u64));
    }
    return c.xcb_poll_for_event(conn);
}

fn eventLoop(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, screen_num: c_int, wm_s_atom: c.xcb_atom_t, monitors: *model.MonitorList, randr: RandrInfo, tfd: c_int) void {
    const root = screen.root;
    var clients: model.ClientList = .{};
    var focused: c.xcb_window_t = 0;
    var current_desktop: u32 = 0;
    var desktop_count: u32 = g_config.desktops;
    if (internAtom(conn, shared.atoms.net_current_desktop)) |atom| {
        if (getCardinalProperty(conn, root, atom)) |d| {
            if (d < desktop_count) current_desktop = d;
        }
    }
    var raw_keys = setupRawKeys(conn, root);
    const adopted_focus = adoptExistingWindows(conn, screen, &clients, monitors, current_desktop, desktop_count);
    if (adopted_focus != 0) {
        focused = adopted_focus;
        publishActiveWindow(conn, root, focused);
    }
    publishClientList(conn, root, &clients);
    updateWorkArea(conn, screen, &clients, desktop_count);
    _ = c.xcb_flush(conn);
    var drag_win: c.xcb_window_t = 0;
    var drag_frame: c.xcb_window_t = 0;
    var drag_start_rx: i16 = 0;
    var drag_start_ry: i16 = 0;
    var drag_start_x: i16 = 0;
    var drag_start_y: i16 = 0;
    var clean_quit = false;
    event_loop: while (true) {
        const ev = nextEvent(conn, tfd) orelse continue;
        defer std.c.free(ev);

        const kind = ev.*.response_type & 0x7f;
        if (randr.base != 0 and kind == randr.base + c.XCB_RANDR_SCREEN_CHANGE_NOTIFY) {
            monitors.* = queryMonitors(conn, root, screen, randr);
            updateWorkArea(conn, screen, &clients, desktop_count);
            std.log.info("randr screen change: monitors={d}", .{monitors.len});
            continue;
        }
        switch (kind) {
            c.XCB_MAP_REQUEST => {
                const e: *c.xcb_map_request_event_t = @ptrCast(@alignCast(ev));
                const new_focused = manageWindow(conn, &clients, e.window, screen, monitors, focused, current_desktop, null, null, false);
                if (new_focused != 0) {
                    focused = new_focused;
                    publishActiveWindow(conn, root, focused);
                }
                publishClientList(conn, root, &clients);
                updateWorkArea(conn, screen, &clients, desktop_count);
            },
            c.XCB_CONFIGURE_REQUEST => {
                const e: *c.xcb_configure_request_event_t = @ptrCast(@alignCast(ev));
                configureWindow(conn, &clients, e);
                _ = c.xcb_flush(conn);
            },
            c.XCB_DESTROY_NOTIFY => {
                const e: *c.xcb_destroy_notify_event_t = @ptrCast(@alignCast(ev));
                const was_managed = clients.contains(e.window);
                focused = unmanageWindow(conn, &clients, e.window, focused, root, current_desktop, true);
                if (was_managed) {
                    publishClientList(conn, root, &clients);
                    publishActiveWindow(conn, root, focused);
                    updateWorkArea(conn, screen, &clients, desktop_count);
                }
            },
            c.XCB_UNMAP_NOTIFY => {
                const e: *c.xcb_unmap_notify_event_t = @ptrCast(@alignCast(ev));
                if (clients.contains(e.window)) {
                    if (clients.state(e.window)) |st| {
                        if (st.ignore_unmap) {
                            var ns = st;
                            ns.ignore_unmap = false;
                            clients.setState(e.window, ns);
                            continue;
                        }
                    }
                    const attrs_cookie = c.xcb_get_window_attributes(conn, e.window);
                    const attrs = c.xcb_get_window_attributes_reply(conn, attrs_cookie, null);
                    if (attrs != null) {
                        defer std.c.free(attrs);
                        // Stale UnmapNotify from WM reparenting/remapping while client is mapped again.
                        if (attrs.*.map_state != c.XCB_MAP_STATE_UNMAPPED) continue;
                    } else continue;
                    focused = unmanageWindow(conn, &clients, e.window, focused, root, current_desktop, false);
                    if (!clients.contains(e.window)) {
                        publishClientList(conn, root, &clients);
                        publishActiveWindow(conn, root, focused);
                        updateWorkArea(conn, screen, &clients, desktop_count);
                    }
                    continue;
                }
                if (e.event != root) continue;
                if (clients.findByFrame(e.window)) |cw| {
                    if (clients.state(cw)) |st| {
                        if (st.ignore_unmap) {
                            var ns = st;
                            ns.ignore_unmap = false;
                            clients.setState(cw, ns);
                        }
                    }
                    continue;
                }
                const was_managed = clients.contains(e.window);
                focused = unmanageWindow(conn, &clients, e.window, focused, root, current_desktop, false);
                if (was_managed) {
                    publishClientList(conn, root, &clients);
                    publishActiveWindow(conn, root, focused);
                    updateWorkArea(conn, screen, &clients, desktop_count);
                }
            },
            c.XCB_GE_GENERIC => {
                if (!raw_keys.active) continue;
                const ge: *c.xcb_ge_generic_event_t = @ptrCast(@alignCast(ev));
                if (ge.extension != raw_keys.major_opcode) continue;
                if (ge.event_type != c.XCB_INPUT_RAW_KEY_PRESS and ge.event_type != c.XCB_INPUT_RAW_KEY_RELEASE) continue;
                const re: *c.xcb_input_raw_key_press_event_t = @ptrCast(@alignCast(ev));
                if (handleRawKeyEvent(conn, screen, &clients, monitors, &focused, &current_desktop, &desktop_count, &raw_keys, re.detail, ge.event_type == c.XCB_INPUT_RAW_KEY_PRESS)) {
                    clean_quit = true;
                    break :event_loop;
                }
            },
            c.XCB_KEY_PRESS => {
                if (raw_keys.active) continue;
                const e: *c.xcb_key_press_event_t = @ptrCast(@alignCast(ev));
                if (handleKeyAction(conn, screen, &clients, monitors, &focused, &current_desktop, &desktop_count, e.detail, e.state)) {
                    clean_quit = true;
                    break :event_loop;
                }
            },
            c.XCB_CLIENT_MESSAGE => {
                const e: *c.xcb_client_message_event_t = @ptrCast(@alignCast(ev));
                current_desktop = handleClientMessage(conn, screen, &clients, monitors, e, current_desktop, desktop_count, &focused, &drag_win, &drag_frame, &drag_start_rx, &drag_start_ry, &drag_start_x, &drag_start_y);
            },
            c.XCB_PROPERTY_NOTIFY => {
                const e: *c.xcb_property_notify_event_t = @ptrCast(@alignCast(ev));
                handlePropertyNotify(conn, screen, &clients, monitors, desktop_count, current_desktop, &focused, e);
            },
            c.XCB_SELECTION_CLEAR => {
                const e: *c.xcb_selection_clear_event_t = @ptrCast(@alignCast(ev));
                if (e.selection == wm_s_atom) {
                    std.log.info("WM_S{d} selection lost, exiting", .{screen_num});
                    break :event_loop;
                }
            },
            c.XCB_BUTTON_PRESS => {
                const e: *c.xcb_button_press_event_t = @ptrCast(@alignCast(ev));
                handleButtonPress(conn, screen, &clients, monitors, e, current_desktop, &focused, &drag_win, &drag_frame, &drag_start_rx, &drag_start_ry, &drag_start_x, &drag_start_y);
            },
            c.XCB_MOTION_NOTIFY => {
                const e: *c.xcb_motion_notify_event_t = @ptrCast(@alignCast(ev));
                if (drag_frame != 0) {
                    const nx: i32 = @as(i32, drag_start_x) + (@as(i32, e.root_x) - @as(i32, drag_start_rx));
                    const ny: i32 = @as(i32, drag_start_y) + (@as(i32, e.root_y) - @as(i32, drag_start_ry));
                    const vals = [_]u32{ @bitCast(nx), @bitCast(ny) };
                    _ = c.xcb_configure_window(conn, drag_frame, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y, &vals);
                    _ = c.xcb_flush(conn);
                }
            },
            c.XCB_BUTTON_RELEASE => {
                if (drag_frame != 0) {
                    _ = c.xcb_ungrab_pointer(conn, c.XCB_CURRENT_TIME);
                    drag_frame = 0;
                    drag_win = 0;
                    _ = c.xcb_flush(conn);
                }
            },
            c.XCB_ENTER_NOTIFY => {
                if (!g_config.focus_follows_mouse) continue;
                const e: *c.xcb_enter_notify_event_t = @ptrCast(@alignCast(ev));
                if (e.mode != c.XCB_NOTIFY_MODE_NORMAL) continue;
                var win = e.event;
                if (clients.findByFrame(win)) |w| win = w;
                if (!clients.contains(win) or win == focused) continue;
                if (isSkipFocusKind(classifyWindow(conn, win))) continue;
                focusWindow(conn, &clients, focused, win);
                publishActiveWindow(conn, root, win);
                clients.mruBump(win);
                focused = win;
            },
            else => {},
        }
    }
    cleanupOnExit(conn, screen, &clients, current_desktop, desktop_count, wm_s_atom, clean_quit);
}

fn deleteRootProperty(conn: *c.xcb_connection_t, root: c.xcb_window_t, name: [:0]const u8) void {
    const atom = internAtom(conn, name) orelse return;
    _ = c.xcb_delete_property(conn, root, atom);
}

fn cleanupOnExit(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, current_desktop: u32, desktop_count: u32, wm_s_atom: c.xcb_atom_t, release_selection: bool) void {
    _ = desktop_count;
    const zero_bw = [_]u32{0};
    const count = clients.len;
    for (clients.items[0..clients.len], 0..) |win, i| {
        const st = clients.states[i];
        const desktop = clients.desktops[i];
        const visible = !st.hidden and (desktop == 0xFFFFFFFF or desktop == current_desktop);
        const frame = clients.frames[i];
        _ = c.xcb_change_save_set(conn, c.XCB_SET_MODE_DELETE, win);
        if (frame != 0) {
            const r = getWindowRect(conn, frame);
            const y: i16 = if (st.fullscreen) r.y else r.y + TITLE_H;
            _ = c.xcb_reparent_window(conn, win, screen.root, r.x, y);
            if (visible) _ = c.xcb_map_window(conn, win) else _ = c.xcb_unmap_window(conn, win);
            if (clients.btn_close[i] != 0) _ = c.xcb_destroy_window(conn, clients.btn_close[i]);
            if (clients.btn_min[i] != 0) _ = c.xcb_destroy_window(conn, clients.btn_min[i]);
            if (clients.btn_max[i] != 0) _ = c.xcb_destroy_window(conn, clients.btn_max[i]);
            _ = c.xcb_destroy_window(conn, frame);
        } else {
            if (visible) _ = c.xcb_map_window(conn, win) else _ = c.xcb_unmap_window(conn, win);
        }
        _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &zero_bw);
    }
    clients.len = 0;

    if (g_check_window != 0) {
        _ = c.xcb_destroy_window(conn, g_check_window);
        g_check_window = 0;
    }
    deleteRootProperty(conn, screen.root, shared.atoms.net_supporting_wm_check);
    deleteRootProperty(conn, screen.root, shared.atoms.net_supported);
    deleteRootProperty(conn, screen.root, shared.atoms.net_client_list);
    deleteRootProperty(conn, screen.root, shared.atoms.net_client_list_stacking);
    deleteRootProperty(conn, screen.root, shared.atoms.net_workarea);
    if (internAtom(conn, shared.atoms.net_active_window)) |atom| {
        const zero = [_]u32{0};
        _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, atom, c.XCB_ATOM_WINDOW, 32, 1, &zero);
    }
    if (release_selection) {
        _ = c.xcb_set_selection_owner(conn, c.XCB_NONE, wm_s_atom, c.XCB_CURRENT_TIME);
    }
    _ = c.xcb_flush(conn);
    std.log.info("wm cleaned up: reparented {d} clients, release_selection={}", .{ count, release_selection });
}

const WindowKind = enum { normal, dock, desktop, notification, splash, dialog };

fn isSkipFocusKind(kind: WindowKind) bool {
    return kind == .dock or kind == .desktop or kind == .notification or kind == .splash;
}

fn getAtomProperty(conn: *c.xcb_connection_t, win: c.xcb_window_t, prop: c.xcb_atom_t) c.xcb_atom_t {
    const cookie = c.xcb_get_property(conn, 0, win, prop, c.XCB_ATOM_ATOM, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return c.XCB_ATOM_NONE;
    defer std.c.free(reply);
    const len = c.xcb_get_property_value_length(reply);
    if (len < @sizeOf(c.xcb_atom_t)) return c.XCB_ATOM_NONE;
    const ptr: *align(1) const c.xcb_atom_t = @ptrCast(c.xcb_get_property_value(reply));
    return ptr.*;
}

fn getTransientFor(conn: *c.xcb_connection_t, win: c.xcb_window_t) c.xcb_window_t {
    const cookie = c.xcb_get_property(conn, 0, win, c.XCB_ATOM_WM_TRANSIENT_FOR, c.XCB_ATOM_WINDOW, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return c.XCB_NONE;
    defer std.c.free(reply);
    const len = c.xcb_get_property_value_length(reply);
    if (len < @sizeOf(c.xcb_window_t)) return c.XCB_NONE;
    const ptr: *align(1) const c.xcb_window_t = @ptrCast(c.xcb_get_property_value(reply));
    return ptr.*;
}

fn isCsdWindow(conn: *c.xcb_connection_t, win: c.xcb_window_t) bool {
    // GTK CSD: _GTK_FRAME_EXTENTS present
    if (internAtom(conn, shared.atoms.gtk_frame_extents)) |a| {
        const cookie = c.xcb_get_property(conn, 0, win, a, c.XCB_ATOM_CARDINAL, 0, 4);
        const reply = c.xcb_get_property_reply(conn, cookie, null);
        if (reply != null) {
            defer std.c.free(reply);
            if (c.xcb_get_property_value_length(reply) >= @as(c_int, 4 * @sizeOf(u32))) return true;
        }
    }
    // Motif hints: decorations explicitly disabled
    if (internAtom(conn, shared.atoms.motif_wm_hints)) |a| {
        const cookie = c.xcb_get_property(conn, 0, win, a, a, 0, 5);
        const reply = c.xcb_get_property_reply(conn, cookie, null);
        if (reply != null) {
            defer std.c.free(reply);
            if (c.xcb_get_property_value_length(reply) >= @as(c_int, 5 * @sizeOf(u32))) {
                const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
                const flags = p[0];
                const decorations = p[2];
                const MWM_HINTS_DECORATIONS: u32 = 2;
                if ((flags & MWM_HINTS_DECORATIONS) != 0 and decorations == 0) return true;
            }
        }
    }
    return false;
}

fn classifyWindow(conn: *c.xcb_connection_t, win: c.xcb_window_t) WindowKind {
    const transient = getTransientFor(conn, win);
    if (transient != c.XCB_NONE) return .dialog;

    const type_prop = internAtom(conn, shared.atoms.net_wm_window_type) orelse return .normal;
    const type_atom = getAtomProperty(conn, win, type_prop);
    if (type_atom == c.XCB_ATOM_NONE) return .normal;

    const dock = internAtom(conn, shared.atoms.net_wm_window_type_dock) orelse c.XCB_ATOM_NONE;
    const desktop = internAtom(conn, shared.atoms.net_wm_window_type_desktop) orelse c.XCB_ATOM_NONE;
    const notification = internAtom(conn, shared.atoms.net_wm_window_type_notification) orelse c.XCB_ATOM_NONE;
    const splash = internAtom(conn, shared.atoms.net_wm_window_type_splash) orelse c.XCB_ATOM_NONE;
    const dialog = internAtom(conn, shared.atoms.net_wm_window_type_dialog) orelse c.XCB_ATOM_NONE;

    if (type_atom == dock) return .dock;
    if (type_atom == desktop) return .desktop;
    if (type_atom == notification) return .notification;
    if (type_atom == splash) return .splash;
    if (type_atom == dialog) return .dialog;
    return .normal;
}

fn readStrut(conn: *c.xcb_connection_t, win: c.xcb_window_t) logic.Strut {
    if (internAtom(conn, shared.atoms.net_wm_strut_partial)) |partial_atom| {
        const cookie = c.xcb_get_property(conn, 0, win, partial_atom, c.XCB_ATOM_CARDINAL, 0, 12);
        const reply = c.xcb_get_property_reply(conn, cookie, null);
        if (reply != null) {
            defer std.c.free(reply);
            const len = c.xcb_get_property_value_length(reply);
            if (len >= @as(c_int, 12 * @sizeOf(u32))) {
                const ptr: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
                return logic.strutFromValues(ptr[0..12]);
            }
        }
    }
    if (internAtom(conn, shared.atoms.net_wm_strut)) |strut_atom| {
        const cookie = c.xcb_get_property(conn, 0, win, strut_atom, c.XCB_ATOM_CARDINAL, 0, 4);
        const reply = c.xcb_get_property_reply(conn, cookie, null);
        if (reply != null) {
            defer std.c.free(reply);
            const len = c.xcb_get_property_value_length(reply);
            if (len >= @as(c_int, 4 * @sizeOf(u32))) {
                const ptr: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
                return logic.strutFromValues(ptr[0..4]);
            }
        }
    }
    return .{};
}

fn dockStrut(conn: *c.xcb_connection_t, clients: *const model.ClientList) logic.Strut {
    var strut: logic.Strut = .{};
    for (clients.items[0..clients.len]) |win| {
        if (classifyWindow(conn, win) == .dock) {
            strut = strut.max(readStrut(conn, win));
        }
    }
    return strut;
}

fn intersectionArea(a: model.Rect, b: model.Rect) i64 {
    const ax0: i64 = a.x;
    const ay0: i64 = a.y;
    const ax1: i64 = ax0 + a.w;
    const ay1: i64 = ay0 + a.h;
    const bx0: i64 = b.x;
    const by0: i64 = b.y;
    const bx1: i64 = bx0 + b.w;
    const by1: i64 = by0 + b.h;
    const w = @min(ax1, bx1) - @max(ax0, bx0);
    const h = @min(ay1, by1) - @max(ay0, by0);
    if (w <= 0 or h <= 0) return 0;
    return w * h;
}

fn monitorForRect(monitors: *const model.MonitorList, screen: *c.xcb_screen_t, r: model.Rect) model.Rect {
    if (monitors.len == 0) return screenRect(screen);
    const cx_i32: i32 = std.math.clamp(@as(i32, r.x) + @divTrunc(@as(i32, r.w), 2), std.math.minInt(i16), std.math.maxInt(i16));
    const cy_i32: i32 = std.math.clamp(@as(i32, r.y) + @divTrunc(@as(i32, r.h), 2), std.math.minInt(i16), std.math.maxInt(i16));
    const cx: i16 = @intCast(cx_i32);
    const cy: i16 = @intCast(cy_i32);
    var best: usize = 0;
    var best_area: i64 = 0;
    var found = false;
    for (monitors.items[0..monitors.len], 0..) |m, i| {
        if (m.contains(cx, cy)) {
            best = i;
            found = true;
            break;
        }
        const area = intersectionArea(m, r);
        if (area > best_area) {
            best_area = area;
            best = i;
            found = true;
        }
    }
    if (!found) return monitors.primary() orelse monitors.items[0];
    return monitors.items[best];
}

fn windowRect(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t) model.Rect {
    if (clients.frameOf(win)) |f| {
        if (f != 0) return getWindowRect(conn, f);
    }
    return getWindowRect(conn, win);
}

fn monitorForWindow(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t) model.Rect {
    return monitorForRect(monitors, screen, windowRect(conn, clients, win));
}

fn workAreaForMonitor(conn: *c.xcb_connection_t, clients: *const model.ClientList, monitor: model.Rect) model.Rect {
    return logic.workArea(monitor, dockStrut(conn, clients));
}

fn workAreaForWindow(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t) model.Rect {
    return workAreaForMonitor(conn, clients, monitorForWindow(conn, screen, clients, monitors, win));
}

fn publishWorkArea(conn: *c.xcb_connection_t, root: c.xcb_window_t, net_workarea: c.xcb_atom_t, wa: model.Rect, desktop_count: u32) void {
    const count: usize = @intCast(@min(@max(desktop_count, 1), 9));
    var vals: [4 * 9]u32 = undefined;
    const rect = [_]u32{
        @bitCast(@as(i32, wa.x)),
        @bitCast(@as(i32, wa.y)),
        wa.w,
        wa.h,
    };
    for (0..count) |i| {
        @memcpy(vals[i * 4 ..][0..4], rect[0..]);
    }
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_workarea, c.XCB_ATOM_CARDINAL, 32, @intCast(count * 4), &vals);
}

fn updateWorkArea(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, desktop_count: u32) void {
    const net_workarea = internAtom(conn, shared.atoms.net_workarea) orelse return;
    publishWorkArea(conn, screen.root, net_workarea, workAreaForMonitor(conn, clients, screenRect(screen)), desktop_count);
    _ = c.xcb_flush(conn);
}

fn handleClientMessage(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, e: *c.xcb_client_message_event_t, current_desktop: u32, desktop_count: u32, focused: *c.xcb_window_t, drag_win: *c.xcb_window_t, drag_frame: *c.xcb_window_t, drag_start_rx: *i16, drag_start_ry: *i16, drag_start_x: *i16, drag_start_y: *i16) u32 {
    const net_wm_state = internAtom(conn, shared.atoms.net_wm_state) orelse return current_desktop;
    const net_wm_desktop = internAtom(conn, shared.atoms.net_wm_desktop) orelse return current_desktop;
    const net_cur = internAtom(conn, shared.atoms.net_current_desktop) orelse return current_desktop;
    const net_active_window = internAtom(conn, shared.atoms.net_active_window) orelse return current_desktop;
    const net_close_window = internAtom(conn, shared.atoms.net_close_window) orelse return current_desktop;

    if (e.type == net_wm_state) {
        handleWmState(conn, screen, clients, monitors, e, current_desktop, focused);
        return current_desktop;
    }

    if (e.type == net_wm_desktop) {
        const win = e.window;
        const target = e.data.data32[0];
        if (!clients.contains(win)) return current_desktop;
        if (target != 0xFFFFFFFF and target >= desktop_count) return current_desktop;
        const old = clients.desktopOf(win) orelse return current_desktop;
        if (old == target) return current_desktop;
        var st = clients.state(win) orelse return current_desktop;
        const was_visible = old == 0xFFFFFFFF or old == current_desktop;
        const now_visible = target == 0xFFFFFFFF or target == current_desktop;
        clients.setDesktop(win, target);
        setWindowDesktop(conn, win, target);
        const frame = clients.frameOf(win) orelse 0;
        const target_win = if (frame != 0) frame else win;
        if (!st.hidden) {
            if (now_visible and !was_visible) {
                st.ignore_unmap = false;
                clients.setState(win, st);
                _ = c.xcb_map_window(conn, target_win);
                if (target_win != win) _ = c.xcb_map_window(conn, win);
            } else if (!now_visible and was_visible) {
                st.ignore_unmap = true;
                clients.setState(win, st);
                _ = c.xcb_unmap_window(conn, target_win);
                if (target_win != win) _ = c.xcb_unmap_window(conn, win);
            }
        }
        if (focused.* == win and !now_visible) {
            ensureVisibleFocus(conn, screen, clients, current_desktop, focused);
        } else {
            _ = c.xcb_flush(conn);
        }
        return current_desktop;
    }

    if (e.type == net_cur) {
        const target = e.data.data32[0];
        if (target >= desktop_count or target == current_desktop) return current_desktop;
        focused.* = switchDesktop(conn, screen, clients, focused.*, target);
        return target;
    }

    if (e.type == net_active_window) {
        const win = e.window;
        if (!clients.contains(win)) return current_desktop;
        var new_desktop = current_desktop;
        if (clients.desktopOf(win)) |d| {
            if (d != 0xFFFFFFFF and d != current_desktop) {
                focused.* = switchDesktop(conn, screen, clients, focused.*, d);
                new_desktop = d;
            }
        }
        var desired = clients.state(win) orelse model.StateFlags{};
        desired.hidden = false;
        applyWmState(conn, screen, clients, monitors, win, desired, true);
        raiseWindow(conn, clients, win);
        focusWindow(conn, clients, focused.*, win);
        publishActiveWindow(conn, screen.root, win);
        publishClientList(conn, screen.root, clients);
        clients.mruBump(win);
        _ = c.xcb_flush(conn);
        focused.* = win;
        return new_desktop;
    }

    if (e.type == net_close_window) {
        closeWindow(conn, e.window);
        return current_desktop;
    }

    const net_moveresize = internAtom(conn, shared.atoms.net_wm_moveresize) orelse c.XCB_ATOM_NONE;
    if (e.type == net_moveresize) {
        const win = e.window;
        if (!clients.contains(win)) return current_desktop;
        const direction = e.data.data32[2];
        if (direction == 8) { // _NET_WM_MOVERESIZE_MOVE
            const frame = clients.frameOf(win) orelse 0;
            if (frame == 0) return current_desktop;
            const geom_cookie = c.xcb_get_geometry(conn, frame);
            const geom = c.xcb_get_geometry_reply(conn, geom_cookie, null);
            if (geom == null) return current_desktop;
            defer std.c.free(geom);
            const ptr_cookie = c.xcb_query_pointer(conn, screen.root);
            const ptr = c.xcb_query_pointer_reply(conn, ptr_cookie, null);
            if (ptr == null) return current_desktop;
            defer std.c.free(ptr);
            drag_win.* = win;
            drag_frame.* = frame;
            drag_start_rx.* = ptr.*.root_x;
            drag_start_ry.* = ptr.*.root_y;
            drag_start_x.* = geom.*.x;
            drag_start_y.* = geom.*.y;
            _ = c.xcb_grab_pointer(conn, 0, screen.root, c.XCB_EVENT_MASK_BUTTON_RELEASE | c.XCB_EVENT_MASK_POINTER_MOTION, c.XCB_GRAB_MODE_ASYNC, c.XCB_GRAB_MODE_ASYNC, c.XCB_NONE, c.XCB_NONE, c.XCB_CURRENT_TIME);
            _ = c.xcb_flush(conn);
        }
        return current_desktop;
    }

    return current_desktop;
}

fn stateEqual(a: model.StateFlags, b: model.StateFlags) bool {
    return a.maximized_h == b.maximized_h and
        a.maximized_v == b.maximized_v and
        a.fullscreen == b.fullscreen and
        a.hidden == b.hidden and
        a.above == b.above and
        a.urgent == b.urgent;
}

fn isTiledState(st: model.StateFlags) bool {
    return st.maximized_h or st.maximized_v or st.fullscreen;
}

fn applyTiledGeometry(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t, st: model.StateFlags) void {
    if (st.fullscreen) {
        const bounds = monitorForWindow(conn, screen, clients, monitors, win);
        applyRectToClient(conn, clients, win, bounds, true);
        const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
        const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
        _ = c.xcb_configure_window(conn, target, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
    } else if (st.maximized_h or st.maximized_v) {
        const wa = workAreaForWindow(conn, screen, clients, monitors, win);
        var r = clients.savedRect(win) orelse wa;
        if (st.maximized_h) {
            r.x = wa.x;
            r.w = wa.w;
        }
        if (st.maximized_v) {
            r.y = wa.y;
            r.h = wa.h;
        }
        applyRectToClient(conn, clients, win, r, false);
    }
}

fn parseNetWmState(conn: *c.xcb_connection_t, win: c.xcb_window_t) model.StateFlags {
    var st: model.StateFlags = .{};
    const net_wm_state = internAtom(conn, shared.atoms.net_wm_state) orelse return st;
    const cookie = c.xcb_get_property(conn, 0, win, net_wm_state, c.XCB_ATOM_ATOM, 0, 64);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return st;
    defer std.c.free(reply);
    const len = c.xcb_get_property_value_length(reply);
    if (len <= 0) return st;
    const count: usize = @intCast(@divTrunc(len, 4));
    const ptr: [*]align(1) const c.xcb_atom_t = @ptrCast(c.xcb_get_property_value(reply));
    const max_v = internAtom(conn, shared.atoms.net_wm_state_maximized_vert) orelse c.XCB_ATOM_NONE;
    const max_h = internAtom(conn, shared.atoms.net_wm_state_maximized_horz) orelse c.XCB_ATOM_NONE;
    const full = internAtom(conn, shared.atoms.net_wm_state_fullscreen) orelse c.XCB_ATOM_NONE;
    const hidden = internAtom(conn, shared.atoms.net_wm_state_hidden) orelse c.XCB_ATOM_NONE;
    const above = internAtom(conn, shared.atoms.net_wm_state_above) orelse c.XCB_ATOM_NONE;
    const attention = internAtom(conn, shared.atoms.net_wm_state_demands_attention) orelse c.XCB_ATOM_NONE;
    for (ptr[0..count]) |a| {
        if (a == max_v) st.maximized_v = true;
        if (a == max_h) st.maximized_h = true;
        if (a == full) st.fullscreen = true;
        if (a == hidden) st.hidden = true;
        if (a == above) st.above = true;
        if (a == attention) st.urgent = true;
    }
    return st;
}

fn applyWmState(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t, desired: model.StateFlags, publish: bool) void {
    const existing = clients.state(win) orelse return;
    if (stateEqual(existing, desired)) return;
    var st = desired;
    st.ignore_unmap = existing.ignore_unmap;
    const was_tiled = isTiledState(existing);
    const was_hidden = existing.hidden;
    const was_urgent = existing.urgent;
    const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;

    if (st.hidden != was_hidden) {
        if (st.hidden) {
            st.ignore_unmap = true;
            _ = c.xcb_unmap_window(conn, target);
            if (target != win) _ = c.xcb_unmap_window(conn, win);
        } else {
            st.ignore_unmap = false;
            _ = c.xcb_map_window(conn, target);
            if (target != win) _ = c.xcb_map_window(conn, win);
        }
    }

    const tiled = isTiledState(st);
    if (!was_tiled and tiled) {
        clients.setSavedRect(win, windowRect(conn, clients, win));
    }
    if (!st.hidden) {
        if (tiled) {
            applyTiledGeometry(conn, screen, clients, monitors, win, st);
        } else if (was_tiled) {
            if (clients.savedRect(win)) |r| applyRectToClient(conn, clients, win, r, false);
        }
        if (st.above and !st.fullscreen) {
            const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
            _ = c.xcb_configure_window(conn, target, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        }
    }

    clients.setState(win, st);
    if (publish) publishWindowState(conn, win, st);
    if (st.urgent != was_urgent) {
        const color: u32 = if (st.urgent) 0xe0a000 else g_config.normal_color;
        setFrameColor(conn, clients, win, color);
    }
    _ = c.xcb_flush(conn);
}

fn handleWmState(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, e: *c.xcb_client_message_event_t, current_desktop: u32, focused: *c.xcb_window_t) void {
    const win = e.window;
    if (!clients.contains(win)) return;
    const action = e.data.data32[0]; // 0 remove, 1 add, 2 toggle
    const props = [_]c.xcb_atom_t{ e.data.data32[1], e.data.data32[2] };

    const max_v = internAtom(conn, shared.atoms.net_wm_state_maximized_vert) orelse c.XCB_ATOM_NONE;
    const max_h = internAtom(conn, shared.atoms.net_wm_state_maximized_horz) orelse c.XCB_ATOM_NONE;
    const full = internAtom(conn, shared.atoms.net_wm_state_fullscreen) orelse c.XCB_ATOM_NONE;
    const hidden = internAtom(conn, shared.atoms.net_wm_state_hidden) orelse c.XCB_ATOM_NONE;
    const above = internAtom(conn, shared.atoms.net_wm_state_above) orelse c.XCB_ATOM_NONE;
    const attention = internAtom(conn, shared.atoms.net_wm_state_demands_attention) orelse c.XCB_ATOM_NONE;

    var desired = clients.state(win) orelse return;
    for (props) |p| {
        if (p == c.XCB_ATOM_NONE) continue;
        const want = switch (action) {
            0 => false,
            1 => true,
            2 => blk: {
                if (p == max_h) break :blk !desired.maximized_h;
                if (p == max_v) break :blk !desired.maximized_v;
                if (p == full) break :blk !desired.fullscreen;
                if (p == hidden) break :blk !desired.hidden;
                if (p == above) break :blk !desired.above;
                if (p == attention) break :blk !desired.urgent;
                break :blk false;
            },
            else => false,
        };
        if (p == max_h) desired.maximized_h = want;
        if (p == max_v) desired.maximized_v = want;
        if (p == full) desired.fullscreen = want;
        if (p == hidden) desired.hidden = want;
        if (p == above) desired.above = want;
        if (p == attention) desired.urgent = want;
    }

    applyWmState(conn, screen, clients, monitors, win, desired, true);
    ensureVisibleFocus(conn, screen, clients, current_desktop, focused);
}

fn handlePropertyNotify(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, desktop_count: u32, current_desktop: u32, focused: *c.xcb_window_t, e: *c.xcb_property_notify_event_t) void {
    if (e.window == screen.root) return;
    var win = e.window;
    if (!clients.contains(win)) {
        win = clients.findByFrame(e.window) orelse return;
    }
    const strut_partial = internAtom(conn, shared.atoms.net_wm_strut_partial) orelse c.XCB_ATOM_NONE;
    const strut = internAtom(conn, shared.atoms.net_wm_strut) orelse c.XCB_ATOM_NONE;
    if (e.atom == strut_partial or e.atom == strut) {
        updateWorkArea(conn, screen, clients, desktop_count);
        for (clients.items[0..clients.len]) |cw| {
            const cs = clients.state(cw) orelse continue;
            if (cs.hidden or !isTiledState(cs)) continue;
            applyTiledGeometry(conn, screen, clients, monitors, cw, cs);
        }
        _ = c.xcb_flush(conn);
        return;
    }
    const win_type = internAtom(conn, shared.atoms.net_wm_window_type) orelse c.XCB_ATOM_NONE;
    if (e.atom == win_type or e.atom == c.XCB_ATOM_WM_TRANSIENT_FOR) {
        updateWorkArea(conn, screen, clients, desktop_count);
        const cs = clients.state(win) orelse return;
        if (!cs.hidden and isTiledState(cs)) applyTiledGeometry(conn, screen, clients, monitors, win, cs);
        _ = c.xcb_flush(conn);
        return;
    }
    if (e.atom == c.XCB_ATOM_WM_NORMAL_HINTS) {
        const cs = clients.state(win) orelse return;
        if (!cs.hidden and isTiledState(cs)) {
            applyTiledGeometry(conn, screen, clients, monitors, win, cs);
            _ = c.xcb_flush(conn);
        }
        return;
    }
    const net_wm_state = internAtom(conn, shared.atoms.net_wm_state) orelse c.XCB_ATOM_NONE;
    if (e.atom == net_wm_state) {
        const desired = parseNetWmState(conn, win);
        applyWmState(conn, screen, clients, monitors, win, desired, false);
        ensureVisibleFocus(conn, screen, clients, current_desktop, focused);
        _ = c.xcb_flush(conn);
    }
}

fn getWindowRect(conn: *c.xcb_connection_t, win: c.xcb_window_t) model.Rect {
    const cookie = c.xcb_get_geometry(conn, win);
    const reply = c.xcb_get_geometry_reply(conn, cookie, null);
    if (reply == null) return .{};
    defer std.c.free(reply);
    return .{ .x = reply.*.x, .y = reply.*.y, .w = reply.*.width, .h = reply.*.height };
}

fn getSizeHints(conn: *c.xcb_connection_t, win: c.xcb_window_t) logic.SizeHints {
    var h: logic.SizeHints = .{};
    const cookie = c.xcb_get_property(conn, 0, win, c.XCB_ATOM_WM_NORMAL_HINTS, c.XCB_ATOM_WM_SIZE_HINTS, 0, 18);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return h;
    defer std.c.free(reply);
    const raw_len = c.xcb_get_property_value_length(reply);
    if (raw_len < 0) return h;
    const len_bytes: usize = @intCast(raw_len);
    if (len_bytes < 18 * @sizeOf(u32)) return h;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    const flags = p[0];
    if (flags & 0x10 != 0) { // PMinSize
        h.min_w = u32ToI32(p[5]);
        h.min_h = u32ToI32(p[6]);
    }
    if (flags & 0x20 != 0) { // PMaxSize
        h.max_w = u32ToI32(p[7]);
        h.max_h = u32ToI32(p[8]);
        h.has_max = h.max_w > 0 or h.max_h > 0;
    }
    if (flags & 0x100 != 0) { // PBaseSize
        h.base_w = u32ToI32(p[15]);
        h.base_h = u32ToI32(p[16]);
        h.has_base = true;
    }
    if (flags & 0x40 != 0) { // PResizeInc
        h.inc_w = u32ToI32(p[9]);
        h.inc_h = u32ToI32(p[10]);
        if (h.inc_w <= 0) h.inc_w = 1;
        if (h.inc_h <= 0) h.inc_h = 1;
    }
    if (!h.has_base) {
        h.base_w = h.min_w;
        h.base_h = h.min_h;
    }
    return h;
}

fn maybeSyncRequest(conn: *c.xcb_connection_t, win: c.xcb_window_t) void {
    const wm_protocols = internAtom(conn, shared.atoms.wm_protocols) orelse return;
    const sync_req = internAtom(conn, shared.atoms.net_wm_sync_request) orelse return;
    if (!supportsProtocol(conn, win, sync_req)) return;

    const counter_atom = internAtom(conn, shared.atoms.net_wm_sync_request_counter) orelse return;
    const cookie = c.xcb_get_property(conn, 0, win, counter_atom, c.XCB_ATOM_CARDINAL, 0, 2);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return;
    defer std.c.free(reply);
    const len = c.xcb_get_property_value_length(reply);
    if (len < @as(c_int, 2 * @sizeOf(u32))) return;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    const counter: u64 = (@as(u64, p[1]) << 32) | p[0];
    const next = counter + 1;

    var ev: c.xcb_client_message_event_t = std.mem.zeroes(c.xcb_client_message_event_t);
    ev.response_type = c.XCB_CLIENT_MESSAGE;
    ev.format = 32;
    ev.window = win;
    ev.type = wm_protocols;
    ev.data.data32[0] = sync_req;
    ev.data.data32[1] = c.XCB_CURRENT_TIME;
    ev.data.data32[2] = @truncate(next);
    ev.data.data32[3] = @truncate(next >> 32);
    ev.data.data32[4] = 0;
    _ = c.xcb_send_event(conn, 0, win, c.XCB_EVENT_MASK_NO_EVENT, @ptrCast(&ev));

    if (g_sync_tfd >= 0) {
        var spec: c.struct_itimerspec = std.mem.zeroes(c.struct_itimerspec);
        spec.it_value.tv_nsec = 150 * 1000 * 1000; // 150ms fallback
        _ = c.timerfd_settime(g_sync_tfd, 0, &spec, null);
    }
}

fn applyRect(conn: *c.xcb_connection_t, win: c.xcb_window_t, r: model.Rect) void {
    maybeSyncRequest(conn, win);
    const hints = getSizeHints(conn, win);
    const size = logic.applySizeHints(hints, @intCast(r.w), @intCast(r.h));
    const vals = [_]u32{
        @bitCast(@as(i32, r.x)),
        @bitCast(@as(i32, r.y)),
        size.w,
        size.h,
    };
    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y | c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &vals);
}

fn applyRectToClient(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t, outer: model.Rect, fullscreen: bool) void {
    maybeSyncRequest(conn, win);
    const title_h: u16 = @intCast(TITLE_H);
    if (clients.frameOf(win)) |frame| {
        if (frame != 0) {
            var target = outer;
            if (!fullscreen) {
                const hints = getSizeHints(conn, win);
                const avail_h: u16 = if (outer.h > title_h) outer.h - title_h else 1;
                const size = logic.applySizeHints(hints, @intCast(outer.w), @intCast(avail_h));
                const total_h: u32 = @as(u32, size.h) + @as(u32, title_h);
                target.w = size.w;
                target.h = @intCast(@min(total_h, std.math.maxInt(u16)));
            }
            const p = logic.placement(target, true, fullscreen, title_h);
            const fv = [_]u32{
                @bitCast(@as(i32, p.frame.x)),
                @bitCast(@as(i32, p.frame.y)),
                p.frame.w,
                p.frame.h,
            };
            _ = c.xcb_configure_window(conn, frame, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y | c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &fv);
            const cv = [_]u32{
                @bitCast(@as(i32, p.client_rel.x)),
                @bitCast(@as(i32, p.client_rel.y)),
                p.client_rel.w,
                p.client_rel.h,
            };
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y | c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &cv);
            positionButtons(conn, clients, win, p.client_rel.w);
            return;
        }
    }
    var target = outer;
    if (!fullscreen) {
        const hints = getSizeHints(conn, win);
        const size = logic.applySizeHints(hints, @intCast(outer.w), @intCast(outer.h));
        target.w = size.w;
        target.h = size.h;
    }
    const p = logic.placement(target, false, false, title_h);
    const vals = [_]u32{
        @bitCast(@as(i32, p.client_root.x)),
        @bitCast(@as(i32, p.client_root.y)),
        p.client_root.w,
        p.client_root.h,
    };
    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y | c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &vals);
}

fn publishWindowState(conn: *c.xcb_connection_t, win: c.xcb_window_t, st: model.StateFlags) void {
    const net_wm_state = internAtom(conn, shared.atoms.net_wm_state) orelse return;
    var atoms: [6]c.xcb_atom_t = undefined;
    var n: u32 = 0;
    if (st.maximized_h) {
        if (internAtom(conn, shared.atoms.net_wm_state_maximized_horz)) |a| {
            atoms[n] = a;
            n += 1;
        }
    }
    if (st.maximized_v) {
        if (internAtom(conn, shared.atoms.net_wm_state_maximized_vert)) |a| {
            atoms[n] = a;
            n += 1;
        }
    }
    if (st.fullscreen) {
        if (internAtom(conn, shared.atoms.net_wm_state_fullscreen)) |a| {
            atoms[n] = a;
            n += 1;
        }
    }
    if (st.hidden) {
        if (internAtom(conn, shared.atoms.net_wm_state_hidden)) |a| {
            atoms[n] = a;
            n += 1;
        }
    }
    if (st.above) {
        if (internAtom(conn, shared.atoms.net_wm_state_above)) |a| {
            atoms[n] = a;
            n += 1;
        }
    }
    if (st.urgent) {
        if (internAtom(conn, shared.atoms.net_wm_state_demands_attention)) |a| {
            atoms[n] = a;
            n += 1;
        }
    }
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, win, net_wm_state, c.XCB_ATOM_ATOM, 32, n, &atoms);
}

fn switchDesktop(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, prev: c.xcb_window_t, target: u32) c.xcb_window_t {
    const next_focus: c.xcb_window_t = clients.mruTopOnDesktop(target) orelse 0;
    for (clients.items[0..clients.len], 0..) |win, i| {
        const d = clients.desktops[i];
        if (d == 0xFFFFFFFF) continue; // sticky
        const target_win = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
        var st = clients.state(win) orelse model.StateFlags{};
        if (d == target) {
            if (!st.hidden) {
                _ = c.xcb_map_window(conn, target_win);
                if (target_win != win) _ = c.xcb_map_window(conn, win);
            }
        } else {
            if (!st.hidden) {
                st.ignore_unmap = true;
                clients.setState(win, st);
                _ = c.xcb_unmap_window(conn, target_win);
                if (target_win != win) _ = c.xcb_unmap_window(conn, win);
            }
        }
    }
    if (internAtom(conn, shared.atoms.net_current_desktop)) |net_cur| {
        _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_cur, c.XCB_ATOM_CARDINAL, 32, 1, &target);
    }
    if (next_focus != 0) {
        clients.mruBump(next_focus);
        raiseWindow(conn, clients, next_focus);
    }
    focusWindow(conn, clients, prev, next_focus);
    publishActiveWindow(conn, screen.root, next_focus);
    if (next_focus != 0) publishClientList(conn, screen.root, clients);
    _ = c.xcb_flush(conn);
    std.log.info("switched to desktop {d}", .{target});
    return next_focus;
}

const TITLE_H: i16 = 20;
const BTN_W: u16 = 24;
var g_sync_tfd: c_int = -1;
var g_check_window: c.xcb_window_t = 0;

fn buttonX(width: u16, from_right: u16) i16 {
    const x: i32 = @as(i32, width) - @as(i32, from_right);
    return @intCast(std.math.clamp(x, std.math.minInt(i16), std.math.maxInt(i16)));
}

fn frameHeight(h: u16) u16 {
    const total: u32 = @as(u32, h) + @as(u32, @intCast(TITLE_H));
    return @intCast(@min(total, std.math.maxInt(u16)));
}

fn u32ToI32(v: u32) i32 {
    return @intCast(@min(v, @as(u32, @intCast(std.math.maxInt(i32)))));
}

const default_terminal_cmd = "xterm -fa Monospace -fs 10";
const default_desktops: u32 = 4;
const default_focus_color: u32 = 0x4a90d9;
const default_normal_color: u32 = 0x2d2d2d;
const default_focus_follows_mouse = false;
const default_border_width: u32 = 0;

const Config = struct {
    terminal: [256]u8 = [_]u8{0} ** 256,
    terminal_len: usize = 0,
    desktops: u32 = default_desktops,
    focus_color: u32 = default_focus_color,
    normal_color: u32 = default_normal_color,
    focus_follows_mouse: bool = default_focus_follows_mouse,
    border_width: u32 = default_border_width,

    fn terminalCmd(self: *const Config) []const u8 {
        if (self.terminal_len == 0) return default_terminal_cmd;
        return self.terminal[0..self.terminal_len];
    }
};
var g_config: Config = .{};

fn manageWindow(conn: *c.xcb_connection_t, clients: *model.ClientList, win: c.xcb_window_t, screen: *c.xcb_screen_t, monitors: *const model.MonitorList, focused: c.xcb_window_t, current_desktop: u32, initial_desktop: ?u32, initial_state: ?model.StateFlags, adopted: bool) c.xcb_window_t {
    if (clients.contains(win)) return win;
    const kind = classifyWindow(conn, win);
    const skip_focus = isSkipFocusKind(kind);
    const sticky = kind == .dock or kind == .desktop;
    const framed = (kind == .normal or kind == .dialog) and !isCsdWindow(conn, win);

    const border: [1]u32 = .{g_config.border_width};
    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &border);
    const bpix = [_]u32{g_config.normal_color};
    _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_BORDER_PIXEL, &bpix);
    const initial_geom = if (framed or kind == .dialog) getWindowRect(conn, win) else model.Rect{};
    var dialog_pos: ?logic.WindowPos = null;
    if (kind == .dialog and !adopted) {
        dialog_pos = dialogPlacement(conn, screen, clients, monitors, win, initial_geom, framed, focused);
        if (dialog_pos) |pos| {
            if (!framed) {
                const vals = [_]u32{ @bitCast(@as(i32, pos.x)), @bitCast(@as(i32, pos.y)) };
                _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y, &vals);
            }
        }
    }

    switch (kind) {
        .desktop => {
            const geom = [_]u32{ 0, 0, screen.width_in_pixels, screen.height_in_pixels };
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y | c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &geom);
            const stack = [_]u32{c.XCB_STACK_MODE_BELOW};
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        },
        .dock => {
            const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        },
        .dialog => {},
        .notification, .splash => {
            const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        },
        .normal => {},
    }

    const desktop: u32 = if (sticky) 0xFFFFFFFF else (initial_desktop orelse current_desktop);
    const init_state = initial_state orelse model.StateFlags{};
    const visible = !init_state.hidden and (desktop == 0xFFFFFFFF or desktop == current_desktop);
    var frame: c.xcb_window_t = 0;
    var btn_close: c.xcb_window_t = 0;
    var btn_min: c.xcb_window_t = 0;
    var btn_max: c.xcb_window_t = 0;
    if (framed) {
        const g = initial_geom;
        const w: u16 = if (g.w > 0) g.w else 400;
        const h: u16 = if (g.h > 0) g.h else 300;
        var x: i16 = if (g.x != 0) g.x else 40;
        var y: i16 = if (g.y != 0) g.y else 40;
        if (adopted) {
            x = g.x;
            const offset: i32 = if (init_state.fullscreen) 0 else @as(i32, TITLE_H);
            const fy: i32 = @as(i32, g.y) - offset;
            y = @intCast(std.math.clamp(fy, std.math.minInt(i16), std.math.maxInt(i16)));
        } else if (dialog_pos) |pos| {
            x = pos.x;
            y = pos.y;
        }

        frame = c.xcb_generate_id(conn);
        const frame_mask: u32 = c.XCB_CW_BACK_PIXEL | c.XCB_CW_BORDER_PIXEL | c.XCB_CW_EVENT_MASK;
        const frame_vals = [_]u32{ g_config.normal_color, g_config.normal_color, c.XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | c.XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY | c.XCB_EVENT_MASK_BUTTON_PRESS | c.XCB_EVENT_MASK_EXPOSURE | c.XCB_EVENT_MASK_ENTER_WINDOW | c.XCB_EVENT_MASK_PROPERTY_CHANGE };
        _ = c.xcb_create_window(conn, c.XCB_COPY_FROM_PARENT, frame, screen.root, x, y, w, frameHeight(h), @intCast(g_config.border_width), c.XCB_WINDOW_CLASS_INPUT_OUTPUT, screen.root_visual, frame_mask, &frame_vals);

        btn_close = createButton(conn, frame, screen, 0xcc4444, buttonX(w, BTN_W), 0);
        btn_max = createButton(conn, frame, screen, 0x44aa44, buttonX(w, BTN_W * 2), 0);
        btn_min = createButton(conn, frame, screen, 0xdddd44, buttonX(w, BTN_W * 3), 0);

        // Add before reparent so the reparent-triggered unmap can be ignored.
        if (!clients.add(win, frame, desktop)) {
            _ = c.xcb_destroy_window(conn, btn_close);
            _ = c.xcb_destroy_window(conn, btn_max);
            _ = c.xcb_destroy_window(conn, btn_min);
            _ = c.xcb_destroy_window(conn, frame);
            _ = c.xcb_unmap_window(conn, win);
            std.log.warn("client limit reached; ignoring window 0x{x}", .{win});
            _ = c.xcb_flush(conn);
            return 0;
        }
        const client_mask = [_]u32{c.XCB_EVENT_MASK_ENTER_WINDOW | c.XCB_EVENT_MASK_STRUCTURE_NOTIFY | c.XCB_EVENT_MASK_PROPERTY_CHANGE};
        _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_EVENT_MASK, &client_mask);
        clients.setButtons(win, btn_close, btn_min, btn_max);
        var st = clients.state(win) orelse model.StateFlags{};
        st.ignore_unmap = true;
        clients.setState(win, st);
        setWindowDesktop(conn, win, desktop);

        _ = c.xcb_change_save_set(conn, c.XCB_SET_MODE_INSERT, win);
        _ = c.xcb_reparent_window(conn, win, frame, 0, TITLE_H);
        if (visible) {
            _ = c.xcb_map_window(conn, win);
            _ = c.xcb_map_window(conn, btn_close);
            _ = c.xcb_map_window(conn, btn_max);
            _ = c.xcb_map_window(conn, btn_min);
            _ = c.xcb_map_window(conn, frame);
        } else {
            _ = c.xcb_unmap_window(conn, win);
            _ = c.xcb_map_window(conn, btn_close);
            _ = c.xcb_map_window(conn, btn_max);
            _ = c.xcb_map_window(conn, btn_min);
        }

        // resize client to match frame
        const cw = [_]u32{w};
        const ch = [_]u32{h};
        _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_WIDTH, &cw);
        _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_HEIGHT, &ch);
    } else {
        if (!clients.add(win, frame, desktop)) {
            _ = c.xcb_unmap_window(conn, win);
            std.log.warn("client limit reached; ignoring window 0x{x}", .{win});
            _ = c.xcb_flush(conn);
            return 0;
        }
        const evmask = [_]u32{c.XCB_EVENT_MASK_ENTER_WINDOW | c.XCB_EVENT_MASK_STRUCTURE_NOTIFY | c.XCB_EVENT_MASK_PROPERTY_CHANGE};
        _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_EVENT_MASK, &evmask);
        if (visible) {
            _ = c.xcb_map_window(conn, win);
        } else {
            var st = clients.state(win) orelse model.StateFlags{};
            st.ignore_unmap = true;
            clients.setState(win, st);
            _ = c.xcb_unmap_window(conn, win);
        }
        clients.setButtons(win, btn_close, btn_min, btn_max);
        setWindowDesktop(conn, win, desktop);
    }

    if (!skip_focus) {
        _ = c.xcb_grab_button(conn, 0, win, c.XCB_EVENT_MASK_BUTTON_PRESS, c.XCB_GRAB_MODE_SYNC, c.XCB_GRAB_MODE_ASYNC, c.XCB_NONE, c.XCB_NONE, c.XCB_BUTTON_INDEX_ANY, c.XCB_MOD_MASK_ANY);
    }
    if (!skip_focus and visible) {
        focusWindow(conn, clients, focused, win);
        clients.mruBump(win);
    } else {
        _ = c.xcb_flush(conn);
    }
    std.log.info("managed window 0x{x} kind={s} desktop={d} (clients={d})", .{ win, @tagName(kind), desktop, clients.len });
    return if (skip_focus or !visible) 0 else win;
}

fn createButton(conn: *c.xcb_connection_t, frame: c.xcb_window_t, screen: *c.xcb_screen_t, color: u32, x: i16, y: i16) c.xcb_window_t {
    const btn = c.xcb_generate_id(conn);
    const mask: u32 = c.XCB_CW_BACK_PIXEL | c.XCB_CW_EVENT_MASK;
    const vals = [_]u32{ color, c.XCB_EVENT_MASK_BUTTON_PRESS };
    _ = c.xcb_create_window(conn, c.XCB_COPY_FROM_PARENT, btn, frame, x, y, BTN_W, @intCast(TITLE_H), 0, c.XCB_WINDOW_CLASS_INPUT_OUTPUT, screen.root_visual, mask, &vals);
    return btn;
}

fn setWindowDesktop(conn: *c.xcb_connection_t, win: c.xcb_window_t, desktop: u32) void {
    const net_wm_desktop = internAtom(conn, shared.atoms.net_wm_desktop) orelse return;
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, win, net_wm_desktop, c.XCB_ATOM_CARDINAL, 32, 1, &desktop);
}

fn adoptExistingWindows(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, current_desktop: u32, desktop_count: u32) c.xcb_window_t {
    const cookie = c.xcb_query_tree(conn, screen.root);
    const tree = c.xcb_query_tree_reply(conn, cookie, null) orelse return 0;
    defer std.c.free(tree);
    const children = c.xcb_query_tree_children(tree);
    const raw_len = c.xcb_query_tree_children_length(tree);
    const n: usize = if (raw_len > 0) @intCast(raw_len) else 0;
    const net_wm_desktop = internAtom(conn, shared.atoms.net_wm_desktop);
    var last_focused: c.xcb_window_t = 0;
    for (0..n) |i| {
        const win = children[i];
        if (clients.contains(win)) continue;
        const attrs_cookie = c.xcb_get_window_attributes(conn, win);
        const attrs = c.xcb_get_window_attributes_reply(conn, attrs_cookie, null) orelse continue;
        defer std.c.free(attrs);
        if (attrs.*.override_redirect != 0) continue;
        const old_desktop: ?u32 = if (net_wm_desktop) |atom| getCardinalProperty(conn, win, atom) else null;
        const preserved: ?u32 = if (old_desktop) |d| (if (d == 0xFFFFFFFF or d < desktop_count) d else null) else null;
        const viewable = attrs.*.map_state == c.XCB_MAP_STATE_VIEWABLE;
        // Adopt unmapped root children only when a previous WM left our desktop tag
        // on them (minimized or off-desktop clients preserved across --replace).
        if (!viewable and (attrs.*.map_state != c.XCB_MAP_STATE_UNMAPPED or preserved == null)) continue;
        const initial_state = parseNetWmState(conn, win);
        const new_focused = manageWindow(conn, clients, win, screen, monitors, last_focused, current_desktop, preserved, initial_state, true);
        if (clients.contains(win)) {
            applyWmState(conn, screen, clients, monitors, win, initial_state, true);
        }
        if (new_focused != 0) last_focused = new_focused;
    }
    return last_focused;
}

fn publishClientList(conn: *c.xcb_connection_t, root: c.xcb_window_t, clients: *const model.ClientList) void {
    const net_client_list = internAtom(conn, shared.atoms.net_client_list) orelse return;
    const net_client_list_stacking = internAtom(conn, shared.atoms.net_client_list_stacking) orelse return;
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_client_list, c.XCB_ATOM_WINDOW, 32, @intCast(clients.len), clients.items[0..clients.len].ptr);
    var stacked: [256]c.xcb_window_t = undefined;
    var count: usize = 0;
    const cookie = c.xcb_query_tree(conn, root);
    const tree = c.xcb_query_tree_reply(conn, cookie, null);
    if (tree != null) {
        defer std.c.free(tree);
        const children = c.xcb_query_tree_children(tree);
        const raw_len = c.xcb_query_tree_children_length(tree);
        const n: usize = if (raw_len > 0) @intCast(raw_len) else 0;
        for (0..n) |i| {
            if (count >= stacked.len) break;
            const child = children[i];
            if (clients.contains(child)) {
                stacked[count] = child;
                count += 1;
            } else if (clients.findByFrame(child)) |client| {
                stacked[count] = client;
                count += 1;
            }
        }
    }
    if (count > 0) {
        _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_client_list_stacking, c.XCB_ATOM_WINDOW, 32, @intCast(count), &stacked);
    } else {
        _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_client_list_stacking, c.XCB_ATOM_WINDOW, 32, @intCast(clients.len), clients.items[0..clients.len].ptr);
    }
}

fn publishActiveWindow(conn: *c.xcb_connection_t, root: c.xcb_window_t, win: c.xcb_window_t) void {
    const net_active_window = internAtom(conn, shared.atoms.net_active_window) orelse return;
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_active_window, c.XCB_ATOM_WINDOW, 32, 1, &win);
}

fn currentDialogWorkArea(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList, focused: c.xcb_window_t) model.Rect {
    if (focused != 0 and clients.contains(focused)) {
        return workAreaForWindow(conn, screen, clients, monitors, focused);
    }
    const cookie = c.xcb_query_pointer(conn, screen.root);
    const reply = c.xcb_query_pointer_reply(conn, cookie, null);
    if (reply != null) {
        defer std.c.free(reply);
        const point = model.Rect{ .x = reply.*.root_x, .y = reply.*.root_y, .w = 1, .h = 1 };
        return workAreaForMonitor(conn, clients, monitorForRect(monitors, screen, point));
    }
    return workAreaForMonitor(conn, clients, monitorForRect(monitors, screen, screenRect(screen)));
}

fn dialogPlacement(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t, geometry: model.Rect, framed: bool, focused: c.xcb_window_t) ?logic.WindowPos {
    if (geometry.w == 0 or geometry.h == 0) return null;
    const outer_h: u16 = if (framed) frameHeight(geometry.h) else geometry.h;
    const transient = getTransientFor(conn, win);
    var anchor: ?model.Rect = null;
    if (transient != c.XCB_NONE) {
        const r = windowRect(conn, clients, transient);
        if (r.w > 0 and r.h > 0) anchor = r;
    }
    const bounds = if (anchor) |a| workAreaForMonitor(conn, clients, monitorForRect(monitors, screen, a)) else currentDialogWorkArea(conn, screen, clients, monitors, focused);
    return logic.dialogPosition(anchor, geometry.w, outer_h, bounds);
}

fn unmanageWindow(conn: *c.xcb_connection_t, clients: *model.ClientList, win: c.xcb_window_t, focused: c.xcb_window_t, root: c.xcb_window_t, current_desktop: u32, force: bool) c.xcb_window_t {
    const d = clients.desktopOf(win) orelse return focused;
    // Ignore unmaps from workspace switching (window is still managed, just on another desktop).
    if (!force and d != 0xFFFFFFFF and d != current_desktop) return focused;
    // Ignore unmaps from minimize (hidden state); destroyed windows still force-remove.
    if (!force) {
        if (clients.state(win)) |st| {
            if (st.hidden) return focused;
        }
        _ = c.xcb_ungrab_button(conn, c.XCB_BUTTON_INDEX_ANY, win, c.XCB_MOD_MASK_ANY);
    }

    if (clients.frameOf(win)) |frame| {
        if (frame != 0) {
            if (!force) {
                const r = getWindowRect(conn, frame);
                const fullscreen = if (clients.state(win)) |st| st.fullscreen else false;
                const y_i32: i32 = @as(i32, r.y) + if (fullscreen) @as(i32, 0) else @as(i32, TITLE_H);
                const y_i16: i16 = @intCast(std.math.clamp(y_i32, std.math.minInt(i16), std.math.maxInt(i16)));
                _ = c.xcb_reparent_window(conn, win, root, r.x, y_i16);
                _ = c.xcb_change_save_set(conn, c.XCB_SET_MODE_DELETE, win);
            }
            if (clients.indexOf(win)) |idx| {
                const bc = clients.btn_close[idx];
                const bm = clients.btn_min[idx];
                const bx = clients.btn_max[idx];
                if (bc != 0) _ = c.xcb_destroy_window(conn, bc);
                if (bm != 0) _ = c.xcb_destroy_window(conn, bm);
                if (bx != 0) _ = c.xcb_destroy_window(conn, bx);
            }
            _ = c.xcb_destroy_window(conn, frame);
        }
    }
    if (!force) {
        if (internAtom(conn, shared.atoms.net_wm_desktop)) |atom| {
            _ = c.xcb_delete_property(conn, win, atom);
        }
        if (internAtom(conn, shared.atoms.net_wm_state)) |atom| {
            _ = c.xcb_delete_property(conn, win, atom);
        }
    }
    clients.remove(win);
    var next: c.xcb_window_t = focused;
    if (focused == win) {
        next = clients.mruTopOnDesktop(current_desktop) orelse 0;
        if (next != 0) raiseWindow(conn, clients, next);
        focusWindow(conn, clients, focused, next);
    } else {
        _ = c.xcb_flush(conn);
    }
    std.log.info("unmanaged window 0x{x} (clients={d})", .{ win, clients.len });
    return next;
}

fn supportsProtocol(conn: *c.xcb_connection_t, win: c.xcb_window_t, proto: c.xcb_atom_t) bool {
    const wm_protocols = internAtom(conn, shared.atoms.wm_protocols) orelse return false;
    const cookie = c.xcb_get_property(conn, 0, win, wm_protocols, c.XCB_ATOM_ATOM, 0, 64);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return false;
    defer std.c.free(reply);
    const raw_len = c.xcb_get_property_value_length(reply);
    if (raw_len < 0) return false;
    const len: usize = @intCast(raw_len);
    const count = len / @sizeOf(c.xcb_atom_t);
    const ptr: [*]align(1) const c.xcb_atom_t = @ptrCast(c.xcb_get_property_value(reply));
    for (0..count) |i| {
        if (ptr[i] == proto) return true;
    }
    return false;
}

fn closeWindow(conn: *c.xcb_connection_t, win: c.xcb_window_t) void {
    const wm_protocols = internAtom(conn, shared.atoms.wm_protocols) orelse {
        _ = c.xcb_kill_client(conn, win);
        _ = c.xcb_flush(conn);
        return;
    };
    const del = internAtom(conn, shared.atoms.wm_delete_window) orelse {
        _ = c.xcb_kill_client(conn, win);
        _ = c.xcb_flush(conn);
        return;
    };
    if (supportsProtocol(conn, win, del)) {
        var ev: c.xcb_client_message_event_t = std.mem.zeroes(c.xcb_client_message_event_t);
        ev.response_type = c.XCB_CLIENT_MESSAGE;
        ev.format = 32;
        ev.window = win;
        ev.type = wm_protocols;
        ev.data.data32[0] = del;
        ev.data.data32[1] = c.XCB_CURRENT_TIME;
        _ = c.xcb_send_event(conn, 0, win, c.XCB_EVENT_MASK_NO_EVENT, @ptrCast(&ev));
        _ = c.xcb_flush(conn);
    } else {
        _ = c.xcb_kill_client(conn, win);
        _ = c.xcb_flush(conn);
    }
}

fn setFrameColor(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t, color: u32) void {
    if (clients.frameOf(win)) |frame| {
        if (frame != 0) {
            _ = c.xcb_change_window_attributes(conn, frame, c.XCB_CW_BACK_PIXEL | c.XCB_CW_BORDER_PIXEL, &[_]u32{ color, color });
            _ = c.xcb_clear_area(conn, 0, frame, 0, 0, 0, 0);
            return;
        }
    }
    const v = [_]u32{color};
    _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_BORDER_PIXEL, &v);
}

fn raiseWindow(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t) void {
    const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
    const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
    _ = c.xcb_configure_window(conn, target, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
}

fn focusWindow(conn: *c.xcb_connection_t, clients: *const model.ClientList, prev: c.xcb_window_t, win: c.xcb_window_t) void {
    if (prev != 0 and prev != win and clients.contains(prev)) setFrameColor(conn, clients, prev, g_config.normal_color);
    if (win == 0 or win == c.XCB_NONE or !clients.contains(win)) {
        _ = c.xcb_set_input_focus(conn, c.XCB_INPUT_FOCUS_NONE, c.XCB_NONE, c.XCB_CURRENT_TIME);
        _ = c.xcb_flush(conn);
        return;
    }
    setFrameColor(conn, clients, win, g_config.focus_color);
    _ = c.xcb_set_input_focus(conn, c.XCB_INPUT_FOCUS_POINTER_ROOT, win, c.XCB_CURRENT_TIME);
    const wm_protocols = internAtom(conn, shared.atoms.wm_protocols) orelse {
        _ = c.xcb_flush(conn);
        return;
    };
    const take_focus = internAtom(conn, shared.atoms.wm_take_focus) orelse {
        _ = c.xcb_flush(conn);
        return;
    };
    if (supportsProtocol(conn, win, take_focus)) {
        var ev: c.xcb_client_message_event_t = std.mem.zeroes(c.xcb_client_message_event_t);
        ev.response_type = c.XCB_CLIENT_MESSAGE;
        ev.format = 32;
        ev.window = win;
        ev.type = wm_protocols;
        ev.data.data32[0] = take_focus;
        ev.data.data32[1] = c.XCB_CURRENT_TIME;
        _ = c.xcb_send_event(conn, 0, win, c.XCB_EVENT_MASK_NO_EVENT, @ptrCast(&ev));
    }
    _ = c.xcb_flush(conn);
}

fn ensureVisibleFocus(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, current_desktop: u32, focused: *c.xcb_window_t) void {
    const cur = focused.*;
    const valid = blk: {
        if (cur == 0 or !clients.contains(cur)) break :blk false;
        const st = clients.state(cur) orelse break :blk false;
        if (st.hidden) break :blk false;
        const d = clients.desktopOf(cur) orelse break :blk false;
        break :blk d == 0xFFFFFFFF or d == current_desktop;
    };
    if (valid) return;
    const next = clients.mruTopOnDesktop(current_desktop) orelse 0;
    if (next != 0) {
        raiseWindow(conn, clients, next);
        focusWindow(conn, clients, cur, next);
        clients.mruBump(next);
    } else if (cur != 0) {
        focusWindow(conn, clients, cur, 0);
    }
    focused.* = next;
    publishActiveWindow(conn, screen.root, next);
    publishClientList(conn, screen.root, clients);
    _ = c.xcb_flush(conn);
}

fn toggleMinimize(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t, current_desktop: u32, focused: *c.xcb_window_t) void {
    var st = clients.state(win) orelse return;
    st.hidden = !st.hidden;
    const prev = focused.*;
    applyWmState(conn, screen, clients, monitors, win, st, true);
    if (!st.hidden) {
        raiseWindow(conn, clients, win);
        focusWindow(conn, clients, prev, win);
        publishActiveWindow(conn, screen.root, win);
        publishClientList(conn, screen.root, clients);
        clients.mruBump(win);
        focused.* = win;
    } else {
        ensureVisibleFocus(conn, screen, clients, current_desktop, focused);
    }
}

fn toggleMaximize(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t) void {
    var st = clients.state(win) orelse return;
    const want = !(st.maximized_h and st.maximized_v);
    st.maximized_h = want;
    st.maximized_v = want;
    st.fullscreen = false;
    applyWmState(conn, screen, clients, monitors, win, st, true);
}

fn toggleFullscreen(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t) void {
    var st = clients.state(win) orelse return;
    st.fullscreen = !st.fullscreen;
    if (st.fullscreen) {
        st.maximized_h = false;
        st.maximized_v = false;
    }
    applyWmState(conn, screen, clients, monitors, win, st, true);
}

fn positionButtons(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t, width: u16) void {
    const i = clients.indexOf(win) orelse return;
    const close = clients.btn_close[i];
    const max = clients.btn_max[i];
    const min = clients.btn_min[i];
    if (close != 0) {
        const v = [_]u32{@bitCast(@as(i32, buttonX(width, BTN_W)))};
        _ = c.xcb_configure_window(conn, close, c.XCB_CONFIG_WINDOW_X, &v);
    }
    if (max != 0) {
        const v = [_]u32{@bitCast(@as(i32, buttonX(width, BTN_W * 2)))};
        _ = c.xcb_configure_window(conn, max, c.XCB_CONFIG_WINDOW_X, &v);
    }
    if (min != 0) {
        const v = [_]u32{@bitCast(@as(i32, buttonX(width, BTN_W * 3)))};
        _ = c.xcb_configure_window(conn, min, c.XCB_CONFIG_WINDOW_X, &v);
    }
}

fn handleButtonPress(
    conn: *c.xcb_connection_t,
    screen: *c.xcb_screen_t,
    clients: *model.ClientList,
    monitors: *const model.MonitorList,
    e: *c.xcb_button_press_event_t,
    current_desktop: u32,
    focused: *c.xcb_window_t,
    drag_win: *c.xcb_window_t,
    drag_frame: *c.xcb_window_t,
    drag_start_rx: *i16,
    drag_start_ry: *i16,
    drag_start_x: *i16,
    drag_start_y: *i16,
) void {
    const target = e.event;
    // Button window?
    if (clients.findByButton(target)) |hit| {
        switch (hit.action) {
            .close => closeWindow(conn, hit.win),
            .min => toggleMinimize(conn, screen, clients, monitors, hit.win, current_desktop, focused),
            .max => toggleMaximize(conn, screen, clients, monitors, hit.win),
        }
        return;
    }

    // Frame/titlebar drag
    if (clients.findByFrame(target)) |win| {
        raiseWindow(conn, clients, win);
        focusWindow(conn, clients, focused.*, win);
        publishActiveWindow(conn, screen.root, win);
        publishClientList(conn, screen.root, clients);
        clients.mruBump(win);
        focused.* = win;

        // only start drag on left button
        if (e.detail == 1) {
            const frame = clients.frameOf(win) orelse return;
            if (frame == 0) return;
            const geom_cookie = c.xcb_get_geometry(conn, frame);
            const geom = c.xcb_get_geometry_reply(conn, geom_cookie, null);
            if (geom == null) return;
            defer std.c.free(geom);
            drag_win.* = win;
            drag_frame.* = frame;
            drag_start_rx.* = e.root_x;
            drag_start_ry.* = e.root_y;
            drag_start_x.* = geom.*.x;
            drag_start_y.* = geom.*.y;
            _ = c.xcb_grab_pointer(conn, 0, screen.root, c.XCB_EVENT_MASK_BUTTON_RELEASE | c.XCB_EVENT_MASK_POINTER_MOTION, c.XCB_GRAB_MODE_ASYNC, c.XCB_GRAB_MODE_ASYNC, c.XCB_NONE, c.XCB_NONE, c.XCB_CURRENT_TIME);
            _ = c.xcb_flush(conn);
        }
        return;
    }

    // Click inside a managed client (captured by its passive button grab): focus normal buttons,
    // ignore wheel buttons (4-7) for focus, then always replay and unfreeze the grab.
    if (clients.contains(target) and (e.detail < 4 or e.detail > 7)) {
        raiseWindow(conn, clients, target);
        focusWindow(conn, clients, focused.*, target);
        publishActiveWindow(conn, screen.root, target);
        publishClientList(conn, screen.root, clients);
        clients.mruBump(target);
        focused.* = target;
    }
    _ = c.xcb_allow_events(conn, c.XCB_ALLOW_REPLAY_POINTER, e.time);
    _ = c.xcb_flush(conn);
}

fn printShortcuts() void {
    std.log.info("keybinds: Mod4+Return terminal | Mod4+Q close | Mod4+M minimize | Mod4+Shift+M maximize | Mod4+F fullscreen | Mod4+Tab cycle | Mod4+Shift+Tab cycle-back | Mod4+1..{d} workspace | Mod4+Shift+1..{d} move-to-workspace | Mod4+Shift+Q quit | Mod4+F1 shortcuts | Mod4+Shift+C reload config", .{ g_config.desktops, g_config.desktops });
}

fn publishDesktopCount(conn: *c.xcb_connection_t, root: c.xcb_window_t, count: u32) void {
    const atom = internAtom(conn, shared.atoms.net_number_of_desktops) orelse return;
    const value = [_]u32{count};
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, atom, c.XCB_ATOM_CARDINAL, 32, 1, &value);
}

fn reloadConfig(
    conn: *c.xcb_connection_t,
    screen: *c.xcb_screen_t,
    clients: *model.ClientList,
    focused: *c.xcb_window_t,
    current_desktop: *u32,
    desktop_count: *u32,
) void {
    const old_count = desktop_count.*;
    g_config = .{};
    loadConfig();
    const new_count: u32 = @max(@as(u32, 1), @min(g_config.desktops, 9));
    if (new_count != old_count) {
        if (c.xcb_key_symbols_alloc(conn)) |syms| {
            defer c.xcb_key_symbols_free(syms);
            ungrabDesktopKeys(conn, screen.root, syms);
            grabDesktopKeys(conn, screen.root, syms, new_count);
        }
        desktop_count.* = new_count;
        const last = new_count - 1;
        var reassigned = false;
        for (clients.items[0..clients.len], 0..) |win, i| {
            const d = clients.desktops[i];
            if (d != 0xFFFFFFFF and d >= new_count) {
                clients.setDesktop(win, last);
                setWindowDesktop(conn, win, last);
                reassigned = true;
            }
        }
        publishDesktopCount(conn, screen.root, new_count);
        updateWorkArea(conn, screen, clients, new_count);
        const target: u32 = if (current_desktop.* >= new_count) last else current_desktop.*;
        if (reassigned or target != current_desktop.*) {
            focused.* = switchDesktop(conn, screen, clients, focused.*, target);
            current_desktop.* = target;
        }
    }
    const bw = [_]u32{g_config.border_width};
    for (clients.items[0..clients.len]) |win| {
        _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &bw);
        if (clients.frameOf(win)) |frame| {
            if (frame != 0) _ = c.xcb_configure_window(conn, frame, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &bw);
        }
        const st = clients.state(win) orelse model.StateFlags{};
        const color: u32 = if (win == focused.*) g_config.focus_color else if (st.urgent) 0xe0a000 else g_config.normal_color;
        setFrameColor(conn, clients, win, color);
    }
    _ = c.xcb_flush(conn);
    std.log.info("config reloaded (terminal={s}, desktops={d})", .{ g_config.terminalCmd(), g_config.desktops });
}

fn handleKeyAction(
    conn: *c.xcb_connection_t,
    screen: *c.xcb_screen_t,
    clients: *model.ClientList,
    monitors: *const model.MonitorList,
    focused: *c.xcb_window_t,
    current_desktop: *u32,
    desktop_count: *u32,
    keycode: c.xcb_keycode_t,
    state: u16,
) bool {
    // shortcut: match by raw keycode via keysyms lookup each press; cheap enough and keeps grab logic simple.
    const syms = c.xcb_key_symbols_alloc(conn);
    if (syms == null) return false;
    defer c.xcb_key_symbols_free(syms);
    const keysym = c.xcb_key_symbols_get_keysym(syms, keycode, 0);

    const mod4 = (state & c.XCB_MOD_MASK_4) != 0;
    const shift = (state & c.XCB_MOD_MASK_SHIFT) != 0;
    if (!mod4) return false;

    if (keysym == XK_Return and !shift) {
        spawnTerminal();
        return false;
    }
    if (keysym == XK_F1) {
        printShortcuts();
        return false;
    }
    if (keysym == XK_c and shift) {
        reloadConfig(conn, screen, clients, focused, current_desktop, desktop_count);
        return false;
    }
    if (keysym == XK_q and shift) {
        std.log.info("quit requested", .{});
        return true;
    }
    if (keysym == XK_q and !shift) {
        if (focused.* != 0 and focused.* != screen.root and clients.contains(focused.*)) {
            closeWindow(conn, focused.*);
            std.log.info("close requested 0x{x}", .{focused.*});
        }
        return false;
    }
    if (keysym == XK_m and !shift) {
        if (focused.* != 0 and focused.* != screen.root and clients.contains(focused.*)) {
            toggleMinimize(conn, screen, clients, monitors, focused.*, current_desktop.*, focused);
        }
        return false;
    }
    if (keysym == XK_m and shift) {
        if (focused.* != 0 and focused.* != screen.root and clients.contains(focused.*)) {
            toggleMaximize(conn, screen, clients, monitors, focused.*);
        }
        return false;
    }
    if (keysym == XK_f and !shift) {
        if (focused.* != 0 and focused.* != screen.root and clients.contains(focused.*)) {
            toggleFullscreen(conn, screen, clients, monitors, focused.*);
        }
        return false;
    }
    if (keysym == XK_Tab and !shift) {
        if (clients.mruNext(focused.*, current_desktop.*)) |next| {
            raiseWindow(conn, clients, next);
            focusWindow(conn, clients, focused.*, next);
            publishActiveWindow(conn, screen.root, next);
            publishClientList(conn, screen.root, clients);
            clients.mruBump(next);
            focused.* = next;
        }
        return false;
    }
    if (keysym == XK_Tab and shift) {
        if (clients.mruPrev(focused.*, current_desktop.*)) |next| {
            raiseWindow(conn, clients, next);
            focusWindow(conn, clients, focused.*, next);
            publishActiveWindow(conn, screen.root, next);
            publishClientList(conn, screen.root, clients);
            clients.mruBump(next);
            focused.* = next;
        }
        return false;
    }
    const desk: ?u32 = switch (keysym) {
        XK_1 => 0,
        XK_2 => 1,
        XK_3 => 2,
        XK_4 => 3,
        XK_5 => 4,
        XK_6 => 5,
        XK_7 => 6,
        XK_8 => 7,
        XK_9 => 8,
        else => null,
    };
    if (desk) |d| {
        if (d < desktop_count.*) {
            if (shift) {
                const win = focused.*;
                if (win != 0 and win != screen.root and clients.contains(win)) {
                    const cur_d = clients.desktopOf(win) orelse current_desktop.*;
                    if (cur_d == 0xFFFFFFFF) return false; // sticky
                    clients.setDesktop(win, d);
                    setWindowDesktop(conn, win, d);
                    if (d != current_desktop.*) {
                        const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
                        var st = clients.state(win) orelse model.StateFlags{};
                        st.ignore_unmap = true;
                        clients.setState(win, st);
                        _ = c.xcb_unmap_window(conn, target);
                        if (target != win) _ = c.xcb_unmap_window(conn, win);
                        // focus next on current desktop
                        focused.* = 0;
                        var i: usize = clients.len;
                        while (i > 0) {
                            i -= 1;
                            const cd = clients.desktops[i];
                            if ((cd == current_desktop.* or cd == 0xFFFFFFFF) and clients.items[i] != win and !clients.states[i].hidden) {
                                focused.* = clients.items[i];
                                break;
                            }
                        }
                        if (focused.* != 0) raiseWindow(conn, clients, focused.*);
                        focusWindow(conn, clients, win, focused.*);
                        publishActiveWindow(conn, screen.root, focused.*);
                        publishClientList(conn, screen.root, clients);
                        _ = c.xcb_flush(conn);
                    }
                }
            } else if (d != current_desktop.*) {
                focused.* = switchDesktop(conn, screen, clients, focused.*, d);
                current_desktop.* = d;
            }
        }
        return false;
    }
    return false;
}

fn parseColor(s: []const u8) ?u32 {
    var v = s;
    if (v.len > 0 and v[0] == '#') v = v[1..];
    if (v.len > 2 and v[0] == '0' and (v[1] == 'x' or v[1] == 'X')) v = v[2..];
    if (v.len != 6) return null;
    return std.fmt.parseInt(u32, v, 16) catch null;
}

fn loadConfigFile(path: []const u8) void {
    var path_z: [512]u8 = undefined;
    if (path.len >= path_z.len) {
        std.log.warn("config path too long: {s}", .{path});
        return;
    }
    @memcpy(path_z[0..path.len], path);
    path_z[path.len] = 0;
    const f = c.fopen(@ptrCast(path_z[0..path.len :0].ptr), "r") orelse return;
    defer _ = c.fclose(f);
    var buf: [1025]u8 = undefined;
    const raw_n = c.fread(&buf, 1, buf.len, f);
    if (raw_n == 0) return;
    var n: usize = @intCast(raw_n);
    if (n > 1024) {
        std.log.warn("config {s}: exceeds 1024 bytes; truncating", .{path});
        n = 1024;
    }
    var line_no: usize = 0;
    var it = std.mem.splitScalar(u8, buf[0..n], '\n');
    while (it.next()) |line| {
        line_no += 1;
        const l = std.mem.trim(u8, line, " \t\r");
        if (l.len == 0 or l[0] == '#') continue;
        if (std.mem.startsWith(u8, l, "terminal=")) {
            const val = l["terminal=".len..];
            if (val.len == 0) {
                std.log.warn("config {s}:{d}: terminal is empty, using default", .{ path, line_no });
                g_config.terminal_len = 0;
                continue;
            }
            if (val.len > g_config.terminal.len) {
                std.log.warn("config {s}:{d}: terminal command too long; truncating", .{ path, line_no });
            }
            const len = @min(val.len, g_config.terminal.len);
            @memcpy(g_config.terminal[0..len], val[0..len]);
            g_config.terminal_len = len;
        } else if (std.mem.startsWith(u8, l, "desktops=")) {
            const val = l["desktops=".len..];
            const n_desktops = std.fmt.parseInt(u32, val, 10) catch {
                std.log.warn("config {s}:{d}: desktops must be 1-9, using default", .{ path, line_no });
                g_config.desktops = default_desktops;
                continue;
            };
            if (n_desktops < 1 or n_desktops > 9) {
                std.log.warn("config {s}:{d}: desktops must be 1-9, using default", .{ path, line_no });
                g_config.desktops = default_desktops;
                continue;
            }
            g_config.desktops = n_desktops;
        } else if (std.mem.startsWith(u8, l, "focus_color=")) {
            const val = parseColor(l["focus_color=".len..]) orelse {
                std.log.warn("config {s}:{d}: focus_color must be hex (e.g. 4a90d9), using default", .{ path, line_no });
                g_config.focus_color = default_focus_color;
                continue;
            };
            g_config.focus_color = val;
        } else if (std.mem.startsWith(u8, l, "normal_color=")) {
            const val = parseColor(l["normal_color=".len..]) orelse {
                std.log.warn("config {s}:{d}: normal_color must be hex (e.g. 2d2d2d), using default", .{ path, line_no });
                g_config.normal_color = default_normal_color;
                continue;
            };
            g_config.normal_color = val;
        } else if (std.mem.startsWith(u8, l, "focus_follows_mouse=")) {
            const val = l["focus_follows_mouse=".len..];
            if (std.mem.eql(u8, val, "1") or std.mem.eql(u8, val, "true") or std.mem.eql(u8, val, "yes")) {
                g_config.focus_follows_mouse = true;
            } else if (std.mem.eql(u8, val, "0") or std.mem.eql(u8, val, "false") or std.mem.eql(u8, val, "no")) {
                g_config.focus_follows_mouse = false;
            } else {
                std.log.warn("config {s}:{d}: focus_follows_mouse must be 0/1/true/false, using default", .{ path, line_no });
                g_config.focus_follows_mouse = default_focus_follows_mouse;
            }
        } else if (std.mem.startsWith(u8, l, "border_width=")) {
            const val = l["border_width=".len..];
            const bw = std.fmt.parseInt(u32, val, 10) catch {
                std.log.warn("config {s}:{d}: border_width must be 0-32, using default", .{ path, line_no });
                g_config.border_width = default_border_width;
                continue;
            };
            if (bw > 32) {
                std.log.warn("config {s}:{d}: border_width must be 0-32, using default", .{ path, line_no });
                g_config.border_width = default_border_width;
                continue;
            }
            g_config.border_width = bw;
        } else {
            std.log.warn("config {s}:{d}: unknown key (supported: terminal=, desktops=, focus_color=, normal_color=, focus_follows_mouse=, border_width=): {s}", .{ path, line_no, l });
        }
    }
}

fn loadConfig() void {
    if (std.c.getenv("XDG_CONFIG_HOME")) |p| {
        const xdg = std.mem.span(@as([*:0]const u8, @ptrCast(p)));
        if (xdg.len > 0) {
            var path: [512]u8 = undefined;
            if (std.fmt.bufPrint(&path, "{s}/allinwm/config", .{xdg})) |cfg| {
                loadConfigFile(cfg);
                return;
            } else |_| {
                std.log.warn("XDG_CONFIG_HOME config path too long; falling back to HOME", .{});
            }
        }
    }
    if (std.c.getenv("HOME")) |p| {
        const home = std.mem.span(@as([*:0]const u8, @ptrCast(p)));
        var path: [512]u8 = undefined;
        const cfg = std.fmt.bufPrint(&path, "{s}/.config/allinwm/config", .{home}) catch {
            std.log.warn("HOME config path too long", .{});
            return;
        };
        loadConfigFile(cfg);
    }
}

fn spawnTerminal() void {
    // shortcut: uses system()+shell; upgrade to fork/execvp when arg/env control matters.
    const cmd = g_config.terminalCmd();
    var buf: [300]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "{s} &", .{cmd}) catch return;
    // need null-terminated
    var z: [301]u8 = undefined;
    @memcpy(z[0..line.len], line);
    z[line.len] = 0;
    _ = c.system(@ptrCast(z[0..line.len :0].ptr));
}

fn configureWindow(conn: *c.xcb_connection_t, clients: *const model.ClientList, e: *c.xcb_configure_request_event_t) void {
    // Framed client: size applies to client, position applies to frame.
    if (clients.frameOf(e.window)) |frame| {
        if (frame != 0) {
            const req_w = (e.value_mask & c.XCB_CONFIG_WINDOW_WIDTH) != 0;
            const req_h = (e.value_mask & c.XCB_CONFIG_WINDOW_HEIGHT) != 0;
            if (req_w) {
                const cw = [_]u32{e.width};
                _ = c.xcb_configure_window(conn, e.window, c.XCB_CONFIG_WINDOW_WIDTH, &cw);
            }
            if (req_h) {
                const ch = [_]u32{e.height};
                _ = c.xcb_configure_window(conn, e.window, c.XCB_CONFIG_WINDOW_HEIGHT, &ch);
            }

            var sibling = e.sibling;
            if ((e.value_mask & c.XCB_CONFIG_WINDOW_SIBLING) != 0 and sibling != 0 and sibling != c.XCB_NONE) {
                if (clients.frameOf(sibling)) |sf| {
                    if (sf != 0) sibling = sf;
                }
            }

            var fv: [7]u32 = undefined;
            var fm: u16 = 0;
            var fi: usize = 0;
            if (e.value_mask & c.XCB_CONFIG_WINDOW_X != 0) {
                fm |= c.XCB_CONFIG_WINDOW_X;
                fv[fi] = @bitCast(@as(i32, e.x));
                fi += 1;
            }
            if (e.value_mask & c.XCB_CONFIG_WINDOW_Y != 0) {
                fm |= c.XCB_CONFIG_WINDOW_Y;
                fv[fi] = @bitCast(@as(i32, e.y));
                fi += 1;
            }
            if (req_w) {
                fm |= c.XCB_CONFIG_WINDOW_WIDTH;
                fv[fi] = e.width;
                fi += 1;
            }
            if (req_h) {
                fm |= c.XCB_CONFIG_WINDOW_HEIGHT;
                fv[fi] = frameHeight(e.height);
                fi += 1;
            }
            if (e.value_mask & c.XCB_CONFIG_WINDOW_BORDER_WIDTH != 0) {
                fm |= c.XCB_CONFIG_WINDOW_BORDER_WIDTH;
                fv[fi] = e.border_width;
                fi += 1;
            }
            if (e.value_mask & c.XCB_CONFIG_WINDOW_SIBLING != 0) {
                fm |= c.XCB_CONFIG_WINDOW_SIBLING;
                fv[fi] = sibling;
                fi += 1;
            }
            if (e.value_mask & c.XCB_CONFIG_WINDOW_STACK_MODE != 0) {
                fm |= c.XCB_CONFIG_WINDOW_STACK_MODE;
                fv[fi] = e.stack_mode;
                fi += 1;
            }
            if (fm != 0) _ = c.xcb_configure_window(conn, frame, fm, &fv);
            if (req_w) positionButtons(conn, clients, e.window, e.width);
            return;
        }
    }

    var values: [7]u32 = undefined;
    var fm: u16 = 0;
    var i: usize = 0;
    // xcb_config_window_t bits: X=1 Y=2 WIDTH=4 HEIGHT=8 BORDER_WIDTH=16 SIBLING=32 STACK_MODE=64
    if (e.value_mask & c.XCB_CONFIG_WINDOW_X != 0) {
        fm |= c.XCB_CONFIG_WINDOW_X;
        values[i] = @bitCast(@as(i32, e.x));
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_Y != 0) {
        fm |= c.XCB_CONFIG_WINDOW_Y;
        values[i] = @bitCast(@as(i32, e.y));
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_WIDTH != 0) {
        fm |= c.XCB_CONFIG_WINDOW_WIDTH;
        values[i] = e.width;
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_HEIGHT != 0) {
        fm |= c.XCB_CONFIG_WINDOW_HEIGHT;
        values[i] = e.height;
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_BORDER_WIDTH != 0) {
        fm |= c.XCB_CONFIG_WINDOW_BORDER_WIDTH;
        values[i] = e.border_width;
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_SIBLING != 0) {
        fm |= c.XCB_CONFIG_WINDOW_SIBLING;
        values[i] = e.sibling;
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_STACK_MODE != 0) {
        fm |= c.XCB_CONFIG_WINDOW_STACK_MODE;
        values[i] = e.stack_mode;
        i += 1;
    }
    if (fm != 0) _ = c.xcb_configure_window(conn, e.window, fm, &values);
}
