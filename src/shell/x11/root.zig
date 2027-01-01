const std = @import("std");
const shared = @import("shared");

const c = @cImport({
    @cInclude("xcb/xcb.h");
    @cInclude("xcb/xcb_keysyms.h");
    @cInclude("stdlib.h");
    @cInclude("string.h");
    @cInclude("time.h");
});

const Mode = enum { actions, help, switcher };

const max_title = 128;
const max_filter = 64;
const max_entries = 256;

const Entry = struct {
    window: c.xcb_window_t = 0,
    desktop: i64 = -2, // -2 missing, -1 sticky (0xFFFFFFFF)
    is_active: bool = false,
    is_hidden: bool = false,
    is_urgent: bool = false,
    title_len: usize = 0,
    title: [max_title]u8 = [_]u8{0} ** max_title,

    fn titleSlice(self: *const Entry) []const u8 {
        return self.title[0..self.title_len];
    }
};

const Atoms = struct {
    utf8_string: c.xcb_atom_t = 0,
    net_wm_name: c.xcb_atom_t = 0,
    wm_name: c.xcb_atom_t = c.XCB_ATOM_WM_NAME,
    net_client_list: c.xcb_atom_t = 0,
    net_client_list_stacking: c.xcb_atom_t = 0,
    net_number_of_desktops: c.xcb_atom_t = 0,
    net_current_desktop: c.xcb_atom_t = 0,
    net_desktop_names: c.xcb_atom_t = 0,
    net_active_window: c.xcb_atom_t = 0,
    net_wm_desktop: c.xcb_atom_t = 0,
    net_wm_state: c.xcb_atom_t = 0,
    net_wm_state_hidden: c.xcb_atom_t = 0,
    net_wm_state_demands_attention: c.xcb_atom_t = 0,
    net_close_window: c.xcb_atom_t = 0,
    net_wm_window_type: c.xcb_atom_t = 0,
    wm_protocols: c.xcb_atom_t = 0,
    wm_delete_window: c.xcb_atom_t = 0,
    allinwm_config_status: c.xcb_atom_t = 0,
};

