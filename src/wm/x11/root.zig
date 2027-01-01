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
    @cInclude("sys/wait.h");
    @cInclude("sys/timerfd.h");
    @cInclude("sys/signalfd.h");
    @cInclude("signal.h");
    @cInclude("poll.h");
});

extern var xcb_randr_id: c.xcb_extension_t;
extern var xcb_input_id: c.xcb_extension_t;


pub const Error = error{
    ConnectFailed,
    NoScreen,
    WmAlreadyRunning,
    ConnectionLost,
};

pub const RandrInfo = struct {
    base: u8 = 0,
    available: bool = false,
    has_monitors: bool = false,
};

pub const CtlError = error{
    ConnectFailed,
    NoScreen,
    UnknownCommand,
    MissingArg,
    InvalidArg,
    WmNotRunning,
    CommandFailed,
};

fn internAtomCtl(conn: *c.xcb_connection_t, name: [:0]const u8) c.xcb_atom_t {
    const cookie = c.xcb_intern_atom(conn, 0, @intCast(name.len), name.ptr);
    const reply = c.xcb_intern_atom_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer c.free(reply);
    return reply.*.atom;
}

fn readCardinal(conn: *c.xcb_connection_t, window: c.xcb_window_t, prop: c.xcb_atom_t) ?u32 {
    if (prop == 0) return null;
    const cookie = c.xcb_get_property(conn, 0, window, prop, c.XCB_ATOM_CARDINAL, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return null;
    defer c.free(reply);
    if (reply.*.format != 32 or c.xcb_get_property_value_length(reply) < @sizeOf(u32)) return null;
    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
    var v: u32 = 0;
    @memcpy(std.mem.asBytes(&v), ptr[0..@sizeOf(u32)]);
    return v;
}

fn readWindowProp(conn: *c.xcb_connection_t, window: c.xcb_window_t, prop: c.xcb_atom_t) ?u32 {
    if (prop == 0) return null;
    const cookie = c.xcb_get_property(conn, 0, window, prop, c.XCB_ATOM_WINDOW, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return null;
    defer c.free(reply);
    if (reply.*.format != 32 or c.xcb_get_property_value_length(reply) < @sizeOf(u32)) return null;
    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
    var v: u32 = 0;
    @memcpy(std.mem.asBytes(&v), ptr[0..@sizeOf(u32)]);
    return v;
}

fn readTextProp(conn: *c.xcb_connection_t, window: c.xcb_window_t, prop: c.xcb_atom_t, prop_type: c.xcb_atom_t, buf: []u8) []const u8 {
    if (prop == 0 or prop_type == 0) return "";
    const cookie = c.xcb_get_property(conn, 0, window, prop, prop_type, 0, @intCast(@min(buf.len, 1024)));
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return "";
    defer c.free(reply);
    const len = c.xcb_get_property_value_length(reply);
    if (len <= 0) return "";
    const n: usize = @min(buf.len, @as(usize, @intCast(len)));
    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
    @memcpy(buf[0..n], ptr[0..n]);
    return buf[0..n];
}

fn readClientListCount(conn: *c.xcb_connection_t, root: c.xcb_window_t, prop: c.xcb_atom_t) usize {
    if (prop == 0) return 0;
    const cookie = c.xcb_get_property(conn, 0, root, prop, c.XCB_ATOM_WINDOW, 0, 4096);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer c.free(reply);
    const len = c.xcb_get_property_value_length(reply);
    if (len <= 0) return 0;
    return @intCast(@divTrunc(len, @as(c_int, @sizeOf(c.xcb_window_t))));
}

pub fn runCtl(argv: []const []const u8) CtlError!u8 {
    const action = shared.ctl.parse(argv) catch |err| return switch (err) {
        error.UnknownCommand => error.UnknownCommand,
        error.MissingArg => error.MissingArg,
        error.InvalidArg => error.InvalidArg,
    };

    var screen_idx: c_int = 0;
    const conn = c.xcb_connect(null, &screen_idx) orelse return error.ConnectFailed;
    defer c.xcb_disconnect(conn);
    if (c.xcb_connection_has_error(conn) != 0) return error.ConnectFailed;

    const setup = c.xcb_get_setup(conn);
    var it = c.xcb_setup_roots_iterator(setup);
    var i: c_int = 0;
    while (i < screen_idx) : (i += 1) c.xcb_screen_next(&it);
    const screen = it.data;
    if (screen == null) return error.NoScreen;
    const root = screen.*.root;

    const atom_net_current = internAtomCtl(conn, shared.atoms.net_current_desktop);
    const atom_net_active = internAtomCtl(conn, shared.atoms.net_active_window);
    const atom_net_num = internAtomCtl(conn, shared.atoms.net_number_of_desktops);
    const atom_net_clients = internAtomCtl(conn, shared.atoms.net_client_list);
    const atom_utf8 = internAtomCtl(conn, shared.atoms.utf8_string);
    const atom_cfg = internAtomCtl(conn, shared.atoms.allinwm_config_status);
    const atom_ctl = internAtomCtl(conn, shared.atoms.allinwm_ctl);
    const atom_supporting = internAtomCtl(conn, shared.atoms.net_supporting_wm_check);

    const wm_check = readWindowProp(conn, root, atom_supporting) orelse return error.WmNotRunning;
    if (wm_check == 0) return error.WmNotRunning;

    switch (action) {
        .status => {
            const cur = readCardinal(conn, root, atom_net_current);
            const num = readCardinal(conn, root, atom_net_num);
            const active = readWindowProp(conn, root, atom_net_active) orelse 0;
            const clients = readClientListCount(conn, root, atom_net_clients);
            var cfg_buf: [256]u8 = undefined;
            const cfg = readTextProp(conn, root, atom_cfg, atom_utf8, &cfg_buf);
            std.debug.print("desktop={d}/{d} active=0x{x} clients={d} config={s}\n", .{
                cur orelse 0,
                num orelse 0,
                active,
                clients,
                if (cfg.len == 0) "(none)" else cfg,
            });
            return 0;
        },
        else => {
            const wire = shared.ctl.toWire(action) orelse return 0;
            var ev: c.xcb_client_message_event_t = std.mem.zeroes(c.xcb_client_message_event_t);
            ev.response_type = c.XCB_CLIENT_MESSAGE;
            ev.format = 32;
            ev.window = root;
            ev.type = atom_ctl;
            ev.data.data32[0] = @intCast(@intFromEnum(wire.cmd));
            ev.data.data32[1] = @intCast(wire.arg);
            const mask: u32 = c.XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | c.XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY;
            _ = c.xcb_send_event(conn, 0, root, mask, @ptrCast(&ev));
            // Round-trip so the X server has processed the SendEvent request before
            // disconnect; xcb_flush alone can leave it unsent when the socket would block.
            const focus_cookie = c.xcb_get_input_focus(conn);
            const focus_reply = c.xcb_get_input_focus_reply(conn, focus_cookie, null);
            if (focus_reply != null) std.c.free(focus_reply);
            return 0;
        },
    }
}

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
    defer monitors.deinit();
    std.log.info("monitors: {d}", .{monitors.len});

    const tfd = c.timerfd_create(c.CLOCK_MONOTONIC, 0);
    g_sync_tfd = tfd;
    defer if (tfd >= 0) {
        _ = c.close(tfd);
        g_sync_tfd = -1;
    };
    const sfd = setupSignals();
    defer if (sfd >= 0) {
        _ = c.close(sfd);
    };

    std.log.info("wm: claimed WM_S{d} and SubstructureRedirect, entering event loop", .{screen_num});
    if (eventLoop(conn, screen, screen_num, wm_s_atom, &monitors, randr, tfd, sfd)) {
        return error.ConnectionLost;
    }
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
        std.log.err("another WM owns {s}; stop it or pass --replace", .{name});
        return error.WmAlreadyRunning;
    }

    const sel_cookie = c.xcb_set_selection_owner_checked(conn, screen.root, wm_s_atom, c.XCB_CURRENT_TIME);
    if (c.xcb_request_check(conn, sel_cookie)) |err| {
        std.c.free(err);
        std.log.err("could not claim {s} selection; another WM may own it, retry with --replace", .{name});
        return error.WmAlreadyRunning;
    }
    _ = c.xcb_flush(conn);

    // Claim SubstructureRedirect on root; retry briefly when replacing.
    const mask: u32 = c.XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | c.XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY | c.XCB_EVENT_MASK_PROPERTY_CHANGE | c.XCB_EVENT_MASK_BUTTON_PRESS;
    const value = [_]u32{mask};
    var attempts: u8 = if (replace and old_owner != c.XCB_NONE) 50 else 1;
    while (attempts > 0) : (attempts -= 1) {
        const cw_cookie = c.xcb_change_window_attributes_checked(conn, screen.root, c.XCB_CW_EVENT_MASK, &value);
        const err = c.xcb_request_check(conn, cw_cookie);
        if (err == null) {
            setupEwmh(conn, screen);
            initXkb(conn);
            grabKeys(conn, screen.root);
            // Desktop-background scroll switches workspaces only when enabled; no global
            // button 4-7 grabs (they would steal app scrolling). Root BUTTON_PRESS mask
            // already delivers background-wheel events when the pointer is on root.
            return wm_s_atom;
        }
        std.c.free(err);
        if (attempts == 1) break;
        _ = c.usleep(100_000);
    }

    // X11 makes the requesting client the selection owner, so another client's
    // previous ownership cannot be restored from this connection.
    const release_cookie = c.xcb_set_selection_owner_checked(conn, c.XCB_NONE, wm_s_atom, c.XCB_CURRENT_TIME);
    if (c.xcb_request_check(conn, release_cookie)) |err| {
        std.log.err("could not release {s} selection after failed replace: X error {d}", .{ name, err.*.error_code });
        std.c.free(err);
    }
    _ = c.xcb_flush(conn);
    std.log.err("SubstructureRedirect denied on screen {d}; another WM owns the screen. Stop it or pass --replace", .{screen_num});
    return error.WmAlreadyRunning;
}

fn keysymFromName(name: []const u8) ?c.xcb_keysym_t {
    const ks = logic.config.keysymFromName(name) orelse return null;
    return @intCast(ks);
}

fn bindingIsActiveForDesktop(action: logic.Action, desktop_count: u32) bool {
    return switch (action.kind) {
        .switch_ws, .move_to_ws => action.ws >= 1 and @as(u32, action.ws) <= desktop_count,
        else => true,
    };
}

fn grabBinding(conn: *c.xcb_connection_t, root: c.xcb_window_t, syms: *c.xcb_key_symbols_t, binding: logic.Binding) bool {
    const keysym = keysymFromName(binding.spec.keyName()) orelse return false;
    return grabKeySym(conn, root, syms, keysym, binding.spec.mods & logic.mod_relevant);
}

fn ungrabBinding(conn: *c.xcb_connection_t, root: c.xcb_window_t, syms: *c.xcb_key_symbols_t, binding: logic.Binding) void {
    const keysym = keysymFromName(binding.spec.keyName()) orelse return;
    const keycodes = c.xcb_key_symbols_get_keycode(syms, keysym) orelse return;
    defer std.c.free(keycodes);
    const mod: u16 = binding.spec.mods & logic.mod_relevant;
    const locks = [_]u16{
        0,
        c.XCB_MOD_MASK_LOCK,
        c.XCB_MOD_MASK_2,
        c.XCB_MOD_MASK_LOCK | c.XCB_MOD_MASK_2,
    };
    var i: usize = 0;
    while (keycodes[i] != 0) : (i += 1) {
        for (locks) |lock| {
            _ = c.xcb_ungrab_key(conn, keycodes[i], root, mod | lock);
        }
    }
}

fn grabKeys(conn: *c.xcb_connection_t, root: c.xcb_window_t) void {
    const syms = c.xcb_key_symbols_alloc(conn) orelse return;
    defer c.xcb_key_symbols_free(syms);
    for (g_config.bindings[0..g_config.bindings_len]) |b| {
        if (!bindingIsActiveForDesktop(b.action, g_config.desktops)) continue;
        _ = grabBinding(conn, root, syms, b);
    }
}


fn grabKeySym(
    conn: *c.xcb_connection_t,
    root: c.xcb_window_t,
    syms: *c.xcb_key_symbols_t,
    keysym: c.xcb_keysym_t,
    modifiers: u16,
) bool {
    const keycodes = c.xcb_key_symbols_get_keycode(syms, keysym);
    if (keycodes == null) return false;
    defer std.c.free(keycodes);
    const locks = [_]u16{
        0,
        c.XCB_MOD_MASK_LOCK,
        c.XCB_MOD_MASK_2,
        c.XCB_MOD_MASK_LOCK | c.XCB_MOD_MASK_2,
    };
    var i: usize = 0;
    var any = false;
    var grabbed_any = false;
    while (keycodes[i] != 0) : (i += 1) {
        any = true;
        for (locks) |lock| {
            const ck = c.xcb_grab_key_checked(conn, 0, root, modifiers | lock, keycodes[i], c.XCB_GRAB_MODE_ASYNC, c.XCB_GRAB_MODE_ASYNC);
            if (c.xcb_request_check(conn, ck)) |err| {
                c.free(err);
                // Some lock variants may already be grabbed; keep trying others.
            } else {
                grabbed_any = true;
            }
        }
    }
    return any and grabbed_any;
}

