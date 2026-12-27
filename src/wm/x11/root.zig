const std = @import("std");
const shared = @import("shared");
const model = @import("model");
const logic = @import("logic");

const c = @cImport({
    @cDefine("_FORTIFY_SOURCE", "0");
    @cInclude("xcb/xcb.h");
    @cInclude("xcb/xcb_keysyms.h");
    @cInclude("xcb/randr.h");
    @cInclude("xkbcommon/xkbcommon.h");
    @cInclude("xkbcommon/xkbcommon-x11.h");
    @cInclude("stdlib.h");
    @cInclude("stdio.h");
    @cInclude("unistd.h");
    @cInclude("sys/timerfd.h");
    @cInclude("poll.h");
});

extern var xcb_randr_id: c.xcb_extension_t;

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

pub fn run(replace: bool) Error!void {
    loadConfig();
    const conn = c.xcb_connect(null, null) orelse return error.ConnectFailed;
    defer c.xcb_disconnect(conn);

    if (c.xcb_connection_has_error(conn) != 0) return error.ConnectFailed;

    const screen = rootScreen(conn) orelse return error.NoScreen;
    const root = screen.root;
    std.log.info("connected: root=0x{x} {d}x{d}", .{ root, screen.width_in_pixels, screen.height_in_pixels });

    const wm_s_atom = try becomeWm(conn, screen, replace);

    const randr_base = setupRandr(conn, root);
    var monitors = queryMonitors(conn, root, screen);
    std.log.info("monitors: {d}", .{monitors.len});

    const tfd = c.timerfd_create(c.CLOCK_MONOTONIC, 0);
    g_sync_tfd = tfd;
    defer if (tfd >= 0) {
        _ = c.close(tfd);
        g_sync_tfd = -1;
    };

    std.log.info("wm: claimed WM_S0 and SubstructureRedirect, entering event loop", .{});
    eventLoop(conn, screen, wm_s_atom, &monitors, randr_base, tfd);
}

fn rootScreen(conn: *c.xcb_connection_t) ?*c.xcb_screen_t {
    const setup = c.xcb_get_setup(conn);
    const iter = c.xcb_setup_roots_iterator(setup);
    if (iter.rem < 1) return null;
    return iter.data;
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

fn becomeWm(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, replace: bool) Error!c.xcb_atom_t {
    // Claim WM_S{screen} selection (ICCCM).
    const screen_num: i32 = 0; // shortcut: assumes screen 0; upgrade to use xcb_connect's preferred screen index.
    var name_buf: [32]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "WM_S{d}", .{screen_num}) catch unreachable;

    const atom_cookie = c.xcb_intern_atom(conn, 0, @intCast(name.len), name.ptr);
    const atom_reply = c.xcb_intern_atom_reply(conn, atom_cookie, null);
    if (atom_reply == null) return error.ConnectFailed;
    defer std.c.free(atom_reply);
    const wm_s_atom = atom_reply.*.atom;

    // If another WM owns WM_S0, only replace when asked.
    const owner_cookie = c.xcb_get_selection_owner(conn, wm_s_atom);
    const owner_reply = c.xcb_get_selection_owner_reply(conn, owner_cookie, null);
    if (owner_reply == null) return error.ConnectFailed;
    const old_owner = owner_reply.*.owner;
    std.c.free(owner_reply);
    if (old_owner != c.XCB_NONE and !replace) {
        std.log.err("another WM owns {s} (use --replace)", .{name});
        return error.WmAlreadyRunning;
    }

    _ = c.xcb_set_selection_owner(conn, screen.root, wm_s_atom, c.XCB_CURRENT_TIME);
    _ = c.xcb_flush(conn);

    // Claim SubstructureRedirect on root; retry briefly when replacing.
    const mask: u32 = c.XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | c.XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY;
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
    const desktop_keys = [_]c.xcb_keysym_t{ XK_1, XK_2, XK_3, XK_4, XK_5, XK_6, XK_7, XK_8, XK_9 };
    for (desktop_keys[0..g_config.desktops]) |k| {
        grabKeySym(conn, root, syms, k, c.XCB_MOD_MASK_4);
        grabKeySym(conn, root, syms, k, c.XCB_MOD_MASK_4 | c.XCB_MOD_MASK_SHIFT);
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

fn internAtom(conn: *c.xcb_connection_t, name: [:0]const u8) ?c.xcb_atom_t {
    const cookie = c.xcb_intern_atom(conn, 0, @intCast(name.len), name.ptr);
    const reply = c.xcb_intern_atom_reply(conn, cookie, null);
    if (reply == null) return null;
    defer std.c.free(reply);
    return reply.*.atom;
}

fn setupRandr(conn: *c.xcb_connection_t, root: c.xcb_window_t) u8 {
    const ext = c.xcb_get_extension_data(conn, &xcb_randr_id);
    if (ext == null or ext.*.present == 0) return 0;
    // Select screen change notifications.
    _ = c.xcb_randr_select_input(conn, root, c.XCB_RANDR_NOTIFY_MASK_SCREEN_CHANGE);
    return ext.*.first_event;
}

fn queryMonitors(conn: *c.xcb_connection_t, root: c.xcb_window_t, screen: *c.xcb_screen_t) model.MonitorList {
    var monitors: model.MonitorList = .{};

    const cookie = c.xcb_randr_get_monitors(conn, root, 1);
    const reply = c.xcb_randr_get_monitors_reply(conn, cookie, null);
    if (reply == null) {
        // fallback: single monitor = root screen
        monitors.set(&.{.{ .x = 0, .y = 0, .w = screen.width_in_pixels, .h = screen.height_in_pixels }});
        return monitors;
    }
    defer std.c.free(reply);

    var iter = c.xcb_randr_get_monitors_monitors_iterator(reply);
    var tmp: [8]model.Rect = undefined;
    var n: usize = 0;
    while (iter.rem > 0 and n < tmp.len) : (c.xcb_randr_monitor_info_next(&iter)) {
        const m = iter.data.*;
        tmp[n] = .{ .x = m.x, .y = m.y, .w = m.width, .h = m.height };
        n += 1;
    }
    if (n == 0) {
        monitors.set(&.{.{ .x = 0, .y = 0, .w = screen.width_in_pixels, .h = screen.height_in_pixels }});
    } else {
        monitors.set(tmp[0..n]);
    }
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
    _ = c.xcb_create_window(conn, c.XCB_COPY_FROM_PARENT, check, screen.root, -1, -1, 1, 1, 0, c.XCB_WINDOW_CLASS_INPUT_OUTPUT, screen.root_visual, 0, null);

    // _NET_SUPPORTING_WM_CHECK on root and on check window (EWMH requires both).
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_supporting, c.XCB_ATOM_WINDOW, 32, 1, &check);
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, check, net_supporting, c.XCB_ATOM_WINDOW, 32, 1, &check);

    // _NET_WM_NAME on check window.
    const name = shared.brand.name;
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, check, net_name, utf8, 8, @intCast(name.len), name.ptr);

    // _NET_SUPPORTED on root.
    const supported = [_]c.xcb_atom_t{
        net_supported,            net_supporting,             net_name,
        net_wm_window_type,       net_workarea,               net_wm_state,
        net_wm_state_max_v,       net_wm_state_max_h,         net_wm_state_fullscreen,
        net_wm_state_hidden,      net_wm_state_above,         net_num_desktops,
        net_cur_desktop,          net_wm_desktop,             net_client_list,
        net_client_list_stacking, net_active_window,          net_close_window,
        net_wm_moveresize,        net_wm_sync_request,
    };
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_supported, c.XCB_ATOM_ATOM, 32, supported.len, &supported);

    // Initial _NET_WORKAREA = full screen (no struts yet).
    const wa = [_]u32{ 0, 0, screen.width_in_pixels, screen.height_in_pixels };
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_workarea, c.XCB_ATOM_CARDINAL, 32, wa.len, &wa);

    const desktops: u32 = g_config.desktops;
    const current: u32 = 0;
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