pub fn run(mode_arg: ?[]const u8) !void {
    var mode: Mode = .help;
    if (mode_arg) |a| {
        if (std.mem.eql(u8, a, "--actions") or std.mem.eql(u8, a, "actions")) mode = .actions;
        if (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "--help-overlay") or std.mem.eql(u8, a, "help")) mode = .help;
        if (std.mem.eql(u8, a, "--switcher") or std.mem.eql(u8, a, "switcher") or std.mem.eql(u8, a, "--overview") or std.mem.eql(u8, a, "overview")) mode = .switcher;
    }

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

    const atoms = internAtoms(conn);

    // Watch root properties for switcher refresh (per-client mask; safe).
    if (mode == .switcher) {
        const root_mask = [_]u32{c.XCB_EVENT_MASK_PROPERTY_CHANGE};
        _ = c.xcb_change_window_attributes(conn, screen.*.root, c.XCB_CW_EVENT_MASK, &root_mask);
    }

    const screen_w: u16 = screen.*.width_in_pixels;
    const screen_h: u16 = screen.*.height_in_pixels;
    const win_w: u16 = switch (mode) {
        .switcher => @min(@as(u16, 860), if (screen_w > 120) screen_w - 120 else screen_w),
        else => @min(@as(u16, 760), if (screen_w > 80) screen_w - 80 else screen_w),
    };
    const win_h: u16 = switch (mode) {
        .switcher => @min(@as(u16, 520), if (screen_h > 120) screen_h - 120 else screen_h),
        else => @min(@as(u16, 480), if (screen_h > 80) screen_h - 80 else screen_h),
    };
    const x_i32 = std.math.clamp(@divTrunc(@as(i32, screen_w) - @as(i32, win_w), 2), @as(i32, std.math.minInt(i16)), @as(i32, std.math.maxInt(i16)));
    const y_i32 = std.math.clamp(@divTrunc(@as(i32, screen_h) - @as(i32, win_h), 3), @as(i32, std.math.minInt(i16)), @as(i32, std.math.maxInt(i16)));
    const x: i16 = @intCast(x_i32);
    const y: i16 = @intCast(y_i32);

    const window = c.xcb_generate_id(conn);
    const events: u32 = c.XCB_EVENT_MASK_EXPOSURE | c.XCB_EVENT_MASK_KEY_PRESS | c.XCB_EVENT_MASK_BUTTON_PRESS | c.XCB_EVENT_MASK_STRUCTURE_NOTIFY;
    // Value list MUST follow XCB_CW_* bit order: BACK_PIXEL, BORDER_PIXEL, ..., OVERRIDE_REDIRECT, ..., EVENT_MASK, ...
    const cw_mask: u32 = c.XCB_CW_BACK_PIXEL | c.XCB_CW_OVERRIDE_REDIRECT | c.XCB_CW_EVENT_MASK;
    const vals = [_]u32{ 0x1f2328, 1, events };
    const create_cookie = c.xcb_create_window_checked(
        conn,
        c.XCB_COPY_FROM_PARENT,
        window,
        screen.*.root,
        x,
        y,
        win_w,
        win_h,
        0,
        c.XCB_WINDOW_CLASS_INPUT_OUTPUT,
        screen.*.root_visual,
        cw_mask,
        &vals,
    );
    if (c.xcb_request_check(conn, create_cookie)) |err| {
        c.free(err);
        std.log.err("shell: failed to create overlay window", .{});
        return error.WindowCreationFailed;
    }

    // WM_DELETE_WINDOW protocol.
    var protocols = [_]c.xcb_atom_t{atoms.wm_delete_window};
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, window, atoms.wm_protocols, c.XCB_ATOM_ATOM, 32, 1, &protocols);

    const title = switch (mode) {
        .actions => "allinwm actions",
        .help => "allinwm shortcuts",
        .switcher => "allinwm switcher",
    };
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, window, c.XCB_ATOM_WM_NAME, c.XCB_ATOM_STRING, 8, @intCast(title.len), title.ptr);
    _ = c.xcb_change_property(conn, c.XCB_PROP_MODE_REPLACE, window, atoms.net_wm_name, atoms.utf8_string, 8, @intCast(title.len), title.ptr);

    const font = c.xcb_generate_id(conn);
    var font_loaded = false;
    const font_names = [_][:0]const u8{
        "-misc-fixed-medium-r-normal--13-120-75-75-c-70-iso10646-1",
        "-*-fixed-medium-r-normal-*-13-*-*-*-*-*-iso10646-1",
        "6x13",
        "7x13",
        "9x15",
        "fixed",
    };
    for (font_names) |font_name| {
        const font_cookie = c.xcb_open_font_checked(conn, font, @intCast(font_name.len), font_name.ptr);
        if (c.xcb_request_check(conn, font_cookie)) |err| {
            c.free(err);
            continue;
        }
        font_loaded = true;
        break;
    }
    if (!font_loaded) {
        _ = c.xcb_destroy_window(conn, window);
        _ = c.xcb_flush(conn);
        std.log.err("shell: no usable text font found", .{});
        return error.NoFont;
    }

    const gc = c.xcb_generate_id(conn);
    var gc_vals: [4]u32 = undefined;
    var gc_n: usize = 0;
    gc_vals[gc_n] = 0xe6edf3; gc_n += 1; // FOREGROUND
    gc_vals[gc_n] = 0x1f2328; gc_n += 1; // BACKGROUND
    gc_vals[gc_n] = @intCast(font); gc_n += 1; // FONT
    gc_vals[gc_n] = 0; gc_n += 1; // GRAPHICS_EXPOSURES
    const gc_mask: u32 = @intCast(c.XCB_GC_FOREGROUND | c.XCB_GC_BACKGROUND | c.XCB_GC_FONT | c.XCB_GC_GRAPHICS_EXPOSURES);
    _ = c.xcb_create_gc(conn, gc, window, gc_mask, &gc_vals);

    _ = c.xcb_map_window(conn, window);
    _ = c.xcb_flush(conn);
    // Wait briefly for the overlay to become viewable before grabbing focus.
    var map_tries: usize = 0;
    while (map_tries < 20) : (map_tries += 1) {
        const ac = c.xcb_get_window_attributes(conn, window);
        if (c.xcb_get_window_attributes_reply(conn, ac, null)) |ar| {
            const viewable = ar.*.map_state == c.XCB_MAP_STATE_VIEWABLE;
            c.free(ar);
            if (viewable) break;
        }
        const delay = c.struct_timespec{ .tv_sec = 0, .tv_nsec = 10_000_000 };
        _ = c.nanosleep(&delay, null);
    }

    var restore_focus: c.xcb_window_t = 0;
    var restore_revert_to: u8 = c.XCB_INPUT_FOCUS_POINTER_ROOT;
    {
        const focus_cookie = c.xcb_get_input_focus(conn);
        if (c.xcb_get_input_focus_reply(conn, focus_cookie, null)) |focus_reply| {
            restore_focus = focus_reply.*.focus;
            restore_revert_to = focus_reply.*.revert_to;
            c.free(focus_reply);
        }
    }
    {
        const focus_cookie = c.xcb_set_input_focus_checked(conn, c.XCB_INPUT_FOCUS_POINTER_ROOT, window, c.XCB_CURRENT_TIME);
        if (c.xcb_request_check(conn, focus_cookie)) |err| c.free(err);
    }
    _ = c.xcb_configure_window(conn, window, c.XCB_CONFIG_WINDOW_STACK_MODE, &[_]u32{c.XCB_STACK_MODE_ABOVE});
    _ = c.xcb_flush(conn);

    // Grab keyboard so Escape/typing work even if focus races under the WM.
    // Retry briefly on ALREADY_GRABBED (common during focus transitions).
    var grabbed = false;
    var grab_attempt: usize = 0;
    while (grab_attempt < 10) : (grab_attempt += 1) {
        const grab_cookie = c.xcb_grab_keyboard(conn, 0, window, c.XCB_CURRENT_TIME, c.XCB_GRAB_MODE_ASYNC, c.XCB_GRAB_MODE_ASYNC);
        if (c.xcb_grab_keyboard_reply(conn, grab_cookie, null)) |grab_reply| {
            defer c.free(grab_reply);
            if (grab_reply.*.status == c.XCB_GRAB_STATUS_SUCCESS) {
                grabbed = true;
                break;
            }
            if (grab_reply.*.status != c.XCB_GRAB_STATUS_ALREADY_GRABBED) {
                std.log.warn("shell: keyboard grab failed (status={d})", .{grab_reply.*.status});
                break;
            }
        } else {
            std.log.warn("shell: keyboard grab reply missing", .{});
            break;
        }
        // brief backoff via a round-trip and 10ms sleep
        _ = c.xcb_flush(conn);
        const delay = c.struct_timespec{ .tv_sec = 0, .tv_nsec = 10_000_000 };
        _ = c.nanosleep(&delay, null);
    }
    if (!grabbed) {
        std.log.warn("shell: could not grab keyboard; closing overlay", .{});
        if (restore_focus != 0 and restore_focus != window and restore_focus != c.XCB_INPUT_FOCUS_POINTER_ROOT) {
            const focus_cookie = c.xcb_set_input_focus_checked(conn, restore_revert_to, restore_focus, c.XCB_CURRENT_TIME);
            if (c.xcb_request_check(conn, focus_cookie)) |err| c.free(err);
        }
        _ = c.xcb_free_gc(conn, gc);
        if (font_loaded) _ = c.xcb_close_font(conn, font);
        _ = c.xcb_destroy_window(conn, window);
        _ = c.xcb_flush(conn);
        return error.KeyboardGrabFailed;
    }

    const keysyms = c.xcb_key_symbols_alloc(conn);
    defer c.xcb_key_symbols_free(keysyms);

    var entries: [max_entries]Entry = undefined;
    var entry_count: usize = 0;
    var selected: usize = 0;
    var filter_len: usize = 0;
    var filter: [max_filter]u8 = [_]u8{0} ** max_filter;

    if (mode == .switcher) {
        entry_count = refreshEntries(conn, screen.*.root, &atoms, &entries);
        subscribeClientProperties(conn, &entries, entry_count);
        selected = initialSelection(&entries, entry_count);
    }

    var dirty = true;
    var activated = false;
    while (true) {
        if (dirty) {
            draw(conn, window, gc, win_w, win_h, mode, &atoms, screen.*.root, &entries, entry_count, selected, filter[0..filter_len]);
            dirty = false;
        }
        const ev = c.xcb_wait_for_event(conn) orelse {
            if (c.xcb_connection_has_error(conn) != 0) return error.ConnectionLost;
            break;
        };
        defer c.free(ev);
        const etype = ev.*.response_type & 0x7f;
        switch (etype) {
            c.XCB_EXPOSE => {
                dirty = true;
            },
            c.XCB_KEY_PRESS => {
                const kp: *c.xcb_key_press_event_t = @ptrCast(@alignCast(ev));
                const ks = keysymOf(keysyms, kp.detail, kp.state);
                if (ks == 0xff1b) break; // Escape
                if (mode == .switcher) {
                    if (handleSwitcherKey(conn, screen.*.root, &atoms, ks, kp.state, &entries, &entry_count, &selected, &filter, &filter_len)) {
                        activated = true;
                        break;
                    }
                    dirty = true;
                } else {
                    if (ks == 'q' or ks == 'Q' or ks == 0xff0d or ks == 0x20) break; // q / Enter / Space
                }
            },
            c.XCB_BUTTON_PRESS => {
                if (mode != .switcher) break;
                // Click does not activate (keep simple); ignore.
            },
            c.XCB_CLIENT_MESSAGE => {
                const cm: *c.xcb_client_message_event_t = @ptrCast(@alignCast(ev));
                if (cm.type == atoms.wm_protocols and cm.format == 32 and atoms.wm_delete_window != 0 and cm.data.data32[0] == atoms.wm_delete_window) break;
            },
            c.XCB_PROPERTY_NOTIFY => {
                if (mode == .switcher) {
                    const pn: *c.xcb_property_notify_event_t = @ptrCast(@alignCast(ev));
                    const is_root = pn.window == screen.*.root and isSwitcherRootProperty(&atoms, pn.atom);
                    const is_client = pn.window != screen.*.root and isSwitcherClientProperty(&atoms, pn.atom);
                    if (is_root or is_client) {
                        const prev_window = if (selected < entry_count) entries[selected].window else 0;
                        const prev_selected = selected;
                        entry_count = refreshEntries(conn, screen.*.root, &atoms, &entries);
                        if (is_root and (pn.atom == atoms.net_client_list or pn.atom == atoms.net_client_list_stacking)) {
                            subscribeClientProperties(conn, &entries, entry_count);
                        }
                        if (prev_window != 0) {
                            if (indexOfWindow(&entries, entry_count, prev_window)) |idx| {
                                selected = idx;
                            } else if (entry_count > 0) {
                                selected = @min(prev_selected, entry_count - 1);
                            } else {
                                selected = 0;
                            }
                        } else if (entry_count > 0) {
                            selected = @min(prev_selected, entry_count - 1);
                        } else {
                            selected = 0;
                        }
                        clampSelection(&entries, entry_count, filter[0..filter_len], &selected);
                        dirty = true;
                    }
                }
            },
            c.XCB_DESTROY_NOTIFY, c.XCB_UNMAP_NOTIFY => break,
            else => {},
        }
    }

    _ = c.xcb_ungrab_keyboard(conn, c.XCB_CURRENT_TIME);
    if (!activated and restore_focus != 0 and restore_focus != window and restore_focus != c.XCB_INPUT_FOCUS_POINTER_ROOT) {
        const focus_cookie = c.xcb_set_input_focus_checked(conn, restore_revert_to, restore_focus, c.XCB_CURRENT_TIME);
        if (c.xcb_request_check(conn, focus_cookie)) |err| c.free(err);
    }
    _ = c.xcb_free_gc(conn, gc);
    if (font_loaded) _ = c.xcb_close_font(conn, font);
    _ = c.xcb_destroy_window(conn, window);
    _ = c.xcb_flush(conn);
}