const RawKeyState = struct {
    active: bool = false,
    major_opcode: u8 = 0,
    mod4: bool = false,
    shift: bool = false,
    control: bool = false,
    mod1: bool = false,
    mod5: bool = false,
    mod4_count: u8 = 0,
    shift_count: u8 = 0,
    control_count: u8 = 0,
    mod1_count: u8 = 0,
    mod5_count: u8 = 0,
    mod4_codes: [16]u8 = [_]u8{0} ** 16,
    shift_codes: [16]u8 = [_]u8{0} ** 16,
    control_codes: [16]u8 = [_]u8{0} ** 16,
    mod1_codes: [16]u8 = [_]u8{0} ** 16,
    mod5_codes: [16]u8 = [_]u8{0} ** 16,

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

    fn isControl(self: *const RawKeyState, keycode: u8) bool {
        for (self.control_codes[0..@as(usize, self.control_count)]) |kc| {
            if (kc == keycode) return true;
        }
        return false;
    }

    fn isMod1(self: *const RawKeyState, keycode: u8) bool {
        for (self.mod1_codes[0..@as(usize, self.mod1_count)]) |kc| {
            if (kc == keycode) return true;
        }
        return false;
    }

    fn isMod5(self: *const RawKeyState, keycode: u8) bool {
        for (self.mod5_codes[0..@as(usize, self.mod5_count)]) |kc| {
            if (kc == keycode) return true;
        }
        return false;
    }

    fn releaseModifier(self: *RawKeyState, keycode: u8) void {
        if (self.isMod4(keycode)) self.mod4 = false;
        if (self.isShift(keycode)) self.shift = false;
        if (self.isControl(keycode)) self.control = false;
        if (self.isMod1(keycode)) self.mod1 = false;
        if (self.isMod5(keycode)) self.mod5 = false;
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
        const control_kc = keycodes[2 * per + i];
        if (control_kc != 0 and raw.control_count < raw.control_codes.len) {
            raw.control_codes[@as(usize, raw.control_count)] = control_kc;
            raw.control_count += 1;
        }
        const mod1_kc = keycodes[3 * per + i];
        if (mod1_kc != 0 and raw.mod1_count < raw.mod1_codes.len) {
            raw.mod1_codes[@as(usize, raw.mod1_count)] = mod1_kc;
            raw.mod1_count += 1;
        }
        const mod5_kc = keycodes[7 * per + i];
        if (mod5_kc != 0 and raw.mod5_count < raw.mod5_codes.len) {
            raw.mod5_codes[@as(usize, raw.mod5_count)] = mod5_kc;
            raw.mod5_count += 1;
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
    for (raw.control_codes[0..@as(usize, raw.control_count)]) |kc| {
        const byte = keys[@as(usize, kc / 8)];
        if ((byte & (@as(u8, 1) << @intCast(kc % 8))) != 0) raw.control = true;
    }
    for (raw.mod1_codes[0..@as(usize, raw.mod1_count)]) |kc| {
        const byte = keys[@as(usize, kc / 8)];
        if ((byte & (@as(u8, 1) << @intCast(kc % 8))) != 0) raw.mod1 = true;
    }
    for (raw.mod5_codes[0..@as(usize, raw.mod5_count)]) |kc| {
        const byte = keys[@as(usize, kc / 8)];
        if ((byte & (@as(u8, 1) << @intCast(kc % 8))) != 0) raw.mod5 = true;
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
    if (raw.isControl(kc)) {
        raw.control = press;
        return false;
    }
    if (raw.isMod1(kc)) {
        raw.mod1 = press;
        return false;
    }
    if (raw.isMod5(kc)) {
        raw.mod5 = press;
        return false;
    }
    if (!press) return false;
    var state: u16 = 0;
    if (raw.mod4) state |= c.XCB_MOD_MASK_4;
    if (raw.shift) state |= c.XCB_MOD_MASK_SHIFT;
    if (raw.control) state |= c.XCB_MOD_MASK_CONTROL;
    if (raw.mod1) state |= c.XCB_MOD_MASK_1;
    if (raw.mod5) state |= c.XCB_MOD_MASK_5;
    return handleKeyAction(conn, screen, clients, monitors, focused, current_desktop, desktop_count, kc, state);
}

fn windowIsMapped(conn: *c.xcb_connection_t, win: c.xcb_window_t) bool {
    const cookie = c.xcb_get_window_attributes(conn, win);
    const reply = c.xcb_get_window_attributes_reply(conn, cookie, null) orelse return false;
    defer std.c.free(reply);
    return reply.*.map_state != c.XCB_MAP_STATE_UNMAPPED;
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

    const mask: u16 = c.XCB_RANDR_NOTIFY_MASK_SCREEN_CHANGE |
        c.XCB_RANDR_NOTIFY_MASK_CRTC_CHANGE |
        c.XCB_RANDR_NOTIFY_MASK_OUTPUT_CHANGE;
    const sel_cookie = c.xcb_randr_select_input_checked(conn, root, mask);
    if (c.xcb_request_check(conn, sel_cookie)) |err| {
        std.c.free(err);
        // Fallback to screen-change only on older servers.
        const fallback = c.xcb_randr_select_input_checked(conn, root, c.XCB_RANDR_NOTIFY_MASK_SCREEN_CHANGE);
        if (c.xcb_request_check(conn, fallback)) |err2| {
            std.c.free(err2);
            return .{ .available = true };
        }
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
    if (!monitors.set(&.{screenRect(screen)})) return monitors;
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
            if (n > 0 and monitors.set(tmp[0..n])) {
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
    if (n > 0) _ = monitors.set(tmp[0..n]);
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
    const net_moveresize_window = internAtom(conn, shared.atoms.net_moveresize_window) orelse return;
    const net_request_frame_extents = internAtom(conn, shared.atoms.net_request_frame_extents) orelse return;
    const net_frame_extents = internAtom(conn, shared.atoms.net_frame_extents) orelse return;
    const net_wm_sync_request = internAtom(conn, shared.atoms.net_wm_sync_request) orelse return;
    const net_wm_state_below = internAtom(conn, shared.atoms.net_wm_state_below) orelse return;
    const net_wm_state_modal = internAtom(conn, shared.atoms.net_wm_state_modal) orelse return;
    const net_wm_state_sticky = internAtom(conn, shared.atoms.net_wm_state_sticky) orelse return;
    const net_wm_state_skip_taskbar = internAtom(conn, shared.atoms.net_wm_state_skip_taskbar) orelse return;
    const net_wm_state_skip_pager = internAtom(conn, shared.atoms.net_wm_state_skip_pager) orelse return;
    const net_wm_state_shaded = internAtom(conn, shared.atoms.net_wm_state_shaded) orelse return;
    const net_wm_state_attention = internAtom(conn, shared.atoms.net_wm_state_demands_attention) orelse return;
    const type_toolbar = internAtom(conn, shared.atoms.net_wm_window_type_toolbar) orelse return;
    const type_menu = internAtom(conn, shared.atoms.net_wm_window_type_menu) orelse return;
    const type_utility = internAtom(conn, shared.atoms.net_wm_window_type_utility) orelse return;
    const type_dropdown = internAtom(conn, shared.atoms.net_wm_window_type_dropdown_menu) orelse return;
    const type_tooltip = internAtom(conn, shared.atoms.net_wm_window_type_tooltip) orelse return;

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
        net_supported,                net_supporting,           net_name,
        net_wm_window_type,           net_workarea,             net_wm_state,
        net_wm_state_max_v,           net_wm_state_max_h,       net_wm_state_fullscreen,
        net_wm_state_hidden,          net_wm_state_above,       net_num_desktops,
        net_cur_desktop,              net_wm_desktop,           net_client_list,
        net_client_list_stacking,     net_active_window,        net_close_window,
        net_wm_moveresize,            net_moveresize_window,    net_request_frame_extents,
        net_frame_extents,            net_wm_sync_request,      net_wm_state_below,
        net_wm_state_modal,           net_wm_state_sticky,      net_wm_state_skip_taskbar,
        net_wm_state_skip_pager,      net_wm_state_shaded,      net_wm_state_attention,
        type_toolbar,                 type_menu,                type_utility,
        type_dropdown,                type_tooltip,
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

fn setWmState(conn: *c.xcb_connection_t, win: c.xcb_window_t, state: u32) void {
    const atom = internAtom(conn, shared.atoms.wm_state) orelse return;
    const vals = [_]u32{ state, 0 };
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, win, atom, atom, 32, 2, &vals);
}

fn publishFrameExtents(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t) void {
    const atom = internAtom(conn, shared.atoms.net_frame_extents) orelse return;
    const framed = if (clients.frameOf(win)) |f| f != 0 else false;
    const fullscreen = if (clients.state(win)) |st| st.fullscreen else false;
    const top: u32 = if (framed and !fullscreen) @intCast(TITLE_H) else 0;
    const vals = [_]u32{ 0, 0, top, 0 };
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, win, atom, c.XCB_ATOM_CARDINAL, 32, 4, &vals);
}

const WmHints = struct {
    input: bool = true,
    iconic: bool = false,
    urgency: bool = false,
};

fn getWmHints(conn: *c.xcb_connection_t, win: c.xcb_window_t) WmHints {
    var h: WmHints = .{};
    const cookie = c.xcb_get_property(conn, 0, win, c.XCB_ATOM_WM_HINTS, c.XCB_ATOM_WM_HINTS, 0, 9);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return h;
    defer std.c.free(reply);
    if (reply.*.format != 32) return h;
    const raw_len = c.xcb_get_property_value_length(reply);
    if (raw_len < @as(c_int, 2 * @sizeOf(u32))) return h;
    const n: usize = @intCast(@divTrunc(raw_len, @as(c_int, @sizeOf(u32))));
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    const flags = p[0];
    if ((flags & 0x100) != 0) h.urgency = true;
    if ((flags & 0x1) != 0 and n >= 2) h.input = p[1] != 0;
    if ((flags & 0x2) != 0 and n >= 3) h.iconic = p[2] == 3;
    return h;
}

const SignalAction = struct { terminate: bool = false };

fn setupSignals() c_int {
    var mask: c.sigset_t = undefined;
    _ = c.sigemptyset(&mask);
    _ = c.sigaddset(&mask, c.SIGINT);
    _ = c.sigaddset(&mask, c.SIGTERM);
    _ = c.sigprocmask(c.SIG_BLOCK, &mask, null);
    return c.signalfd(-1, &mask, c.SFD_NONBLOCK | c.SFD_CLOEXEC);
}

fn drainSignalfd(sfd: c_int) SignalAction {
    var action: SignalAction = .{};
    if (sfd < 0) return action;
    var infos: [8]c.struct_signalfd_siginfo = undefined;
    while (true) {
        const n = c.read(sfd, @ptrCast(&infos), @sizeOf(@TypeOf(infos)));
        if (n <= 0) break;
        const count = @divTrunc(@as(usize, @intCast(n)), @sizeOf(c.struct_signalfd_siginfo));
        for (infos[0..count]) |info| {
            const signo: c_int = @intCast(info.ssi_signo);
            if (signo == c.SIGINT or signo == c.SIGTERM) action.terminate = true;
        }
    }
    return action;
}

fn nextEvent(conn: *c.xcb_connection_t, tfd: c_int, sfd: c_int) ?*c.xcb_generic_event_t {
    _ = sfd;
    if (c.xcb_connection_has_error(conn) != 0) return null;
    const ev = c.xcb_poll_for_event(conn);
    if (ev != null) return ev;
    if (c.xcb_connection_has_error(conn) != 0) return null;
    _ = c.xcb_flush(conn);
    if (c.xcb_connection_has_error(conn) != 0) return null;
    var pfds = [_]c.struct_pollfd{
        .{ .fd = c.xcb_get_file_descriptor(conn), .events = c.POLLIN, .revents = 0 },
        .{ .fd = -1, .events = 0, .revents = 0 },
    };
    var pn: c.nfds_t = 1;
    var tfd_idx: ?usize = null;
    if (tfd >= 0) {
        pfds[pn] = .{ .fd = tfd, .events = c.POLLIN, .revents = 0 };
        tfd_idx = pn;
        pn += 1;
    }
    // 1s timeout gives periodic wake for close-request escalation and signal drain.
    const pr = c.poll(&pfds, pn, 1000);
    if (pr < 0) return null;
    if (tfd_idx) |ti| {
        if ((pfds[ti].revents & c.POLLIN) != 0) {
            var expirations: u64 = 0;
            _ = c.read(tfd, &expirations, @sizeOf(u64));
        }
    }
    if ((pfds[0].revents & (c.POLLERR | c.POLLHUP | c.POLLNVAL)) != 0) {
        const pending = c.xcb_poll_for_event(conn);
        if (pending != null) return pending;
        _ = c.xcb_flush(conn);
        return null;
    }
    return c.xcb_poll_for_event(conn);
}

fn eventLoop(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, screen_num: c_int, wm_s_atom: c.xcb_atom_t, monitors: *model.MonitorList, randr: RandrInfo, tfd: c_int, sfd: c_int) bool {
    const root = screen.root;
    var clients: model.ClientList = .{};
    defer clients.deinit();
    var focused: c.xcb_window_t = 0;
    var current_desktop: u32 = 0;
    var last_user_time: u32 = 0;
    var desktop_count: u32 = @max(@as(u32, 1), @min(g_config.desktops, 9));
    if (internAtom(conn, shared.atoms.net_current_desktop)) |atom| {
        if (getCardinalProperty(conn, root, atom)) |d| {
            if (d < desktop_count) current_desktop = d;
        }
    }
    loadRestartSnapshot();
    if (g_restart_snapshot) |snap| {
        if (snap.desktop_count >= 1 and snap.desktop_count <= 9) desktop_count = snap.desktop_count;
        if (snap.current_desktop < desktop_count) current_desktop = snap.current_desktop;
    }
    var raw_keys = setupRawKeys(conn, root);
    const adopted_focus = adoptExistingWindows(conn, screen, &clients, monitors, current_desktop, desktop_count);
    if (adopted_focus != 0) {
        focused = adopted_focus;
        publishActiveWindow(conn, root, focused);
    }
    if (g_restart_snapshot) |*snap| {
        applyRestartSnapshot(conn, screen, &clients, monitors, snap, &current_desktop, &focused);
        snap.deinit();
        g_restart_snapshot = null;
    }
    publishClientList(conn, root, &clients);
    publishDesktopCount(conn, root, desktop_count);
    publishDesktopNames(conn, root, desktop_count);
    publishCurrentDesktop(conn, root, current_desktop);
    publishConfigStatus(conn, root, configStatus());
    updateWorkArea(conn, screen, &clients, desktop_count);
    applyWorkAreaToClients(conn, screen, &clients, monitors, current_desktop);
    applyWorkspaceLayout(conn, screen, &clients, monitors, current_desktop, focused);
    initTitleFont(conn, screen);
    for (clients.items[0..clients.len]) |cw| {
        syncWindowTitle(conn, &clients, cw);
        drawTitle(conn, &clients, cw, frameBgColor(&clients, cw, focused));
    }
    _ = c.xcb_flush(conn);
    var drag_win: c.xcb_window_t = 0;
    var drag_frame: c.xcb_window_t = 0;
    var drag_mode: DragMode = .none;
    var drag_start_rx: i16 = 0;
    var drag_start_ry: i16 = 0;
    var drag_start_x: i16 = 0;
    var drag_start_y: i16 = 0;
    var drag_start_w: u16 = 0;
    var drag_start_h: u16 = 0;
    var clean_quit = false;
    var connection_lost = false;
    event_loop: while (true) {
        const sa = drainSignalfd(sfd);
        if (sa.terminate) {
            std.log.info("signal received, exiting wm", .{});
            clean_quit = true;
            break :event_loop;
        }
        const ev = nextEvent(conn, tfd, sfd) orelse {
            if (c.xcb_connection_has_error(conn) != 0) {
                std.log.err("X connection lost (error {d}); exiting without cleanup; check the X server and rerun allinwm", .{c.xcb_connection_has_error(conn)});
                connection_lost = true;
                break :event_loop;
            }
            killStaleCloseRequests(conn, &clients);
            continue;
        };
        defer std.c.free(ev);
        killStaleCloseRequests(conn, &clients);

        const kind = ev.*.response_type & 0x7f;
        const is_randr = randr.base != 0 and
            (kind == randr.base + c.XCB_RANDR_SCREEN_CHANGE_NOTIFY or kind == randr.base + c.XCB_RANDR_NOTIFY);
        if (is_randr) {
            const old_len = monitors.len;
            const new_monitors = queryMonitors(conn, root, screen, randr);
            if (new_monitors.len == 0) {
                // Zero-output transient: keep previous state; fall back to screen rect only when empty.
                var keep = new_monitors;
                keep.deinit();
                if (monitors.len == 0) _ = monitors.set(&.{screenRect(screen)});
                std.log.warn("randr change reported 0 outputs; keeping previous monitor state", .{});
            } else {
                monitors.deinit();
                monitors.* = new_monitors;
            }
            updateWorkArea(conn, screen, &clients, desktop_count);
            applyWorkAreaToClients(conn, screen, &clients, monitors, current_desktop);
            for (clients.items[0..clients.len], 0..) |win, i| {
                const st = clients.states[i];
                if (isTiledState(st)) applyTiledGeometry(conn, screen, &clients, monitors, win, st);
            }
            applyWorkspaceLayout(conn, screen, &clients, monitors, current_desktop, focused);
            _ = c.xcb_flush(conn);
            std.log.info("randr screen change: monitors={d} (was {d})", .{ monitors.len, old_len });
            continue;
        }
        switch (kind) {
            c.XCB_MAP_REQUEST => {
                const e: *c.xcb_map_request_event_t = @ptrCast(@alignCast(ev));
                const new_focused = manageWindow(conn, &clients, e.window, screen, monitors, focused, current_desktop, desktop_count, null, null, false);
                if (new_focused != 0) {
                    focused = new_focused;
                    publishActiveWindow(conn, root, focused);
                }
                publishClientList(conn, root, &clients);
                updateWorkArea(conn, screen, &clients, desktop_count);
                if (clients.strutOf(e.window) != null) {
                    applyWorkAreaToClients(conn, screen, &clients, monitors, current_desktop);
                }
            },
            c.XCB_CONFIGURE_REQUEST => {
                const e: *c.xcb_configure_request_event_t = @ptrCast(@alignCast(ev));
                configureWindow(conn, screen, &clients, monitors, e);
                _ = c.xcb_flush(conn);
            },
            c.XCB_DESTROY_NOTIFY => {
                const e: *c.xcb_destroy_notify_event_t = @ptrCast(@alignCast(ev));
                var destroyed = e.window;
                if (!clients.contains(destroyed)) {
                    destroyed = clients.findByFrame(destroyed) orelse destroyed;
                }
                if (destroyed == g_scratchpad_win) g_scratchpad_win = 0;
                const was_managed = clients.contains(destroyed);
                focused = unmanageWindow(conn, &clients, destroyed, focused, root, current_desktop, true);
                if (was_managed) {
                    updateWorkArea(conn, screen, &clients, desktop_count);
                    applyWorkAreaToClients(conn, screen, &clients, monitors, current_desktop);
                    applyWorkspaceLayout(conn, screen, &clients, monitors, current_desktop, focused);
                    publishClientList(conn, root, &clients);
                    publishActiveWindow(conn, root, focused);
                }
            },
            c.XCB_UNMAP_NOTIFY => {
                const e: *c.xcb_unmap_notify_event_t = @ptrCast(@alignCast(ev));
                if (clients.contains(e.window)) {
                    // One client unmap can arrive twice (StructureNotify on client and
                    // SubstructureNotify on frame); handle only the client-source event.
                    if (e.event != e.window) continue;
                    if (clients.state(e.window)) |st| {
                        if (st.ignore_unmap > 0) {
                            var ns = st;
                            ns.ignore_unmap = ns.ignore_unmap -| 1;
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
                        updateWorkArea(conn, screen, &clients, desktop_count);
                        applyWorkAreaToClients(conn, screen, &clients, monitors, current_desktop);
                        publishClientList(conn, root, &clients);
                        publishActiveWindow(conn, root, focused);
                    }
                    continue;
                }
                if (e.event != root) continue;
                if (clients.findByFrame(e.window)) |cw| {
                    if (clients.state(cw)) |st| {
                        if (st.ignore_unmap > 0) {
                            var ns = st;
                            ns.ignore_unmap = ns.ignore_unmap -| 1;
                            clients.setState(cw, ns);
                            continue;
                        }
                    }
                    if (windowIsMapped(conn, e.window)) continue;
                    // Unexpected frame unmap: treat as client unmap.
                    focused = unmanageWindow(conn, &clients, cw, focused, root, current_desktop, false);
                    if (!clients.contains(cw)) {
                        updateWorkArea(conn, screen, &clients, desktop_count);
                        applyWorkAreaToClients(conn, screen, &clients, monitors, current_desktop);
                        publishClientList(conn, root, &clients);
                        publishActiveWindow(conn, root, focused);
                    }
                    continue;
                }
                const was_managed = clients.contains(e.window);
                focused = unmanageWindow(conn, &clients, e.window, focused, root, current_desktop, false);
                if (was_managed) {
                    updateWorkArea(conn, screen, &clients, desktop_count);
                    applyWorkAreaToClients(conn, screen, &clients, monitors, current_desktop);
                    applyWorkspaceLayout(conn, screen, &clients, monitors, current_desktop, focused);
                    publishClientList(conn, root, &clients);
                    publishActiveWindow(conn, root, focused);
                }
            },
            c.XCB_GE_GENERIC => {
                if (!raw_keys.active) continue;
                const ge: *c.xcb_ge_generic_event_t = @ptrCast(@alignCast(ev));
                if (ge.extension != raw_keys.major_opcode) continue;
                if (ge.event_type != c.XCB_INPUT_RAW_KEY_PRESS and ge.event_type != c.XCB_INPUT_RAW_KEY_RELEASE) continue;
                const re: *c.xcb_input_raw_key_press_event_t = @ptrCast(@alignCast(ev));
                if (re.time != c.XCB_CURRENT_TIME) { last_user_time = re.time; g_last_user_time = re.time; }
                if (handleRawKeyEvent(conn, screen, &clients, monitors, &focused, &current_desktop, &desktop_count, &raw_keys, re.detail, ge.event_type == c.XCB_INPUT_RAW_KEY_PRESS)) {
                    clean_quit = true;
                    break :event_loop;
                }
            },
            c.XCB_KEY_PRESS => {
                if (raw_keys.active) continue;
                const e: *c.xcb_key_press_event_t = @ptrCast(@alignCast(ev));
                if (e.time != c.XCB_CURRENT_TIME) { last_user_time = e.time; g_last_user_time = e.time; }
                if (handleKeyAction(conn, screen, &clients, monitors, &focused, &current_desktop, &desktop_count, e.detail, e.state)) {
                    clean_quit = true;
                    break :event_loop;
                }
            },
            c.XCB_KEY_RELEASE => {
                if (!raw_keys.active) continue;
                // Raw releases are not delivered for keys consumed by passive grabs.
                const e: *c.xcb_key_release_event_t = @ptrCast(@alignCast(ev));
                raw_keys.releaseModifier(e.detail);
            },
            c.XCB_CLIENT_MESSAGE => {
                const e: *c.xcb_client_message_event_t = @ptrCast(@alignCast(ev));
                if (!handleAllinwmCtl(conn, screen, &clients, monitors, e, &current_desktop, &desktop_count, &focused)) {
                    current_desktop = handleClientMessage(conn, screen, &clients, monitors, e, current_desktop, desktop_count, &focused, &drag_win, &drag_frame, &drag_mode, &drag_start_rx, &drag_start_ry, &drag_start_x, &drag_start_y, &drag_start_w, &drag_start_h, last_user_time);
                }
                if (g_restart_requested) {
                    performRestart(conn, screen, &clients, monitors, current_desktop, focused);
                    g_restart_requested = false;
                }
            },
            c.XCB_PROPERTY_NOTIFY => {
                const e: *c.xcb_property_notify_event_t = @ptrCast(@alignCast(ev));
                handlePropertyNotify(conn, screen, &clients, monitors, desktop_count, current_desktop, &focused, e);
            },
            c.XCB_EXPOSE => {
                const e: *c.xcb_expose_event_t = @ptrCast(@alignCast(ev));
                if (e.count == 0) {
                    if (clients.findByFrame(e.window)) |cw| {
                        if (clients.frameOf(cw) != e.window) continue;
                        drawTitle(conn, &clients, cw, frameBgColor(&clients, cw, focused));
                        _ = c.xcb_flush(conn);
                    }
                }
            },
            c.XCB_SELECTION_CLEAR => {
                const e: *c.xcb_selection_clear_event_t = @ptrCast(@alignCast(ev));
                if (e.selection == wm_s_atom) {
                    std.log.err("WM_S{d} ownership lost (another WM replaced or stopped this instance); exiting and handing off clients. Restart with --replace to take over", .{screen_num});
                    break :event_loop;
                }
            },
            c.XCB_BUTTON_PRESS => {
                const e: *c.xcb_button_press_event_t = @ptrCast(@alignCast(ev));
                if (e.time != c.XCB_CURRENT_TIME) { last_user_time = e.time; g_last_user_time = e.time; }
                if (g_config.mouse_wheel_desktop_switch and (e.event == screen.root) and (e.detail == 4 or e.detail == 5)) {
                    const delta: i32 = if (e.detail == 4) -1 else 1;
                    const max_i: i32 = @intCast(@max(desktop_count, 1));
                    const cur_i: i32 = @intCast(current_desktop);
                    const next_i = @mod(cur_i + delta + max_i, max_i);
                    const next: u32 = @intCast(next_i);
                    if (next != current_desktop) {
                        focused = switchDesktop(conn, screen, &clients, monitors, focused, next);
                        current_desktop = next;
                    }
                    _ = c.xcb_flush(conn);
                } else {
                    handleButtonPress(conn, screen, &clients, monitors, e, current_desktop, &focused, &drag_win, &drag_frame, &drag_mode, &drag_start_rx, &drag_start_ry, &drag_start_x, &drag_start_y, &drag_start_w, &drag_start_h);
                }
            },
            c.XCB_MOTION_NOTIFY => {
                const e: *c.xcb_motion_notify_event_t = @ptrCast(@alignCast(ev));
                if (drag_frame != 0) {
                    const cur_frame = clients.frameOf(drag_win) orelse 0;
                    const cur_target = if (cur_frame != 0) cur_frame else drag_win;
                    if (!clients.contains(drag_win) or cur_target != drag_frame) {
                        _ = c.xcb_ungrab_pointer(conn, c.XCB_CURRENT_TIME);
                        drag_frame = 0;
                        drag_win = 0;
                        drag_mode = .none;
                        _ = c.xcb_flush(conn);
                        continue;
                    }
                    const button_mask: u16 = c.XCB_BUTTON_MASK_1 | c.XCB_BUTTON_MASK_2 | c.XCB_BUTTON_MASK_3;
                    if ((e.state & button_mask) == 0) {
                        _ = c.xcb_ungrab_pointer(conn, c.XCB_CURRENT_TIME);
                        drag_frame = 0;
                        drag_win = 0;
                        drag_mode = .none;
                        _ = c.xcb_flush(conn);
                        continue;
                    }
                    const wa = workAreaForWindow(conn, screen, &clients, monitors, drag_win);
                    switch (drag_mode) {
                        .move => {
                            const nx: i32 = @as(i32, drag_start_x) + (@as(i32, e.root_x) - @as(i32, drag_start_rx));
                            const ny: i32 = @as(i32, drag_start_y) + (@as(i32, e.root_y) - @as(i32, drag_start_ry));
                            const rx: i16 = @intCast(std.math.clamp(nx, std.math.minInt(i16), std.math.maxInt(i16)));
                            const ry: i16 = @intCast(std.math.clamp(ny, std.math.minInt(i16), std.math.maxInt(i16)));
                            const clamped = logic.rescuesRect(wa, model.Rect{ .x = rx, .y = ry, .w = drag_start_w, .h = drag_start_h });
                            const vals = [_]u32{ @bitCast(@as(i32, clamped.x)), @bitCast(@as(i32, clamped.y)) };
                            _ = c.xcb_configure_window(conn, drag_frame, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y, &vals);
                        },
                        .resize => {
                            const dw: i32 = @as(i32, e.root_x) - @as(i32, drag_start_rx);
                            const dh: i32 = @as(i32, e.root_y) - @as(i32, drag_start_ry);
                            const max_u16: i32 = @intCast(std.math.maxInt(u16));
                            const nw: u16 = @intCast(std.math.clamp(@as(i32, drag_start_w) + dw, 1, max_u16));
                            const nh: u16 = @intCast(std.math.clamp(@as(i32, drag_start_h) + dh, 1, max_u16));
                            const outer = logic.rescuesRect(wa, model.Rect{ .x = drag_start_x, .y = drag_start_y, .w = nw, .h = nh });
                            applyRectToClient(conn, &clients, drag_win, outer, false);
                        },
                        .none => {},
                    }
                    _ = c.xcb_flush(conn);
                }
            },
            c.XCB_BUTTON_RELEASE => {
                if (drag_frame != 0) {
                    _ = c.xcb_ungrab_pointer(conn, c.XCB_CURRENT_TIME);
                    drag_frame = 0;
                    drag_win = 0;
                    drag_mode = .none;
                    _ = c.xcb_flush(conn);
                }
            },
            c.XCB_ENTER_NOTIFY => {
                if (!g_config.focus_follows_mouse) continue;
                const e: *c.xcb_enter_notify_event_t = @ptrCast(@alignCast(ev));
                if (e.mode != c.XCB_NOTIFY_MODE_NORMAL) continue;
                var win = e.event;
                if (clients.findByFrame(win)) |w| {
                    if (clients.frameOf(w) != win) continue; // decoration child, not frame
                    win = w;
                } else if (!clients.contains(win)) {
                    // Ignore enters on titlebar buttons/decoration child windows.
                    continue;
                }
                if (!clients.contains(win) or win == focused) continue;
                if (isSkipFocusKind(classifyWindow(conn, win))) continue;
                const win_st = clients.state(win) orelse continue;
                if (win_st.hidden) continue;
                const win_d = clients.desktopOf(win) orelse continue;
                if (win_d != 0xFFFFFFFF and win_d != current_desktop) continue;
                const focus_target = focusWindow(conn, &clients, current_desktop, focused, win);
                if (focus_target == 0) continue;
                publishActiveWindow(conn, root, focus_target);
                clients.mruBump(focus_target);
                focused = focus_target;
            },
            else => {},
        }
    }
    if (connection_lost or c.xcb_connection_has_error(conn) != 0) {
        std.log.err("skipping cleanup: X connection is gone; start a new X session and rerun allinwm", .{});
        return true;
    }
    cleanupOnExit(conn, screen, &clients, current_desktop, desktop_count, wm_s_atom, clean_quit);
    return false;
}

fn deleteRootProperty(conn: *c.xcb_connection_t, root: c.xcb_window_t, name: [:0]const u8) void {
    const atom = internAtom(conn, name) orelse return;
    _ = c.xcb_delete_property(conn, root, atom);
}

fn cleanupOnExit(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, current_desktop: u32, desktop_count: u32, wm_s_atom: c.xcb_atom_t, release_selection: bool) void {
    _ = desktop_count;
    if (c.xcb_connection_has_error(conn) != 0) {
        std.log.err("X connection unavailable during cleanup; leaving {d} clients as-is", .{clients.len});
        return;
    }
    deinitTitleFont(conn);
    const zero_bw = [_]u32{0};
    const net_wm_desktop_atom = internAtom(conn, shared.atoms.net_wm_desktop);
    const net_wm_state_atom = internAtom(conn, shared.atoms.net_wm_state);
    const net_frame_extents_atom = internAtom(conn, shared.atoms.net_frame_extents);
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
        if (st.hidden) {
            setWmState(conn, win, 3); // IconicState
        } else {
            // Visible/normal: clear WM state so next WM sees a clean client.
            if (internAtom(conn, shared.atoms.wm_state)) |atom| _ = c.xcb_delete_property(conn, win, atom);
        }
        // Preserve desktop for off-desktop/hidden clients so --replace can adopt them.
        if (!st.hidden and (desktop == 0xFFFFFFFF or desktop == current_desktop)) {
            if (net_wm_desktop_atom) |atom| _ = c.xcb_delete_property(conn, win, atom);
        }
        // Preserve _NET_WM_STATE for hidden windows (iconic) so restart can restore.
        if (!st.hidden) {
            if (net_wm_state_atom) |atom| _ = c.xcb_delete_property(conn, win, atom);
        }
        if (net_frame_extents_atom) |atom| _ = c.xcb_delete_property(conn, win, atom);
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

fn isActionTarget(clients: *const model.ClientList, win: c.xcb_window_t, current_desktop: u32) bool {
    if (win == 0 or win == c.XCB_NONE) return false;
    const st = clients.state(win) orelse return false;
    if (st.hidden or st.skip_focus) return false;
    const d = clients.desktopOf(win) orelse return false;
    return d == 0xFFFFFFFF or d == current_desktop;
}

fn isWorkAreaExempt(conn: *c.xcb_connection_t, win: c.xcb_window_t) bool {
    const kind = classifyWindow(conn, win);
    return kind == .dock or kind == .desktop;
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
    const toolbar = internAtom(conn, shared.atoms.net_wm_window_type_toolbar) orelse c.XCB_ATOM_NONE;
    const menu = internAtom(conn, shared.atoms.net_wm_window_type_menu) orelse c.XCB_ATOM_NONE;
    const utility = internAtom(conn, shared.atoms.net_wm_window_type_utility) orelse c.XCB_ATOM_NONE;
    const dropdown = internAtom(conn, shared.atoms.net_wm_window_type_dropdown_menu) orelse c.XCB_ATOM_NONE;
    const popup = internAtom(conn, shared.atoms.net_wm_window_type_popup_menu) orelse c.XCB_ATOM_NONE;
    const tooltip = internAtom(conn, shared.atoms.net_wm_window_type_tooltip) orelse c.XCB_ATOM_NONE;

    if (type_atom == dock) return .dock;
    if (type_atom == desktop) return .desktop;
    if (type_atom == notification) return .notification;
    if (type_atom == splash) return .splash;
    if (type_atom == dialog) return .dialog;
    if (type_atom == toolbar or type_atom == utility) return .normal;
    if (type_atom == menu or type_atom == dropdown or type_atom == popup or type_atom == tooltip) return .notification;
    return .normal;
}

fn getWindowTypeName(conn: *c.xcb_connection_t, win: c.xcb_window_t) []const u8 {
    const transient = getTransientFor(conn, win);
    if (transient != c.XCB_NONE) return "dialog";
    const type_prop = internAtom(conn, shared.atoms.net_wm_window_type) orelse return "normal";
    const type_atom = getAtomProperty(conn, win, type_prop);
    if (type_atom == c.XCB_ATOM_NONE) return "normal";
    if (internAtom(conn, shared.atoms.net_wm_window_type_dock)) |a| { if (type_atom == a) return "dock"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_desktop)) |a| { if (type_atom == a) return "desktop"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_notification)) |a| { if (type_atom == a) return "notification"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_splash)) |a| { if (type_atom == a) return "splash"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_dialog)) |a| { if (type_atom == a) return "dialog"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_toolbar)) |a| { if (type_atom == a) return "toolbar"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_menu)) |a| { if (type_atom == a) return "menu"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_utility)) |a| { if (type_atom == a) return "utility"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_dropdown_menu)) |a| { if (type_atom == a) return "dropdown_menu"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_popup_menu)) |a| { if (type_atom == a) return "popup_menu"; }
    if (internAtom(conn, shared.atoms.net_wm_window_type_tooltip)) |a| { if (type_atom == a) return "tooltip"; }
    return "normal";
}

fn readStrut(conn: *c.xcb_connection_t, win: c.xcb_window_t) model.PartialStrut {
    if (internAtom(conn, shared.atoms.net_wm_strut_partial)) |partial_atom| {
        const cookie = c.xcb_get_property(conn, 0, win, partial_atom, c.XCB_ATOM_CARDINAL, 0, 12);
        const reply = c.xcb_get_property_reply(conn, cookie, null);
        if (reply != null) {
            defer std.c.free(reply);
            if (reply.*.format == 32) {
                const len_bytes = c.xcb_get_property_value_length(reply);
                if (len_bytes > 0) {
                    const n: usize = @min(@as(usize, @intCast(len_bytes)) / @sizeOf(u32), 12);
                    const ptr: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
                    const s = logic.partialStrutFromValues(ptr[0..n]);
                    if (n >= 4) return s;
                }
            }
        }
    }
    if (internAtom(conn, shared.atoms.net_wm_strut)) |strut_atom| {
        const cookie = c.xcb_get_property(conn, 0, win, strut_atom, c.XCB_ATOM_CARDINAL, 0, 4);
        const reply = c.xcb_get_property_reply(conn, cookie, null);
        if (reply != null) {
            defer std.c.free(reply);
            if (reply.*.format == 32) {
                const len_bytes = c.xcb_get_property_value_length(reply);
                if (len_bytes > 0) {
                    const n: usize = @min(@as(usize, @intCast(len_bytes)) / @sizeOf(u32), 4);
                    const ptr: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
                    const s = logic.partialStrutFromValues(ptr[0..n]);
                    if (n >= 4) return s;
                }
            }
        }
    }
    return .{};
}

fn strutIsZero(s: model.PartialStrut) bool {
    return s.left == 0 and s.right == 0 and s.top == 0 and s.bottom == 0;
}

fn storedDockStruts(clients: *const model.ClientList, out: *[256]model.PartialStrut) []const model.PartialStrut {
    var n: usize = 0;
    for (clients.items[0..clients.len]) |cw| {
        const s = clients.strutOf(cw) orelse continue;
        if (strutIsZero(s)) continue;
        if (n >= out.len) break;
        out[n] = s;
        n += 1;
    }
    return out[0..n];
}