fn eventLoop(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, wm_s_atom: c.xcb_atom_t, monitors: *model.MonitorList, randr_base: u8, tfd: c_int) void {
    const root = screen.root;
    var clients: model.ClientList = .{};
    var focused: c.xcb_window_t = 0;
    var current_desktop: u32 = 0;
    const desktop_count: u32 = g_config.desktops;
    var drag_win: c.xcb_window_t = 0;
    var drag_frame: c.xcb_window_t = 0;
    var drag_start_rx: i16 = 0;
    var drag_start_ry: i16 = 0;
    var drag_start_x: i16 = 0;
    var drag_start_y: i16 = 0;
    while (true) {
        const ev = nextEvent(conn, tfd) orelse continue;
        defer std.c.free(ev);

        const kind = ev.*.response_type & 0x7f;
        if (randr_base != 0 and kind == randr_base + c.XCB_RANDR_SCREEN_CHANGE_NOTIFY) {
            monitors.* = queryMonitors(conn, root, screen);
            updateWorkArea(conn, screen, &clients, monitors);
            std.log.info("randr screen change: monitors={d}", .{monitors.len});
            continue;
        }
        switch (kind) {
            c.XCB_MAP_REQUEST => {
                const e: *c.xcb_map_request_event_t = @ptrCast(@alignCast(ev));
                const new_focused = manageWindow(conn, &clients, e.window, screen, current_desktop);
                if (new_focused != 0) {
                    focused = new_focused;
                    publishActiveWindow(conn, root, focused);
                }
                publishClientList(conn, root, &clients);
                updateWorkArea(conn, screen, &clients, monitors);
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
                    updateWorkArea(conn, screen, &clients, monitors);
                }
            },
            c.XCB_UNMAP_NOTIFY => {
                const e: *c.xcb_unmap_notify_event_t = @ptrCast(@alignCast(ev));
                if (clients.state(e.window)) |st| {
                    if (st.ignore_unmap) {
                        var ns = st;
                        ns.ignore_unmap = false;
                        clients.setState(e.window, ns);
                        continue;
                    }
                }
                if (e.event != root) continue;
                const was_managed = clients.contains(e.window);
                focused = unmanageWindow(conn, &clients, e.window, focused, root, current_desktop, false);
                if (was_managed) {
                    publishClientList(conn, root, &clients);
                    publishActiveWindow(conn, root, focused);
                    updateWorkArea(conn, screen, &clients, monitors);
                }
            },
            c.XCB_KEY_PRESS => {
                const e: *c.xcb_key_press_event_t = @ptrCast(@alignCast(ev));
                if (handleKeyPress(conn, screen, &clients, monitors, &focused, &current_desktop, desktop_count, e)) return;
            },
            c.XCB_CLIENT_MESSAGE => {
                const e: *c.xcb_client_message_event_t = @ptrCast(@alignCast(ev));
                current_desktop = handleClientMessage(conn, screen, &clients, monitors, e, current_desktop, desktop_count, &focused, &drag_win, &drag_frame, &drag_start_rx, &drag_start_ry, &drag_start_x, &drag_start_y);
            },
            c.XCB_SELECTION_CLEAR => {
                const e: *c.xcb_selection_clear_event_t = @ptrCast(@alignCast(ev));
                if (e.selection == wm_s_atom) {
                    std.log.info("WM_S0 selection lost, exiting", .{});
                    return;
                }
            },
            c.XCB_BUTTON_PRESS => {
                const e: *c.xcb_button_press_event_t = @ptrCast(@alignCast(ev));
                handleButtonPress(conn, screen, &clients, monitors, e, &focused, &drag_win, &drag_frame, &drag_start_rx, &drag_start_ry, &drag_start_x, &drag_start_y);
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
                focusWindow(conn, &clients, focused, win);
                publishActiveWindow(conn, root, win);
                clients.mruBump(win);
                focused = win;
            },
            else => {},
        }
    }
}