fn internAtom(conn: *c.xcb_connection_t, name: [:0]const u8) c.xcb_atom_t {
    const cookie = c.xcb_intern_atom(conn, 0, @intCast(name.len), name.ptr);
    const reply = c.xcb_intern_atom_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer c.free(reply);
    return reply.*.atom;
}

fn internAtoms(conn: *c.xcb_connection_t) Atoms {
    var a: Atoms = .{};
    a.utf8_string = internAtom(conn, shared.atoms.utf8_string);
    a.net_wm_name = internAtom(conn, shared.atoms.net_wm_name);
    a.net_client_list = internAtom(conn, shared.atoms.net_client_list);
    a.net_client_list_stacking = internAtom(conn, shared.atoms.net_client_list_stacking);
    a.net_number_of_desktops = internAtom(conn, shared.atoms.net_number_of_desktops);
    a.net_current_desktop = internAtom(conn, shared.atoms.net_current_desktop);
    a.net_desktop_names = internAtom(conn, shared.atoms.net_desktop_names);
    a.net_active_window = internAtom(conn, shared.atoms.net_active_window);
    a.net_wm_desktop = internAtom(conn, shared.atoms.net_wm_desktop);
    a.net_wm_state = internAtom(conn, shared.atoms.net_wm_state);
    a.net_wm_state_hidden = internAtom(conn, shared.atoms.net_wm_state_hidden);
    a.net_wm_state_demands_attention = internAtom(conn, shared.atoms.net_wm_state_demands_attention);
    a.net_close_window = internAtom(conn, shared.atoms.net_close_window);
    a.net_wm_window_type = internAtom(conn, shared.atoms.net_wm_window_type);
    a.wm_protocols = internAtom(conn, shared.atoms.wm_protocols);
    a.wm_delete_window = internAtom(conn, shared.atoms.wm_delete_window);
    a.allinwm_config_status = internAtom(conn, shared.atoms.allinwm_config_status);
    return a;
}

fn keysymOf(keysyms: ?*c.xcb_key_symbols_t, keycode: c.xcb_keycode_t, state: u16) c.xcb_keysym_t {
    const ks = keysyms orelse return 0;
    const group: c_int = @intCast((state >> 13) & 0x3);
    const base_col: c_int = group * 2;
    const caps_lock = (state & c.XCB_MOD_MASK_LOCK) != 0;
    var shifted = (state & c.XCB_MOD_MASK_SHIFT) != 0;
    if (caps_lock) {
        const base = c.xcb_key_symbols_get_keysym(ks, keycode, base_col);
        if ((base >= 'a' and base <= 'z') or (base >= 'A' and base <= 'Z')) {
            shifted = !shifted;
        }
    }
    var col: c_int = base_col + @as(c_int, if (shifted) 1 else 0);
    var sym = c.xcb_key_symbols_get_keysym(ks, keycode, col);
    if (sym == 0 and col != base_col) {
        col = base_col;
        sym = c.xcb_key_symbols_get_keysym(ks, keycode, col);
    }
    if (sym == 0 and col != 0) {
        sym = c.xcb_key_symbols_get_keysym(ks, keycode, 0);
    }
    return sym;
}

fn isSwitcherRootProperty(atoms: *const Atoms, atom: c.xcb_atom_t) bool {
    return atom == atoms.net_client_list or
        atom == atoms.net_client_list_stacking or
        atom == atoms.net_active_window or
        atom == atoms.net_current_desktop or
        atom == atoms.net_number_of_desktops or
        atom == atoms.net_desktop_names or
        atom == atoms.allinwm_config_status;
}

fn isSwitcherClientProperty(atoms: *const Atoms, atom: c.xcb_atom_t) bool {
    return atom == atoms.net_wm_name or
        atom == c.XCB_ATOM_WM_NAME or
        atom == atoms.net_wm_state or
        atom == atoms.net_wm_desktop or
        atom == c.XCB_ATOM_WM_HINTS;
}

fn subscribeClientProperties(conn: *c.xcb_connection_t, entries: []const Entry, count: usize) void {
    for (entries[0..count]) |e| {
        const mask = [_]u32{c.XCB_EVENT_MASK_PROPERTY_CHANGE};
        // unchecked: BadWindow races are harmless here and avoid per-window round-trips
        _ = c.xcb_change_window_attributes(conn, e.window, c.XCB_CW_EVENT_MASK, &mask);
    }
}