fn readDockStrut(conn: *c.xcb_connection_t, win: c.xcb_window_t) model.PartialStrut {
    if (classifyWindow(conn, win) != .dock) return .{};
    return readStrut(conn, win);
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

fn workAreaForMonitor(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitor: model.Rect) model.Rect {
    _ = conn;
    var buf: [256]model.PartialStrut = undefined;
    var wa = logic.workAreaPartial(screenRect(screen), monitor, storedDockStruts(clients, &buf));
    const gap: u32 = if (g_config.outer_gap > 0) g_config.outer_gap else g_config.gap;
    if (gap > 0 and wa.w > gap * 2 and wa.h > gap * 2) {
        wa.x = @intCast(@as(i32, wa.x) + @as(i32, @intCast(gap)));
        wa.y = @intCast(@as(i32, wa.y) + @as(i32, @intCast(gap)));
        wa.w = @intCast(wa.w - gap * 2);
        wa.h = @intCast(wa.h - gap * 2);
    }
    return wa;
}

fn workAreaForWindow(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t) model.Rect {
    return workAreaForMonitor(conn, screen, clients, monitorForWindow(conn, screen, clients, monitors, win));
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
    // The cached setup screen keeps startup dimensions after a RandR resize.
    const current = getWindowRect(conn, screen.root);
    const bounds = if (current.w == 0 or current.h == 0) screenRect(screen) else current;
    publishWorkArea(conn, screen.root, net_workarea, workAreaForMonitor(conn, screen, clients, bounds), desktop_count);
    _ = c.xcb_flush(conn);
}

fn applyWorkAreaToClients(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList, current_desktop: u32) void {
    for (clients.items[0..clients.len]) |cw| {
        const cs = clients.state(cw) orelse continue;
        if (cs.hidden) continue;
        if (isTiledState(cs)) {
            applyTiledGeometry(conn, screen, clients, monitors, cw, cs);
            continue;
        }
        if (isWorkAreaExempt(conn, cw)) continue;
        const d = clients.desktopOf(cw) orelse current_desktop;
        if (d != 0xFFFFFFFF and d != current_desktop) continue;
        const wa = workAreaForWindow(conn, screen, clients, monitors, cw);
        const r = windowRect(conn, clients, cw);
        const nr = logic.rescuesRect(wa, r);
        if (nr.x != r.x or nr.y != r.y or nr.w != r.w or nr.h != r.h) {
            applyRectToClient(conn, clients, cw, nr, false);
        }
    }
}

fn activateClientWindow(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t, current_desktop: u32, focused: *c.xcb_window_t) u32 {
    var new_desktop = current_desktop;
    if (clients.desktopOf(win)) |d| {
        if (d != 0xFFFFFFFF and d != current_desktop) {
            focused.* = switchDesktop(conn, screen, clients, monitors, focused.*, d);
            new_desktop = d;
        }
    }
    var desired = clients.state(win) orelse model.StateFlags{};
    desired.hidden = false;
    applyWmState(conn, screen, clients, monitors, win, desired, true, focused.*);
    const focus_target = focusWindow(conn, clients, new_desktop, focused.*, win);
    const raise_target = if (focus_target != 0) focus_target else win;
    raiseWindow(conn, clients, raise_target);
    publishActiveWindow(conn, screen.root, focus_target);
    publishClientList(conn, screen.root, clients);
    if (focus_target != 0) clients.mruBump(focus_target);
    _ = c.xcb_flush(conn);
    focused.* = focus_target;
    return new_desktop;
}

fn handleAllinwmCtl(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, e: *c.xcb_client_message_event_t, current_desktop: *u32, desktop_count: *u32, focused: *c.xcb_window_t) bool {
    const ctl_atom = internAtom(conn, shared.atoms.allinwm_ctl) orelse return false;
    if (e.type != ctl_atom) return false;

    const cmd: shared.ctl.Cmd = @enumFromInt(e.data.data32[0]);
    const arg: u32 = @bitCast(e.data.data32[1]);
    switch (cmd) {
        .reload => {
            reloadConfig(conn, screen, clients, monitors, focused, current_desktop, desktop_count);
        },
        .restart => {
            g_restart_requested = true;
        },
        .close_active => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                closeWindow(conn, clients, focused.*);
            }
        },
        .switch_desktop => {
            if (arg == 0) return true;
            const target = arg - 1;
            if (target >= desktop_count.* or target == current_desktop.*) return true;
            if (focused.* != 0 and focused.* != screen.*.root) {
                if (modalBlocker(clients, current_desktop.*, focused.*) != null) return true;
                if (clients.state(focused.*)) |fst| {
                    if (fst.modal) return true;
                }
            }
            focused.* = switchDesktop(conn, screen, clients, monitors, focused.*, target);
            current_desktop.* = target;
        },
        .ws_next, .ws_prev => {
            const count = desktop_count.*;
            if (count > 1) {
                const delta: i32 = if (cmd == .ws_next) 1 else -1;
                const d = logic.wrapWorkspace(current_desktop.*, count, delta);
                if (d != current_desktop.*) {
                    if (focused.* != 0 and focused.* != screen.*.root) {
                        if (modalBlocker(clients, current_desktop.*, focused.*) != null) return true;
                        if (clients.state(focused.*)) |fst| { if (fst.modal) return true; }
                    }
                    focused.* = switchDesktop(conn, screen, clients, monitors, focused.*, d);
                    current_desktop.* = d;
                }
            }
        },
        .toggle_fullscreen => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                toggleFullscreen(conn, screen, clients, monitors, focused.*, current_desktop.*);
            }
        },
        .focus_window => {
            const win: c.xcb_window_t = @intCast(arg);
            if (win != 0 and clients.contains(win)) {
                current_desktop.* = activateClientWindow(conn, screen, clients, monitors, win, current_desktop.*, focused);
            }
        },
        .layout => {
            const l = wsLayout(current_desktop.*);
            l.mode = switch (arg) {
                0 => .dwindle,
                1 => .monocle,
                2 => .floating,
                3 => l.mode.next(),
                else => l.mode,
            };
            applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
        },
        .toggle_floating => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                const win = focused.*;
                if (clients.isFloating(win)) {
                    const r = windowRect(conn, clients, win);
                    if (r.w > 0 and r.h > 0) clients.setFloatRect(win, r);
                    clients.setFloating(win, false);
                } else {
                    const existing = clients.floatRect(win) orelse model.Rect{};
                    if (existing.w == 0 or existing.h == 0) {
                        const wa = workAreaForWindow(conn, screen, clients, monitors, win);
                        clients.setFloatRect(win, defaultFloatRect(wa));
                    } else {
                        // keep saved float rect
                    }
                    // remember current geometry as saved fallback if no previous float rect
                    const cur = windowRect(conn, clients, win);
                    if ((clients.floatRect(win) orelse model.Rect{}).w == 0 and cur.w > 0 and cur.h > 0) {
                        clients.setFloatRect(win, cur);
                    }
                    clients.setFloating(win, true);
                }
                applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
            }
        },
        .toggle_split => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                _ = wsLayout(current_desktop.*).tree.toggleSplit(focused.*);
                applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
            }
        },
        .swap => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                const dir: logic.layout.Dir = switch (arg) {
                    0 => .left,
                    1 => .right,
                    2 => .up,
                    else => .down,
                };
                const wa = workAreaForMonitor(conn, screen, clients, primaryMonitorRect(monitors, screen));
                const l = wsLayout(current_desktop.*);
                // keep tree synced for accurate rects
                var tiled_buf: [256]u32 = undefined;
                const tn = collectTiledForDesktop(clients, current_desktop.*, &tiled_buf);
                syncTreeMembers(&l.tree, tiled_buf[0..tn], wa, effectiveInnerGap(), g_config.dwindle_ratio, g_config.dwindle_smart_split, focused.*);
                var placements = l.tree.collectDwindlePlacements(wa, .{ .inner = effectiveInnerGap(), .outer = 0 }, layoutBorderWidth(), std.heap.page_allocator) catch {
                    return true;
                };
                defer placements.deinit();
                var entries: [256]logic.layout.RectEntry = undefined;
                var en: usize = 0;
                for (placements.slice()) |pl| {
                    if (en < entries.len) {
                        entries[en] = .{ .window = pl.window, .rect = pl.rect };
                        en += 1;
                    }
                }
                if (logic.layout.directionalNeighbor(entries[0..en], focused.*, dir)) |target| {
                    _ = l.tree.swapWindows(focused.*, target);
                    applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
                }
            }
        },
        .resize_split => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                const dir: logic.layout.Dir = switch (arg) {
                    0 => .left,
                    1 => .right,
                    2 => .up,
                    else => .down,
                };
                _ = wsLayout(current_desktop.*).tree.resizeSplit(focused.*, dir, 0.05);
                applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
            }
        },
        _ => return true,
    }
    return true;
}

fn handleClientMessage(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, e: *c.xcb_client_message_event_t, current_desktop: u32, desktop_count: u32, focused: *c.xcb_window_t, drag_win: *c.xcb_window_t, drag_frame: *c.xcb_window_t, drag_mode: *DragMode, drag_start_rx: *i16, drag_start_ry: *i16, drag_start_x: *i16, drag_start_y: *i16, drag_start_w: *u16, drag_start_h: *u16, last_user_time: u32) u32 {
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
                st.ignore_unmap = 0;
                clients.setState(win, st);
                _ = c.xcb_map_window(conn, target_win);
                if (target_win != win) _ = c.xcb_map_window(conn, win);
            } else if (!now_visible and was_visible) {
                st.ignore_unmap = st.ignore_unmap +| 1;
                clients.setState(win, st);
                _ = c.xcb_unmap_window(conn, target_win);
                if (target_win != win) _ = c.xcb_unmap_window(conn, win);
            }
        }
        moveModalDescendantsToDesktop(conn, clients, win, target, current_desktop);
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
        if (focused.* != 0 and focused.* != screen.root) {
            if (modalBlocker(clients, current_desktop, focused.*) != null) return current_desktop;
            if (clients.state(focused.*)) |fst| { if (fst.modal) return current_desktop; }
        }
        if (drag_frame.* != 0) {
            _ = c.xcb_ungrab_pointer(conn, c.XCB_CURRENT_TIME);
            drag_frame.* = 0;
            drag_win.* = 0;
            drag_mode.* = .none;
        }
        focused.* = switchDesktop(conn, screen, clients, monitors, focused.*, target);
        return target;
    }

    if (e.type == net_active_window) {
        const win = e.window;
        if (!clients.contains(win)) return current_desktop;
        const source = e.data.data32[0];
        const ts = e.data.data32[1];
        const has_focus = focused.* != 0 and focused.* != screen.root;
        if (!logic.allowActivate(source, has_focus, ts, last_user_time)) {
            var st = clients.state(win) orelse model.StateFlags{};
            st.urgent = true;
            clients.setState(win, st);
            publishWindowState(conn, win, st);
            setFrameColor(conn, clients, win, 0xe0a000);
            _ = c.xcb_flush(conn);
            return current_desktop;
        }
        return activateClientWindow(conn, screen, clients, monitors, win, current_desktop, focused);
    }

    if (e.type == net_close_window) {
        if (!clients.contains(e.window)) return current_desktop;
        const source = e.data.data32[0];
        // Accept only common EWMH source indications (legacy/app/pager).
        if (source > 2) return current_desktop;
        closeWindow(conn, clients, e.window);
        return current_desktop;
    }

    const net_moveresize = internAtom(conn, shared.atoms.net_wm_moveresize) orelse c.XCB_ATOM_NONE;
    if (e.type == net_moveresize) {
        const win = e.window;
        if (!clients.contains(win)) return current_desktop;
        const direction = e.data.data32[2];
        if (direction == 11) { // _NET_WM_MOVERESIZE_CANCEL
            if (drag_frame.* != 0) {
                _ = c.xcb_ungrab_pointer(conn, c.XCB_CURRENT_TIME);
                drag_frame.* = 0;
                drag_win.* = 0;
                drag_mode.* = .none;
            }
            return current_desktop;
        }
        const mode: ?DragMode = if (direction == 8 or direction == 10)
            .move
        else if (direction <= 7 or direction == 9)
            .resize
        else
            null;
        if (mode) |m| {
            const ptr_cookie = c.xcb_query_pointer(conn, screen.root);
            const ptr = c.xcb_query_pointer_reply(conn, ptr_cookie, null);
            if (ptr == null) return current_desktop;
            defer std.c.free(ptr);
            _ = startFrameDrag(conn, screen, clients, win, ptr.*.root_x, ptr.*.root_y, m, drag_win, drag_frame, drag_mode, drag_start_rx, drag_start_ry, drag_start_x, drag_start_y, drag_start_w, drag_start_h);
        }
        return current_desktop;
    }

    const net_moveresize_window = internAtom(conn, shared.atoms.net_moveresize_window) orelse c.XCB_ATOM_NONE;
    if (e.type == net_moveresize_window) {
        const win = e.window;
        if (!clients.contains(win)) return current_desktop;
        const st = clients.state(win) orelse return current_desktop;
        if (st.fullscreen or st.hidden) return current_desktop;
        const gravity_and_flags: u32 = e.data.data32[0];
        const flags = gravity_and_flags & 0x0fff;
        const gravity = (gravity_and_flags >> 8) & 0xff;
        const hint_x = @as(i16, @bitCast(@as(u16, @truncate(e.data.data32[1] & 0xffff))));
        const hint_y = @as(i16, @bitCast(@as(u16, @truncate(e.data.data32[2] & 0xffff))));
        const hint_w: u32 = e.data.data32[3];
        const hint_h: u32 = e.data.data32[4];
        const cur = windowRect(conn, clients, win);
        var next = cur;
        if ((flags & 0x1) != 0) next.x = hint_x;
        if ((flags & 0x2) != 0) next.y = hint_y;
        if ((flags & 0x4) != 0) next.w = @intCast(@max(@as(u32, 1), @min(hint_w, std.math.maxInt(u16))));
        if ((flags & 0x8) != 0) next.h = @intCast(@max(@as(u32, 1), @min(hint_h, std.math.maxInt(u16))));
        if (flags == 0) return current_desktop;
        const hinted = logic.applySizeHints(getSizeHints(conn, win), @intCast(next.w), @intCast(next.h));
        next.w = hinted.w;
        next.h = hinted.h;
        if (gravity != 0) next = logic.applyGravity(cur, next.w, next.h, gravity);
        applyRectToClient(conn, clients, win, next, isTiledState(st));
        publishWindowState(conn, win, st);
        _ = c.xcb_flush(conn);
        return current_desktop;
    }

    const net_request_frame_extents = internAtom(conn, shared.atoms.net_request_frame_extents) orelse c.XCB_ATOM_NONE;
    if (e.type == net_request_frame_extents) {
        if (e.window == 0) return current_desktop;
        if (clients.contains(e.window)) {
            publishFrameExtents(conn, clients, e.window);
        } else {
            // Safe estimate for an unmanaged window (no frame by default).
            const atom = internAtom(conn, shared.atoms.net_frame_extents) orelse return current_desktop;
            const vals = [_]u32{ 0, 0, 0, 0 };
            _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, e.window, atom, c.XCB_ATOM_CARDINAL, 32, 4, &vals);
        }
        _ = c.xcb_flush(conn);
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
        a.below == b.below and
        a.modal == b.modal and
        a.sticky == b.sticky and
        a.skip_taskbar == b.skip_taskbar and
        a.skip_pager == b.skip_pager and
        a.shaded == b.shaded and
        a.urgent == b.urgent and
        a.skip_focus == b.skip_focus;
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
        r = logic.rescuesRect(wa, r);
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
    const below = internAtom(conn, shared.atoms.net_wm_state_below) orelse c.XCB_ATOM_NONE;
    const modal = internAtom(conn, shared.atoms.net_wm_state_modal) orelse c.XCB_ATOM_NONE;
    const sticky = internAtom(conn, shared.atoms.net_wm_state_sticky) orelse c.XCB_ATOM_NONE;
    const skip_t = internAtom(conn, shared.atoms.net_wm_state_skip_taskbar) orelse c.XCB_ATOM_NONE;
    const skip_p = internAtom(conn, shared.atoms.net_wm_state_skip_pager) orelse c.XCB_ATOM_NONE;
    const shaded = internAtom(conn, shared.atoms.net_wm_state_shaded) orelse c.XCB_ATOM_NONE;
    const attention = internAtom(conn, shared.atoms.net_wm_state_demands_attention) orelse c.XCB_ATOM_NONE;
    for (ptr[0..count]) |a| {
        if (a == max_v) st.maximized_v = true;
        if (a == max_h) st.maximized_h = true;
        if (a == full) st.fullscreen = true;
        if (a == hidden) st.hidden = true;
        if (a == above) st.above = true;
        if (a == below) st.below = true;
        if (a == modal) st.modal = true;
        if (a == sticky) st.sticky = true;
        if (a == skip_t) st.skip_taskbar = true;
        if (a == skip_p) st.skip_pager = true;
        if (a == shaded) st.shaded = true;
        if (a == attention) st.urgent = true;
    }
    return st;
}

fn applyWmState(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t, desired: model.StateFlags, publish: bool, focused: c.xcb_window_t) void {
    const existing = clients.state(win) orelse return;
    if (stateEqual(existing, desired)) return;
    var st = desired;
    st.ignore_unmap = existing.ignore_unmap;
    st.close_requested = existing.close_requested;
    st.skip_focus = existing.skip_focus;
    const was_tiled = isTiledState(existing);
    const was_hidden = existing.hidden;
    const was_urgent = existing.urgent;
    const was_fullscreen = existing.fullscreen;
    const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;

    if (st.hidden != was_hidden) {
        if (st.hidden) {
            st.ignore_unmap = st.ignore_unmap +| 1;
            _ = c.xcb_unmap_window(conn, target);
            if (target != win) _ = c.xcb_unmap_window(conn, win);
            setWmState(conn, win, 3);
        } else {
            st.ignore_unmap = 0;
            _ = c.xcb_map_window(conn, target);
            if (target != win) _ = c.xcb_map_window(conn, win);
            setWmState(conn, win, 1);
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
        if (st.below and !st.fullscreen) {
            const stack = [_]u32{c.XCB_STACK_MODE_BELOW};
            _ = c.xcb_configure_window(conn, target, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        } else if (st.above and !st.fullscreen) {
            const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
            _ = c.xcb_configure_window(conn, target, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
        }
        if (st.shaded and !isTiledState(st)) {
            if (!existing.shaded and !was_tiled) clients.setSavedRect(win, windowRect(conn, clients, win));
            if (clients.frameOf(win)) |f| {
                if (f != 0) {
                    const sh = [_]u32{@intCast(TITLE_H)};
                    _ = c.xcb_configure_window(conn, f, c.XCB_CONFIG_WINDOW_HEIGHT, &sh);
                }
            }
            if (!existing.shaded) {
                st.ignore_unmap = st.ignore_unmap +| 1;
                _ = c.xcb_unmap_window(conn, win);
            }
        } else if (!st.shaded and existing.shaded) {
            if (!isTiledState(st)) {
                if (clients.savedRect(win)) |r| applyRectToClient(conn, clients, win, r, false);
            }
            _ = c.xcb_map_window(conn, win);
        }
    }

    clients.setState(win, st);
    if (publish) publishWindowState(conn, win, st);
    if (st.fullscreen != was_fullscreen) publishFrameExtents(conn, clients, win);
    const marker_changed = (st.maximized_h != existing.maximized_h) or (st.maximized_v != existing.maximized_v) or (st.fullscreen != existing.fullscreen);
    const became_visible = was_hidden and !st.hidden;
    if (st.urgent != was_urgent) {
        const color: u32 = if (st.urgent) 0xe0a000 else g_config.normal_color;
        setFrameColor(conn, clients, win, color);
    } else if ((marker_changed or became_visible) and !st.hidden) {
        drawTitle(conn, clients, win, frameBgColor(clients, win, focused));
    }
    if (!st.hidden and !st.fullscreen and !st.above) {
        const kind = classifyWindow(conn, win);
        if (kind == .normal or kind == .dialog) restackDockLayer(conn, clients);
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
    const below = internAtom(conn, shared.atoms.net_wm_state_below) orelse c.XCB_ATOM_NONE;
    const modal = internAtom(conn, shared.atoms.net_wm_state_modal) orelse c.XCB_ATOM_NONE;
    const sticky = internAtom(conn, shared.atoms.net_wm_state_sticky) orelse c.XCB_ATOM_NONE;
    const skip_t = internAtom(conn, shared.atoms.net_wm_state_skip_taskbar) orelse c.XCB_ATOM_NONE;
    const skip_p = internAtom(conn, shared.atoms.net_wm_state_skip_pager) orelse c.XCB_ATOM_NONE;
    const shaded = internAtom(conn, shared.atoms.net_wm_state_shaded) orelse c.XCB_ATOM_NONE;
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
                if (p == below) break :blk !desired.below;
                if (p == modal) break :blk !desired.modal;
                if (p == sticky) break :blk !desired.sticky;
                if (p == skip_t) break :blk !desired.skip_taskbar;
                if (p == skip_p) break :blk !desired.skip_pager;
                if (p == shaded) break :blk !desired.shaded;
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
        if (p == below) desired.below = want;
        if (p == modal) desired.modal = want;
        if (p == sticky) desired.sticky = want;
        if (p == skip_t) desired.skip_taskbar = want;
        if (p == skip_p) desired.skip_pager = want;
        if (p == shaded) desired.shaded = want;
        if (p == attention) desired.urgent = want;
    }
    if (desired.sticky) {
        clients.setDesktop(win, 0xFFFFFFFF);
        setWindowDesktop(conn, win, 0xFFFFFFFF);
        const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
        if (!desired.hidden) {
            _ = c.xcb_map_window(conn, target);
            if (target != win) _ = c.xcb_map_window(conn, win);
        }
    } else if ((clients.desktopOf(win) orelse 0) == 0xFFFFFFFF) {
        clients.setDesktop(win, current_desktop);
        setWindowDesktop(conn, win, current_desktop);
        const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
        if (!desired.hidden) {
            _ = c.xcb_map_window(conn, target);
            if (target != win) _ = c.xcb_map_window(conn, win);
        }
    }

    applyWmState(conn, screen, clients, monitors, win, desired, true, focused.*);
    ensureVisibleFocus(conn, screen, clients, current_desktop, focused);
}

fn handlePropertyNotify(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, desktop_count: u32, current_desktop: u32, focused: *c.xcb_window_t, e: *c.xcb_property_notify_event_t) void {
    if (e.window == screen.root) return;
    var win = e.window;
    if (!clients.contains(win)) {
        win = clients.findByFrame(e.window) orelse return;
        // Guard stale frame->client mapping (frame may have been recycled/recreated).
        const mapped_frame = clients.frameOf(win) orelse return;
        if (mapped_frame != e.window) return;
    }
    const net_name = internAtom(conn, shared.atoms.net_wm_name) orelse c.XCB_ATOM_NONE;
    if (e.atom == c.XCB_ATOM_WM_NAME or (net_name != c.XCB_ATOM_NONE and e.atom == net_name)) {
        syncWindowTitle(conn, clients, win);
        drawTitle(conn, clients, win, frameBgColor(clients, win, focused.*));
        _ = c.xcb_flush(conn);
        return;
    }
    const strut_partial = internAtom(conn, shared.atoms.net_wm_strut_partial) orelse c.XCB_ATOM_NONE;
    const strut = internAtom(conn, shared.atoms.net_wm_strut) orelse c.XCB_ATOM_NONE;
    if (e.atom == strut_partial or e.atom == strut) {
        clients.setStrut(win, readDockStrut(conn, win));
        updateWorkArea(conn, screen, clients, desktop_count);
        applyWorkAreaToClients(conn, screen, clients, monitors, current_desktop);
        _ = c.xcb_flush(conn);
        return;
    }
    const win_type = internAtom(conn, shared.atoms.net_wm_window_type) orelse c.XCB_ATOM_NONE;
    if (e.atom == c.XCB_ATOM_WM_TRANSIENT_FOR) {
        clients.setTransientFor(win, getTransientFor(conn, win));
        _ = c.xcb_flush(conn);
        return;
    }
    if (e.atom == c.XCB_ATOM_WM_HINTS) {
        const hints = getWmHints(conn, win);
        var st = clients.state(win) orelse return;
        if (st.urgent != hints.urgency) {
            st.urgent = hints.urgency;
            applyWmState(conn, screen, clients, monitors, win, st, true, focused.*);
        }
        _ = c.xcb_flush(conn);
        return;
    }
    if (e.atom == win_type) {
        const kind = classifyWindow(conn, win);
        if (kind == .dock or kind == .desktop) {
            const old_desktop = clients.desktopOf(win);
            if (old_desktop == null or old_desktop.? != 0xFFFFFFFF) {
                clients.setDesktop(win, 0xFFFFFFFF);
                setWindowDesktop(conn, win, 0xFFFFFFFF);
            }
            if (kind == .dock) clients.setStrut(win, readDockStrut(conn, win));
            if (clients.frameOf(win)) |frame| {
                if (frame != 0) {
                    const r = getWindowRect(conn, frame);
                    const st = clients.state(win) orelse model.StateFlags{};
                    const y_off: i32 = if (st.fullscreen) 0 else @as(i32, TITLE_H);
                    const y_i32: i32 = @as(i32, r.y) + y_off;
                    const y_i16: i16 = @intCast(std.math.clamp(y_i32, std.math.minInt(i16), std.math.maxInt(i16)));
                    if (clients.indexOf(win)) |idx| {
                        const bc = clients.btn_close[idx];
                        const bm = clients.btn_min[idx];
                        const bx = clients.btn_max[idx];
                        if (bc != 0) _ = c.xcb_destroy_window(conn, bc);
                        if (bm != 0) _ = c.xcb_destroy_window(conn, bm);
                        if (bx != 0) _ = c.xcb_destroy_window(conn, bx);
                    }
                    _ = c.xcb_reparent_window(conn, win, screen.root, r.x, y_i16);
                    _ = c.xcb_destroy_window(conn, frame);
                    clients.setFrame(win, 0);
                    clients.setButtons(win, 0, 0, 0);
                    const bw0 = [_]u32{0};
                    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &bw0);
                    if (internAtom(conn, shared.atoms.net_frame_extents)) |atom| {
                        _ = c.xcb_delete_property(conn, win, atom);
                    }
                }
            }
            const st = clients.state(win) orelse model.StateFlags{};
            if (!st.hidden) {
                _ = c.xcb_map_window(conn, win);
            }
            const stack = [_]u32{if (kind == .desktop) c.XCB_STACK_MODE_BELOW else c.XCB_STACK_MODE_ABOVE};
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
            if (focused.* == win) {
                focused.* = 0;
                var next: c.xcb_window_t = 0;
                var i: usize = clients.len;
                while (i > 0) {
                    i -= 1;
                    if (clients.items[i] == win) continue;
                    const d = clients.desktops[i];
                    if (d == current_desktop and !clients.states[i].hidden) {
                        next = clients.items[i];
                        break;
                    }
                }
                if (next == 0) {
                    i = clients.len;
                    while (i > 0) {
                        i -= 1;
                        if (clients.items[i] == win) continue;
                        const d = clients.desktops[i];
                        if (d == 0xFFFFFFFF and !clients.states[i].hidden) {
                            next = clients.items[i];
                            break;
                        }
                    }
                }
                if (next != 0) {
                    next = focusWindow(conn, clients, current_desktop, 0, next);
                    if (next != 0) {
                        clients.mruBump(next);
                    }
                } else {
                    _ = focusWindow(conn, clients, current_desktop, 0, 0);
                }
                focused.* = next;
                publishActiveWindow(conn, screen.root, next);
                publishClientList(conn, screen.root, clients);
                _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
            }
            updateWorkArea(conn, screen, clients, desktop_count);
            applyWorkAreaToClients(conn, screen, clients, monitors, current_desktop);
            _ = c.xcb_flush(conn);
            return;
        }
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
        var desired = parseNetWmState(conn, win);
        // skip_focus is WM policy (window type/rules); _NET_WM_STATE cannot define it.
        if (clients.state(win)) |cur| desired.skip_focus = cur.skip_focus;
        if (desired.sticky) {
            clients.setDesktop(win, 0xFFFFFFFF);
            setWindowDesktop(conn, win, 0xFFFFFFFF);
        } else if ((clients.desktopOf(win) orelse 0) == 0xFFFFFFFF) {
            const kind = classifyWindow(conn, win);
            if (kind != .dock and kind != .desktop) {
                clients.setDesktop(win, current_desktop);
                setWindowDesktop(conn, win, current_desktop);
            }
        }
        applyWmState(conn, screen, clients, monitors, win, desired, false, focused.*);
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

fn getWindowBorderWidth(conn: *c.xcb_connection_t, win: c.xcb_window_t) u16 {
    const cookie = c.xcb_get_geometry(conn, win);
    const reply = c.xcb_get_geometry_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer std.c.free(reply);
    return reply.*.border_width;
}

fn hasPositionHint(conn: *c.xcb_connection_t, win: c.xcb_window_t) bool {
    const cookie = c.xcb_get_property(conn, 0, win, c.XCB_ATOM_WM_NORMAL_HINTS, c.XCB_ATOM_WM_SIZE_HINTS, 0, 18);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return false;
    defer std.c.free(reply);
    const raw_len = c.xcb_get_property_value_length(reply);
    if (raw_len < @as(c_int, @sizeOf(u32))) return false;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    const flags = p[0];
    return (flags & 0x1) != 0 or (flags & 0x2) != 0; // USPosition or PPosition
}

fn getSizeHints(conn: *c.xcb_connection_t, win: c.xcb_window_t) logic.SizeHints {
    const cookie = c.xcb_get_property(conn, 0, win, c.XCB_ATOM_WM_NORMAL_HINTS, c.XCB_ATOM_WM_SIZE_HINTS, 0, 18);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return .{};
    defer std.c.free(reply);
    if (reply.*.format != 32) return .{};
    const raw_len = c.xcb_get_property_value_length(reply);
    if (raw_len < 0) return .{};
    const n: usize = @min(@as(usize, @intCast(raw_len)) / @sizeOf(u32), 18);
    if (n < 18) return .{};
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    var h = logic.sizeHintsFromValues(p[0..n]);
    if (!h.has_base) {
        if (h.has_min) {
            h.base_w = h.min_w;
            h.base_h = h.min_h;
        } else {
            h.base_w = 0;
            h.base_h = 0;
        }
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
    const flags = [_]struct { on: bool, name: [:0]const u8 }{
        .{ .on = st.maximized_h, .name = shared.atoms.net_wm_state_maximized_horz },
        .{ .on = st.maximized_v, .name = shared.atoms.net_wm_state_maximized_vert },
        .{ .on = st.fullscreen, .name = shared.atoms.net_wm_state_fullscreen },
        .{ .on = st.hidden, .name = shared.atoms.net_wm_state_hidden },
        .{ .on = st.above, .name = shared.atoms.net_wm_state_above },
        .{ .on = st.below, .name = shared.atoms.net_wm_state_below },
        .{ .on = st.modal, .name = shared.atoms.net_wm_state_modal },
        .{ .on = st.sticky, .name = shared.atoms.net_wm_state_sticky },
        .{ .on = st.skip_taskbar, .name = shared.atoms.net_wm_state_skip_taskbar },
        .{ .on = st.skip_pager, .name = shared.atoms.net_wm_state_skip_pager },
        .{ .on = st.shaded, .name = shared.atoms.net_wm_state_shaded },
        .{ .on = st.urgent, .name = shared.atoms.net_wm_state_demands_attention },
    };
    var atoms: [flags.len]c.xcb_atom_t = undefined;
    var n: u32 = 0;
    for (flags) |flag| {
        if (!flag.on) continue;
        if (internAtom(conn, flag.name)) |a| {
            atoms[n] = a;
            n += 1;
        }
    }
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, win, net_wm_state, c.XCB_ATOM_ATOM, 32, n, &atoms);
}

fn switchDesktop(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, prev: c.xcb_window_t, target: u32) c.xcb_window_t {
    const next_focus: c.xcb_window_t = blk: {
        const base = clients.mruTopOnDesktop(target) orelse break :blk 0;
        var cur = base;
        var guard: usize = 0;
        while (guard < clients.len) : (guard += 1) {
            cur = modalBlocker(clients, target, cur) orelse break;
        }
        break :blk cur;
    };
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
            if (!st.hidden and windowIsMapped(conn, target_win)) {
                st.ignore_unmap = st.ignore_unmap +| 1;
                clients.setState(win, st);
                _ = c.xcb_unmap_window(conn, target_win);
                if (target_win != win) _ = c.xcb_unmap_window(conn, win);
            }
        }
    }
    if (internAtom(conn, shared.atoms.net_current_desktop)) |net_cur| {
        _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, screen.root, net_cur, c.XCB_ATOM_CARDINAL, 32, 1, &target);
    }
    var focus_target: c.xcb_window_t = 0;
    if (next_focus != 0) {
        focus_target = focusWindow(conn, clients, target, prev, next_focus);
        if (focus_target != 0) {
            clients.mruBump(focus_target);
            raiseWindow(conn, clients, focus_target);
        }
    } else {
        _ = focusWindow(conn, clients, target, prev, 0);
    }
    // Fallback: ensure some visible window on target desktop is activated.
    if (focus_target == 0) {
        var i: usize = clients.len;
        while (i > 0) {
            i -= 1;
            const w = clients.items[i];
            const st = clients.states[i];
            const d = clients.desktops[i];
            if (st.hidden or st.skip_focus) continue;
            if (d != target and d != 0xFFFFFFFF) continue;
            focus_target = focusWindow(conn, clients, target, prev, w);
            if (focus_target != 0) {
                clients.mruBump(focus_target);
                raiseWindow(conn, clients, focus_target);
                break;
            }
        }
    }
    applyWorkspaceLayout(conn, screen, clients, monitors, target, focus_target);
    const fs = if (focus_target != 0) (clients.state(focus_target) orelse model.StateFlags{}).fullscreen else false;
    if (!fs) restackDockLayer(conn, clients);
    publishActiveWindow(conn, screen.root, focus_target);
    publishClientList(conn, screen.root, clients);
    _ = c.xcb_flush(conn);
    std.log.info("switched to desktop {d}", .{target});
    return focus_target;
}

const TITLE_H: i16 = 20;
const BTN_W: u16 = 24;
const TITLE_PAD_X: i16 = 6;
const default_title_font = "fixed";
var g_sync_tfd: c_int = -1;
var g_scratchpad_win: c.xcb_window_t = 0;
var g_check_window: c.xcb_window_t = 0;
var g_title_font: c.xcb_font_t = 0;
var g_title_gc: c.xcb_gcontext_t = 0;
var g_title_gc_drawable: c.xcb_drawable_t = 0;
var g_title_ascent: i16 = 11;
var g_title_descent: i16 = 4;
var g_title_font_ok: bool = false;

var g_restart_requested: bool = false;

var g_ws_layouts: [9]logic.layout.WorkspaceLayout = [_]logic.layout.WorkspaceLayout{.{}} ** 9;
var g_layouts_initialized: bool = false;

fn wsLayout(desktop: u32) *logic.layout.WorkspaceLayout {
    const idx: usize = @intCast(@min(desktop, 8));
    return &g_ws_layouts[idx];
}

fn wsLayoutMode(desktop: u32) logic.layout.LayoutMode {
    return wsLayout(desktop).mode;
}

fn effectiveInnerGap() u32 {
    return g_config.inner_gap;
}

fn effectiveOuterGap() u32 {
    return if (g_config.outer_gap > 0) g_config.outer_gap else g_config.gap;
}

fn layoutBorderWidth() u16 {
    return @intCast(@min(g_config.border_width, @as(u32, std.math.maxInt(u16))));
}

fn primaryMonitorRect(monitors: *const model.MonitorList, screen: *c.xcb_screen_t) model.Rect {
    return monitors.primary() orelse screenRect(screen);
}

fn isLayoutManagedCandidate(clients: *const model.ClientList, win: u32, desktop: u32) bool {
    const i = clients.indexOf(win) orelse return false;
    const st = clients.states[i];
    const d = clients.desktops[i];
    if (d != desktop and !(st.sticky and d == 0xFFFFFFFF)) return false;
    if (st.hidden) return false;
    if (st.fullscreen) return false;
    if (st.maximized_h or st.maximized_v) return false;
    if (clients.is_floating[i]) return false;
    if (clients.transients[i] != 0) return false;
    if (st.skip_focus and (d == 0xFFFFFFFF)) {
        // likely dock/desktop special; skip
        return false;
    }
    return true;
}

fn isFloatingLike(clients: *const model.ClientList, win: u32) bool {
    const i = clients.indexOf(win) orelse return true;
    if (clients.is_floating[i]) return true;
    if (clients.transients[i] != 0) return true;
    const st = clients.states[i];
    return st.fullscreen or st.maximized_h or st.maximized_v or st.hidden;
}

fn clampFloatRectToWorkArea(wa: model.Rect, r: model.Rect) model.Rect {
    return logic.rescuesRect(wa, r);
}

fn defaultFloatRect(wa: model.Rect) model.Rect {
    const w: u32 = @max(@as(u32, 1), (wa.w * 7) / 10);
    const h: u32 = @max(@as(u32, 1), (wa.h * 7) / 10);
    const x: i32 = @as(i32, wa.x) + @divTrunc(@as(i32, @intCast(wa.w)) - @as(i32, @intCast(w)), 2);
    const y: i32 = @as(i32, wa.y) + @divTrunc(@as(i32, @intCast(wa.h)) - @as(i32, @intCast(h)), 2);
    return logic.rescuesRect(wa, .{
        .x = @intCast(std.math.clamp(x, std.math.minInt(i16), std.math.maxInt(i16))),
        .y = @intCast(std.math.clamp(y, std.math.minInt(i16), std.math.maxInt(i16))),
        .w = @intCast(w),
        .h = @intCast(h),
    });
}

fn ensureFloatRect(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t) void {
    const i = clients.indexOf(win) orelse return;
    const existing = clients.float_rects[i];
    if (existing.w > 0 and existing.h > 0) return;
    const wa = workAreaForWindow(conn, screen, clients, monitors, win);
    clients.float_rects[i] = defaultFloatRect(wa);
}

fn collectTiledForDesktop(clients: *const model.ClientList, desktop: u32, out: []u32) usize {
    var n: usize = 0;
    for (clients.items[0..clients.len]) |win| {
        if (!isLayoutManagedCandidate(clients, win, desktop)) continue;
        if (n < out.len) {
            out[n] = win;
            n += 1;
        }
    }
    return n;
}

fn syncTreeMembers(tree: *logic.layout.Tree, tiled: []const u32, work_area: model.Rect, inner_gap: u32, ratio: f32, smart_split: bool, focused: ?u32) void {
    // Remove windows no longer tiled.
    // Collect to-remove first (small N).
    var remove_buf: [256]u32 = undefined;
    var rn: usize = 0;
    for (tree.slots[0..tree.len]) |slot| {
        if (!slot.used) continue;
        switch (slot.node.kind) {
            .leaf => |w| {
                var keep = false;
                for (tiled) |tw| { if (tw == w) { keep = true; break; } }
                if (!keep) {
                    if (rn < remove_buf.len) { remove_buf[rn] = w; rn += 1; }
                }
            },
            .split => {},
        }
    }
    for (remove_buf[0..rn]) |w| _ = tree.removeWindow(w);

    // Insert missing tiled windows in stable order.
    for (tiled) |w| {
        if (!tree.containsWindow(w)) {
            tree.insertWindow(w, focused, work_area, inner_gap, ratio, smart_split) catch {
                std.log.warn("layout: failed to insert window {x}", .{w});
            };
        }
    }
}

fn applyDwindleLayout(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, desktop: u32, focused: c.xcb_window_t) void {
    const wa = workAreaForMonitor(conn, screen, clients, primaryMonitorRect(monitors, screen));
    const inner_gap = effectiveInnerGap();
    const bw = layoutBorderWidth();

    var tiled_buf: [256]u32 = undefined;
    const tn = collectTiledForDesktop(clients, desktop, &tiled_buf);
    const tiled = tiled_buf[0..tn];
    const l = wsLayout(desktop);
    const focus_opt: ?u32 = if (focused != 0) focused else null;
    // workAreaForMonitor already applied outer gap; do not apply again.
    syncTreeMembers(&l.tree, tiled, wa, inner_gap, g_config.dwindle_ratio, g_config.dwindle_smart_split, focus_opt);

    var placements = l.tree.collectDwindlePlacements(wa, .{ .inner = inner_gap, .outer = 0 }, bw, std.heap.page_allocator) catch {
        std.log.warn("layout: failed to collect dwindle placements", .{});
        return;
    };
    defer placements.deinit();

    for (placements.slice()) |pl| {
        applyRectToClient(conn, clients, pl.window, pl.rect, false);
    }

    // Floating windows: apply saved float rect clamped to their monitor work area.
    for (clients.items[0..clients.len], 0..) |win, i| {
        const st = clients.states[i];
        const d = clients.desktops[i];
        if (d != desktop and !(st.sticky and d == 0xFFFFFFFF)) continue;
        if (st.hidden or st.fullscreen or st.maximized_h or st.maximized_v) continue;
        if (isWorkAreaExempt(conn, win)) continue;
        if (clients.transients[i] != 0 or clients.is_floating[i] or wsLayoutMode(desktop) == .floating) {
            ensureFloatRect(conn, screen, clients, monitors, win);
            const r = clampFloatRectToWorkArea(workAreaForWindow(conn, screen, clients, monitors, win), clients.float_rects[i]);
            clients.float_rects[i] = r;
            applyRectToClient(conn, clients, win, r, false);
        }
    }
}

fn applyMonocleLayout(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, desktop: u32, focused: c.xcb_window_t) void {
    const wa0 = workAreaForMonitor(conn, screen, clients, primaryMonitorRect(monitors, screen));
    const use_gaps = g_config.monocle_gaps;
    const use_borders = g_config.monocle_borders;
    // workAreaForMonitor already applies configured outer gap when gaps are enabled.
    // For monocle_gaps=false, use raw monitor work area without outer gap.
    const wa = if (use_gaps) wa0 else blk: {
        // remove outer gap by recomputing from raw monitor; simplest: use monitor work area without gap
        const mon = primaryMonitorRect(monitors, screen);
        var r = workAreaForMonitor(conn, screen, clients, mon);
        // r already has outer gap; if gaps disabled, compensate by using strut-only rect.
        // Approximate by using logic.workAreaPartial result directly.
        var buf: [256]model.PartialStrut = undefined;
        r = logic.workAreaPartial(screenRect(screen), mon, storedDockStruts(clients, &buf));
        break :blk r;
    };
    const bw: u16 = if (use_borders) layoutBorderWidth() else 0;

    var tiled_buf: [256]u32 = undefined;
    const tn = collectTiledForDesktop(clients, desktop, &tiled_buf);
    const tiled = tiled_buf[0..tn];
    // Keep dwindle tree in sync in background.
    const l = wsLayout(desktop);
    const focus_opt: ?u32 = if (focused != 0) focused else null;
    syncTreeMembers(&l.tree, tiled, wa, effectiveInnerGap(), g_config.dwindle_ratio, g_config.dwindle_smart_split, focus_opt);

    for (tiled) |win| {
        const slot = wa;
        const w: i32 = @as(i32, @intCast(slot.w)) - @as(i32, bw) * 2;
        const h: i32 = @as(i32, @intCast(slot.h)) - @as(i32, bw) * 2;
        const rect = logic.layout.rectFromXYWH(slot.x, slot.y, @max(1, w), @max(1, h));
        // set border width
        if (clients.frameOf(win)) |frame| {
            if (frame != 0) {
                const bwv = [_]u32{@intCast(bw)};
                _ = c.xcb_configure_window(conn, frame, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &bwv);
            }
        } else {
            const bwv = [_]u32{@intCast(bw)};
            _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &bwv);
        }
        applyRectToClient(conn, clients, win, rect, false);
    }

    // Floating windows keep float rects.
    for (clients.items[0..clients.len], 0..) |win, i| {
        const st = clients.states[i];
        const d = clients.desktops[i];
        if (d != desktop and !(st.sticky and d == 0xFFFFFFFF)) continue;
        if (st.hidden or st.fullscreen or st.maximized_h or st.maximized_v) continue;
        if (isWorkAreaExempt(conn, win)) continue;
        if (clients.transients[i] != 0 or clients.is_floating[i]) {
            ensureFloatRect(conn, screen, clients, monitors, win);
            const r = clampFloatRectToWorkArea(workAreaForWindow(conn, screen, clients, monitors, win), clients.float_rects[i]);
            clients.float_rects[i] = r;
            applyRectToClient(conn, clients, win, r, false);
        }
    }

    // Raise focused tiled window within tiled layer (above other tiled, below floating/fullscreen).
    if (focused != 0 and isLayoutManagedCandidate(clients, focused, desktop)) {
        raiseWindow(conn, clients, focused);
    }
}