const WindowKind = enum { normal, dock, desktop, notification, splash, dialog };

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

fn computeWorkArea(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList) model.Rect {
    var strut: logic.Strut = .{};
    for (clients.items[0..clients.len]) |win| {
        if (classifyWindow(conn, win) == .dock) {
            strut = strut.max(readStrut(conn, win));
        }
    }
    const bounds = monitors.primary() orelse model.Rect{ .x = 0, .y = 0, .w = screen.width_in_pixels, .h = screen.height_in_pixels };
    return logic.workArea(bounds, strut);
}

fn updateWorkArea(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList) void {
    const wa = computeWorkArea(conn, screen, clients, monitors);
    const net_workarea = internAtom(conn, shared.atoms.net_workarea) orelse return;
    const vals = [_]u32{
        @bitCast(@as(i32, wa.x)),
        @bitCast(@as(i32, wa.y)),
        wa.w,
        wa.h,
    };
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_workarea, c.XCB_ATOM_CARDINAL, 32, vals.len, &vals);
    _ = c.xcb_flush(conn);
}

fn handleClientMessage(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, e: *c.xcb_client_message_event_t, current_desktop: u32, desktop_count: u32, focused: *c.xcb_window_t, drag_win: *c.xcb_window_t, drag_frame: *c.xcb_window_t, drag_start_rx: *i16, drag_start_ry: *i16, drag_start_x: *i16, drag_start_y: *i16) u32 {
    const net_wm_state = internAtom(conn, shared.atoms.net_wm_state) orelse return current_desktop;
    const net_cur = internAtom(conn, shared.atoms.net_current_desktop) orelse return current_desktop;
    const net_active_window = internAtom(conn, shared.atoms.net_active_window) orelse return current_desktop;
    const net_close_window = internAtom(conn, shared.atoms.net_close_window) orelse return current_desktop;

    if (e.type == net_wm_state) {
        handleWmState(conn, screen, clients, monitors, e);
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
        var st = clients.state(win) orelse model.StateFlags{};
        if (st.hidden) {
            st.hidden = false;
            clients.setState(win, st);
            const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
            _ = c.xcb_map_window(conn, target);
            _ = c.xcb_map_window(conn, win);
            publishWindowState(conn, win, st);
        }
        const stack_target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
        const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
        _ = c.xcb_configure_window(conn, stack_target, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        focusWindow(conn, clients, focused.*, win);
        publishActiveWindow(conn, screen.root, win);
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

fn handleWmState(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, e: *c.xcb_client_message_event_t) void {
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

    var st = clients.state(win) orelse return;
    const was_tiled = st.maximized_h or st.maximized_v or st.fullscreen;
    const was_urgent = st.urgent;

    for (props) |p| {
        if (p == c.XCB_ATOM_NONE) continue;
        const want = switch (action) {
            0 => false,
            1 => true,
            2 => blk: {
                if (p == max_h) break :blk !st.maximized_h;
                if (p == max_v) break :blk !st.maximized_v;
                if (p == full) break :blk !st.fullscreen;
                if (p == hidden) break :blk !st.hidden;
                if (p == above) break :blk !st.above;
                if (p == attention) break :blk !st.urgent;
                break :blk false;
            },
            else => false,
        };
        if (p == max_h) st.maximized_h = want;
        if (p == max_v) st.maximized_v = want;
        if (p == full) st.fullscreen = want;
        if (p == hidden) st.hidden = want;
        if (p == above) st.above = want;
        if (p == attention) st.urgent = want;
    }

    const is_tiled = st.maximized_h or st.maximized_v or st.fullscreen;
    if (!was_tiled and is_tiled) {
        clients.setSavedRect(win, getWindowRect(conn, win));
    }

    if (st.hidden) {
        _ = c.xcb_unmap_window(conn, win);
    } else {
        _ = c.xcb_map_window(conn, win);
        if (st.fullscreen) {
            const bounds = monitors.primary() orelse model.Rect{ .x = 0, .y = 0, .w = screen.width_in_pixels, .h = screen.height_in_pixels };
            applyRectToClient(conn, clients, win, bounds);
            const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        } else if (st.maximized_h or st.maximized_v) {
            const wa = computeWorkArea(conn, screen, clients, monitors);
            var r = clients.savedRect(win) orelse wa;
            if (st.maximized_h) {
                r.x = wa.x;
                r.w = wa.w;
            }
            if (st.maximized_v) {
                r.y = wa.y;
                r.h = wa.h;
            }
            applyRectToClient(conn, clients, win, r);
        } else if (was_tiled) {
            if (clients.savedRect(win)) |r| applyRectToClient(conn, clients, win, r);
        }

        if (st.above and !st.fullscreen) {
            const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        }
    }

    clients.setState(win, st);
    publishWindowState(conn, win, st);
    if (st.urgent != was_urgent) {
        const color: u32 = if (st.urgent) 0xe0a000 else g_config.normal_color;
        setFrameColor(conn, clients, win, color);
    }
    _ = c.xcb_flush(conn);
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
    const len_bytes: usize = @intCast(c.xcb_get_property_value_length(reply));
    if (len_bytes < 18 * @sizeOf(u32)) return h;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    const flags = p[0];
    if (flags & 0x10 != 0) { // PMinSize
        h.min_w = @intCast(p[5]);
        h.min_h = @intCast(p[6]);
    }
    if (flags & 0x20 != 0) { // PMaxSize
        h.max_w = @intCast(p[7]);
        h.max_h = @intCast(p[8]);
        h.has_max = h.max_w > 0 and h.max_h > 0;
    }
    if (flags & 0x100 != 0) { // PBaseSize
        h.base_w = @intCast(p[15]);
        h.base_h = @intCast(p[16]);
        h.has_base = true;
    }
    if (flags & 0x40 != 0) { // PResizeInc
        h.inc_w = @intCast(p[9]);
        h.inc_h = @intCast(p[10]);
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

fn applyRectToClient(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t, r: model.Rect) void {
    maybeSyncRequest(conn, win);
    const hints = getSizeHints(conn, win);
    const size = logic.applySizeHints(hints, @intCast(r.w), @intCast(r.h));
    if (clients.frameOf(win)) |frame| {
        if (frame != 0) {
            const fv = [_]u32{ @bitCast(@as(i32, r.x)), @bitCast(@as(i32, r.y)), size.w, size.h + @as(u16, @intCast(TITLE_H)) };
            _ = c.xcb_configure_window(conn, frame, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y | c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &fv);
            const cv = [_]u32{ 0, @as(u32, @intCast(TITLE_H)), size.w, size.h };
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y | c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &cv);
            positionButtons(conn, clients, win, size.w);
            return;
        }
    }
    const vals = [_]u32{ @bitCast(@as(i32, r.x)), @bitCast(@as(i32, r.y)), size.w, size.h };
    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y | c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &vals);
}

fn publishWindowState(conn: *c.xcb_connection_t, win: c.xcb_window_t, st: model.StateFlags) void {
    const net_wm_state = internAtom(conn, shared.atoms.net_wm_state) orelse return;
    var atoms: [6]c.xcb_atom_t = undefined;
    var n: u32 = 0;
    if (st.maximized_h) {
        if (internAtom(conn, shared.atoms.net_wm_state_maximized_horz)) |a| { atoms[n] = a; n += 1; }
    }
    if (st.maximized_v) {
        if (internAtom(conn, shared.atoms.net_wm_state_maximized_vert)) |a| { atoms[n] = a; n += 1; }
    }
    if (st.fullscreen) {
        if (internAtom(conn, shared.atoms.net_wm_state_fullscreen)) |a| { atoms[n] = a; n += 1; }
    }
    if (st.hidden) {
        if (internAtom(conn, shared.atoms.net_wm_state_hidden)) |a| { atoms[n] = a; n += 1; }
    }
    if (st.above) {
        if (internAtom(conn, shared.atoms.net_wm_state_above)) |a| { atoms[n] = a; n += 1; }
    }
    if (st.urgent) {
        if (internAtom(conn, shared.atoms.net_wm_state_demands_attention)) |a| { atoms[n] = a; n += 1; }
    }
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, win, net_wm_state, c.XCB_ATOM_ATOM, 32, n, &atoms);
}

fn switchDesktop(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, prev: c.xcb_window_t, target: u32) c.xcb_window_t {
    var next_focus: c.xcb_window_t = screen.root;
    for (clients.items[0..clients.len], 0..) |win, i| {
        const d = clients.desktops[i];
        if (d == 0xFFFFFFFF) continue; // sticky
        const target_win = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
        var st = clients.state(win) orelse model.StateFlags{};
        if (d == target) {
            if (!st.hidden) {
                _ = c.xcb_map_window(conn, target_win);
                _ = c.xcb_map_window(conn, win);
                next_focus = win;
            }
        } else {
            if (!st.hidden) {
                st.ignore_unmap = true;
                clients.setState(win, st);
                _ = c.xcb_unmap_window(conn, target_win);
            }
        }
    }
    const net_cur = internAtom(conn, shared.atoms.net_current_desktop) orelse return next_focus;
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_cur, c.XCB_ATOM_CARDINAL, 32, 1, &target);
    if (next_focus != screen.root) clients.mruBump(next_focus);
    focusWindow(conn, clients, prev, next_focus);
    publishActiveWindow(conn, screen.root, next_focus);
    _ = c.xcb_flush(conn);
    std.log.info("switched to desktop {d}", .{target});
    return next_focus;
}

const TITLE_H: i16 = 20;
const BTN_W: u16 = 24;
var g_sync_tfd: c_int = -1;

const Config = struct {
    terminal: [256]u8 = [_]u8{0} ** 256,
    terminal_len: usize = 0,
    desktops: u32 = 4,
    focus_color: u32 = 0x4a90d9,
    normal_color: u32 = 0x2d2d2d,
    focus_follows_mouse: bool = false,
    border_width: u32 = 0,

    fn terminalCmd(self: *const Config) []const u8 {
        if (self.terminal_len == 0) return "xterm -fa Monospace -fs 10";
        return self.terminal[0..self.terminal_len];
    }
};
var g_config: Config = .{};

fn manageWindow(conn: *c.xcb_connection_t, clients: *model.ClientList, win: c.xcb_window_t, screen: *c.xcb_screen_t, current_desktop: u32) c.xcb_window_t {
    if (clients.contains(win)) return win;
    const kind = classifyWindow(conn, win);
    const skip_focus = kind == .dock or kind == .desktop or kind == .notification or kind == .splash;
    const sticky = kind == .dock or kind == .desktop;
    const framed = (kind == .normal or kind == .dialog) and !isCsdWindow(conn, win);

    const border: [1]u32 = .{g_config.border_width};
    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &border);
    const bpix = [_]u32{g_config.normal_color};
    _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_BORDER_PIXEL, &bpix);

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
        .dialog => {
            centerOnParent(conn, win, screen);
        },
        .notification, .splash => {
            const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        },
        .normal => {},
    }

    const desktop: u32 = if (sticky) 0xFFFFFFFF else current_desktop;
    var frame: c.xcb_window_t = 0;
    var btn_close: c.xcb_window_t = 0;
    var btn_min: c.xcb_window_t = 0;
    var btn_max: c.xcb_window_t = 0;
    if (framed) {
        const g = getWindowRect(conn, win);
        const w: u16 = if (g.w > 0) g.w else 400;
        const h: u16 = if (g.h > 0) g.h else 300;
        const x: i16 = if (g.x != 0 or g.y != 0) g.x else 40;
        const y: i16 = if (g.x != 0 or g.y != 0) g.y else 40;

        frame = c.xcb_generate_id(conn);
        const frame_mask: u32 = c.XCB_CW_BACK_PIXEL | c.XCB_CW_BORDER_PIXEL | c.XCB_CW_EVENT_MASK;
        const frame_vals = [_]u32{ g_config.normal_color, g_config.normal_color, c.XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | c.XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY | c.XCB_EVENT_MASK_BUTTON_PRESS | c.XCB_EVENT_MASK_EXPOSURE | c.XCB_EVENT_MASK_ENTER_WINDOW };
        _ = c.xcb_create_window(conn, c.XCB_COPY_FROM_PARENT, frame, screen.root, x, y, w, h + @as(u16, @intCast(TITLE_H)), @intCast(g_config.border_width), c.XCB_WINDOW_CLASS_INPUT_OUTPUT, screen.root_visual, frame_mask, &frame_vals);

        btn_close = createButton(conn, frame, screen, 0xcc4444, @as(i16, @intCast(w - BTN_W)), 0);
        btn_max = createButton(conn, frame, screen, 0x44aa44, @as(i16, @intCast(w - BTN_W * 2)), 0);
        btn_min = createButton(conn, frame, screen, 0xdddd44, @as(i16, @intCast(w - BTN_W * 3)), 0);

        // Add before reparent so the reparent-triggered unmap can be ignored.
        clients.add(win, frame, desktop);
        clients.setButtons(win, btn_close, btn_min, btn_max);
        var st = clients.state(win) orelse model.StateFlags{};
        st.ignore_unmap = true;
        clients.setState(win, st);
        setWindowDesktop(conn, win, desktop);

        _ = c.xcb_change_save_set(conn, c.XCB_SET_MODE_INSERT, win);
        _ = c.xcb_reparent_window(conn, win, frame, 0, TITLE_H);
        _ = c.xcb_map_window(conn, win);
        _ = c.xcb_map_window(conn, btn_close);
        _ = c.xcb_map_window(conn, btn_max);
        _ = c.xcb_map_window(conn, btn_min);
        _ = c.xcb_map_window(conn, frame);

        // resize client to match frame
        const cw = [_]u32{w};
        const ch = [_]u32{h};
        _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_WIDTH, &cw);
        _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_HEIGHT, &ch);
    } else {
        const evmask = [_]u32{c.XCB_EVENT_MASK_ENTER_WINDOW};
        _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_EVENT_MASK, &evmask);
        _ = c.xcb_map_window(conn, win);
        clients.add(win, frame, desktop);
        clients.setButtons(win, btn_close, btn_min, btn_max);
        setWindowDesktop(conn, win, desktop);
    }

    if (!skip_focus) {
        focusWindow(conn, clients, 0, win);
        clients.mruBump(win);
    } else {
        _ = c.xcb_flush(conn);
    }
    std.log.info("managed window 0x{x} kind={s} desktop={d} (clients={d})", .{ win, @tagName(kind), desktop, clients.len });
    return if (skip_focus) 0 else win;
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