fn readWindowProperty(conn: *c.xcb_connection_t, window: c.xcb_window_t, prop: c.xcb_atom_t, prop_type: c.xcb_atom_t, long_len: u32) ?*c.xcb_get_property_reply_t {
    const cookie = c.xcb_get_property(conn, 0, window, prop, prop_type, 0, long_len);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return null;
    if (reply.*.format == 0) {
        c.free(reply);
        return null;
    }
    return reply;
}

fn readU32Property(conn: *c.xcb_connection_t, window: c.xcb_window_t, prop: c.xcb_atom_t, prop_type: c.xcb_atom_t) ?u32 {
    if (prop == 0 or prop_type == 0) return null;
    const reply = readWindowProperty(conn, window, prop, prop_type, 1) orelse return null;
    defer c.free(reply);
    if (reply.*.format != 32) return null;
    const len = c.xcb_get_property_value_length(reply);
    if (len < @sizeOf(u32)) return null;
    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
    var value: u32 = 0;
    @memcpy(std.mem.asBytes(&value), ptr[0..@sizeOf(u32)]);
    return value;
}

fn readI32Property(conn: *c.xcb_connection_t, window: c.xcb_window_t, prop: c.xcb_atom_t, prop_type: c.xcb_atom_t) ?i32 {
    const v = readU32Property(conn, window, prop, prop_type) orelse return null;
    return @bitCast(v);
}

fn readAtomListContains(conn: *c.xcb_connection_t, window: c.xcb_window_t, prop: c.xcb_atom_t, needle: c.xcb_atom_t) bool {
    if (prop == 0 or needle == 0) return false;
    var offset: u32 = 0;
    var pages: usize = 0;
    while (pages < 16) : (pages += 1) {
        const cookie = c.xcb_get_property(conn, 0, window, prop, c.XCB_ATOM_ATOM, offset, 64);
        const reply = c.xcb_get_property_reply(conn, cookie, null) orelse return false;
        defer c.free(reply);
        if (reply.*.format != 32) return false;
        const len = c.xcb_get_property_value_length(reply);
        if (len >= @sizeOf(c.xcb_atom_t)) {
            const count: usize = @intCast(@divTrunc(len, @as(c_int, @sizeOf(c.xcb_atom_t))));
            const ptr: [*]const c.xcb_atom_t = @ptrCast(@alignCast(c.xcb_get_property_value(reply)));
            for (0..count) |idx| {
                if (ptr[idx] == needle) return true;
            }
        }
        if (reply.*.bytes_after == 0) return false;
        const step: u32 = @intCast(@divTrunc(len, @as(c_int, @sizeOf(c.xcb_atom_t))));
        if (step == 0) return false;
        offset += step;
    }
    return false;
}

fn readWindowList(conn: *c.xcb_connection_t, root: c.xcb_window_t, prop: c.xcb_atom_t, out: []c.xcb_window_t) usize {
    if (prop == 0) return 0;
    var count: usize = 0;
    var offset: u32 = 0;
    var pages: usize = 0;
    while (pages < 16 and count < out.len) : (pages += 1) {
        const cookie = c.xcb_get_property(conn, 0, root, prop, c.XCB_ATOM_WINDOW, offset, 4096);
        const reply = c.xcb_get_property_reply(conn, cookie, null) orelse return count;
        defer c.free(reply);
        if (reply.*.format != 32) return count;
        const len = c.xcb_get_property_value_length(reply);
        if (len >= @sizeOf(c.xcb_window_t)) {
            const n: usize = @intCast(@divTrunc(len, @as(c_int, @sizeOf(c.xcb_window_t))));
            const wins: [*]const c.xcb_window_t = @ptrCast(@alignCast(c.xcb_get_property_value(reply)));
            var idx: usize = 0;
            while (idx < n and count < out.len) : (idx += 1) {
                out[count] = wins[idx];
                count += 1;
            }
        }
        if (reply.*.bytes_after == 0) break;
        if (count >= out.len) break;
        const step: u32 = @intCast(@divTrunc(len, @as(c_int, @sizeOf(c.xcb_window_t))));
        if (step == 0) break;
        offset += step;
    }
    return count;
}

fn copyText(out: []u8, bytes: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < bytes.len) {
        const b = bytes[i];
        if (b == 0) break;
        if (b == '\n' or b == '\r' or b == '\t') {
            if (n >= out.len) break;
            out[n] = ' ';
            n += 1;
            i += 1;
            continue;
        }
        if (b < 0x80) {
            if (n >= out.len) break;
            out[n] = b;
            n += 1;
            i += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b) catch 1;
        if (i + seq_len > bytes.len) {
            if (n >= out.len) break;
            out[n] = '?';
            n += 1;
            i += 1;
            continue;
        }
        if (std.unicode.utf8Decode(bytes[i .. i + seq_len])) |_| {
            if (n + seq_len > out.len) break;
            @memcpy(out[n .. n + seq_len], bytes[i .. i + seq_len]);
            n += seq_len;
            i += seq_len;
        } else |_| {
            if (n >= out.len) break;
            out[n] = '?';
            n += 1;
            i += 1;
        }
    }
    // trim trailing spaces
    while (n > 0 and out[n - 1] == ' ') n -= 1;
    return n;
}

fn readWindowTitle(conn: *c.xcb_connection_t, window: c.xcb_window_t, atoms: *const Atoms, out: []u8) usize {
    // Prefer _NET_WM_NAME (UTF8)
    if (atoms.net_wm_name != 0 and atoms.utf8_string != 0) {
        if (readWindowProperty(conn, window, atoms.net_wm_name, atoms.utf8_string, 256)) |reply| {
            defer c.free(reply);
            if (reply.*.format == 8) {
                const len = c.xcb_get_property_value_length(reply);
                if (len > 0) {
                    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
                    const n: usize = @intCast(len);
                    const copied = copyText(out, ptr[0..n]);
                    if (copied > 0) return copied;
                }
            }
            // malformed/empty: fall through to WM_NAME
        }
    }
    // Fallback WM_NAME (accept UTF8_STRING or STRING; ignore COMPOUND_TEXT)
    const wm_name_cookie = c.xcb_get_property(conn, 0, window, c.XCB_ATOM_WM_NAME, c.XCB_GET_PROPERTY_TYPE_ANY, 0, 256);
    const reply = c.xcb_get_property_reply(conn, wm_name_cookie, null) orelse return 0;
    defer c.free(reply);
    if (reply.*.format != 8) return 0;
    const rtype = reply.*.type;
    const is_utf8 = (atoms.utf8_string != 0 and rtype == atoms.utf8_string);
    const is_string = (rtype == c.XCB_ATOM_STRING);
    if (!is_utf8 and !is_string) return 0;
    const len = c.xcb_get_property_value_length(reply);
    if (len <= 0) return 0;
    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
    const n: usize = @intCast(len);
    return copyText(out, ptr[0..n]);
}