fn applyFloatingLayout(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, desktop: u32, focused: c.xcb_window_t) void {
    _ = focused;
    // Keep tree intact (do not delete). All non-fullscreen/max/hidden windows use float rect.
    // Ensure tiled windows also have float rects so switching back/forth is stable.
    for (clients.items[0..clients.len], 0..) |win, i| {
        const st = clients.states[i];
        const d = clients.desktops[i];
        if (d != desktop and !(st.sticky and d == 0xFFFFFFFF)) continue;
        if (st.hidden or st.fullscreen or st.maximized_h or st.maximized_v) continue;
        if (isWorkAreaExempt(conn, win)) continue;
        ensureFloatRect(conn, screen, clients, monitors, win);
        const r = clampFloatRectToWorkArea(workAreaForWindow(conn, screen, clients, monitors, win), clients.float_rects[i]);
        clients.float_rects[i] = r;
        applyRectToClient(conn, clients, win, r, false);
    }
}

fn applyWorkspaceLayout(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, desktop: u32, focused: c.xcb_window_t) void {
    switch (wsLayoutMode(desktop)) {
        .dwindle => applyDwindleLayout(conn, screen, clients, monitors, desktop, focused),
        .monocle => applyMonocleLayout(conn, screen, clients, monitors, desktop, focused),
        .floating => applyFloatingLayout(conn, screen, clients, monitors, desktop, focused),
    }
    // Re-raise focused above tiled siblings in monocle/dwindle if it's tiled.
    if (focused != 0) {
        const idx = clients.indexOf(focused) orelse return;
        const st = clients.states[idx];
        if (!st.hidden and !st.fullscreen) {
            // keep floating/fullscreen layering simple: raise focused if floating
            if (clients.is_floating[idx] or clients.transients[idx] != 0 or st.above) {
                raiseWindow(conn, clients, focused);
            }
        }
    }
    _ = c.xcb_flush(conn);
}


fn restartStatePath(buf: []u8) ?[]const u8 {
    if (std.c.getenv("XDG_RUNTIME_DIR")) |rd| {
        const rd_s = std.mem.span(rd);
        return std.fmt.bufPrint(buf, "{s}/allinwm-restart.state", .{rd_s}) catch null;
    }
    const home = std.c.getenv("HOME") orelse return null;
    const home_s = std.mem.span(home);
    return std.fmt.bufPrint(buf, "{s}/.cache/allinwm-restart.state", .{home_s}) catch null;
}

var g_restart_snapshot: ?logic.restart.Decoded = null;


fn applyRestartSnapshot(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, snap: *logic.restart.Decoded, current_desktop: *u32, focused: *c.xcb_window_t) void {
    if (snap.desktop_count >= 1 and snap.desktop_count <= 9) {
        g_config.desktops = snap.desktop_count;
    }
    if (snap.current_desktop < g_config.desktops) current_desktop.* = snap.current_desktop;
    for (snap.clients) |cs| {
        if (clients.indexOf(cs.win) == null) continue;
        clients.setDesktop(cs.win, cs.desktop);
        clients.setTransientFor(cs.win, cs.transient_for);
        clients.setSavedRect(cs.win, cs.saved);
        const st = logic.restart.unpackFlags(cs.flags);
        clients.setState(cs.win, st);
        clients.setFloating(cs.win, cs.is_floating);
        clients.setFloatRect(cs.win, cs.float_rect);
        clients.setStrut(cs.win, cs.strut);
        setWindowDesktop(conn, cs.win, cs.desktop);
        publishWindowState(conn, cs.win, st);
    }
    // Restore focus if present.
    if (snap.focused_window != 0 and clients.contains(snap.focused_window)) {
        focused.* = focusWindow(conn, clients, current_desktop.*, focused.*, snap.focused_window);
    }
    publishDesktopCount(conn, screen.root, g_config.desktops);
    publishCurrentDesktop(conn, screen.root, current_desktop.*);
    publishClientList(conn, screen.root, clients);
    updateWorkArea(conn, screen, clients, g_config.desktops);
    applyWorkAreaToClients(conn, screen, clients, monitors, current_desktop.*);
    _ = c.xcb_flush(conn);
}

fn loadRestartSnapshot() void {
    // Try common locations (current pid unknown for previous process; use stable names).
    var candidates_buf: [2][std.fs.max_path_bytes]u8 = undefined;
    var candidates_len: [2]usize = .{ 0, 0 };
    var n_cand: usize = 0;
    if (std.c.getenv("XDG_RUNTIME_DIR")) |rd| {
        const rd_s = std.mem.span(rd);
        if (std.fmt.bufPrint(&candidates_buf[n_cand], "{s}/allinwm-restart.state", .{rd_s})) |p| {
            candidates_len[n_cand] = p.len;
            n_cand += 1;
        } else |_| {}
    }
    if (n_cand < 2) {
        if (std.c.getenv("HOME")) |home| {
            const home_s = std.mem.span(home);
            if (std.fmt.bufPrint(&candidates_buf[n_cand], "{s}/.cache/allinwm-restart.state", .{home_s})) |p| {
                candidates_len[n_cand] = p.len;
                n_cand += 1;
            } else |_| {}
        }
    }
    // Also scan runtime dir for allinwm-restart-*.state (previous pid).
    // Minimal: only stable names above.
    for (0..n_cand) |i| {
        const path = candidates_buf[i][0..candidates_len[i]];
        var path_z_buf: [std.fs.max_path_bytes:0]u8 = undefined;
        if (path.len >= path_z_buf.len) continue;
        @memcpy(path_z_buf[0..path.len], path);
        path_z_buf[path.len] = 0;
        const path_z: [:0]const u8 = path_z_buf[0..path.len :0];
        const f = std.c.fopen(path_z.ptr, "rb") orelse continue;
        const bytes = std.heap.page_allocator.alloc(u8, logic.restart.max_payload_bytes) catch { _ = std.c.fclose(f); _ = std.c.unlink(path_z.ptr); continue; };
        const nread = std.c.fread(bytes.ptr, 1, bytes.len, f);
        _ = std.c.fclose(f);
        _ = std.c.unlink(path_z.ptr);
        if (nread == 0) { std.heap.page_allocator.free(bytes); continue; }
        const payload = bytes[0..nread];
        // decode consumes a copy; keep bytes allocated for decode then free
        const decoded = logic.restart.decode(std.heap.page_allocator, payload) catch |err| {
            std.log.err("restart: ignoring invalid state file {s}: {}", .{ path, err });
            std.heap.page_allocator.free(bytes);
            continue;
        };
        std.heap.page_allocator.free(bytes);
        g_restart_snapshot = decoded;
        std.log.info("restart: loaded state ({d} clients, {d} monitors)", .{ decoded.clients.len, decoded.monitors.len });
        return;
    }
}

fn performRestart(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *const model.ClientList, monitors: *const model.MonitorList, current_desktop: u32, focused: c.xcb_window_t) void {
    _ = screen;
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const exe_len = std.c.readlink("/proc/self/exe", &exe_buf, exe_buf.len);
    if (exe_len <= 0) {
        std.log.err("restart: cannot resolve executable path", .{});
        return;
    }
    const exe = exe_buf[0..@intCast(exe_len)];
    var exe_z_check: [std.fs.max_path_bytes:0]u8 = undefined;
    @memcpy(exe_z_check[0..exe.len], exe);
    exe_z_check[exe.len] = 0;
    if (std.c.access(@ptrCast(&exe_z_check), std.c.X_OK) != 0) {
        std.log.err("restart: executable path not executable: {s}", .{exe});
        return;
    }

    var client_buf: [4096]logic.restart.ClientState = undefined;
    const n: usize = @min(clients.len, client_buf.len);
    for (clients.items[0..n], 0..) |win, i| {
        const st = clients.states[i];
        const frame = clients.frames[i];
        const geom = if (frame != 0) getWindowRect(conn, frame) else getWindowRect(conn, win);
        client_buf[i] = .{
            .win = win,
            .desktop = clients.desktops[i],
            .transient_for = clients.transients[i],
            .flags = logic.restart.packFlags(st),
            .border_width = clients.border_widths[i],
            .saved = clients.saved[i],
            .geom = geom,
            .is_floating = clients.is_floating[i],
            .float_rect = clients.float_rects[i],
            .strut = clients.struts[i],
        };
    }
    const snap = logic.restart.Snapshot{
        .desktop_count = g_config.desktops,
        .current_desktop = current_desktop,
        .focused_window = focused,
        .primary_monitor = @intCast(monitors.primary_index),
        .monitors = monitors.items[0..monitors.len],
        .clients = client_buf[0..n],
    };
    const bytes = logic.restart.encode(std.heap.page_allocator, snap) catch {
        std.log.err("restart: failed to encode state", .{});
        return;
    };
    defer std.heap.page_allocator.free(bytes);

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = restartStatePath(&path_buf) orelse {
        std.log.err("restart: cannot determine state file path", .{});
        return;
    };
    // write atomically: temp then rename
    var tmp_buf: [std.fs.max_path_bytes]u8 = undefined;
    const tmp_path = std.fmt.bufPrint(&tmp_buf, "{s}.tmp", .{path}) catch {
        std.log.err("restart: state path too long", .{});
        return;
    };
    var tmp_z: [std.fs.max_path_bytes:0]u8 = undefined;
    @memcpy(tmp_z[0..tmp_path.len], tmp_path);
    tmp_z[tmp_path.len] = 0;
    var path_z2: [std.fs.max_path_bytes:0]u8 = undefined;
    @memcpy(path_z2[0..path.len], path);
    path_z2[path.len] = 0;
    {
        const f = std.c.fopen(@ptrCast(&tmp_z), "wb") orelse {
            std.log.err("restart: cannot create temp state file: {s}", .{tmp_path});
            return;
        };
        // best-effort private mode
        _ = std.c.chmod(@ptrCast(&tmp_z), 0o600);
        const wrote = std.c.fwrite(bytes.ptr, 1, bytes.len, f);
        _ = std.c.fclose(f);
        if (wrote != bytes.len) {
            std.log.err("restart: cannot write state file", .{});
            _ = std.c.unlink(@ptrCast(&tmp_z));
            return;
        }
    }
    if (std.c.rename(@ptrCast(&tmp_z), @ptrCast(&path_z2)) != 0) {
        std.log.err("restart: cannot rename state file", .{});
        _ = std.c.unlink(@ptrCast(&tmp_z));
        return;
    }

    // release grabs before exec
    _ = c.xcb_ungrab_keyboard(conn, c.XCB_CURRENT_TIME);
    _ = c.xcb_ungrab_pointer(conn, c.XCB_CURRENT_TIME);
    _ = c.xcb_flush(conn);

    var exe_z: [std.fs.max_path_bytes:0]u8 = undefined;
    if (exe.len >= exe_z.len) {
        std.log.err("restart: executable path too long", .{});
        return;
    }
    @memcpy(exe_z[0..exe.len], exe);
    exe_z[exe.len] = 0;
    const argv = [_:null]?[*:0]const u8{ @ptrCast(&exe_z), null };
    const envp: [*:null]const ?[*:0]const u8 = @ptrCast(std.c.environ);
    _ = std.c.execve(@ptrCast(&exe_z), @ptrCast(&argv), @ptrCast(envp));
    std.log.err("restart: execve failed", .{});
    // leave state file for manual debugging? better unlink on failed exec
    var path_z3: [std.fs.max_path_bytes:0]u8 = undefined;
    @memcpy(path_z3[0..path.len], path);
    path_z3[path.len] = 0;
    _ = std.c.unlink(@ptrCast(&path_z3));
}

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
const default_mouse_wheel_desktop_switch = false;
const default_border_width: u32 = 0;
const max_bindings: usize = 64;
const max_rules: usize = 32;

const max_cmd_len: usize = 256;
const max_config_status_len: usize = 512;