fn publishClientList(conn: *c.xcb_connection_t, root: c.xcb_window_t, clients: *const model.ClientList) void {
    const net_client_list = internAtom(conn, shared.atoms.net_client_list) orelse return;
    const net_client_list_stacking = internAtom(conn, shared.atoms.net_client_list_stacking) orelse return;
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_client_list, c.XCB_ATOM_WINDOW, 32, @intCast(clients.len), clients.items[0..clients.len].ptr);
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_client_list_stacking, c.XCB_ATOM_WINDOW, 32, @intCast(clients.len), clients.items[0..clients.len].ptr);
}

fn publishActiveWindow(conn: *c.xcb_connection_t, root: c.xcb_window_t, win: c.xcb_window_t) void {
    const net_active_window = internAtom(conn, shared.atoms.net_active_window) orelse return;
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_active_window, c.XCB_ATOM_WINDOW, 32, 1, &win);
}

fn centerOnParent(conn: *c.xcb_connection_t, win: c.xcb_window_t, screen: *c.xcb_screen_t) void {
    const transient = getTransientFor(conn, win);
    if (transient == c.XCB_NONE) return;

    const g_cookie = c.xcb_get_geometry(conn, win);
    const g_reply = c.xcb_get_geometry_reply(conn, g_cookie, null);
    if (g_reply == null) return;
    defer std.c.free(g_reply);

    const p_cookie = c.xcb_get_geometry(conn, transient);
    const p_reply = c.xcb_get_geometry_reply(conn, p_cookie, null);
    if (p_reply == null) return;
    defer std.c.free(p_reply);

    const pw: i32 = p_reply.*.width;
    const ph: i32 = p_reply.*.height;
    const ww: i32 = g_reply.*.width;
    const wh: i32 = g_reply.*.height;
    var x: i32 = p_reply.*.x + @divTrunc(pw - ww, 2);
    var y: i32 = p_reply.*.y + @divTrunc(ph - wh, 2);
    if (x < 0) x = 0;
    if (y < 0) y = 0;
    const max_x: i32 = @as(i32, screen.width_in_pixels) - ww;
    const max_y: i32 = @as(i32, screen.height_in_pixels) - wh;
    if (max_x > 0 and x > max_x) x = max_x;
    if (max_y > 0 and y > max_y) y = max_y;

    const pos = [_]u32{ @bitCast(x), @bitCast(y) };
    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y, &pos);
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
    }

    if (clients.frameOf(win)) |frame| {
        if (frame != 0) _ = c.xcb_destroy_window(conn, frame);
    }
    clients.remove(win);
    var next: c.xcb_window_t = focused;
    if (focused == win) {
        next = root;
        var i: usize = clients.len;
        while (i > 0) {
            i -= 1;
            const cd = clients.desktops[i];
            if (cd == current_desktop or cd == 0xFFFFFFFF) {
                next = clients.items[i];
                break;
            }
        }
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
    const len: usize = @intCast(c.xcb_get_property_value_length(reply));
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

fn focusWindow(conn: *c.xcb_connection_t, clients: *const model.ClientList, prev: c.xcb_window_t, win: c.xcb_window_t) void {
    if (prev != 0 and prev != win) setFrameColor(conn, clients, prev, g_config.normal_color);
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

fn toggleMinimize(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t) void {
    _ = screen;
    _ = monitors;
    var st = clients.state(win) orelse return;
    st.hidden = !st.hidden;
    st.ignore_unmap = st.hidden;
    clients.setState(win, st);
    const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
    if (st.hidden) {
        _ = c.xcb_unmap_window(conn, target);
    } else {
        _ = c.xcb_map_window(conn, target);
        _ = c.xcb_map_window(conn, win);
        focusWindow(conn, clients, 0, win);
    }
    publishWindowState(conn, win, st);
    _ = c.xcb_flush(conn);
}

fn toggleMaximize(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t) void {
    var st = clients.state(win) orelse return;
    const was_tiled = st.maximized_h or st.maximized_v or st.fullscreen;
    const want = !(st.maximized_h and st.maximized_v);
    st.maximized_h = want;
    st.maximized_v = want;
    st.fullscreen = false;
    const is_tiled = st.maximized_h or st.maximized_v or st.fullscreen;
    if (!was_tiled and is_tiled) clients.setSavedRect(win, getWindowRect(conn, win));
    if (is_tiled) {
        const wa = computeWorkArea(conn, screen, clients, monitors);
        applyRectToClient(conn, clients, win, wa);
    } else if (was_tiled) {
        if (clients.savedRect(win)) |r| applyRectToClient(conn, clients, win, r);
    }
    clients.setState(win, st);
    publishWindowState(conn, win, st);
    _ = c.xcb_flush(conn);
}

fn toggleFullscreen(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t) void {
    var st = clients.state(win) orelse return;
    const was_tiled = st.maximized_h or st.maximized_v or st.fullscreen;
    st.fullscreen = !st.fullscreen;
    if (st.fullscreen) {
        st.maximized_h = false;
        st.maximized_v = false;
    }
    const is_tiled = st.maximized_h or st.maximized_v or st.fullscreen;
    if (!was_tiled and is_tiled) clients.setSavedRect(win, getWindowRect(conn, win));
    if (st.fullscreen) {
        const bounds = monitors.primary() orelse model.Rect{ .x = 0, .y = 0, .w = screen.width_in_pixels, .h = screen.height_in_pixels };
        applyRectToClient(conn, clients, win, bounds);
        const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
        const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
        _ = c.xcb_configure_window(conn, target, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
    } else if (was_tiled) {
        if (clients.savedRect(win)) |r| applyRectToClient(conn, clients, win, r);
    }
    clients.setState(win, st);
    publishWindowState(conn, win, st);
    _ = c.xcb_flush(conn);
}

fn positionButtons(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t, width: u16) void {
    const i = clients.indexOf(win) orelse return;
    const close = clients.btn_close[i];
    const max = clients.btn_max[i];
    const min = clients.btn_min[i];
    if (close != 0) {
        const v = [_]u32{@bitCast(@as(i32, @intCast(width - BTN_W)))};
        _ = c.xcb_configure_window(conn, close, c.XCB_CONFIG_WINDOW_X, &v);
    }
    if (max != 0) {
        const v = [_]u32{@bitCast(@as(i32, @intCast(width - BTN_W * 2)))};
        _ = c.xcb_configure_window(conn, max, c.XCB_CONFIG_WINDOW_X, &v);
    }
    if (min != 0) {
        const v = [_]u32{@bitCast(@as(i32, @intCast(width - BTN_W * 3)))};
        _ = c.xcb_configure_window(conn, min, c.XCB_CONFIG_WINDOW_X, &v);
    }
}

fn handleButtonPress(
    conn: *c.xcb_connection_t,
    screen: *c.xcb_screen_t,
    clients: *model.ClientList,
    monitors: *const model.MonitorList,
    e: *c.xcb_button_press_event_t,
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
            .min => toggleMinimize(conn, screen, clients, monitors, hit.win),
            .max => toggleMaximize(conn, screen, clients, monitors, hit.win),
        }
        return;
    }

    // Frame/titlebar drag
    if (clients.findByFrame(target)) |win| {
        focusWindow(conn, clients, focused.*, win);
        publishActiveWindow(conn, screen.root, win);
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
}

fn printShortcuts() void {
    std.log.info("keybinds: Mod4+Return terminal | Mod4+Q close | Mod4+M minimize | Mod4+Shift+M maximize | Mod4+F fullscreen | Mod4+Tab cycle | Mod4+Shift+Tab cycle-back | Mod4+1..{d} workspace | Mod4+Shift+1..{d} move-to-workspace | Mod4+Shift+Q quit | Mod4+F1 shortcuts | Mod4+Shift+C reload config", .{ g_config.desktops, g_config.desktops });
}

fn reloadConfig() void {
    g_config = .{};
    loadConfig();
    std.log.info("config reloaded (terminal={s}, desktops={d}; desktop count applies on restart)", .{ g_config.terminalCmd(), g_config.desktops });
}

fn handleKeyPress(
    conn: *c.xcb_connection_t,
    screen: *c.xcb_screen_t,
    clients: *model.ClientList,
    monitors: *const model.MonitorList,
    focused: *c.xcb_window_t,
    current_desktop: *u32,
    desktop_count: u32,
    e: *c.xcb_key_press_event_t,
) bool {
    // shortcut: match by raw keycode via keysyms lookup each press; cheap enough and keeps grab logic simple.
    const syms = c.xcb_key_symbols_alloc(conn);
    if (syms == null) return false;
    defer c.xcb_key_symbols_free(syms);
    const keysym = c.xcb_key_symbols_get_keysym(syms, e.detail, 0);

    const mod4 = (e.state & c.XCB_MOD_MASK_4) != 0;
    const shift = (e.state & c.XCB_MOD_MASK_SHIFT) != 0;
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
        reloadConfig();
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
            toggleMinimize(conn, screen, clients, monitors, focused.*);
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
            focusWindow(conn, clients, focused.*, next);
            publishActiveWindow(conn, screen.root, next);
            clients.mruBump(next);
            focused.* = next;
        }
        return false;
    }
    if (keysym == XK_Tab and shift) {
        if (clients.mruPrev(focused.*, current_desktop.*)) |next| {
            focusWindow(conn, clients, focused.*, next);
            publishActiveWindow(conn, screen.root, next);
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
        if (d < desktop_count) {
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
                        // focus next on current desktop
                        focused.* = screen.root;
                        var i: usize = clients.len;
                        while (i > 0) {
                            i -= 1;
                            const cd = clients.desktops[i];
                            if ((cd == current_desktop.* or cd == 0xFFFFFFFF) and clients.items[i] != win) {
                                focused.* = clients.items[i];
                                break;
                            }
                        }
                        focusWindow(conn, clients, win, focused.*);
                        publishActiveWindow(conn, screen.root, focused.*);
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
    var buf: [1024]u8 = undefined;
    const n = c.fread(&buf, 1, buf.len, f);
    if (n <= 0) return;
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
                continue;
            }
            const len = @min(val.len, g_config.terminal.len);
            @memcpy(g_config.terminal[0..len], val[0..len]);
            g_config.terminal_len = len;
        } else if (std.mem.startsWith(u8, l, "desktops=")) {
            const val = l["desktops=".len..];
            const n_desktops = std.fmt.parseInt(u32, val, 10) catch {
                std.log.warn("config {s}:{d}: desktops must be 1-9, using default", .{ path, line_no });
                continue;
            };
            if (n_desktops < 1 or n_desktops > 9) {
                std.log.warn("config {s}:{d}: desktops must be 1-9, using default", .{ path, line_no });
                continue;
            }
            g_config.desktops = n_desktops;
        } else if (std.mem.startsWith(u8, l, "focus_color=")) {
            const val = parseColor(l["focus_color=".len..]) orelse {
                std.log.warn("config {s}:{d}: focus_color must be hex (e.g. 4a90d9), using default", .{ path, line_no });
                continue;
            };
            g_config.focus_color = val;
        } else if (std.mem.startsWith(u8, l, "normal_color=")) {
            const val = parseColor(l["normal_color=".len..]) orelse {
                std.log.warn("config {s}:{d}: normal_color must be hex (e.g. 2d2d2d), using default", .{ path, line_no });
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
            }
        } else if (std.mem.startsWith(u8, l, "border_width=")) {
            const val = l["border_width=".len..];
            const bw = std.fmt.parseInt(u32, val, 10) catch {
                std.log.warn("config {s}:{d}: border_width must be 0-32, using default", .{ path, line_no });
                continue;
            };
            if (bw > 32) {
                std.log.warn("config {s}:{d}: border_width must be 0-32, using default", .{ path, line_no });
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
        var path: [512]u8 = undefined;
        const cfg = std.fmt.bufPrint(&path, "{s}/allinwm/config", .{xdg}) catch return;
        loadConfigFile(cfg);
        return;
    }
    if (std.c.getenv("HOME")) |p| {
        const home = std.mem.span(@as([*:0]const u8, @ptrCast(p)));
        var path: [512]u8 = undefined;
        const cfg = std.fmt.bufPrint(&path, "{s}/.config/allinwm/config", .{home}) catch return;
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
            var fw: u16 = 0;
            var fh: u16 = 0;
            if (e.value_mask & c.XCB_CONFIG_WINDOW_WIDTH != 0) fw = e.width;
            if (e.value_mask & c.XCB_CONFIG_WINDOW_HEIGHT != 0) fh = e.height;
            if (fw == 0 or fh == 0) {
                const g = getWindowRect(conn, e.window);
                if (fw == 0) fw = g.w;
                if (fh == 0) fh = g.h;
            }
            const cw = [_]u32{fw};
            const ch = [_]u32{fh};
            _ = c.xcb_configure_window(conn, e.window, c.XCB_CONFIG_WINDOW_WIDTH, &cw);
            _ = c.xcb_configure_window(conn, e.window, c.XCB_CONFIG_WINDOW_HEIGHT, &ch);

            var fv: [4]u32 = undefined;
            var fm: u16 = 0;
            var fi: usize = 0;
            if (e.value_mask & c.XCB_CONFIG_WINDOW_X != 0) { fm |= c.XCB_CONFIG_WINDOW_X; fv[fi] = @bitCast(@as(i32, e.x)); fi += 1; }
            if (e.value_mask & c.XCB_CONFIG_WINDOW_Y != 0) { fm |= c.XCB_CONFIG_WINDOW_Y; fv[fi] = @bitCast(@as(i32, e.y)); fi += 1; }
            if (e.value_mask & c.XCB_CONFIG_WINDOW_WIDTH != 0) { fm |= c.XCB_CONFIG_WINDOW_WIDTH; fv[fi] = fw; fi += 1; }
            if (e.value_mask & c.XCB_CONFIG_WINDOW_HEIGHT != 0) { fm |= c.XCB_CONFIG_WINDOW_HEIGHT; fv[fi] = fh + @as(u16, @intCast(TITLE_H)); fi += 1; }
            if (fm != 0) _ = c.xcb_configure_window(conn, frame, fm, &fv);
            if (e.value_mask & c.XCB_CONFIG_WINDOW_WIDTH != 0) positionButtons(conn, clients, e.window, fw);
            return;
        }
    }

    var values: [7]u32 = undefined;
    var i: usize = 0;
    // xcb_config_window_t bits: X=1 Y=2 WIDTH=4 HEIGHT=8 BORDER_WIDTH=16 SIBLING=32 STACK_MODE=64
    if (e.value_mask & c.XCB_CONFIG_WINDOW_X != 0) {
        values[i] = @bitCast(@as(i32, e.x));
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_Y != 0) {
        values[i] = @bitCast(@as(i32, e.y));
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_WIDTH != 0) {
        values[i] = e.width;
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_HEIGHT != 0) {
        values[i] = e.height;
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_BORDER_WIDTH != 0) {
        values[i] = e.border_width;
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_SIBLING != 0) {
        values[i] = e.sibling;
        i += 1;
    }
    if (e.value_mask & c.XCB_CONFIG_WINDOW_STACK_MODE != 0) {
        values[i] = e.stack_mode;
        i += 1;
    }
    _ = c.xcb_configure_window(conn, e.window, e.value_mask, &values);
}