fn desktopLabel(desktop: i64, current: i64, names: []const u8, buf: []u8) []const u8 {
    if (desktop == -1) return "*";
    if (desktop == -2) return "?";
    if (desktop < 0) return "?";
    const idx: usize = @intCast(desktop);
    // names is a NUL-separated list
    var pos: usize = 0;
    var cur_idx: usize = 0;
    while (pos < names.len) {
        const end = std.mem.indexOfScalarPos(u8, names, pos, 0) orelse names.len;
        if (cur_idx == idx) {
            const name = names[pos..end];
            if (name.len > 0) {
                var n = @min(name.len, buf.len);
                while (n > 0 and n < name.len and (name[n] & 0xC0) == 0x80) : (n -= 1) {}
                if (n > 0) @memcpy(buf[0..n], name[0..n]);
                return buf[0..n];
            }
            break;
        }
        cur_idx += 1;
        if (end >= names.len) break;
        pos = end + 1;
    }
    _ = current;
    return std.fmt.bufPrint(buf, "{d}", .{desktop + 1}) catch "?";
}

fn readRootDesktopNames(conn: *c.xcb_connection_t, root: c.xcb_window_t, atoms: *const Atoms, out: []u8) usize {
    if (atoms.net_desktop_names == 0 or atoms.utf8_string == 0) return 0;
    const reply = readWindowProperty(conn, root, atoms.net_desktop_names, atoms.utf8_string, 1024) orelse return 0;
    defer c.free(reply);
    if (reply.*.format != 8) return 0;
    const len = c.xcb_get_property_value_length(reply);
    if (len <= 0) return 0;
    const n: usize = @min(out.len, @as(usize, @intCast(len)));
    const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
    @memcpy(out[0..n], ptr[0..n]);
    return n;
}

fn refreshEntries(conn: *c.xcb_connection_t, root: c.xcb_window_t, atoms: *const Atoms, out: *[max_entries]Entry) usize {
    var count: usize = 0;
    const active = readU32Property(conn, root, atoms.net_active_window, c.XCB_ATOM_WINDOW) orelse 0;

    // Prefer stacking list (bottom-to-top); keep the top-most slice.
    var wins_buf: [4096]c.xcb_window_t = undefined;
    var wins_len = readWindowList(conn, root, atoms.net_client_list_stacking, &wins_buf);
    if (wins_len == 0) wins_len = readWindowList(conn, root, atoms.net_client_list, &wins_buf);
    const keep = @min(wins_len, max_entries);
    const start = wins_len - keep;
    // Iterate in reverse so top-most/most-recent stacking appears first.
    var idx: usize = wins_len;
    while (idx > start and count < max_entries) {
        idx -= 1;
        const w = wins_buf[idx];
        if (w == 0) continue;
        var e: Entry = .{ .window = w, .desktop = -2, .is_active = (w == active) };
        if (readI32Property(conn, w, atoms.net_wm_desktop, c.XCB_ATOM_CARDINAL)) |desk| {
            e.desktop = desk;
        }
        e.is_hidden = readAtomListContains(conn, w, atoms.net_wm_state, atoms.net_wm_state_hidden);
        e.is_urgent = readAtomListContains(conn, w, atoms.net_wm_state, atoms.net_wm_state_demands_attention);
        if (!e.is_urgent) {
            if (readU32Property(conn, w, c.XCB_ATOM_WM_HINTS, c.XCB_ATOM_WM_HINTS)) |hints_flags| {
                e.is_urgent = (hints_flags & 0x100) != 0; // XUrgencyHint
            }
        }
        e.title_len = readWindowTitle(conn, w, atoms, &e.title);
        out[count] = e;
        count += 1;
    }
    return count;
}

fn entryMatchesFilter(entry: *const Entry, filter: []const u8) bool {
    if (filter.len == 0) return true;
    if (entry.title_len == 0) {
        // Match "(unnamed)" against filter too.
        return containsIgnoreCase("(unnamed window)", filter);
    }
    return containsIgnoreCase(entry.titleSlice(), filter);
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var ok = true;
        for (0..needle.len) |j| {
            if (lowerAscii(haystack[i + j]) != lowerAscii(needle[j])) {
                ok = false;
                break;
            }
        }
        if (ok) return true;
    }
    return false;
}

fn lowerAscii(ch: u8) u8 {
    if (ch >= 'A' and ch <= 'Z') return ch + ('a' - 'A');
    return ch;
}

fn filteredCount(entries: []const Entry, count: usize, filter: []const u8) usize {
    var n: usize = 0;
    for (entries[0..count]) |*e| {
        if (entryMatchesFilter(e, filter)) n += 1;
    }
    return n;
}

fn nthFiltered(entries: []const Entry, count: usize, filter: []const u8, nth: usize) ?usize {
    var n: usize = 0;
    for (entries[0..count], 0..) |*e, idx| {
        if (!entryMatchesFilter(e, filter)) continue;
        if (n == nth) return idx;
        n += 1;
    }
    return null;
}

fn indexOfWindow(entries: []const Entry, count: usize, window: c.xcb_window_t) ?usize {
    for (entries[0..count], 0..) |e, idx| {
        if (e.window == window) return idx;
    }
    return null;
}

fn initialSelection(entries: *const [max_entries]Entry, count: usize) usize {
    // Prefer active window, else first entry.
    for (0..count) |idx| {
        if (entries[idx].is_active) return idx;
    }
    return 0;
}

fn clampSelection(entries: *const [max_entries]Entry, count: usize, filter: []const u8, selected: *usize) void {
    if (count == 0) {
        selected.* = 0;
        return;
    }
    if (selected.* < count and entryMatchesFilter(&entries[selected.*], filter)) return;
    // Move to first filtered entry.
    if (nthFiltered(entries[0..count], count, filter, 0)) |idx| {
        selected.* = idx;
        return;
    }
    selected.* = 0;
}

fn moveSelection(entries: *const [max_entries]Entry, count: usize, filter: []const u8, selected: *usize, delta: i32) void {
    const total = filteredCount(entries[0..count], count, filter);
    if (total == 0) {
        selected.* = 0;
        return;
    }
    // Find current filtered position.
    var cur_pos: usize = 0;
    var found = false;
    var n: usize = 0;
    for (entries[0..count], 0..) |*e, idx| {
        if (!entryMatchesFilter(e, filter)) continue;
        if (idx == selected.*) {
            cur_pos = n;
            found = true;
            break;
        }
        n += 1;
    }
    if (!found) {
        if (nthFiltered(entries[0..count], count, filter, 0)) |idx| selected.* = idx;
        return;
    }
    const total_i: i32 = @intCast(total);
    var next: i32 = @as(i32, @intCast(cur_pos)) + delta;
    while (next < 0) next += total_i;
    while (next >= total_i) next -= total_i;
    if (nthFiltered(entries[0..count], count, filter, @intCast(next))) |idx| {
        selected.* = idx;
    }
}