const Config = struct {
    terminal: [max_cmd_len]u8 = [_]u8{0} ** max_cmd_len,
    terminal_len: usize = 0,
    launcher_cmd: [max_cmd_len]u8 = [_]u8{0} ** max_cmd_len,
    launcher_cmd_len: usize = 0,
    volume_up_cmd: [max_cmd_len]u8 = [_]u8{0} ** max_cmd_len,
    volume_up_cmd_len: usize = 0,
    volume_down_cmd: [max_cmd_len]u8 = [_]u8{0} ** max_cmd_len,
    volume_down_cmd_len: usize = 0,
    volume_mute_cmd: [max_cmd_len]u8 = [_]u8{0} ** max_cmd_len,
    volume_mute_cmd_len: usize = 0,
    brightness_up_cmd: [max_cmd_len]u8 = [_]u8{0} ** max_cmd_len,
    brightness_up_cmd_len: usize = 0,
    brightness_down_cmd: [max_cmd_len]u8 = [_]u8{0} ** max_cmd_len,
    brightness_down_cmd_len: usize = 0,
    desktops: u32 = default_desktops,
    focus_color: u32 = default_focus_color,
    normal_color: u32 = default_normal_color,
    focus_follows_mouse: bool = default_focus_follows_mouse,
    mouse_wheel_desktop_switch: bool = default_mouse_wheel_desktop_switch,
    border_width: u32 = default_border_width,
    gap: u32 = 0,
    inner_gap: u32 = 0,
    outer_gap: u32 = 0,
    snap_gap: u32 = 0,
    default_layout: logic.layout.LayoutMode = .dwindle,
    dwindle_ratio: f32 = 0.5,
    dwindle_smart_split: bool = true,
    monocle_gaps: bool = true,
    monocle_borders: bool = true,
    bindings: [max_bindings]logic.Binding = undefined,
    bindings_len: usize = 0,
    rules: [max_rules]logic.config.Rule = [_]logic.config.Rule{.{}} ** max_rules,
    rules_len: usize = 0,

    fn terminalCmd(self: *const Config) []const u8 {
        if (self.terminal_len == 0) return default_terminal_cmd;
        return self.terminal[0..self.terminal_len];
    }

    fn launcherCmd(self: *const Config) []const u8 {
        return self.launcher_cmd[0..self.launcher_cmd_len];
    }

    fn commandForAction(self: *const Config, action: logic.ActionKind) []const u8 {
        return switch (action) {
            .volume_up => self.volume_up_cmd[0..self.volume_up_cmd_len],
            .volume_down => self.volume_down_cmd[0..self.volume_down_cmd_len],
            .volume_mute => self.volume_mute_cmd[0..self.volume_mute_cmd_len],
            .brightness_up => self.brightness_up_cmd[0..self.brightness_up_cmd_len],
            .brightness_down => self.brightness_down_cmd[0..self.brightness_down_cmd_len],
            else => "",
        };
    }

    fn loadDefaultBindings(self: *Config) void {
        self.bindings_len = 0;
        for (logic.default_bindings) |d| {
            const spec = logic.parseBindingSpec(d.spec) orelse continue;
            if (self.bindings_len >= self.bindings.len) break;
            self.bindings[self.bindings_len] = .{ .action = d.action, .spec = spec };
            self.bindings_len += 1;
        }
    }

    fn setBinding(self: *Config, action: logic.Action, spec: logic.BindingSpec) void {
        // Replace existing binding for this action.
        for (self.bindings[0..self.bindings_len]) |*b| {
            if (b.action.eql(action)) {
                b.spec = spec;
                return;
            }
        }
        if (self.bindings_len < self.bindings.len) {
            self.bindings[self.bindings_len] = .{ .action = action, .spec = spec };
            self.bindings_len += 1;
        }
    }
};
var g_config: Config = .{};
var g_config_status: [max_config_status_len]u8 = [_]u8{0} ** max_config_status_len;
var g_config_status_len: usize = 0;
var g_config_had_error: bool = false;
var g_config_error_count: u32 = 0;
var g_last_user_time: u32 = 0;

fn setConfigStatus(msg: []const u8, had_error: bool) void {
    const real_len = @min(msg.len, max_config_status_len);
    @memcpy(g_config_status[0..real_len], msg[0..real_len]);
    g_config_status_len = real_len;
    g_config_had_error = had_error;
}

fn configStatus() []const u8 {
    return g_config_status[0..g_config_status_len];
}

fn recordConfigError(comptime fmt: []const u8, args: anytype) void {
    g_config_error_count += 1;
    g_config_had_error = true;
    std.log.warn(fmt, args);
}

fn finalizeConfigStatus(loaded: bool) void {
    if (g_config_error_count > 0) {
        var buf: [max_config_status_len]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "warn: {d} issue(s)", .{g_config_error_count}) catch "warn: config issues";
        setConfigStatus(msg, true);
    } else if (loaded) {
        setConfigStatus("ok: config loaded", false);
    } else {
        setConfigStatus("ok: defaults (no config file)", false);
    }
}

fn manageWindow(conn: *c.xcb_connection_t, clients: *model.ClientList, win: c.xcb_window_t, screen: *c.xcb_screen_t, monitors: *const model.MonitorList, focused: c.xcb_window_t, current_desktop: u32, desktop_count: u32, initial_desktop: ?u32, initial_state: ?model.StateFlags, adopted: bool) c.xcb_window_t {
    if (clients.contains(win)) return win;
    const kind = classifyWindow(conn, win);
    var rule_desktop: ?u32 = null;
    var rule_skip_focus: ?bool = null;
    var rule_fullscreen: ?bool = null;
    var rule_borderless: ?bool = null;
    var rule_opacity: ?u32 = null;
    var rule_sticky: ?bool = null;
    {
        var class_buf: [logic.config.max_rule_match_len]u8 = undefined;
        var inst_buf: [logic.config.max_rule_match_len]u8 = undefined;
        var name_buf: [logic.config.max_rule_match_len]u8 = undefined;
        const cls = readWindowClass(conn, win, &inst_buf, &class_buf);
        const name_len = readWindowTitle(conn, win, &name_buf);
        const type_name = getWindowTypeName(conn, win);
        for (g_config.rules[0..g_config.rules_len]) |r| {
            if (logic.config.ruleMatches(&r, class_buf[0..cls.class_len], inst_buf[0..cls.inst_len], name_buf[0..@as(usize, name_len)], type_name)) {
                if (rule_desktop == null) {
                    if (r.desktop) |d| {
                        if (d >= 1 and d <= desktop_count) {
                            rule_desktop = d - 1;
                        } else {
                            std.log.warn("ignoring rule desktop={d}: configured desktops={d}", .{ d, desktop_count });
                        }
                    }
                }
                if (rule_skip_focus == null) {
                    if (r.skip_focus) |v| rule_skip_focus = v;
                }
                if (rule_fullscreen == null) {
                    if (r.fullscreen) |v| rule_fullscreen = v;
                }
                if (rule_borderless == null) {
                    if (r.borderless) |v| rule_borderless = v;
                }
                if (rule_opacity == null) {
                    if (r.opacity) |o| {
                        // 0-100 percent -> 0..0xFFFFFFFF
                        const pct: u64 = @min(@as(u64, o), 100);
                        rule_opacity = @intCast((pct * 0xFFFFFFFF) / 100);
                    }
                }
                if (rule_sticky == null) {
                    if (r.sticky) |v| rule_sticky = v;
                }
            }
        }
    }
    const skip_focus = rule_skip_focus orelse isSkipFocusKind(kind);
    const sticky = rule_sticky orelse (kind == .dock or kind == .desktop);
    const framed = (kind == .normal or kind == .dialog) and !isCsdWindow(conn, win) and !(rule_borderless orelse false);

    // Capture geometry before mutating border/position (critical for --replace adoption).
    const initial_geom = if (framed or kind == .dialog or kind == .normal) getWindowRect(conn, win) else model.Rect{};

    const border: [1]u32 = .{g_config.border_width};
    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &border);
    const bpix = [_]u32{g_config.normal_color};
    _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_BORDER_PIXEL, &bpix);
    if (rule_opacity) |op| {
        if (internAtom(conn, shared.atoms.net_wm_window_opacity)) |atom| {
            const val = [_]u32{op};
            _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, win, atom, c.XCB_ATOM_CARDINAL, 32, 1, &val);
        }
    }
    var dialog_pos: ?logic.WindowPos = null;
    if (kind == .dialog) {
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

    const hints = getWmHints(conn, win);
    const fresh = initial_state == null;
    var init_state = initial_state orelse parseNetWmState(conn, win);
    if (fresh) {
        if (hints.iconic) init_state.hidden = true;
        if (hints.urgency) init_state.urgent = true;
        if (rule_fullscreen) |v| init_state.fullscreen = v;
        if (rule_sticky) |v| init_state.sticky = v;
    }
    init_state.skip_focus = skip_focus;
    const sticky_state = sticky or init_state.sticky;
    init_state.sticky = sticky_state;
    const desktop: u32 = if (sticky_state) 0xFFFFFFFF else (rule_desktop orelse initial_desktop orelse current_desktop);
    const visible = !init_state.hidden and (desktop == 0xFFFFFFFF or desktop == current_desktop);
    var frame: c.xcb_window_t = 0;
    var btn_close: c.xcb_window_t = 0;
    var btn_min: c.xcb_window_t = 0;
    var btn_max: c.xcb_window_t = 0;
    if (framed) {
        const g = initial_geom;
        var w: u16 = if (g.w > 0) g.w else if (adopted) @intCast(@min(@max(@as(u32, 1), screen.width_in_pixels / 2), @as(u32, std.math.maxInt(u16)))) else 400;
        var h: u16 = if (g.h > 0) g.h else if (adopted) @intCast(@min(@max(@as(u32, 1), (screen.height_in_pixels / 2) -| TITLE_H), @as(u32, std.math.maxInt(u16)))) else 300;
        const size_hints = getSizeHints(conn, win);
        const hinted = logic.applySizeHints(size_hints, @intCast(w), @intCast(h));
        w = hinted.w;
        h = hinted.h;
        var x: i16 = if (g.x != 0) g.x else 40;
        var y: i16 = if (g.y != 0) g.y else 40;
        if (adopted) {
            if (dialog_pos) |pos| {
                x = pos.x;
                y = pos.y;
            } else {
                x = g.x;
                const offset: i32 = if (init_state.fullscreen) 0 else @as(i32, TITLE_H);
                const fy: i32 = @as(i32, g.y) - offset;
                y = @intCast(std.math.clamp(fy, std.math.minInt(i16), std.math.maxInt(i16)));
            }
            if (g.w == 0 or g.h == 0) {
                std.log.warn("adopted window 0x{x} had invalid geometry; using fallback {d}x{d}", .{ win, w, h });
            }
        } else if (kind == .normal and g.x == 0 and g.y == 0 and g.w == 0 and g.h == 0 and !hasPositionHint(conn, win)) {
            const cx: i16 = @intCast(@min(@divTrunc(@as(i32, screen.width_in_pixels), 2), @as(i32, std.math.maxInt(i16))));
            const cy: i16 = @intCast(@min(@divTrunc(@as(i32, screen.height_in_pixels), 2), @as(i32, std.math.maxInt(i16))));
            const mon = monitorForRect(monitors, screen, .{ .x = cx, .y = cy, .w = 1, .h = 1 });
            const wa = workAreaForMonitor(conn, screen, clients, mon);
            var pos = logic.centeredPlacement(wa, w, @as(u16, frameHeight(h)));
            var existing: i32 = 0;
            for (clients.items[0..clients.len]) |cw| {
                if (clients.desktopOf(cw)) |cd| {
                    if (cd == desktop) {
                        if (clients.frameOf(cw)) |cf| {
                            if (cf != 0) existing += 1;
                        }
                    }
                }
            }
            if (existing > 0) {
                const off: i32 = @mod(existing, 10) * 24;
                pos.x = @intCast(std.math.clamp(@as(i32, pos.x) + off, std.math.minInt(i16), std.math.maxInt(i16)));
                pos.y = @intCast(std.math.clamp(@as(i32, pos.y) + off, std.math.minInt(i16), std.math.maxInt(i16)));
            }
            x = pos.x;
            y = pos.y;
        } else if (dialog_pos) |pos| {
            x = pos.x;
            y = pos.y;
        }

        frame = c.xcb_generate_id(conn);
        const frame_mask: u32 = c.XCB_CW_BACK_PIXEL | c.XCB_CW_BORDER_PIXEL | c.XCB_CW_EVENT_MASK;
        const frame_vals = [_]u32{ g_config.normal_color, g_config.normal_color, c.XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | c.XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY | c.XCB_EVENT_MASK_BUTTON_PRESS | c.XCB_EVENT_MASK_EXPOSURE | c.XCB_EVENT_MASK_ENTER_WINDOW | c.XCB_EVENT_MASK_PROPERTY_CHANGE };
        _ = c.xcb_create_window(conn, c.XCB_COPY_FROM_PARENT, frame, screen.root, x, y, w, frameHeight(h), @intCast(g_config.border_width), c.XCB_WINDOW_CLASS_INPUT_OUTPUT, screen.root_visual, frame_mask, &frame_vals);
        if (internAtom(conn, shared.atoms.allinwm_frame_client)) |frame_atom| {
            const client_id = win;
            _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, frame, frame_atom, c.XCB_ATOM_WINDOW, 32, 1, &client_id);
        }

        btn_close = createButton(conn, frame, screen, 0xcc4444, buttonX(w, BTN_W), 0);
        btn_max = createButton(conn, frame, screen, 0x44aa44, buttonX(w, BTN_W * 2), 0);
        btn_min = createButton(conn, frame, screen, 0xdddd44, buttonX(w, BTN_W * 3), 0);

        // Add before reparent so the reparent-triggered unmap can be ignored.
        if (!clients.add(win, frame, desktop)) {
            _ = c.xcb_destroy_window(conn, btn_close);
            _ = c.xcb_destroy_window(conn, btn_max);
            _ = c.xcb_destroy_window(conn, btn_min);
            _ = c.xcb_destroy_window(conn, frame);
            std.log.err("client limit reached ({d}); leaving window 0x{x} mapped but unmanaged", .{ clients.len, win });
            _ = c.xcb_flush(conn);
            return 0;
        }
        const client_mask = [_]u32{c.XCB_EVENT_MASK_ENTER_WINDOW | c.XCB_EVENT_MASK_STRUCTURE_NOTIFY | c.XCB_EVENT_MASK_PROPERTY_CHANGE};
        _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_EVENT_MASK, &client_mask);
        clients.setButtons(win, btn_close, btn_min, btn_max);
        clients.setBorderWidth(win, getWindowBorderWidth(conn, win));
        if (windowIsMapped(conn, win)) {
            var st = clients.state(win) orelse model.StateFlags{};
            st.ignore_unmap = st.ignore_unmap +| 1;
            clients.setState(win, st);
        }
        setWindowDesktop(conn, win, desktop);

        const zero_bw = [_]u32{0};
        _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &zero_bw);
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
        if (kind == .normal or kind == .dialog) {
            const g = initial_geom;
            if (g.w > 0 and g.h > 0) {
                const size_hints = getSizeHints(conn, win);
                const hinted = logic.applySizeHints(size_hints, @intCast(g.w), @intCast(g.h));
                if (hinted.w != g.w or hinted.h != g.h) {
                    const vals = [_]u32{ hinted.w, hinted.h };
                    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &vals);
                }
            }
        }
        if (!clients.add(win, frame, desktop)) {
            std.log.err("client limit reached ({d}); leaving window 0x{x} mapped but unmanaged", .{ clients.len, win });
            _ = c.xcb_flush(conn);
            return 0;
        }
        const evmask = [_]u32{c.XCB_EVENT_MASK_ENTER_WINDOW | c.XCB_EVENT_MASK_STRUCTURE_NOTIFY | c.XCB_EVENT_MASK_PROPERTY_CHANGE};
        _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_EVENT_MASK, &evmask);
        if (visible) {
            _ = c.xcb_map_window(conn, win);
        } else {
            if (windowIsMapped(conn, win)) {
                var st = clients.state(win) orelse model.StateFlags{};
                st.ignore_unmap = st.ignore_unmap +| 1;
                clients.setState(win, st);
            }
            _ = c.xcb_unmap_window(conn, win);
        }
        clients.setButtons(win, btn_close, btn_min, btn_max);
        setWindowDesktop(conn, win, desktop);
    }

    const tf = getTransientFor(conn, win);
    if (tf != 0 and tf != win) clients.setTransientFor(win, tf);
    if (kind == .dock) clients.setStrut(win, readStrut(conn, win));
    if (fresh and !stateEqual(model.StateFlags{}, init_state)) {
        applyWmState(conn, screen, clients, monitors, win, init_state, true, focused);
    }
    {
        var st = clients.state(win) orelse model.StateFlags{};
        if (fresh) {
            st.hidden = init_state.hidden;
            if (init_state.urgent) st.urgent = true;
        }
        st.skip_focus = init_state.skip_focus;
        st.sticky = init_state.sticky;
        clients.setState(win, st);
        publishWindowState(conn, win, st);
        setWmState(conn, win, if (!st.hidden and visible) 1 else 3);
        publishFrameExtents(conn, clients, win);
    }
    syncWindowTitle(conn, clients, win);

    // Layout policy: auto-float transients/dialogs/fixed-size normal windows.
    if (kind == .normal or kind == .dialog) {
        const is_transient = (tf != 0 and tf != win);
        const sh = getSizeHints(conn, win);
        const fixed_size = (sh.has_min and sh.has_max and sh.min_w > 0 and sh.min_h > 0 and sh.min_w == sh.max_w and sh.min_h == sh.max_h);
        const is_dialog_kind = (kind == .dialog);
        const make_floating = is_dialog_kind or is_transient or fixed_size or clients.isFloating(win);
        if (make_floating) {
            clients.setFloating(win, true);
            const fr = windowRect(conn, clients, win);
            if (fr.w > 0 and fr.h > 0) {
                const wa = workAreaForWindow(conn, screen, clients, monitors, win);
                clients.setFloatRect(win, clampFloatRectToWorkArea(wa, fr));
            } else {
                ensureFloatRect(conn, screen, clients, monitors, win);
            }
        } else {
            // Seed float rect from current geometry so floating mode preserves placement.
            const fr = windowRect(conn, clients, win);
            if (fr.w > 0 and fr.h > 0) {
                const wa = workAreaForWindow(conn, screen, clients, monitors, win);
                clients.setFloatRect(win, clampFloatRectToWorkArea(wa, fr));
            } else {
                ensureFloatRect(conn, screen, clients, monitors, win);
            }
        }
    }

    if (!skip_focus) {
        for ([_]u8{ c.XCB_BUTTON_INDEX_1, c.XCB_BUTTON_INDEX_2, c.XCB_BUTTON_INDEX_3 }) |btn| {
            _ = c.xcb_grab_button(conn, 0, win, c.XCB_EVENT_MASK_BUTTON_PRESS, c.XCB_GRAB_MODE_SYNC, c.XCB_GRAB_MODE_ASYNC, c.XCB_NONE, c.XCB_NONE, btn, c.XCB_MOD_MASK_ANY);
        }
    }
    var result_focus: c.xcb_window_t = 0;
    if (!skip_focus and visible) {
        result_focus = focusWindow(conn, clients, current_desktop, focused, win);
        if (result_focus != 0) clients.mruBump(result_focus);
    } else {
        drawTitle(conn, clients, win, frameBgColor(clients, win, focused));
    }

    if ((kind == .normal or kind == .dialog) and visible and desktop == current_desktop) {
        const layout_focus = if (result_focus != 0) result_focus else focused;
        applyWorkspaceLayout(conn, screen, clients, monitors, desktop, layout_focus);
    }

    if (visible) {
        const focus_now = if (result_focus != 0) result_focus else focused;
        const fs = if (focus_now != 0) (clients.state(focus_now) orelse model.StateFlags{}).fullscreen else false;
        if (!fs) restackDockLayer(conn, clients);
    }

    _ = c.xcb_flush(conn);
    std.log.info("managed window 0x{x} kind={s} desktop={d} (clients={d})", .{ win, @tagName(kind), desktop, clients.len });
    return result_focus;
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

fn frameClient(conn: *c.xcb_connection_t, frame: c.xcb_window_t) ?c.xcb_window_t {
    const atom = internAtom(conn, shared.atoms.allinwm_frame_client) orelse return null;
    const cookie = c.xcb_get_property(conn, 0, frame, atom, c.XCB_ATOM_WINDOW, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null) orelse return null;
    defer std.c.free(reply);
    const len = c.xcb_get_property_value_length(reply);
    if (len < @sizeOf(c.xcb_window_t)) return null;
    const ptr: *align(1) const c.xcb_window_t = @ptrCast(c.xcb_get_property_value(reply));
    const w = ptr.*;
    return if (w == 0) null else w;
}

fn hasChildWithWmState(conn: *c.xcb_connection_t, win: c.xcb_window_t) bool {
    const wm_state = internAtom(conn, shared.atoms.wm_state) orelse return false;
    const cookie = c.xcb_query_tree(conn, win);
    const tree = c.xcb_query_tree_reply(conn, cookie, null) orelse return false;
    defer std.c.free(tree);
    const children = c.xcb_query_tree_children(tree);
    const raw_len = c.xcb_query_tree_children_length(tree);
    const n: usize = if (raw_len > 0) @intCast(raw_len) else 0;
    for (0..n) |j| {
        const child = children[j];
        const prop = c.xcb_get_property(conn, 0, child, wm_state, wm_state, 0, 2);
        const reply = c.xcb_get_property_reply(conn, prop, null) orelse continue;
        defer std.c.free(reply);
        if (c.xcb_get_property_value_length(reply) > 0) return true;
    }
    return false;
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
        var win = children[i];
        if (clients.contains(win)) continue;
        const attrs_cookie = c.xcb_get_window_attributes(conn, win);
        const attrs = c.xcb_get_window_attributes_reply(conn, attrs_cookie, null) orelse continue;
        defer std.c.free(attrs);
        if (attrs.*.override_redirect != 0) continue;

        // Recover our own stale frame from a previous WM instance by explicit marker.
        if (frameClient(conn, win)) |client_id| {
            if (clients.contains(client_id)) continue;
            // Save geometry before tearing down stale frame (client coords are frame-relative).
            const cg = getWindowRect(conn, client_id);
            const fg = getWindowRect(conn, win);
            const restore_x: i16 = fg.x;
            const restore_y: i16 = fg.y +| @as(i16, @intCast(@min(@as(u32, TITLE_H), @as(u32, std.math.maxInt(i16)))));
            const restore_w: u16 = if (cg.w > 0) cg.w else if (fg.w > 0) fg.w else 800;
            const restore_h: u16 = if (cg.h > 0) cg.h else if (fg.h > TITLE_H) fg.h - TITLE_H else 600;
            _ = c.xcb_unmap_window(conn, win);
            _ = c.xcb_reparent_window(conn, client_id, screen.root, restore_x, restore_y);
            _ = c.xcb_change_save_set(conn, c.XCB_SET_MODE_DELETE, client_id);
            _ = c.xcb_destroy_window(conn, win);
            const vals = [_]u32{ @bitCast(@as(i32, restore_x)), @bitCast(@as(i32, restore_y)), @as(u32, restore_w), @as(u32, restore_h) };
            _ = c.xcb_configure_window(conn, client_id, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y | c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &vals);
            win = client_id;
            // Refresh attributes for the recovered client window.
            const c_attrs_cookie = c.xcb_get_window_attributes(conn, win);
            const c_attrs = c.xcb_get_window_attributes_reply(conn, c_attrs_cookie, null);
            if (c_attrs == null) continue;
            defer std.c.free(c_attrs);
            if (c_attrs.*.override_redirect != 0) continue;
            const old_desktop: ?u32 = if (net_wm_desktop) |atom| getCardinalProperty(conn, win, atom) else null;
            const preserved: ?u32 = if (old_desktop) |d| (if (d == 0xFFFFFFFF or d < desktop_count) d else null) else null;
            const viewable = c_attrs.*.map_state == c.XCB_MAP_STATE_VIEWABLE;
            const initial_state = parseNetWmState(conn, win);
            if (!viewable) {
                if (c_attrs.*.map_state != c.XCB_MAP_STATE_UNMAPPED) continue;
                const hints = getWmHints(conn, win);
                if (preserved == null and !initial_state.hidden and !hints.iconic) continue;
            }
            const new_focused = manageWindow(conn, clients, win, screen, monitors, last_focused, current_desktop, desktop_count, preserved, initial_state, true);
            if (clients.contains(win)) {
                const focus_for_state = if (new_focused != 0) new_focused else last_focused;
                applyWmState(conn, screen, clients, monitors, win, initial_state, true, focus_for_state);
            }
            if (new_focused != 0) last_focused = new_focused;
            continue;
        }

        // Legacy fallback for older allinwm frames without explicit marker.
        if (hasChildWithWmState(conn, win)) continue;

        const old_desktop: ?u32 = if (net_wm_desktop) |atom| getCardinalProperty(conn, win, atom) else null;
        const preserved: ?u32 = if (old_desktop) |d| (if (d == 0xFFFFFFFF or d < desktop_count) d else null) else null;
        const viewable = attrs.*.map_state == c.XCB_MAP_STATE_VIEWABLE;
        const initial_state = parseNetWmState(conn, win);
        // Adopt unmapped root children only when a previous WM left desktop/state
        // metadata on them (minimized or off-desktop clients preserved across --replace).
        if (!viewable) {
            if (attrs.*.map_state != c.XCB_MAP_STATE_UNMAPPED) continue;
            const hints = getWmHints(conn, win);
            if (preserved == null and !initial_state.hidden and !hints.iconic) continue;
        }
        const new_focused = manageWindow(conn, clients, win, screen, monitors, last_focused, current_desktop, desktop_count, preserved, initial_state, true);
        if (clients.contains(win)) {
            const focus_for_state = if (new_focused != 0) new_focused else last_focused;
            applyWmState(conn, screen, clients, monitors, win, initial_state, true, focus_for_state);
        }
        if (new_focused != 0) last_focused = new_focused;
    }
    return last_focused;
}

fn publishClientList(conn: *c.xcb_connection_t, root: c.xcb_window_t, clients: *const model.ClientList) void {
    const net_client_list = internAtom(conn, shared.atoms.net_client_list) orelse return;
    const net_client_list_stacking = internAtom(conn, shared.atoms.net_client_list_stacking) orelse return;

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

    // Publish managed clients in management order, but skip stale IDs no longer on X.
    var valid: [256]c.xcb_window_t = undefined;
    var vcount: usize = 0;
    for (clients.items[0..clients.len]) |win| {
        if (vcount >= valid.len) break;
        var present = false;
        for (stacked[0..count]) |swin| {
            if (swin == win) {
                present = true;
                break;
            }
        }
        if (!present) {
            const g_cookie = c.xcb_get_geometry(conn, win);
            const g = c.xcb_get_geometry_reply(conn, g_cookie, null);
            if (g == null) continue;
            std.c.free(g);
        }
        valid[vcount] = win;
        vcount += 1;
    }

    if (vcount > 0) {
        _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_client_list, c.XCB_ATOM_WINDOW, 32, @intCast(vcount), &valid);
    } else {
        _ = c.xcb_delete_property(conn, root, net_client_list);
    }
    if (count > 0) {
        _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, net_client_list_stacking, c.XCB_ATOM_WINDOW, 32, @intCast(count), &stacked);
    } else {
        _ = c.xcb_delete_property(conn, root, net_client_list_stacking);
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
        return workAreaForMonitor(conn, screen, clients, monitorForRect(monitors, screen, point));
    }
    return workAreaForMonitor(conn, screen, clients, monitorForRect(monitors, screen, screenRect(screen)));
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
    const bounds = if (anchor) |a| workAreaForMonitor(conn, screen, clients, monitorForRect(monitors, screen, a)) else currentDialogWorkArea(conn, screen, clients, monitors, focused);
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
        for ([_]u8{ c.XCB_BUTTON_INDEX_1, c.XCB_BUTTON_INDEX_2, c.XCB_BUTTON_INDEX_3 }) |btn| {
            _ = c.xcb_ungrab_button(conn, btn, win, c.XCB_MOD_MASK_ANY);
        }
    }

    if (clients.frameOf(win)) |frame| {
        if (frame != 0) {
            if (!force) {
                const st = clients.state(win) orelse model.StateFlags{};
                const tiled = isTiledState(st);
                const r = if (tiled) (clients.savedRect(win) orelse getWindowRect(conn, frame)) else getWindowRect(conn, frame);
                const y_off: i32 = if (tiled) @as(i32, TITLE_H) else if (st.fullscreen) @as(i32, 0) else @as(i32, TITLE_H);
                const y_i32: i32 = @as(i32, r.y) + y_off;
                const y_i16: i16 = @intCast(std.math.clamp(y_i32, std.math.minInt(i16), std.math.maxInt(i16)));
                const orig_bw = [_]u32{clients.borderWidthOf(win)};
                _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &orig_bw);
                if (tiled) {
                    const cw: u32 = @intCast(r.w);
                    const ch: u32 = @intCast(if (r.h > TITLE_H) r.h - TITLE_H else r.h);
                    const vals = [_]u32{ cw, ch };
                    _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_WIDTH | c.XCB_CONFIG_WINDOW_HEIGHT, &vals);
                }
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
        setWmState(conn, win, 0);
        if (internAtom(conn, shared.atoms.net_wm_desktop)) |atom| {
            _ = c.xcb_delete_property(conn, win, atom);
        }
        if (internAtom(conn, shared.atoms.net_wm_state)) |atom| {
            _ = c.xcb_delete_property(conn, win, atom);
        }
        if (internAtom(conn, shared.atoms.net_frame_extents)) |atom| {
            _ = c.xcb_delete_property(conn, win, atom);
        }
    }
    const closed_transient_for = clients.transientFor(win);
    clients.remove(win);
    for (&g_ws_layouts) |*ws| _ = ws.tree.removeWindow(win);

    var next: c.xcb_window_t = focused;
    if (focused == win) {
        next = clients.mruTopOnDesktop(current_desktop) orelse 0;
        if (closed_transient_for) |parent| {
            if (clients.contains(parent)) {
                const pst = clients.state(parent);
                const pd = clients.desktopOf(parent);
                const pok = if (pst) |st| !st.hidden else false;
                const pdesk = if (pd) |pdv| pdv == 0xFFFFFFFF or pdv == current_desktop else false;
                if (pok and pdesk) next = parent;
            }
        }
        if (next != 0) {
            next = focusWindow(conn, clients, current_desktop, focused, next);
            if (next != 0) raiseWindow(conn, clients, next);
        } else {
            _ = focusWindow(conn, clients, current_desktop, focused, 0);
        }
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

fn nowSec() u32 {
    var ts: c.struct_timespec = undefined;
    if (c.clock_gettime(c.CLOCK_MONOTONIC, &ts) != 0) return 0;
    const s: i64 = @intCast(ts.tv_sec);
    return if (s < 0) 0 else @intCast(@min(s, @as(i64, std.math.maxInt(u32))));
}

fn killStaleCloseRequests(conn: *c.xcb_connection_t, clients: *model.ClientList) void {
    const now = nowSec();
    if (now == 0) return;
    for (clients.items[0..clients.len]) |win| {
        const st = clients.state(win) orelse continue;
        if (!st.close_requested or st.close_requested_sec == 0) continue;
        if (now -% st.close_requested_sec >= 5) {
            std.log.warn("window 0x{x} did not close within 5s; killing client", .{win});
            _ = c.xcb_kill_client(conn, win);
            var ns = st;
            ns.close_requested = false;
            ns.close_requested_sec = 0;
            clients.setState(win, ns);
        }
    }
}

fn closeWindow(conn: *c.xcb_connection_t, clients: *model.ClientList, win: c.xcb_window_t) void {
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
        if (clients.state(win)) |st| {
            if (st.close_requested) {
                std.log.warn("window 0x{x} ignored WM_DELETE_WINDOW; killing client", .{win});
                _ = c.xcb_kill_client(conn, win);
                _ = c.xcb_flush(conn);
                return;
            }
            var ns = st;
            ns.close_requested = true;
            ns.close_requested_sec = nowSec();
            clients.setState(win, ns);
        }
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

fn initTitleFont(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t) void {
    g_title_font = c.xcb_generate_id(conn);
    const font_name = default_title_font;
    const cookie = c.xcb_open_font_checked(conn, g_title_font, @intCast(font_name.len), font_name.ptr);
    const err = c.xcb_request_check(conn, cookie);
    if (err != null) {
        std.c.free(err);
        g_title_font = 0;
        g_title_font_ok = false;
        std.log.warn("title font '{s}' unavailable; window titles will be hidden", .{font_name});
        return;
    }

    g_title_gc = c.xcb_generate_id(conn);
    g_title_gc_drawable = screen.root;
    const mask: u32 = c.XCB_GC_FOREGROUND | c.XCB_GC_BACKGROUND | c.XCB_GC_FONT;
    const vals = [_]u32{ 0xf2f2f2, g_config.normal_color, g_title_font };
    const gc_cookie = c.xcb_create_gc_checked(conn, g_title_gc, screen.root, mask, &vals);
    const gc_err = c.xcb_request_check(conn, gc_cookie);
    if (gc_err != null) {
        std.c.free(gc_err);
        _ = c.xcb_close_font(conn, g_title_font);
        g_title_font = 0;
        g_title_gc = 0;
        g_title_font_ok = false;
        std.log.warn("title GC creation failed; window titles will be hidden", .{});
        return;
    }
    g_title_font_ok = true;

    const sample = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789[] ";
    var chars2b: [72]c.xcb_char2b_t = undefined;
    const n: usize = @min(sample.len, chars2b.len);
    for (sample[0..n], 0..) |ch, i| {
        chars2b[i] = .{ .byte1 = 0, .byte2 = ch };
    }
    const ext_cookie = c.xcb_query_text_extents(conn, g_title_gc, @intCast(n), &chars2b[0]);
    const ext = c.xcb_query_text_extents_reply(conn, ext_cookie, null);
    if (ext != null) {
        defer std.c.free(ext);
        g_title_ascent = ext.*.font_ascent;
        g_title_descent = ext.*.font_descent;
    }
}

fn deinitTitleFont(conn: *c.xcb_connection_t) void {
    if (g_title_gc != 0) {
        _ = c.xcb_free_gc(conn, g_title_gc);
        g_title_gc = 0;
    }
    if (g_title_font != 0) {
        _ = c.xcb_close_font(conn, g_title_font);
        g_title_font = 0;
    }
    g_title_font_ok = false;
}

fn textWidth(conn: *c.xcb_connection_t, text: []const u8) u16 {
    if (!g_title_font_ok or text.len == 0) return @intCast(@min(text.len * 6, @as(usize, std.math.maxInt(u16))));
    var chars2b: [model.ClientList.max_title_len + 16]c.xcb_char2b_t = undefined;
    const n = @min(text.len, chars2b.len);
    for (text[0..n], 0..) |ch, i| {
        chars2b[i] = .{ .byte1 = 0, .byte2 = ch };
    }
    const cookie = c.xcb_query_text_extents(conn, g_title_font, @intCast(n), &chars2b[0]);
    const reply = c.xcb_query_text_extents_reply(conn, cookie, null);
    if (reply == null) return @intCast(@min(text.len * 6, @as(usize, std.math.maxInt(u16))));
    defer std.c.free(reply);
    const w: i32 = @intCast(reply.*.overall_width);
    if (w <= 0) return @intCast(@min(text.len * 6, @as(usize, std.math.maxInt(u16))));
    if (w > std.math.maxInt(u16)) return std.math.maxInt(u16);
    return @intCast(w);
}

fn sanitizeTitleByte(b: u8) u8 {
    if (b < 0x20 or b == 0x7f) return ' ';
    return b;
}

const WindowClass = struct { inst_len: usize = 0, class_len: usize = 0 };

fn readWindowClass(conn: *c.xcb_connection_t, win: c.xcb_window_t, inst_out: []u8, class_out: []u8) WindowClass {
    var result: WindowClass = .{};
    const cookie = c.xcb_get_property(conn, 0, win, c.XCB_ATOM_WM_CLASS, c.XCB_ATOM_STRING, 0, 256);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return result;
    defer std.c.free(reply);
    const len_i: usize = @intCast(@max(0, c.xcb_get_property_value_length(reply)));
    if (len_i == 0) return result;
    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
    const data = ptr[0..len_i];
    // WM_CLASS: instance\0class\0
    var i: usize = 0;
    while (i < data.len and data[i] != 0 and result.inst_len < inst_out.len) : (i += 1) {
        inst_out[result.inst_len] = data[i];
        result.inst_len += 1;
    }
    if (i < data.len and data[i] == 0) i += 1;
    while (i < data.len and data[i] != 0 and result.class_len < class_out.len) : (i += 1) {
        class_out[result.class_len] = data[i];
        result.class_len += 1;
    }
    return result;
}

fn readWindowTitle(conn: *c.xcb_connection_t, win: c.xcb_window_t, out: []u8) u16 {
    if (internAtom(conn, shared.atoms.net_wm_name)) |net_name| {
        if (internAtom(conn, shared.atoms.utf8_string)) |utf8| {
            const cookie = c.xcb_get_property(conn, 0, win, net_name, utf8, 0, @intCast(out.len));
            const reply = c.xcb_get_property_reply(conn, cookie, null);
            if (reply != null) {
                defer std.c.free(reply);
                const len_i: usize = @intCast(@max(0, c.xcb_get_property_value_length(reply)));
                if (len_i > 0) {
                    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
                    const n = @min(len_i, out.len);
                    for (0..n) |i| out[i] = sanitizeTitleByte(ptr[i]);
                    return @intCast(n);
                }
            }
        }
    }

    const cookie = c.xcb_get_property(conn, 0, win, c.XCB_ATOM_WM_NAME, c.XCB_GET_PROPERTY_TYPE_ANY, 0, @intCast(out.len));
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer std.c.free(reply);
    const len_i: usize = @intCast(@max(0, c.xcb_get_property_value_length(reply)));
    if (len_i == 0) return 0;
    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
    const n = @min(len_i, out.len);
    for (0..n) |i| out[i] = sanitizeTitleByte(ptr[i]);
    return @intCast(n);
}

fn syncWindowTitle(conn: *c.xcb_connection_t, clients: *model.ClientList, win: c.xcb_window_t) void {
    var buf: [model.ClientList.max_title_len]u8 = undefined;
    const n = readWindowTitle(conn, win, &buf);
    clients.setTitle(win, buf[0..n]);
}

fn frameBgColor(clients: *const model.ClientList, win: c.xcb_window_t, focused: c.xcb_window_t) u32 {
    const st = clients.state(win) orelse return g_config.normal_color;
    if (win == focused) return g_config.focus_color;
    if (st.urgent) return 0xe0a000;
    return g_config.normal_color;
}

fn drawTitle(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t, bg: u32) void {
    const frame = clients.frameOf(win) orelse return;
    if (frame == 0) return;

    const geom_cookie = c.xcb_get_geometry(conn, frame);
    const geom = c.xcb_get_geometry_reply(conn, geom_cookie, null);
    if (geom == null) return;
    defer std.c.free(geom);
    const frame_w: u16 = geom.*.width;
    const title_h: u16 = @intCast(@max(0, TITLE_H));

    _ = c.xcb_clear_area(conn, 0, frame, 0, 0, frame_w, title_h);
    if (!g_title_font_ok) return;

    const raw_title = clients.titleOf(win);
    const st = clients.state(win) orelse model.StateFlags{};
    var label_buf: [model.ClientList.max_title_len + 16]u8 = undefined;
    const label = logic.formatWindowTitle(&label_buf, raw_title, st);

    const buttons_w: i32 = @as(i32, BTN_W) * 3 + 10;
    const avail: i32 = @as(i32, frame_w) - @as(i32, TITLE_PAD_X) - buttons_w;
    if (avail <= 8 or label.len == 0) return;

    var draw_buf: [model.ClientList.max_title_len + 16]u8 = undefined;
    var shown: []const u8 = logic.ellipsizeTitle(&draw_buf, label, @intCast(@max(0, @divTrunc(avail, 6))));
    // refine by measured width when possible
    if (textWidth(conn, shown) > @as(u16, @intCast(avail))) {
        var n: usize = @min(label.len, draw_buf.len);
        @memcpy(draw_buf[0..n], label[0..n]);
        shown = draw_buf[0..n];
        while (shown.len > 0) {
            if (textWidth(conn, shown) <= @as(u16, @intCast(avail))) break;
            var cut = if (shown.len > 4) shown.len - 4 else shown.len - 1;
            while (cut > 0 and (shown[cut] & 0xC0) == 0x80) : (cut -= 1) {}
            if (cut == 0) {
                shown = shown[0..0];
                break;
            }
            const end = @min(cut + 3, draw_buf.len);
            @memcpy(draw_buf[cut..end], "..."[0 .. end - cut]);
            shown = draw_buf[0..end];
            if (textWidth(conn, shown) <= @as(u16, @intCast(avail))) break;
            n = cut;
            shown = draw_buf[0..n];
        }
    }
    if (shown.len == 0) return;

    const fg: u32 = if (st.urgent) 0x1a1a1a else 0xf2f2f2;
    const gc_vals = [_]u32{ fg, bg };
    _ = c.xcb_change_gc(conn, g_title_gc, c.XCB_GC_FOREGROUND | c.XCB_GC_BACKGROUND, &gc_vals);

    const text_h: i16 = g_title_ascent + g_title_descent;
    const y: i16 = @intCast(@divTrunc(@as(i32, TITLE_H) - @as(i32, text_h), 2) + @as(i32, g_title_ascent));
    _ = c.xcb_image_text_8(conn, @intCast(@min(shown.len, 255)), frame, g_title_gc, TITLE_PAD_X, y, shown.ptr);
}

fn setFrameColor(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t, color: u32) void {
    if (clients.frameOf(win)) |frame| {
        if (frame != 0) {
            _ = c.xcb_change_window_attributes(conn, frame, c.XCB_CW_BACK_PIXEL | c.XCB_CW_BORDER_PIXEL, &[_]u32{ color, color });
            _ = c.xcb_clear_area(conn, 0, frame, 0, 0, 0, 0);
            drawTitle(conn, clients, win, color);
            return;
        }
    }
    const v = [_]u32{color};
    _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_BORDER_PIXEL, &v);
}

fn isDockLayerKind(kind: WindowKind) bool {
    return kind == .dock or kind == .notification or kind == .splash;
}

fn restackDockLayer(conn: *c.xcb_connection_t, clients: *const model.ClientList) void {
    // Keep dock/notification windows above normal clients.
    // Fullscreen windows may cover docks (caller must not restack in that case).
    for (clients.items[0..clients.len]) |cw| {
        if (!isDockLayerKind(classifyWindow(conn, cw))) continue;
        const st = clients.state(cw) orelse model.StateFlags{};
        if (st.hidden) continue;
        const target = if (clients.frameOf(cw)) |f| (if (f != 0) f else cw) else cw;
        const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
        _ = c.xcb_configure_window(conn, target, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);
    }
}

fn raiseWindow(conn: *c.xcb_connection_t, clients: *const model.ClientList, win: c.xcb_window_t) void {
    const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
    const stack = [_]u32{c.XCB_STACK_MODE_ABOVE};
    _ = c.xcb_configure_window(conn, target, c.XCB_CONFIG_WINDOW_STACK_MODE, &stack);

    const kind = classifyWindow(conn, win);
    const st = clients.state(win) orelse model.StateFlags{};
    // Normal/dialog windows must not cover dock/notification layer.
    // Fullscreen (and above-state) windows are exempt here.
    if ((kind == .normal or kind == .dialog) and !st.fullscreen and !st.above) {
        restackDockLayer(conn, clients);
    }
}

fn modalBlocker(clients: *const model.ClientList, current_desktop: u32, win: c.xcb_window_t) ?c.xcb_window_t {
    for (clients.items[0..clients.len]) |cw| {
        if (cw == win) continue;
        const st = clients.state(cw) orelse continue;
        if (!st.modal or st.hidden) continue;
        const d = clients.desktopOf(cw) orelse continue;
        if (d != 0xFFFFFFFF and d != current_desktop) continue;
        var parent = clients.transientFor(cw);
        var depth: usize = 0;
        while (parent != null and depth < 8) : (depth += 1) {
            if (parent.? == win) return cw;
            parent = clients.transientFor(parent.?);
        }
    }
    return null;
}

fn restoreModalDescendants(
    conn: *c.xcb_connection_t,
    screen: *c.xcb_screen_t,
    clients: *model.ClientList,
    monitors: *const model.MonitorList,
    parent: c.xcb_window_t,
    focused: c.xcb_window_t,
) void {
    for (clients.items[0..clients.len]) |cw| {
        if (cw == parent) continue;
        const tr = clients.transientFor(cw) orelse continue;
        if (tr != parent) continue;
        const st = clients.state(cw) orelse continue;
        if (!st.modal or !st.hidden) continue;
        var ns = st;
        ns.hidden = false;
        applyWmState(conn, screen, clients, monitors, cw, ns, true, focused);
        restoreModalDescendants(conn, screen, clients, monitors, cw, focused);
    }
}

fn moveModalDescendantsToDesktop(
    conn: *c.xcb_connection_t,
    clients: *model.ClientList,
    parent: c.xcb_window_t,
    target: u32,
    current_desktop: u32,
) void {
    var moved_any = false;
    for (clients.items[0..clients.len]) |cw| {
        if (cw == parent) continue;
        const tr = clients.transientFor(cw) orelse continue;
        if (tr != parent) continue;
        const st = clients.state(cw) orelse continue;
        if (!st.modal) continue;
        const old = clients.desktopOf(cw) orelse continue;
        if (old == target) continue;
        const was_visible = old == 0xFFFFFFFF or old == current_desktop;
        const now_visible = target == 0xFFFFFFFF or target == current_desktop;
        clients.setDesktop(cw, target);
        setWindowDesktop(conn, cw, target);
        if (!st.hidden) {
            const frame = clients.frameOf(cw) orelse 0;
            const target_win = if (frame != 0) frame else cw;
            if (now_visible and !was_visible) {
                var ns = st;
                ns.ignore_unmap = 0;
                clients.setState(cw, ns);
                _ = c.xcb_map_window(conn, target_win);
                if (target_win != cw) _ = c.xcb_map_window(conn, cw);
            } else if (!now_visible and was_visible) {
                var ns = st;
                ns.ignore_unmap = ns.ignore_unmap +| 1;
                clients.setState(cw, ns);
                _ = c.xcb_unmap_window(conn, target_win);
                if (target_win != cw) _ = c.xcb_unmap_window(conn, cw);
            }
        }
        moved_any = true;
        moveModalDescendantsToDesktop(conn, clients, cw, target, current_desktop);
    }
    if (moved_any) _ = c.xcb_flush(conn);
}

fn focusWindow(conn: *c.xcb_connection_t, clients: *model.ClientList, current_desktop: u32, prev: c.xcb_window_t, requested: c.xcb_window_t) c.xcb_window_t {
    var win = requested;
    if (win != 0 and clients.contains(win)) {
        var guard: usize = 0;
        while (guard < 8) : (guard += 1) {
            const blocker = modalBlocker(clients, current_desktop, win) orelse break;
            if (blocker == win) break;
            win = blocker;
        }
    }
    if (prev != 0 and prev != win and clients.contains(prev)) setFrameColor(conn, clients, prev, g_config.normal_color);
    if (win == 0 or win == c.XCB_NONE or !clients.contains(win)) {
        _ = c.xcb_set_input_focus(conn, c.XCB_INPUT_FOCUS_NONE, c.XCB_NONE, c.XCB_CURRENT_TIME);
        _ = c.xcb_flush(conn);
        return 0;
    }
    const hints = getWmHints(conn, win);
    const take_focus_supported = blk: {
        const take_focus = internAtom(conn, shared.atoms.wm_take_focus) orelse break :blk false;
        break :blk supportsProtocol(conn, win, take_focus);
    };
    const mode = logic.focusInputMode(hints.input, take_focus_supported);
    const focus_ts: c.xcb_timestamp_t = @intCast(g_last_user_time);
    setFrameColor(conn, clients, win, g_config.focus_color);
    switch (mode) {
        .input => {
            _ = c.xcb_set_input_focus(conn, c.XCB_INPUT_FOCUS_POINTER_ROOT, win, focus_ts);
            // Locally Active apps may also listen for WM_TAKE_FOCUS.
            if (take_focus_supported) {
                if (internAtom(conn, shared.atoms.wm_protocols)) |wm_protocols| {
                    if (internAtom(conn, shared.atoms.wm_take_focus)) |take_focus| {
                        var ev: c.xcb_client_message_event_t = std.mem.zeroes(c.xcb_client_message_event_t);
                        ev.response_type = c.XCB_CLIENT_MESSAGE;
                        ev.format = 32;
                        ev.window = win;
                        ev.type = wm_protocols;
                        ev.data.data32[0] = take_focus;
                        ev.data.data32[1] = focus_ts;
                        _ = c.xcb_send_event(conn, 0, win, c.XCB_EVENT_MASK_NO_EVENT, @ptrCast(&ev));
                    }
                }
            }
        },
        .take_focus => {
            // Globally Active: do not set input focus; send WM_TAKE_FOCUS.
            if (internAtom(conn, shared.atoms.wm_protocols)) |wm_protocols| {
                if (internAtom(conn, shared.atoms.wm_take_focus)) |take_focus| {
                    var ev: c.xcb_client_message_event_t = std.mem.zeroes(c.xcb_client_message_event_t);
                    ev.response_type = c.XCB_CLIENT_MESSAGE;
                    ev.format = 32;
                    ev.window = win;
                    ev.type = wm_protocols;
                    ev.data.data32[0] = take_focus;
                    ev.data.data32[1] = focus_ts;
                    _ = c.xcb_send_event(conn, 0, win, c.XCB_EVENT_MASK_NO_EVENT, @ptrCast(&ev));
                }
            }
        },
        .none => _ = c.xcb_set_input_focus(conn, c.XCB_INPUT_FOCUS_NONE, c.XCB_NONE, focus_ts),
    }
    var st = clients.state(win) orelse model.StateFlags{};
    if (st.urgent) {
        st.urgent = false;
        clients.setState(win, st);
        publishWindowState(conn, win, st);
        setFrameColor(conn, clients, win, g_config.focus_color);
    }
    _ = c.xcb_flush(conn);
    return win;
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
    var next = clients.mruTopOnDesktop(current_desktop) orelse 0;
    if (next != 0) {
        next = focusWindow(conn, clients, current_desktop, cur, next);
        if (next != 0) {
            raiseWindow(conn, clients, next);
            clients.mruBump(next);
        }
    } else {
        _ = focusWindow(conn, clients, current_desktop, cur, 0);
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
    applyWmState(conn, screen, clients, monitors, win, st, true, focused.*);
    if (!st.hidden) {
        // Restore modal descendants so modal ownership is not bypassed.
        restoreModalDescendants(conn, screen, clients, monitors, win, prev);
        const focus_target = focusWindow(conn, clients, current_desktop, prev, win);
        raiseWindow(conn, clients, focus_target);
        publishActiveWindow(conn, screen.root, focus_target);
        publishClientList(conn, screen.root, clients);
        if (focus_target != 0) clients.mruBump(focus_target);
        focused.* = focus_target;
    } else {
        ensureVisibleFocus(conn, screen, clients, current_desktop, focused);
    }
}

fn toggleMaximize(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t, focused: c.xcb_window_t) void {
    var st = clients.state(win) orelse return;
    const want = !(st.maximized_h and st.maximized_v);
    st.maximized_h = want;
    st.maximized_v = want;
    st.fullscreen = false;
    applyWmState(conn, screen, clients, monitors, win, st, true, focused);
}

fn toggleFullscreen(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, win: c.xcb_window_t, focused: c.xcb_window_t) void {
    var st = clients.state(win) orelse return;
    st.fullscreen = !st.fullscreen;
    if (st.fullscreen) {
        st.maximized_h = false;
        st.maximized_v = false;
    }
    applyWmState(conn, screen, clients, monitors, win, st, true, focused);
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

const DragMode = enum { none, move, resize };

fn startFrameDrag(
    conn: *c.xcb_connection_t,
    screen: *c.xcb_screen_t,
    clients: *const model.ClientList,
    win: c.xcb_window_t,
    root_x: i16,
    root_y: i16,
    mode: DragMode,
    drag_win: *c.xcb_window_t,
    drag_frame: *c.xcb_window_t,
    drag_mode: *DragMode,
    drag_start_rx: *i16,
    drag_start_ry: *i16,
    drag_start_x: *i16,
    drag_start_y: *i16,
    drag_start_w: *u16,
    drag_start_h: *u16,
) bool {
    const st = clients.state(win) orelse return false;
    if (isTiledState(st)) return false;
    const frame = clients.frameOf(win) orelse return false;
    const target = if (frame != 0) frame else win;
    const geom_cookie = c.xcb_get_geometry(conn, target);
    const geom = c.xcb_get_geometry_reply(conn, geom_cookie, null);
    if (geom == null) return false;
    defer std.c.free(geom);

    const grab_cookie = c.xcb_grab_pointer(
        conn,
        0,
        screen.root,
        c.XCB_EVENT_MASK_BUTTON_RELEASE | c.XCB_EVENT_MASK_POINTER_MOTION,
        c.XCB_GRAB_MODE_ASYNC,
        c.XCB_GRAB_MODE_ASYNC,
        c.XCB_NONE,
        c.XCB_NONE,
        c.XCB_CURRENT_TIME,
    );
    const grab = c.xcb_grab_pointer_reply(conn, grab_cookie, null);
    if (grab == null) return false;
    defer std.c.free(grab);
    if (grab.*.status != c.XCB_GRAB_STATUS_SUCCESS) return false;

    drag_win.* = win;
    drag_frame.* = target;
    drag_mode.* = mode;
    drag_start_rx.* = root_x;
    drag_start_ry.* = root_y;
    drag_start_x.* = geom.*.x;
    drag_start_y.* = geom.*.y;
    drag_start_w.* = geom.*.width;
    drag_start_h.* = geom.*.height;
    _ = c.xcb_flush(conn);
    return true;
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
    drag_mode: *DragMode,
    drag_start_rx: *i16,
    drag_start_ry: *i16,
    drag_start_x: *i16,
    drag_start_y: *i16,
    drag_start_w: *u16,
    drag_start_h: *u16,
) void {
    if (drag_frame.* != 0) {
        _ = c.xcb_ungrab_pointer(conn, c.XCB_CURRENT_TIME);
        drag_frame.* = 0;
        drag_win.* = 0;
        drag_mode.* = .none;
    }
    const target = e.event;
    // Button window?
    if (clients.findByButton(target)) |hit| {
        switch (hit.action) {
            .close => closeWindow(conn, clients, hit.win),
            .min => toggleMinimize(conn, screen, clients, monitors, hit.win, current_desktop, focused),
            .max => toggleMaximize(conn, screen, clients, monitors, hit.win, focused.*),
        }
        return;
    }

    // Frame/titlebar drag
    if (clients.findByFrame(target)) |win| {
        const focus_target = focusWindow(conn, clients, current_desktop, focused.*, win);
        const raise_target = if (focus_target != 0) focus_target else win;
        raiseWindow(conn, clients, raise_target);
        publishActiveWindow(conn, screen.root, focus_target);
        publishClientList(conn, screen.root, clients);
        if (focus_target != 0) clients.mruBump(focus_target);
        focused.* = focus_target;

        // left button moves; Mod4 + right button resizes
        if (e.detail == 1) {
            _ = startFrameDrag(conn, screen, clients, win, e.root_x, e.root_y, .move, drag_win, drag_frame, drag_mode, drag_start_rx, drag_start_ry, drag_start_x, drag_start_y, drag_start_w, drag_start_h);
        } else if (e.detail == 3 and (e.state & c.XCB_MOD_MASK_4) != 0) {
            _ = startFrameDrag(conn, screen, clients, win, e.root_x, e.root_y, .resize, drag_win, drag_frame, drag_mode, drag_start_rx, drag_start_ry, drag_start_x, drag_start_y, drag_start_w, drag_start_h);
        }
        return;
    }

    // Click inside a managed client (captured by its passive button grab): focus normal buttons,
    // ignore wheel buttons (4-7) for focus, or move the frame on Mod4+left drag; otherwise replay.
    if (clients.contains(target) and (e.detail < 4 or e.detail > 7)) {
        const focus_target = focusWindow(conn, clients, current_desktop, focused.*, target);
        const raise_target = if (focus_target != 0) focus_target else target;
        raiseWindow(conn, clients, raise_target);
        publishActiveWindow(conn, screen.root, focus_target);
        publishClientList(conn, screen.root, clients);
        if (focus_target != 0) clients.mruBump(focus_target);
        focused.* = focus_target;
        if ((e.detail == 1 or e.detail == 3) and (e.state & c.XCB_MOD_MASK_4) != 0) {
            const mode: DragMode = if (e.detail == 1) .move else .resize;
            if (startFrameDrag(conn, screen, clients, target, e.root_x, e.root_y, mode, drag_win, drag_frame, drag_mode, drag_start_rx, drag_start_ry, drag_start_x, drag_start_y, drag_start_w, drag_start_h)) return;
        }
        // Sync grab (buttons 1-3 on managed clients): replay so the app also receives the click.
        _ = c.xcb_allow_events(conn, c.XCB_ALLOW_REPLAY_POINTER, e.time);
        _ = c.xcb_flush(conn);
        return;
    }
    // Non-sync-grab events (root background, etc.): do not replay.
    _ = c.xcb_flush(conn);
}

fn formatBindingSpec(buf: []u8, spec: logic.BindingSpec) ?[]const u8 {
    var n: usize = 0;
    const parts = [_]struct { mask: u16, name: []const u8 }{
        .{ .mask = logic.mod_shift, .name = "Shift" },
        .{ .mask = logic.mod_control, .name = "Control" },
        .{ .mask = logic.mod_mod1, .name = "Mod1" },
        .{ .mask = logic.mod_mod4, .name = "Mod4" },
        .{ .mask = logic.mod_mod5, .name = "Mod5" },
    };
    var first = true;
    for (parts) |p| {
        if ((spec.mods & p.mask) != 0) {
            if (!first) {
                if (n >= buf.len) return null;
                buf[n] = '+';
                n += 1;
            }
            if (n + p.name.len > buf.len) return null;
            @memcpy(buf[n .. n + p.name.len], p.name);
            n += p.name.len;
            first = false;
        }
    }
    if (!first) {
        if (n >= buf.len) return null;
        buf[n] = '+';
        n += 1;
    }
    const key = spec.keyName();
    if (n + key.len > buf.len) return null;
    @memcpy(buf[n .. n + key.len], key);
    n += key.len;
    return buf[0..n];
}

fn actionDisplayName(action: logic.Action, buf: []u8) []const u8 {
    return switch (action.kind) {
        .switch_ws => std.fmt.bufPrint(buf, "ws_{d}", .{action.ws}) catch "ws_?",
        .move_to_ws => std.fmt.bufPrint(buf, "move_to_ws_{d}", .{action.ws}) catch "move_to_ws_?",
        else => logic.actionName(action.kind),
    };
}

fn printShortcuts() void {
    std.log.info("keybinds (configurable: bind_<action>=Mod+Key in config; reload applies bindings):", .{});
    for (g_config.bindings[0..g_config.bindings_len]) |b| {
        if (!bindingIsActiveForDesktop(b.action, g_config.desktops)) continue;
        var spec_buf: [80]u8 = undefined;
        var action_buf: [32]u8 = undefined;
        const spec = formatBindingSpec(&spec_buf, b.spec) orelse b.spec.keyName();
        const name = actionDisplayName(b.action, &action_buf);
        std.log.info("  bind_{s}={s}", .{ name, spec });
    }
}

fn publishDesktopCount(conn: *c.xcb_connection_t, root: c.xcb_window_t, count: u32) void {
    const atom = internAtom(conn, shared.atoms.net_number_of_desktops) orelse return;
    const value = [_]u32{count};
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, atom, c.XCB_ATOM_CARDINAL, 32, 1, &value);
}

fn publishCurrentDesktop(conn: *c.xcb_connection_t, root: c.xcb_window_t, desktop: u32) void {
    const atom = internAtom(conn, shared.atoms.net_current_desktop) orelse return;
    const value = [_]u32{desktop};
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, atom, c.XCB_ATOM_CARDINAL, 32, 1, &value);
}

fn publishDesktopNames(conn: *c.xcb_connection_t, root: c.xcb_window_t, count: u32) void {
    const atom = internAtom(conn, shared.atoms.net_desktop_names) orelse return;
    const utf8 = internAtom(conn, shared.atoms.utf8_string) orelse return;
    var buf: [32]u8 = undefined;
    var len: usize = 0;
    var i: u32 = 1;
    while (i <= count and i <= 9) : (i += 1) {
        if (len >= buf.len) break;
        buf[len] = @intCast('0' + i);
        len += 1;
        if (len >= buf.len) break;
        buf[len] = 0;
        len += 1;
    }
    if (len == 0) return;
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, atom, utf8, 8, @intCast(len), &buf);
}