fn sendActivateWindow(conn: *c.xcb_connection_t, root: c.xcb_window_t, atoms: *const Atoms, target: c.xcb_window_t) void {
    var ev: c.xcb_client_message_event_t = std.mem.zeroes(c.xcb_client_message_event_t);
    ev.response_type = c.XCB_CLIENT_MESSAGE;
    ev.format = 32;
    ev.sequence = 0;
    ev.window = target;
    ev.type = atoms.net_active_window;
    ev.data.data32[0] = 2; // source indication: pager
    ev.data.data32[1] = c.XCB_CURRENT_TIME;
    ev.data.data32[2] = 0;
    ev.data.data32[3] = 0;
    ev.data.data32[4] = 0;
    _ = c.xcb_send_event(
        conn,
        0,
        root,
        c.XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | c.XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY,
        @ptrCast(&ev),
    );
    _ = c.xcb_flush(conn);
}

fn handleSwitcherKey(
    conn: *c.xcb_connection_t,
    root: c.xcb_window_t,
    atoms: *const Atoms,
    keysym: c.xcb_keysym_t,
    state: u16,
    entries: *[max_entries]Entry,
    entry_count: *usize,
    selected: *usize,
    filter: *[max_filter]u8,
    filter_len: *usize,
) bool {
    const ctrl_or_alt = (state & (c.XCB_MOD_MASK_CONTROL | c.XCB_MOD_MASK_1 | c.XCB_MOD_MASK_4)) != 0;
    if (ctrl_or_alt) return false;
    switch (keysym) {
        0xff0d, 0xff8d => { // Return / KP_Enter
            if (nthFiltered(entries[0..entry_count.*], entry_count.*, filter[0..filter_len.*], 0) == null) return false;
            // Make sure selected is valid in filtered set.
            clampSelection(entries, entry_count.*, filter[0..filter_len.*], selected);
            if (selected.* < entry_count.* and entryMatchesFilter(&entries[selected.*], filter[0..filter_len.*])) {
                const target = entries[selected.*].window;
                const attr_cookie = c.xcb_get_window_attributes(conn, target);
                const attr = c.xcb_get_window_attributes_reply(conn, attr_cookie, null);
                if (attr == null) {
                    entry_count.* = refreshEntries(conn, root, atoms, entries);
                    clampSelection(entries, entry_count.*, filter[0..filter_len.*], selected);
                    return false;
                }
                std.c.free(attr);
                sendActivateWindow(conn, root, atoms, target);
                return true;
            }
            return false;
        },
        0xff52, 0xfe20 => { // Up / ISO_Left_Tab
            moveSelection(entries, entry_count.*, filter[0..filter_len.*], selected, -1);
            return false;
        },
        0xff54 => { // Down
            moveSelection(entries, entry_count.*, filter[0..filter_len.*], selected, 1);
            return false;
        },
        0xff09 => { // Tab (Shift+Tab fallback)
            const shifted = (state & c.XCB_MOD_MASK_SHIFT) != 0;
            moveSelection(entries, entry_count.*, filter[0..filter_len.*], selected, if (shifted) @as(i32, -1) else @as(i32, 1));
            return false;
        },
        0xff08 => { // BackSpace
            if (filter_len.* > 0) {
                filter_len.* -= 1;
                filter[filter_len.*] = 0;
                clampSelection(entries, entry_count.*, filter[0..filter_len.*], selected);
            }
            return false;
        },
        0xff15 => { // Sys_Req/Print etc - ignore
            return false;
        },
        else => {},
    }

    // Printable ASCII (basic latin). Keysym is already shift-resolved by keysymOf().
    // Non-ASCII keysyms are ignored to avoid corrupting the byte buffer/rendering.
    if (keysym >= 0x20 and keysym <= 0x7e) {
        const ch: u8 = @intCast(keysym);
        if (filter_len.* < max_filter) {
            filter[filter_len.*] = ch;
            filter_len.* += 1;
            if (nthFiltered(entries[0..entry_count.*], entry_count.*, filter[0..filter_len.*], 0)) |idx| {
                selected.* = idx;
            }
        }
        return false;
    }
    return false;
}

fn draw(
    conn: *c.xcb_connection_t,
    window: c.xcb_window_t,
    gc: c.xcb_gc_t,
    win_w: u16,
    win_h: u16,
    mode: Mode,
    atoms: *const Atoms,
    root: c.xcb_window_t,
    entries: *const [max_entries]Entry,
    entry_count: usize,
    selected: usize,
    filter: []const u8,
) void {
    _ = c.xcb_clear_area(conn, 0, window, 0, 0, win_w, win_h);

    // header bar
    const bar_mask: u32 = c.XCB_GC_FOREGROUND;
    const bar_vals = [_]u32{0x30363d};
    _ = c.xcb_change_gc(conn, gc, bar_mask, &bar_vals);
    const bar = c.xcb_rectangle_t{ .x = 0, .y = 0, .width = win_w, .height = 40 };
    _ = c.xcb_poly_fill_rectangle(conn, window, gc, 1, &bar);

    setFg(conn, gc, 0xe6edf3);
    const bg_hdr = [_]u32{0x30363d};
    _ = c.xcb_change_gc(conn, gc, c.XCB_GC_BACKGROUND, &bg_hdr);
    drawText(conn, window, gc, win_w, 18, 26, switch (mode) {
        .actions => "allinwm -- Quick Actions / Discoverability",
        .help => "allinwm -- Keyboard Shortcuts",
        .switcher => "allinwm -- Window Switcher / Overview",
    });
    drawText(conn, window, gc, win_w, 18, 56, "Esc close   Enter activate/select   Super+F1 shortcuts   Super+P switcher   Super+A actions");
    const bg_body = [_]u32{0x1f2328};
    _ = c.xcb_change_gc(conn, gc, c.XCB_GC_BACKGROUND, &bg_body);

    var y: i16 = 84;

    if (mode == .switcher) {
        drawSwitcher(conn, window, gc, win_w, win_h, atoms, root, entries, entry_count, selected, filter, &y);
    } else {
        var lines: [40][]const u8 = undefined;
        var status_buf: [128]u8 = undefined;
        const line_count = buildLines(mode, conn, root, atoms, &lines, &status_buf);
        for (lines[0..line_count]) |line| {
            if (line.len == 0) {
                y += 10;
                continue;
            }
            drawText(conn, window, gc, win_w, 22, y, line);
            y += 18;
            const win_h_i16: i16 = @intCast(@min(win_h, @as(u16, std.math.maxInt(i16))));
            if (y > win_h_i16 - 20) break;
        }
    }

    _ = c.xcb_flush(conn);
}