fn publishConfigStatus(conn: *c.xcb_connection_t, root: c.xcb_window_t, msg: []const u8) void {
    const atom = internAtom(conn, shared.atoms.allinwm_config_status) orelse return;
    const utf8 = internAtom(conn, shared.atoms.utf8_string) orelse return;
    const n: u32 = @intCast(@min(msg.len, max_config_status_len));
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, root, atom, utf8, 8, n, msg.ptr);
}

fn keyComboEqual(a: logic.Binding, b: logic.Binding) bool {
    return ((a.spec.mods & logic.mod_relevant) == (b.spec.mods & logic.mod_relevant)) and
        std.ascii.eqlIgnoreCase(a.spec.keyName(), b.spec.keyName());
}

fn reloadConfig(
    conn: *c.xcb_connection_t,
    screen: *c.xcb_screen_t,
    clients: *model.ClientList,
    monitors: *const model.MonitorList,
    focused: *c.xcb_window_t,
    current_desktop: *u32,
    desktop_count: *u32,
) void {
    const old_cfg = g_config;
    const old_count = desktop_count.*;
    const old_error_count = g_config_error_count;
    const old_status = g_config_status;
    const old_status_len = g_config_status_len;
    const old_had_error = g_config_had_error;

    g_config_error_count = 0;
    g_config_had_error = false;
    var next: Config = .{};
    if (!loadConfigInto(&next)) {
        // parse/validation failed: keep active config untouched, show failure status
        g_config = old_cfg;
        publishConfigStatus(conn, screen.root, configStatus());
        _ = c.xcb_flush(conn);
        std.log.warn("config reload failed; keeping previous config", .{});
        return;
    }
    g_config = next;
    const new_count: u32 = @max(@as(u32, 1), @min(g_config.desktops, 9));

    // Apply keybindings transactionally: grab only new key combinations, rollback on failure.
    if (c.xcb_key_symbols_alloc(conn)) |syms| {
        defer c.xcb_key_symbols_free(syms);
        var grab_failed = false;
        var grabbed_new: [g_config.bindings.len]bool = [_]bool{false} ** g_config.bindings.len;
        for (g_config.bindings[0..g_config.bindings_len], 0..) |nb, ni| {
            if (!bindingIsActiveForDesktop(nb.action, new_count)) continue;
            var already_grabbed = false;
            for (old_cfg.bindings[0..old_cfg.bindings_len]) |ob| {
                if (!bindingIsActiveForDesktop(ob.action, old_count)) continue;
                if (keyComboEqual(ob, nb)) {
                    already_grabbed = true;
                    break;
                }
            }
            if (already_grabbed) continue;
            if (!grabBinding(conn, screen.root, syms, nb)) {
                grab_failed = true;
                for (g_config.bindings[0..ni], 0..) |rb, ri| {
                    if (!grabbed_new[ri]) continue;
                    ungrabBinding(conn, screen.root, syms, rb);
                }
                break;
            }
            grabbed_new[ni] = true;
        }
        if (grab_failed) {
            g_config = old_cfg;
            g_config_error_count = old_error_count;
            setConfigStatus(old_status[0..old_status_len], old_had_error);
            publishConfigStatus(conn, screen.root, configStatus());
            _ = c.xcb_flush(conn);
            std.log.warn("config reload failed: key grab error; keeping previous keybindings/config", .{});
            return;
        }
        // Ungrab old key combinations that are not used by the new config.
        for (old_cfg.bindings[0..old_cfg.bindings_len]) |ob| {
            if (!bindingIsActiveForDesktop(ob.action, old_count)) continue;
            var still_active = false;
            for (g_config.bindings[0..g_config.bindings_len]) |nb| {
                if (!bindingIsActiveForDesktop(nb.action, new_count)) continue;
                if (keyComboEqual(ob, nb)) {
                    still_active = true;
                    break;
                }
            }
            if (!still_active) ungrabBinding(conn, screen.root, syms, ob);
        }
    } else {
        g_config = old_cfg;
        g_config_error_count = old_error_count;
        setConfigStatus(old_status[0..old_status_len], old_had_error);
        publishConfigStatus(conn, screen.root, "config reload failed: xkb key symbols unavailable");
        _ = c.xcb_flush(conn);
        std.log.warn("config reload failed: xcb_key_symbols_alloc returned null; keeping previous keybindings/config", .{});
        return;
    }

    if (new_count != old_count) {
        desktop_count.* = new_count;
        const last = new_count - 1;
        var reassigned = false;
        for (clients.items[0..clients.len], 0..) |win, i| {
            const d = clients.desktops[i];
            if (d != 0xFFFFFFFF and d >= new_count) {
                clients.setDesktop(win, last);
                setWindowDesktop(conn, win, last);
                moveModalDescendantsToDesktop(conn, clients, win, last, current_desktop.*);
                reassigned = true;
            }
        }
        publishDesktopCount(conn, screen.root, new_count);
        publishDesktopNames(conn, screen.root, new_count);
        const target: u32 = if (current_desktop.* >= new_count) last else current_desktop.*;
        if (reassigned or target != current_desktop.*) {
            focused.* = switchDesktop(conn, screen, clients, monitors, focused.*, target);
            current_desktop.* = target;
        } else {
            // Focus may still point at a window reassigned away from current desktop.
            ensureVisibleFocus(conn, screen, clients, current_desktop.*, focused);
        }
    } else {
        publishDesktopNames(conn, screen.root, new_count);
    }
    updateWorkArea(conn, screen, clients, new_count);
    applyWorkAreaToClients(conn, screen, clients, monitors, current_desktop.*);
    publishConfigStatus(conn, screen.root, configStatus());
    const bw = [_]u32{g_config.border_width};
    const zero_bw = [_]u32{0};
    for (clients.items[0..clients.len]) |win| {
        if (clients.frameOf(win)) |frame| {
            if (frame != 0) {
                _ = c.xcb_configure_window(conn, frame, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &bw);
                _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_BORDER_WIDTH, &zero_bw);
            }
        }
        const st = clients.state(win) orelse model.StateFlags{};
        const color: u32 = if (win == focused.*) g_config.focus_color else if (st.urgent) 0xe0a000 else g_config.normal_color;
        setFrameColor(conn, clients, win, color);
    }
    _ = c.xcb_flush(conn);
    std.log.info("config reloaded (terminal={s}, desktops={d}, gap={d}, status={s})", .{ g_config.terminalCmd(), g_config.desktops, g_config.gap, configStatus() });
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

    const state_rel: u16 = state & logic.mod_relevant;
    var matched: ?logic.Action = null;
    for (g_config.bindings[0..g_config.bindings_len]) |b| {
        if (!bindingIsActiveForDesktop(b.action, desktop_count.*)) continue;
        const bks = keysymFromName(b.spec.keyName()) orelse continue;
        if (bks == keysym and (b.spec.mods & logic.mod_relevant) == state_rel) {
            matched = b.action;
            break;
        }
    }
    const action = matched orelse return false;

    switch (action.kind) {
        .terminal => {
            spawnTerminal();
            return false;
        },
        .launcher => {
            const cmd = g_config.launcherCmd();
            if (cmd.len == 0) {
                recordConfigError("launcher_cmd is not configured (set launcher_cmd= in config)", .{});
                publishConfigStatus(conn, screen.root, configStatus());
                _ = c.xcb_flush(conn);
                std.log.warn("launcher requested but launcher_cmd is not configured", .{});
                return false;
            }
            if (!spawnDetachedShellCommand(cmd)) {
                recordConfigError("failed to launch launcher_cmd", .{});
                publishConfigStatus(conn, screen.root, configStatus());
                _ = c.xcb_flush(conn);
            }
            return false;
        },
        .show_shortcuts => {
            printShortcuts();
            spawnShellHelp();
            return false;
        },
        .open_actions => {
            spawnShellActions();
            return false;
        },
        .open_switcher => {
            spawnShellSwitcher();
            return false;
        },
        .volume_up, .volume_down, .volume_mute, .brightness_up, .brightness_down => {
            const cmd = g_config.commandForAction(action.kind);
            if (cmd.len == 0) {
                recordConfigError("{s} is not configured (set {s}_cmd= in config)", .{ logic.actionName(action.kind), logic.actionName(action.kind) });
                publishConfigStatus(conn, screen.root, configStatus());
                _ = c.xcb_flush(conn);
                std.log.warn("{s} requested but no command configured", .{logic.actionName(action.kind)});
                return false;
            }
            if (!spawnDetachedShellCommand(cmd)) {
                recordConfigError("failed to run {s} command", .{logic.actionName(action.kind)});
                publishConfigStatus(conn, screen.root, configStatus());
                _ = c.xcb_flush(conn);
            }
            return false;
        },
        .reload_config => {
            reloadConfig(conn, screen, clients, monitors, focused, current_desktop, desktop_count);
            return false;
        },
        .quit => {
            std.log.info("quit requested", .{});
            return true;
        },
        .close => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                closeWindow(conn, clients, focused.*);
                std.log.info("close requested 0x{x}", .{focused.*});
            }
            return false;
        },
        .minimize => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                toggleMinimize(conn, screen, clients, monitors, focused.*, current_desktop.*, focused);
            }
            return false;
        },
        .toggle_maximize => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                toggleMaximize(conn, screen, clients, monitors, focused.*, focused.*);
            }
            return false;
        },
        .fullscreen => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                toggleFullscreen(conn, screen, clients, monitors, focused.*, focused.*);
            }
            return false;
        },
        .cycle_next => {
            if (clients.mruNext(focused.*, current_desktop.*)) |next| {
                raiseWindow(conn, clients, next);
                const focus_target = focusWindow(conn, clients, current_desktop.*, focused.*, next);
                publishActiveWindow(conn, screen.root, focus_target);
                publishClientList(conn, screen.root, clients);
                if (focus_target != 0) clients.mruBump(focus_target);
                focused.* = focus_target;
                _ = c.xcb_flush(conn);
            }
            return false;
        },
        .cycle_prev => {
            if (clients.mruPrev(focused.*, current_desktop.*)) |next| {
                raiseWindow(conn, clients, next);
                const focus_target = focusWindow(conn, clients, current_desktop.*, focused.*, next);
                publishActiveWindow(conn, screen.root, focus_target);
                publishClientList(conn, screen.root, clients);
                if (focus_target != 0) clients.mruBump(focus_target);
                focused.* = focus_target;
                _ = c.xcb_flush(conn);
            }
            return false;
        },
        .layout_dwindle, .layout_monocle, .layout_floating, .layout_next => {
            const l = wsLayout(current_desktop.*);
            l.mode = switch (action.kind) {
                .layout_dwindle => .dwindle,
                .layout_monocle => .monocle,
                .layout_floating => .floating,
                .layout_next => l.mode.next(),
                else => l.mode,
            };
            applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
            return false;
        },
        .toggle_floating => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                const win = focused.*;
                if (clients.isFloating(win)) {
                    const r = windowRect(conn, clients, win);
                    if (r.w > 0 and r.h > 0) clients.setFloatRect(win, r);
                    clients.setFloating(win, false);
                } else {
                    const existing = clients.floatRect(win) orelse model.Rect{};
                    if (existing.w == 0 or existing.h == 0) {
                        const wa = workAreaForWindow(conn, screen, clients, monitors, win);
                        clients.setFloatRect(win, defaultFloatRect(wa));
                    }
                    clients.setFloating(win, true);
                }
                applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
            }
            return false;
        },
        .toggle_split => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                _ = wsLayout(current_desktop.*).tree.toggleSplit(focused.*);
                applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
            }
            return false;
        },
        .swap_left, .swap_right, .swap_up, .swap_down => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                const dir: logic.layout.Dir = switch (action.kind) {
                    .swap_left => .left,
                    .swap_right => .right,
                    .swap_up => .up,
                    else => .down,
                };
                const wa = workAreaForMonitor(conn, screen, clients, primaryMonitorRect(monitors, screen));
                const l = wsLayout(current_desktop.*);
                var tiled_buf: [256]u32 = undefined;
                const tn = collectTiledForDesktop(clients, current_desktop.*, &tiled_buf);
                syncTreeMembers(&l.tree, tiled_buf[0..tn], wa, effectiveInnerGap(), g_config.dwindle_ratio, g_config.dwindle_smart_split, focused.*);
                var placements = l.tree.collectDwindlePlacements(wa, .{ .inner = effectiveInnerGap(), .outer = 0 }, layoutBorderWidth(), std.heap.page_allocator) catch return false;
                defer placements.deinit();
                var entries: [256]logic.layout.RectEntry = undefined;
                var en: usize = 0;
                for (placements.slice()) |pl| {
                    if (en < entries.len) {
                        entries[en] = .{ .window = pl.window, .rect = pl.rect };
                        en += 1;
                    }
                }
                if (logic.layout.directionalNeighbor(entries[0..en], focused.*, dir)) |target| {
                    _ = l.tree.swapWindows(focused.*, target);
                    applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
                }
            }
            return false;
        },
        .resize_split_left, .resize_split_right, .resize_split_up, .resize_split_down => {
            if (isActionTarget(clients, focused.*, current_desktop.*)) {
                const dir: logic.layout.Dir = switch (action.kind) {
                    .resize_split_left => .left,
                    .resize_split_right => .right,
                    .resize_split_up => .up,
                    else => .down,
                };
                _ = wsLayout(current_desktop.*).tree.resizeSplit(focused.*, dir, 0.05);
                applyWorkspaceLayout(conn, screen, clients, monitors, current_desktop.*, focused.*);
            }
            return false;
        },
        .scratchpad_toggle => {
            if (g_scratchpad_win != 0 and clients.contains(g_scratchpad_win)) {
                const st = clients.state(g_scratchpad_win) orelse model.StateFlags{};
                if (st.hidden) {
                    clients.setDesktop(g_scratchpad_win, current_desktop.*);
                    setWindowDesktop(conn, g_scratchpad_win, current_desktop.*);
                    var nst = st;
                    nst.hidden = false;
                    applyWmState(conn, screen, clients, monitors, g_scratchpad_win, nst, true, focused.*);
                    const ft = focusWindow(conn, clients, current_desktop.*, focused.*, g_scratchpad_win);
                    if (ft != 0) {
                        raiseWindow(conn, clients, ft);
                        clients.mruBump(ft);
                        focused.* = ft;
                        publishActiveWindow(conn, screen.root, ft);
                    }
                } else {
                    var nst = st;
                    nst.hidden = true;
                    applyWmState(conn, screen, clients, monitors, g_scratchpad_win, nst, true, focused.*);
                    focused.* = clients.mruTopOnDesktopExcept(current_desktop.*, g_scratchpad_win) orelse 0;
                    const ft = focusWindow(conn, clients, current_desktop.*, g_scratchpad_win, focused.*);
                    if (ft != 0) {
                        raiseWindow(conn, clients, ft);
                        clients.mruBump(ft);
                        focused.* = ft;
                    }
                    publishActiveWindow(conn, screen.root, focused.*);
                }
                publishClientList(conn, screen.root, clients);
                _ = c.xcb_flush(conn);
                return false;
            }
            const win = focused.*;
            if (win == 0 or !clients.contains(win)) return false;
            g_scratchpad_win = win;
            const st = clients.state(win) orelse model.StateFlags{};
            var nst = st;
            nst.hidden = true;
            applyWmState(conn, screen, clients, monitors, win, nst, true, focused.*);
            focused.* = clients.mruTopOnDesktopExcept(current_desktop.*, win) orelse 0;
            const ft = focusWindow(conn, clients, current_desktop.*, win, focused.*);
            if (ft != 0) {
                raiseWindow(conn, clients, ft);
                clients.mruBump(ft);
                focused.* = ft;
            }
            publishActiveWindow(conn, screen.root, focused.*);
            publishClientList(conn, screen.root, clients);
            _ = c.xcb_flush(conn);
            return false;
        },
        .monitor_next, .monitor_prev, .move_to_monitor_next, .move_to_monitor_prev => {
            if (monitors.len < 2) return false;
            const win = focused.*;
            const ref = if (win != 0 and clients.contains(win)) getWindowRect(conn, if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win) else model.Rect{ .x = 0, .y = 0, .w = 1, .h = 1 };
            const cur_mon = monitorForRect(monitors, screen, ref);
            var idx: usize = 0;
            for (monitors.items[0..monitors.len], 0..) |m, mi| {
                if (m.x == cur_mon.x and m.y == cur_mon.y and m.w == cur_mon.w and m.h == cur_mon.h) { idx = mi; break; }
            }
            const delta: i32 = if (action.kind == .monitor_next or action.kind == .move_to_monitor_next) 1 else -1;
            const ni: usize = @intCast(@mod(@as(i32, @intCast(idx)) + delta + @as(i32, @intCast(monitors.len)), @as(i32, @intCast(monitors.len))));
            const target_mon = monitors.items[ni];
            if (action.kind == .monitor_next or action.kind == .monitor_prev) {
                var best: c.xcb_window_t = 0;
                // prefer MRU top overall; fall back to any matching client
                if (clients.mruTopOnDesktop(current_desktop.*)) |cand| {
                    const wr = getWindowRect(conn, if (clients.frameOf(cand)) |f| (if (f != 0) f else cand) else cand);
                    const wm = monitorForRect(monitors, screen, wr);
                    if (wm.x == target_mon.x and wm.y == target_mon.y and wm.w == target_mon.w and wm.h == target_mon.h) best = cand;
                }
                if (best == 0) {
                    for (clients.items[0..clients.len]) |mw| {
                        const st = clients.state(mw) orelse continue;
                        if (st.hidden or st.skip_focus) continue;
                        const d = clients.desktopOf(mw) orelse continue;
                        if (d != 0xFFFFFFFF and d != current_desktop.*) continue;
                        const wr = getWindowRect(conn, if (clients.frameOf(mw)) |f| (if (f != 0) f else mw) else mw);
                        const wm = monitorForRect(monitors, screen, wr);
                        if (wm.x == target_mon.x and wm.y == target_mon.y and wm.w == target_mon.w and wm.h == target_mon.h) { best = mw; break; }
                    }
                }
                if (best != 0) {
                    const focus_target = focusWindow(conn, clients, current_desktop.*, focused.*, best);
                    if (focus_target != 0) {
                        raiseWindow(conn, clients, focus_target);
                        clients.mruBump(focus_target);
                        focused.* = focus_target;
                        publishActiveWindow(conn, screen.root, focus_target);
                        publishClientList(conn, screen.root, clients);
                        _ = c.xcb_flush(conn);
                    }
                }
                return false;
            }
            if (win == 0 or !clients.contains(win)) return false;
            const wa = workAreaForMonitor(conn, screen, clients, target_mon);
            const frame = clients.frameOf(win) orelse 0;
            const old = getWindowRect(conn, if (frame != 0) frame else win);
            const nx = @as(i32, wa.x) + @divTrunc(@max(0, @as(i32, wa.w) - @as(i32, old.w)), 2);
            const ny = @as(i32, wa.y) + @divTrunc(@max(0, @as(i32, wa.h) - @as(i32, old.h)), 2);
            const new_x: i16 = @intCast(std.math.clamp(nx, std.math.minInt(i16), std.math.maxInt(i16)));
            const new_y: i16 = @intCast(std.math.clamp(ny, std.math.minInt(i16), std.math.maxInt(i16)));
            if (frame != 0) {
                const vals = [_]u32{ @bitCast(@as(i32, new_x)), @bitCast(@as(i32, new_y)) };
                _ = c.xcb_configure_window(conn, frame, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y, &vals);
            } else {
                const vals = [_]u32{ @bitCast(@as(i32, new_x)), @bitCast(@as(i32, new_y)) };
                _ = c.xcb_configure_window(conn, win, c.XCB_CONFIG_WINDOW_X | c.XCB_CONFIG_WINDOW_Y, &vals);
            }
            _ = c.xcb_flush(conn);
            return false;
        },
        .move_left, .move_right, .move_up, .move_down, .resize_left, .resize_right, .resize_up, .resize_down => {
            if (!isActionTarget(clients, focused.*, current_desktop.*)) return false;
            const win = focused.*;
            const st = clients.state(win) orelse return false;
            if (st.fullscreen or st.maximized_h or st.maximized_v) return false;
            const wa = workAreaForWindow(conn, screen, clients, monitors, win);
            var r = windowRect(conn, clients, win);
            const step: i32 = 32;
            switch (action.kind) {
                .move_left => r.x = @intCast(std.math.clamp(@as(i32, r.x) - step, std.math.minInt(i16), std.math.maxInt(i16))),
                .move_right => r.x = @intCast(std.math.clamp(@as(i32, r.x) + step, std.math.minInt(i16), std.math.maxInt(i16))),
                .move_up => r.y = @intCast(std.math.clamp(@as(i32, r.y) - step, std.math.minInt(i16), std.math.maxInt(i16))),
                .move_down => r.y = @intCast(std.math.clamp(@as(i32, r.y) + step, std.math.minInt(i16), std.math.maxInt(i16))),
                .resize_left => {
                    const nw = @max(@as(i32, 96), @as(i32, r.w) - step);
                    r.w = @intCast(@min(nw, @as(i32, std.math.maxInt(u16))));
                },
                .resize_right => {
                    const nw = @min(@as(i32, std.math.maxInt(u16)), @as(i32, r.w) + step);
                    r.w = @intCast(@max(@as(i32, 96), nw));
                },
                .resize_up => {
                    const nh = @max(@as(i32, 96), @as(i32, r.h) - step);
                    r.h = @intCast(@min(nh, @as(i32, std.math.maxInt(u16))));
                },
                .resize_down => {
                    const nh = @min(@as(i32, std.math.maxInt(u16)), @as(i32, r.h) + step);
                    r.h = @intCast(@max(@as(i32, 96), nh));
                },
                else => {},
            }
            r = logic.rescuesRect(wa, r);
            applyRectToClient(conn, clients, win, r, false);
            _ = c.xcb_flush(conn);
            return false;
        },
        .snap_left, .snap_right, .snap_top, .snap_bottom, .snap_max, .snap_cycle => {
            if (!isActionTarget(clients, focused.*, current_desktop.*)) return false;
            const win = focused.*;
            const st = clients.state(win) orelse return false;
            if (st.fullscreen) return false;
            const wa = workAreaForWindow(conn, screen, clients, monitors, win);
            const sg: i32 = @intCast(g_config.snap_gap);
            const sg_u: u32 = @intCast(sg);
            const wa2 = model.Rect{
                .x = @intCast(@as(i32, wa.x) + sg),
                .y = @intCast(@as(i32, wa.y) + sg),
                .w = if (wa.w > sg_u * 2) @intCast(wa.w - sg_u * 2) else wa.w,
                .h = if (wa.h > sg_u * 2) @intCast(wa.h - sg_u * 2) else wa.h,
            };
            var r = model.Rect{ .x = wa2.x, .y = wa2.y, .w = wa2.w, .h = wa2.h };
            const cur = windowRect(conn, clients, win);
            const left = model.Rect{ .x = wa2.x, .y = wa2.y, .w = wa2.w / 2, .h = wa2.h };
            const right = model.Rect{ .x = @intCast(@as(i32, wa2.x) + @as(i32, @intCast(wa2.w / 2))), .y = wa2.y, .w = wa2.w - (wa2.w / 2), .h = wa2.h };
            const maxr = model.Rect{ .x = wa2.x, .y = wa2.y, .w = wa2.w, .h = wa2.h };
            const top = model.Rect{ .x = wa2.x, .y = wa2.y, .w = wa2.w, .h = wa2.h / 2 };
            const bottom = model.Rect{ .x = wa2.x, .y = @intCast(@as(i32, wa2.y) + @as(i32, @intCast(wa2.h / 2))), .w = wa2.w, .h = wa2.h - (wa2.h / 2) };
            switch (action.kind) {
                .snap_left => { r = left; },
                .snap_right => { r = right; },
                .snap_top => { r = top; },
                .snap_bottom => { r = bottom; },
                .snap_max => { r = maxr; },
                .snap_cycle => {
                    if (cur.x == left.x and cur.y == left.y and cur.w == left.w and cur.h == left.h) {
                        r = right;
                    } else if (cur.x == right.x and cur.y == right.y and cur.w == right.w and cur.h == right.h) {
                        r = maxr;
                    } else {
                        r = left;
                    }
                },
                else => {},
            }
            var nst = st;
            nst.maximized_h = false;
            nst.maximized_v = false;
            applyRectToClient(conn, clients, win, r, false);
            clients.setState(win, nst);
            publishWindowState(conn, win, nst);
            drawTitle(conn, clients, win, frameBgColor(clients, win, focused.*));
            _ = c.xcb_flush(conn);
            return false;
        },
        .switch_ws => {
            const d: u32 = action.ws - 1;
            if (d < desktop_count.* and d != current_desktop.*) {
                if (focused.* != 0 and focused.* != screen.root) {
                    if (modalBlocker(clients, current_desktop.*, focused.*) != null) return false;
                    if (clients.state(focused.*)) |fst| { if (fst.modal) return false; }
                }
                focused.* = switchDesktop(conn, screen, clients, monitors, focused.*, d);
                current_desktop.* = d;
            }
            return false;
        },
        .ws_next, .ws_prev => {
            const count = desktop_count.*;
            if (count > 1) {
                const delta: i32 = if (action.kind == .ws_next) 1 else -1;
                const d = logic.wrapWorkspace(current_desktop.*, count, delta);
                if (d != current_desktop.*) {
                    if (focused.* != 0 and focused.* != screen.root) {
                    if (modalBlocker(clients, current_desktop.*, focused.*) != null) return false;
                    if (clients.state(focused.*)) |fst| { if (fst.modal) return false; }
                }
                    focused.* = switchDesktop(conn, screen, clients, monitors, focused.*, d);
                    current_desktop.* = d;
                }
            }
            return false;
        },
        .move_to_ws, .move_to_ws_next, .move_to_ws_prev => {
            const count = desktop_count.*;
            const d: u32 = switch (action.kind) {
                .move_to_ws => action.ws - 1,
                .move_to_ws_next => blk: {
                    if (count <= 1) return false;
                    break :blk logic.wrapWorkspace(current_desktop.*, count, 1);
                },
                .move_to_ws_prev => blk: {
                    if (count <= 1) return false;
                    break :blk logic.wrapWorkspace(current_desktop.*, count, -1);
                },
                else => unreachable,
            };
            if (d >= count) return false;
            const win = focused.*;
            if (win == 0 or win == screen.root or !clients.contains(win)) return false;
            const cur_d = clients.desktopOf(win) orelse current_desktop.*;
            if (cur_d == 0xFFFFFFFF) return false; // sticky (e.g. dock/desktop)
            clients.setDesktop(win, d);
            setWindowDesktop(conn, win, d);
            moveModalDescendantsToDesktop(conn, clients, win, d, current_desktop.*);
            if (d != current_desktop.*) {
                const target = if (clients.frameOf(win)) |f| (if (f != 0) f else win) else win;
                var st = clients.state(win) orelse model.StateFlags{};
                st.ignore_unmap = st.ignore_unmap +| 1;
                clients.setState(win, st);
                _ = c.xcb_unmap_window(conn, target);
                if (target != win) _ = c.xcb_unmap_window(conn, win);
                // focus next on current desktop
                focused.* = clients.mruTopOnDesktopExcept(current_desktop.*, win) orelse 0;
                const focus_target = focusWindow(conn, clients, current_desktop.*, win, focused.*);
                if (focus_target != 0) {
                    raiseWindow(conn, clients, focus_target);
                    clients.mruBump(focus_target);
                }
                focused.* = focus_target;
                publishActiveWindow(conn, screen.root, focus_target);
                publishClientList(conn, screen.root, clients);
                _ = c.xcb_flush(conn);
            }
            return false;
        },
    }
}