fn drawSwitcher(
    conn: *c.xcb_connection_t,
    window: c.xcb_window_t,
    gc: c.xcb_gc_t,
    win_w: u16,
    win_h: u16,
    atoms: *const Atoms,
    root: c.xcb_window_t,
    entries: *const [max_entries]Entry,
    entry_count: usize,
    selected: usize,
    filter: []const u8,
    y: *i16,
) void {
    var status_buf: [128]u8 = undefined;
    const status = readRootStatus(conn, root, atoms, &status_buf);

    var names_buf: [4096]u8 = undefined;
    const names_len = readRootDesktopNames(conn, root, atoms, &names_buf);
    const names = names_buf[0..names_len];

    const current_desktop_i32 = readI32Property(conn, root, atoms.net_current_desktop, c.XCB_ATOM_CARDINAL) orelse 0;
    const current_desktop: i64 = current_desktop_i32;

    // Filter line
    var filter_buf: [160]u8 = undefined;
    const filter_line = std.fmt.bufPrint(&filter_buf, "Filter: {s}_", .{filter}) catch "Filter:";
    setFg(conn, gc, 0x9cdcfe);
    drawText(conn, window, gc, win_w, 22, y.*, filter_line);
    y.* += 22;

    setFg(conn, gc, 0x8b949e);
    drawText(conn, window, gc, win_w, 22, y.*, status);
    y.* += 20;

    // Column header
    setFg(conn, gc, 0xd2a8ff);
    drawText(conn, window, gc, win_w, 22, y.*, "  Ws  State  Title");
    y.* += 18;

    const visible = filteredCount(entries[0..entry_count], entry_count, filter);
    if (visible == 0) {
        setFg(conn, gc, 0xffa657);
        if (entry_count == 0) {
            drawText(conn, window, gc, win_w, 22, y.*, "No managed windows reported by the WM (_NET_CLIENT_LIST is empty).");
        } else {
            drawText(conn, window, gc, win_w, 22, y.*, "No windows match this filter.");
        }
        y.* += 18;
        setFg(conn, gc, 0x8b949e);
        const win_h_i16: i16 = @intCast(@min(win_h, @as(u16, std.math.maxInt(i16))));
        const tip_y: i16 = @intCast(@max(@as(i32, y.*) + 8, @as(i32, win_h_i16) - 24));
        drawText(conn, window, gc, win_w, 22, tip_y, "Tip: open windows in the WM, then press Super+P. Up/Down select, Enter activates, Esc closes.");
        return;
    }

    // Render rows
    var shown: usize = 0;
    const avail_rows: usize = blk: {
        const win_h_i16: i16 = @intCast(@min(win_h, @as(u16, std.math.maxInt(i16))));
        const avail = @as(i32, win_h_i16) - @as(i32, y.*) - 30;
        if (avail <= 0) break :blk 0;
        break :blk @intCast(@divTrunc(avail, 18));
    };
    const max_rows: usize = if (visible > avail_rows and avail_rows > 0) avail_rows - 1 else avail_rows;

    var sel_fi: usize = 0;
    var have_sel_fi = false;
    {
        var fi: usize = 0;
        for (entries[0..entry_count], 0..) |*e, idx| {
            if (!entryMatchesFilter(e, filter)) continue;
            if (idx == selected) {
                sel_fi = fi;
                have_sel_fi = true;
                break;
            }
            fi += 1;
        }
    }
    const max_scroll = if (visible > max_rows) visible - max_rows else 0;
    const scroll: usize = if (max_rows == 0 or !have_sel_fi) 0 else @min(sel_fi -| (max_rows / 2), max_scroll);

    var fi2: usize = 0;
    for (entries[0..entry_count], 0..) |*e, idx| {
        if (!entryMatchesFilter(e, filter)) continue;
        if (fi2 < scroll) {
            fi2 += 1;
            continue;
        }
        if (shown >= max_rows) break;
        fi2 += 1;

        const is_selected = idx == selected;
        const marker: u8 = if (is_selected) '>' else ' ';

        var ws_buf: [16]u8 = undefined;
        const ws = desktopLabel(e.desktop, current_desktop, names, &ws_buf);

        var state_buf: [8]u8 = undefined;
        const state_str = makeStateString(e, &state_buf);

        var line_buf: [256]u8 = undefined;
        const title = if (e.title_len == 0) "(unnamed window)" else e.titleSlice();
        const line = std.fmt.bufPrint(&line_buf, "{c} [{s:>3}] {s:<6} {s}", .{ marker, ws, state_str, title }) catch continue;

        if (is_selected) {
            setFg(conn, gc, 0x7ee787);
        } else if (e.is_active) {
            setFg(conn, gc, 0xe6edf3);
        } else if (e.is_urgent) {
            setFg(conn, gc, 0xff7b72);
        } else if (e.is_hidden) {
            setFg(conn, gc, 0x8b949e);
        } else {
            setFg(conn, gc, 0xc9d1d9);
        }
        drawText(conn, window, gc, win_w, 22, y.*, line);
        y.* += 18;
        shown += 1;
    }

    if (shown < visible) {
        var more_buf: [64]u8 = undefined;
        const more = std.fmt.bufPrint(&more_buf, "  ... {d} more (type to filter)", .{visible - shown}) catch "  ... more";
        setFg(conn, gc, 0x8b949e);
        drawText(conn, window, gc, win_w, 22, y.*, more);
    }

    // Footer
    setFg(conn, gc, 0x8b949e);
    var footer_buf: [96]u8 = undefined;
    const footer = std.fmt.bufPrint(&footer_buf, "{d}/{d} windows shown", .{ shown, entry_count }) catch "";
    const win_w_i16: i16 = @intCast(@min(win_w, @as(u16, std.math.maxInt(i16))));
    const win_h_i16: i16 = @intCast(@min(win_h, @as(u16, std.math.maxInt(i16))));
    const footer_x: i16 = @max(@as(i16, 18), win_w_i16 - 190);
    const footer_y: i16 = @max(@as(i16, 18), win_h_i16 - 14);
    drawText(conn, window, gc, win_w, footer_x, footer_y, footer);
}

fn makeStateString(e: *const Entry, buf: []u8) []const u8 {
    var n: usize = 0;
    if (e.is_active and n < buf.len) {
        buf[n] = 'A';
        n += 1;
    }
    if (e.is_hidden and n < buf.len) {
        buf[n] = 'H';
        n += 1;
    }
    if (e.is_urgent and n < buf.len) {
        buf[n] = '!';
        n += 1;
    }
    if (n == 0) return "-";
    return buf[0..n];
}

fn setFg(conn: *c.xcb_connection_t, gc: c.xcb_gc_t, color: u32) void {
    const vals = [_]u32{color};
    _ = c.xcb_change_gc(conn, gc, c.XCB_GC_FOREGROUND, &vals);
}

fn buildLines(mode: Mode, conn: *c.xcb_connection_t, root: c.xcb_window_t, atoms: *const Atoms, out: *[40][]const u8, status_buf: *[128]u8) usize {
    var n: usize = 0;
    switch (mode) {
        .actions => {
            out[n] = "Common actions (configurable in ~/.config/allinwm/allinwm.toml):"; n += 1;
            out[n] = "  Super + Enter         terminal"; n += 1;
            out[n] = "  Super + D             launcher"; n += 1;
            out[n] = "  Super + A             this actions overlay"; n += 1;
            out[n] = "  Super + P             window switcher / overview"; n += 1;
            out[n] = "  Super + F1            shortcut help overlay"; n += 1;
            out[n] = "  Super + Shift + C     reload config"; n += 1;
            out[n] = "  Super + Q             close focused window"; n += 1;
            out[n] = "  Super + M             minimize focused window"; n += 1;
            out[n] = "  Super + Shift + M     maximize toggle"; n += 1;
            out[n] = "  Super + F             fullscreen"; n += 1;
            out[n] = "  Super + 1..9          switch workspace"; n += 1;
            out[n] = "  Super + Shift + 1..9  move window to workspace"; n += 1;
            out[n] = "  Super + Ctrl + Left/Right  switch workspace (prev/next)"; n += 1;
            out[n] = "  Super + Ctrl + Shift + Left/Right  move window to workspace (prev/next)"; n += 1;
            out[n] = "  Super + Shift + Q     quit window manager"; n += 1;
            out[n] = ""; n += 1;
            out[n] = "Status:"; n += 1;
            out[n] = readRootStatus(conn, root, atoms, status_buf); n += 1;
            out[n] = ""; n += 1;
            out[n] = "Notes:"; n += 1;
            out[n] = "  - Shell components are optional; the WM keeps running without them."; n += 1;
            out[n] = "  - Bindings are configurable under [binds] (e.g. terminal = \"Mod+Return\")."; n += 1;
        },
        .help => {
            out[n] = "Keyboard shortcuts (WM defaults / common):"; n += 1;
            out[n] = "  Super + Enter              open terminal"; n += 1;
            out[n] = "  Super + D                  launcher"; n += 1;
            out[n] = "  Super + A                  actions / discoverability overlay"; n += 1;
            out[n] = "  Super + P                  window switcher / overview (workspaces)"; n += 1;
            out[n] = "  Super + F1                 shortcut help overlay"; n += 1;
            out[n] = "  Super + Q                  close focused window"; n += 1;
            out[n] = "  Super + M                  minimize focused window"; n += 1;
            out[n] = "  Super + Shift + M          maximize toggle"; n += 1;
            out[n] = "  Super + F                  fullscreen"; n += 1;
            out[n] = "  Super + Tab                cycle windows (MRU)"; n += 1;
            out[n] = "  Super + Shift + Tab        cycle windows backward (MRU)"; n += 1;
            out[n] = "  Super + 1..9               switch workspace"; n += 1;
            out[n] = "  Super + Shift + 1..9       move window to workspace"; n += 1;
            out[n] = "  Super + Ctrl + Left/Right  switch workspace (prev/next)"; n += 1;
            out[n] = "  Super + Ctrl + Shift + Left/Right  move window to workspace (prev/next)"; n += 1;
            out[n] = "  Super + Shift + C          reload config"; n += 1;
            out[n] = "  Super + Shift + Q          quit window manager"; n += 1;
            out[n] = ""; n += 1;
            out[n] = "Tip: hold Super and left/right-drag to move/resize floating windows."; n += 1;
        },
        .switcher => {
            out[n] = "Window switcher"; n += 1;
        },
    }
    return n;
}

fn readRootStatus(conn: *c.xcb_connection_t, root: c.xcb_window_t, atoms: *const Atoms, out: *[128]u8) []const u8 {
    const desktop_count = readU32Property(conn, root, atoms.net_number_of_desktops, c.XCB_ATOM_CARDINAL);

    var cfg_buf: [96]u8 = undefined;
    var cfg_len: usize = 0;
    // Config status is an optional _ALLINWM_* root property (UTF8_STRING).
    if (atoms.allinwm_config_status != 0 and atoms.utf8_string != 0) {
        if (readWindowProperty(conn, root, atoms.allinwm_config_status, atoms.utf8_string, 96)) |reply| {
            defer c.free(reply);
            if (reply.*.format != 8) {
                const cfg_none = "(no WM config status)";
                if (desktop_count) |dc| {
                    return std.fmt.bufPrint(out, "desktops={d}  config={s}", .{ dc, cfg_none }) catch cfg_none;
                }
                return std.fmt.bufPrint(out, "desktops=?  config={s}", .{cfg_none}) catch cfg_none;
            }
            const len = c.xcb_get_property_value_length(reply);
            if (len > 0) {
                const ptr: [*]const u8 = @ptrCast(c.xcb_get_property_value(reply));
                cfg_len = @min(cfg_buf.len, @as(usize, @intCast(len)));
                @memcpy(cfg_buf[0..cfg_len], ptr[0..cfg_len]);
            }
        }
    }
    const cfg = if (cfg_len == 0) "(no WM config status)" else cfg_buf[0..cfg_len];

    if (desktop_count) |dc| {
        return std.fmt.bufPrint(out, "desktops={d}  config={s}", .{ dc, cfg }) catch cfg;
    }
    return std.fmt.bufPrint(out, "desktops=?  config={s}", .{cfg}) catch cfg;
}

fn drawText(conn: *c.xcb_connection_t, drawable: c.xcb_drawable_t, gc: c.xcb_gc_t, win_w: u16, x: i16, y: i16, text: []const u8) void {
    const avail_px: i32 = @as(i32, @intCast(win_w)) - @as(i32, x) - 12;
    const max_chars: usize = @intCast(@max(@as(i32, 8), @divTrunc(@max(avail_px, 56), 7)));
    var buf: [256]c.xcb_char2b_t = undefined;
    var out_len: usize = 0;
    var i: usize = 0;
    while (i < text.len and out_len < buf.len and out_len < max_chars) {
        const b = text[i];
        if (b < 0x20 or b == 0x7f) {
            i += 1;
            continue;
        }
        var cp: u21 = b;
        var seq_len: usize = 1;
        if (b < 0x80) {
            cp = b;
            seq_len = 1;
        } else {
            seq_len = std.unicode.utf8ByteSequenceLength(b) catch 1;
            if (i + seq_len > text.len) {
                cp = '?';
                seq_len = 1;
            } else {
                cp = std.unicode.utf8Decode(text[i .. i + seq_len]) catch '?';
            }
        }
        const code: u16 = if (cp <= 0xFFFF) @intCast(cp) else '?';
        buf[out_len] = .{ .byte1 = @intCast((code >> 8) & 0xff), .byte2 = @intCast(code & 0xff) };
        out_len += 1;
        i += seq_len;
    }
    if (out_len == 0) return;
    _ = c.xcb_image_text_16(conn, @intCast(out_len), drawable, gc, x, y, &buf);
}