fn parseColor(s: []const u8) ?u32 {
    return logic.config.parseHexColor(s);
}

const max_config_bytes: usize = 256 * 1024;

const ConfigPath = struct {
    buf: [std.fs.max_path_bytes]u8 = [_]u8{0} ** std.fs.max_path_bytes,
    len: usize = 0,
    fn slice(self: *const ConfigPath) []const u8 { return self.buf[0..self.len]; }
};

fn configDir(buf: []u8) ?[]const u8 {
    if (std.c.getenv("XDG_CONFIG_HOME")) |p| {
        const xdg = std.mem.span(@as([*:0]const u8, @ptrCast(p)));
        if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}/allinwm", .{xdg}) catch null;
    }
    if (std.c.getenv("HOME")) |p| {
        const home = std.mem.span(@as([*:0]const u8, @ptrCast(p)));
        return std.fmt.bufPrint(buf, "{s}/.config/allinwm", .{home}) catch null;
    }
    return null;
}

fn joinPath(out: []u8, dir: []const u8, name: []const u8) ?[]const u8 {
    return std.fmt.bufPrint(out, "{s}/{s}", .{ dir, name }) catch null;
}

fn fileExists(path: []const u8) bool {
    var path_z: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= path_z.len) return false;
    @memcpy(path_z[0..path.len], path);
    path_z[path.len] = 0;
    const f = c.fopen(@ptrCast(path_z[0..path.len :0].ptr), "r") orelse return false;
    _ = c.fclose(f);
    return true;
}

fn readConfigFile(path: []const u8, buf: []u8) ?[]const u8 {
    const file = std.fs.openFileAbsolute(path, .{}) catch return null;
    defer file.close();
    const st = file.stat() catch return null;
    if (st.size > max_config_bytes) return null;
    const n = file.readAll(buf[0..@intCast(@min(st.size, buf.len))]) catch return null;
    return buf[0..n];
}

fn parseTomlFileInto(
    out: *logic.config.ParsedConfig,
    path: []const u8,
    depth: usize,
    seen_paths: *[logic.config.max_includes][std.fs.max_path_bytes]u8,
    seen_lens: *[logic.config.max_includes]usize,
    seen_count: *usize,
) bool {
    if (depth > logic.config.max_include_depth) {
        std.log.err("config include depth exceeded (max {d}): {s}", .{ logic.config.max_include_depth, path });
        return false;
    }

    // realpath for cycle detection
    var rp_buf: [std.fs.max_path_bytes]u8 = undefined;
    var path_z: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= path_z.len) {
        std.log.err("config: path too long: {s}", .{path});
        return false;
    }
    @memcpy(path_z[0..path.len], path);
    path_z[path.len] = 0;
    const rp_ptr = c.realpath(@ptrCast(path_z[0..path.len :0].ptr), @ptrCast(&rp_buf)) orelse {
        std.log.err("config: failed to resolve path: {s}", .{path});
        return false;
    };
    const rp: []const u8 = std.mem.span(@as([*:0]const u8, @ptrCast(rp_ptr)));
    for (seen_paths[0..seen_count.*], 0..) |*sp, i| {
        const prev = sp[0..seen_lens.*[i]];
        if (std.mem.eql(u8, prev, rp)) {
            std.log.err("config: circular include detected: {s}", .{path});
            return false;
        }
    }
    if (seen_count.* >= logic.config.max_includes) {
        std.log.err("config: too many included files (max {d})", .{logic.config.max_includes});
        return false;
    }
    @memcpy(seen_paths[seen_count.*][0..rp.len], rp);
    seen_lens.*[seen_count.*] = rp.len;
    seen_count.* += 1;

    var fbuf: [max_config_bytes]u8 = undefined;
    var path_z2: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= path_z2.len) {
        std.log.err("config: path too long: {s}", .{path});
        return false;
    }
    @memcpy(path_z2[0..path.len], path);
    path_z2[path.len] = 0;
    const f = c.fopen(@ptrCast(path_z2[0..path.len :0].ptr), "r") orelse {
        std.log.err("config: cannot open file: {s}", .{path});
        return false;
    };
    defer _ = c.fclose(f);
    const raw_n = c.fread(&fbuf, 1, fbuf.len, f);
    if (raw_n == 0) {
        // empty file is valid TOML
    }
    const n: usize = @intCast(raw_n);
    if (n >= fbuf.len) {
        var extra: [1]u8 = undefined;
        if (c.fread(&extra, 1, 1, f) > 0) {
            std.log.err("config: file exceeds 256 KiB limit: {s}", .{path});
            return false;
        }
    }
    const source = fbuf[0..n];

    var diag: logic.toml.Diagnostic = .{};
    var doc = logic.toml.parse(std.heap.page_allocator, source, path, &diag) catch {
        std.log.err("config: {s}:{d}:{d}: {s}", .{ diag.file_path, diag.line orelse 0, diag.col orelse 0, diag.message });
        return false;
    };
    defer doc.deinit();

    logic.config.applyTomlDocument(&doc, out, path, &diag) catch {
        std.log.err("config: {s}:{d}:{d}: {s}", .{ diag.file_path, diag.line orelse 0, diag.col orelse 0, diag.message });
        return false;
    };


    // Process includes declared in this document.
    if (doc.root.getArray("includes")) |arr| {
        const dir_path = std.fs.path.dirname(path) orelse ".";
        for (arr.items) |it| {
            const inc_name = it.asString() orelse continue;
            var inc_path_buf: [std.fs.max_path_bytes]u8 = undefined;
            const inc_path = std.fmt.bufPrint(&inc_path_buf, "{s}/{s}", .{ dir_path, inc_name }) catch {
                std.log.err("config: include path too long: {s}", .{inc_name});
                return false;
            };
            if (!parseTomlFileInto(out, inc_path, depth + 1, seen_paths, seen_lens, seen_count)) return false;
        }
    }

    return true;
}

fn applyParsedToConfig(out: *Config, parsed: *const logic.config.ParsedConfig) bool {
    // commands (ParsedConfig.default() provides defaults)
    @memcpy(out.terminal[0..parsed.terminal.len], parsed.terminal.slice());
    out.terminal_len = parsed.terminal.len;
    @memcpy(out.launcher_cmd[0..parsed.launcher.len], parsed.launcher.slice());
    out.launcher_cmd_len = parsed.launcher.len;
    @memcpy(out.volume_up_cmd[0..parsed.volume_up.len], parsed.volume_up.slice());
    out.volume_up_cmd_len = parsed.volume_up.len;
    @memcpy(out.volume_down_cmd[0..parsed.volume_down.len], parsed.volume_down.slice());
    out.volume_down_cmd_len = parsed.volume_down.len;
    @memcpy(out.volume_mute_cmd[0..parsed.volume_mute.len], parsed.volume_mute.slice());
    out.volume_mute_cmd_len = parsed.volume_mute.len;
    @memcpy(out.brightness_up_cmd[0..parsed.brightness_up.len], parsed.brightness_up.slice());
    out.brightness_up_cmd_len = parsed.brightness_up.len;
    @memcpy(out.brightness_down_cmd[0..parsed.brightness_down.len], parsed.brightness_down.slice());
    out.brightness_down_cmd_len = parsed.brightness_down.len;

    out.desktops = parsed.desktops;
    out.focus_color = parsed.focus_color;
    out.normal_color = parsed.normal_color;
    out.focus_follows_mouse = parsed.focus_follows_mouse;
    out.mouse_wheel_desktop_switch = parsed.mouse_wheel_desktop_switch;
    out.border_width = parsed.border_width;
    out.gap = parsed.gap;
    out.inner_gap = parsed.gap;
    out.outer_gap = parsed.outer_gap;
    out.snap_gap = parsed.snap_gap;
    out.default_layout = switch (parsed.default_layout) {
        .dwindle => .dwindle,
        .monocle => .monocle,
        .floating => .floating,
    };
    out.dwindle_ratio = parsed.dwindle_ratio;
    out.dwindle_smart_split = parsed.dwindle_smart_split;
    out.monocle_gaps = parsed.monocle_gaps;
    out.monocle_borders = parsed.monocle_borders;

    out.rules_len = 0;
    for (parsed.rules[0..parsed.rule_count]) |r| {
        out.rules[out.rules_len] = r;
        out.rules_len += 1;
    }

    const maybe_mode = parsed.findModeConst("default");
    const mode = maybe_mode orelse return true;
    if (mode.binding_count == 0) {
        // No explicit [binds]: keep built-in defaults (already loaded in out).
        return true;
    }
    out.bindings_len = 0;
    for (mode.bindings[0..mode.binding_count]) |bd| {
        const action_name = bd.actionSlice();
        if (std.mem.startsWith(u8, action_name, "mode:")) {
            std.log.err("config: mode-switch bind not supported yet: {s}", .{action_name});
            return false;
        }
        const action = logic.actionFromName(action_name) orelse {
            std.log.err("config: unknown action in binds: {s}", .{action_name});
            return false;
        };
        const spec = logic.parseBindingSpec(bd.specSlice()) orelse {
            std.log.err("config: invalid bind spec for '{s}': {s}", .{ action_name, bd.specSlice() });
            return false;
        };
        if (out.bindings_len >= out.bindings.len) {
            std.log.err("config: too many bindings", .{});
            return false;
        }
        out.bindings[out.bindings_len] = .{ .action = action, .spec = spec };
        out.bindings_len += 1;
    }
    return true;
}

fn loadConfigInto(out: *Config) bool {
    out.* = .{};
    // defaults
    const def_term = "xterm -fa Monospace -fs 10";
    @memcpy(out.terminal[0..def_term.len], def_term);
    out.terminal_len = def_term.len;
    const def_launcher = "allinwm-menu";
    @memcpy(out.launcher_cmd[0..def_launcher.len], def_launcher);
    out.launcher_cmd_len = def_launcher.len;
    const def_vu = "pamixer -i 5";
    @memcpy(out.volume_up_cmd[0..def_vu.len], def_vu); out.volume_up_cmd_len = def_vu.len;
    const def_vd = "pamixer -d 5";
    @memcpy(out.volume_down_cmd[0..def_vd.len], def_vd); out.volume_down_cmd_len = def_vd.len;
    const def_vm = "pamixer -t";
    @memcpy(out.volume_mute_cmd[0..def_vm.len], def_vm); out.volume_mute_cmd_len = def_vm.len;
    const def_bu = "brightnessctl set +5%";
    @memcpy(out.brightness_up_cmd[0..def_bu.len], def_bu); out.brightness_up_cmd_len = def_bu.len;
    const def_bd = "brightnessctl set 5%-";
    @memcpy(out.brightness_down_cmd[0..def_bd.len], def_bd); out.brightness_down_cmd_len = def_bd.len;
    out.loadDefaultBindings();

    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = configDir(&dir_buf) orelse {
        setConfigStatus("ok: defaults (no config file)", false);
        return true;
    };

    var toml_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const toml_path = joinPath(&toml_path_buf, dir, "allinwm.toml") orelse {
        setConfigStatus("ok: defaults (no config file)", false);
        return true;
    };
    var legacy_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const legacy_path = joinPath(&legacy_path_buf, dir, "config") orelse {
        setConfigStatus("ok: defaults (no config file)", false);
        return true;
    };

    const has_toml = fileExists(toml_path);
    const has_legacy = fileExists(legacy_path);

    if (!has_toml) {
        if (has_legacy) {
            std.log.err("config: legacy flat config found at {s} but allinwm.toml is missing; migrate to {s}", .{ legacy_path, toml_path });
            setConfigStatus("error: legacy config found; migrate to allinwm.toml", true);
            g_config_error_count = 1;
            g_config_had_error = true;
            return false;
        }
        setConfigStatus("ok: defaults (no config file)", false);
        return true;
    }

    var parsed = logic.config.ParsedConfig.default();
    var seen_paths: [logic.config.max_includes][std.fs.max_path_bytes]u8 = undefined;
    var seen_lens: [logic.config.max_includes]usize = [_]usize{0} ** logic.config.max_includes;
    var seen_count: usize = 0;

    if (!parseTomlFileInto(&parsed, toml_path, 0, &seen_paths, &seen_lens, &seen_count)) {
        setConfigStatus("error: invalid config (kept defaults/previous)", true);
        g_config_error_count = @max(g_config_error_count, 1);
        g_config_had_error = true;
        return false;
    }

    var diag: logic.toml.Diagnostic = .{};
    logic.config.finalizeConfig(&parsed, toml_path, &diag) catch {
        std.log.err("config: {s}: {s}", .{ diag.file_path, diag.message });
        setConfigStatus("error: invalid config (kept defaults/previous)", true);
        g_config_error_count = @max(g_config_error_count, 1);
        g_config_had_error = true;
        return false;
    };

    if (!applyParsedToConfig(out, &parsed)) {
        setConfigStatus("error: invalid config (apply failed)", true);
        g_config_error_count = @max(g_config_error_count, 1);
        g_config_had_error = true;
        return false;
    }
    if (g_config_error_count == 0) {
        setConfigStatus("ok: config loaded", false);
    } else {
        finalizeConfigStatus(true);
    }
    return true;
}

fn loadConfig() void {
    g_config_error_count = 0;
    g_config_had_error = false;
    var next: Config = .{};
    if (loadConfigInto(&next)) {
        g_config = next;
    } else {
        // keep defaults (next was initialized with defaults in loadConfigInto, but may be partial on failure)
        g_config = .{};
        g_config.loadDefaultBindings();
        // restore default command values
        const def_term = "xterm -fa Monospace -fs 10";
        @memcpy(g_config.terminal[0..def_term.len], def_term);
        g_config.terminal_len = def_term.len;
        const def_launcher = "allinwm-menu";
        @memcpy(g_config.launcher_cmd[0..def_launcher.len], def_launcher);
        g_config.launcher_cmd_len = def_launcher.len;
        const def_vu = "pamixer -i 5";
        @memcpy(g_config.volume_up_cmd[0..def_vu.len], def_vu); g_config.volume_up_cmd_len = def_vu.len;
        const def_vd = "pamixer -d 5";
        @memcpy(g_config.volume_down_cmd[0..def_vd.len], def_vd); g_config.volume_down_cmd_len = def_vd.len;
        const def_vm = "pamixer -t";
        @memcpy(g_config.volume_mute_cmd[0..def_vm.len], def_vm); g_config.volume_mute_cmd_len = def_vm.len;
        const def_bu = "brightnessctl set +5%";
        @memcpy(g_config.brightness_up_cmd[0..def_bu.len], def_bu); g_config.brightness_up_cmd_len = def_bu.len;
        const def_bd = "brightnessctl set 5%-";
        @memcpy(g_config.brightness_down_cmd[0..def_bd.len], def_bd); g_config.brightness_down_cmd_len = def_bd.len;
        // status was set by loadConfigInto
    }
    if (!g_layouts_initialized) {
        for (&g_ws_layouts) |*ws| ws.mode = g_config.default_layout;
        g_layouts_initialized = true;
    }
}

fn spawnTerminal() void {
    // shortcut: uses system()+shell; config is shell command by design.
    const cmd = g_config.terminalCmd();
    var buf: [300]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "{s} &", .{cmd}) catch {
        std.log.err("terminal command too long", .{});
        return;
    };
    var z: [301]u8 = undefined;
    @memcpy(z[0..line.len], line);
    z[line.len] = 0;
    const rc = c.system(@ptrCast(z[0..line.len :0].ptr));
    if (rc != 0) std.log.err("terminal launch failed (rc={d}): {s}", .{ rc, cmd });
}

fn spawnDetachedShellCommand(cmd: []const u8) bool {
    if (cmd.len == 0) return false;
    var buf: [300]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "{s} &", .{cmd}) catch {
        std.log.err("shell command too long", .{});
        return false;
    };
    var z: [301]u8 = undefined;
    @memcpy(z[0..line.len], line);
    z[line.len] = 0;
    const rc = c.system(@ptrCast(z[0..line.len :0].ptr));
    if (rc != 0) {
        std.log.err("shell command failed (rc={d})", .{rc});
        return false;
    }
    return true;
}

fn spawnSelfShell(arg: [*:0]const u8) void {
    var exe_buf: [4096]u8 = undefined;
    const n_raw = c.readlink("/proc/self/exe", &exe_buf, exe_buf.len - 1);
    if (n_raw <= 0) {
        std.log.warn("shell: could not resolve allinwm executable path", .{});
        return;
    }
    const n: usize = @intCast(n_raw);
    exe_buf[n] = 0;
    const pid = c.fork();
    if (pid < 0) {
        std.log.warn("shell: fork failed", .{});
        return;
    }
    if (pid == 0) {
        // Child: detach and double-fork so WM never needs to reap shell overlays.
        _ = c.setsid();
        const pid2 = c.fork();
        if (pid2 < 0) c._exit(127);
        if (pid2 > 0) c._exit(0);
        var argv = [_:null]?[*:0]const u8{
            @ptrCast(exe_buf[0..n :0].ptr),
            "shell",
            arg,
            null,
        };
        _ = c.execv(@ptrCast(exe_buf[0..n :0].ptr), @ptrCast(&argv));
        c._exit(127);
    }
    // Reap immediate child to avoid zombies.
    var status: c_int = 0;
    _ = c.waitpid(pid, &status, 0);
}

fn spawnShellActions() void {
    spawnSelfShell("--actions");
}

fn spawnShellHelp() void {
    spawnSelfShell("--help-overlay");
}

fn spawnShellSwitcher() void {
    spawnSelfShell("--switcher");
}

fn configureExtras(conn: *c.xcb_connection_t, clients: *const model.ClientList, target: c.xcb_window_t, e: *c.xcb_configure_request_event_t, allow_border: bool) void {
    var values: [3]u32 = undefined;
    var mask: u16 = 0;
    var i: usize = 0;
    // Values must stay in XCB_CONFIG_WINDOW_* ascending bit order.
    if (allow_border and (e.value_mask & c.XCB_CONFIG_WINDOW_BORDER_WIDTH) != 0) {
        mask |= c.XCB_CONFIG_WINDOW_BORDER_WIDTH;
        values[i] = e.border_width;
        i += 1;
    }
    if ((e.value_mask & c.XCB_CONFIG_WINDOW_SIBLING) != 0) {
        var sibling = e.sibling;
        var sibling_ok = false;
        if (sibling != 0 and sibling != c.XCB_NONE) {
            if (clients.frameOf(sibling)) |sf| {
                sibling = if (sf != 0) sf else sibling;
                sibling_ok = true;
            } else if (clients.findByFrame(sibling) != null) {
                sibling_ok = true; // already a managed frame
            }
        }
        if (sibling_ok) {
            mask |= c.XCB_CONFIG_WINDOW_SIBLING;
            values[i] = sibling;
            i += 1;
        }
        // else drop invalid sibling to avoid BadWindow/BadMatch.
    }
    if ((e.value_mask & c.XCB_CONFIG_WINDOW_STACK_MODE) != 0) {
        mask |= c.XCB_CONFIG_WINDOW_STACK_MODE;
        values[i] = e.stack_mode;
        i += 1;
    }
    if (mask != 0) _ = c.xcb_configure_window(conn, target, mask, &values);
}

fn configureWindow(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, clients: *model.ClientList, monitors: *const model.MonitorList, e: *c.xcb_configure_request_event_t) void {
    if (!clients.contains(e.window)) return;
    const st = clients.state(e.window) orelse return;
    const frame_opt = clients.frameOf(e.window);
    const framed = if (frame_opt) |f| f != 0 else false;
    const target: c.xcb_window_t = if (framed) frame_opt.? else e.window;

    if (isTiledState(st)) {
        configureExtras(conn, clients, target, e, false);
        if ((e.value_mask & c.XCB_CONFIG_WINDOW_STACK_MODE) != 0 and !st.fullscreen and !st.above) {
            const kind = classifyWindow(conn, e.window);
            if (kind == .normal or kind == .dialog) restackDockLayer(conn, clients);
        }
        return;
    }

    const current = windowRect(conn, clients, e.window);
    var outer = current;
    const req_x = (e.value_mask & c.XCB_CONFIG_WINDOW_X) != 0;
    const req_y = (e.value_mask & c.XCB_CONFIG_WINDOW_Y) != 0;
    const req_w = (e.value_mask & c.XCB_CONFIG_WINDOW_WIDTH) != 0;
    const req_h = (e.value_mask & c.XCB_CONFIG_WINDOW_HEIGHT) != 0;
    if (req_x) outer.x = e.x;
    if (req_y) outer.y = e.y;
    if (req_w) outer.w = e.width;
    if (req_h) outer.h = if (framed) frameHeight(e.height) else e.height;

    if (req_w or req_h) {
        const hints = getSizeHints(conn, e.window);
        if (framed) {
            const title_h: u16 = @intCast(TITLE_H);
            const avail_h: u16 = if (outer.h > title_h) outer.h - title_h else 1;
            const size = logic.applySizeHints(hints, @intCast(outer.w), @intCast(avail_h));
            outer.w = size.w;
            outer.h = frameHeight(size.h);
        } else {
            const size = logic.applySizeHints(hints, @intCast(outer.w), @intCast(outer.h));
            outer.w = size.w;
            outer.h = size.h;
        }
        const anchored = logic.applyGravity(current, outer.w, outer.h, hints.win_gravity);
        if (!req_x) outer.x = anchored.x;
        if (!req_y) outer.y = anchored.y;
    }

    var final = outer;
    if (!isWorkAreaExempt(conn, e.window)) {
        const mon = monitorForRect(monitors, screen, outer);
        const wa = workAreaForMonitor(conn, screen, clients, mon);
        final = logic.rescuesRect(wa, outer);
    }
    if (req_x or req_y or req_w or req_h) {
        applyRectToClient(conn, clients, e.window, final, false);
        if (clients.isFloating(e.window)) {
            clients.setFloatRect(e.window, final);
        } else if (clients.desktopOf(e.window)) |desk| {
            if (desk != 0xFFFFFFFF and wsLayoutMode(desk) == .floating) {
                clients.setFloatRect(e.window, final);
            }
        }
    }
    configureExtras(conn, clients, target, e, true);
    if ((e.value_mask & c.XCB_CONFIG_WINDOW_STACK_MODE) != 0 and !st.fullscreen and !st.above) {
        const kind = classifyWindow(conn, e.window);
        if (kind == .normal or kind == .dialog) restackDockLayer(conn, clients);
    }
}
