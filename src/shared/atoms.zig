// X11 atom name strings shared by wm/comp. Constants only (no XCB state).

pub const wm_protocols = "WM_PROTOCOLS";
pub const wm_delete_window = "WM_DELETE_WINDOW";
pub const wm_take_focus = "WM_TAKE_FOCUS";
pub const wm_state = "WM_STATE";
pub const wm_hints = "WM_HINTS";
pub const wm_normal_hints = "WM_NORMAL_HINTS";
pub const wm_transient_for = "WM_TRANSIENT_FOR";
pub const net_supported = "_NET_SUPPORTED";
pub const net_wm_name = "_NET_WM_NAME";
pub const net_supporting_wm_check = "_NET_SUPPORTING_WM_CHECK";
pub const net_wm_window_type = "_NET_WM_WINDOW_TYPE";
pub const net_wm_window_type_dock = "_NET_WM_WINDOW_TYPE_DOCK";
pub const net_wm_window_type_desktop = "_NET_WM_WINDOW_TYPE_DESKTOP";
pub const net_wm_window_type_notification = "_NET_WM_WINDOW_TYPE_NOTIFICATION";
pub const net_wm_window_type_splash = "_NET_WM_WINDOW_TYPE_SPLASH";
pub const net_wm_window_type_dialog = "_NET_WM_WINDOW_TYPE_DIALOG";
pub const net_wm_window_type_toolbar = "_NET_WM_WINDOW_TYPE_TOOLBAR";
pub const net_wm_window_type_menu = "_NET_WM_WINDOW_TYPE_MENU";
pub const net_wm_window_type_utility = "_NET_WM_WINDOW_TYPE_UTILITY";
pub const net_wm_window_type_dropdown_menu = "_NET_WM_WINDOW_TYPE_DROPDOWN_MENU";
pub const net_wm_window_type_popup_menu = "_NET_WM_WINDOW_TYPE_POPUP_MENU";
pub const net_wm_window_type_tooltip = "_NET_WM_WINDOW_TYPE_TOOLTIP";
pub const net_wm_state = "_NET_WM_STATE";
pub const net_wm_state_maximized_vert = "_NET_WM_STATE_MAXIMIZED_VERT";
pub const net_wm_state_maximized_horz = "_NET_WM_STATE_MAXIMIZED_HORZ";
pub const net_wm_state_fullscreen = "_NET_WM_STATE_FULLSCREEN";
pub const net_wm_state_hidden = "_NET_WM_STATE_HIDDEN";
pub const net_wm_state_above = "_NET_WM_STATE_ABOVE";
pub const net_wm_state_below = "_NET_WM_STATE_BELOW";
pub const net_wm_state_modal = "_NET_WM_STATE_MODAL";
pub const net_wm_state_sticky = "_NET_WM_STATE_STICKY";
pub const net_wm_state_skip_taskbar = "_NET_WM_STATE_SKIP_TASKBAR";
pub const net_wm_state_skip_pager = "_NET_WM_STATE_SKIP_PAGER";
pub const net_wm_state_shaded = "_NET_WM_STATE_SHADED";
pub const net_wm_state_demands_attention = "_NET_WM_STATE_DEMANDS_ATTENTION";
pub const net_frame_extents = "_NET_FRAME_EXTENTS";
pub const net_wm_sync_request = "_NET_WM_SYNC_REQUEST";
pub const net_wm_sync_request_counter = "_NET_WM_SYNC_REQUEST_COUNTER";
pub const motif_wm_hints = "_MOTIF_WM_HINTS";
pub const gtk_frame_extents = "_GTK_FRAME_EXTENTS";
pub const allinwm_corner_radius = "_ALLINWM_CORNER_RADIUS";
pub const allinwm_blur = "_ALLINWM_BLUR";
pub const allinwm_anim_target = "_ALLINWM_ANIM_TARGET";
pub const allinwm_frame_client = "_ALLINWM_FRAME_CLIENT";
pub const net_wm_strut = "_NET_WM_STRUT";
pub const net_wm_strut_partial = "_NET_WM_STRUT_PARTIAL";
pub const net_workarea = "_NET_WORKAREA";
pub const net_number_of_desktops = "_NET_NUMBER_OF_DESKTOPS";
pub const net_current_desktop = "_NET_CURRENT_DESKTOP";
pub const net_desktop_names = "_NET_DESKTOP_NAMES";
pub const net_wm_desktop = "_NET_WM_DESKTOP";
pub const net_client_list = "_NET_CLIENT_LIST";
pub const net_client_list_stacking = "_NET_CLIENT_LIST_STACKING";
pub const net_active_window = "_NET_ACTIVE_WINDOW";
pub const net_close_window = "_NET_CLOSE_WINDOW";
pub const net_wm_moveresize = "_NET_WM_MOVERESIZE";
pub const net_moveresize_window = "_NET_MOVERESIZE_WINDOW";
pub const net_request_frame_extents = "_NET_REQUEST_FRAME_EXTENTS";
pub const net_wm_window_opacity = "_NET_WM_WINDOW_OPACITY";
pub const utf8_string = "UTF8_STRING";

// AllinWM shell/control protocol (v1, optional; X11-only).
pub const allinwm_ctl = "_ALLINWM_CTL";
pub const allinwm_config_status = "_ALLINWM_CONFIG_STATUS";
pub const allinwm_help = "_ALLINWM_HELP";

test "atom names are non-empty" {
    const std = @import("std");
    try std.testing.expect(wm_protocols.len > 0);
    try std.testing.expect(net_supported[0] == '_');
}

test "extended EWMH atom names are unique" {
    const std = @import("std");
    const names = [_][]const u8{
        net_wm_state_modal,      net_wm_state_sticky,       net_wm_state_skip_taskbar,
        net_wm_state_skip_pager, net_wm_state_shaded,       net_wm_state_below,
        net_frame_extents,       net_wm_window_type_toolbar, net_wm_window_type_utility,
        net_wm_window_type_menu, net_wm_window_type_dropdown_menu, net_wm_window_type_tooltip,
        wm_state,                wm_hints,                  wm_normal_hints,
    };
    for (names, 0..) |a, i| {
        try std.testing.expect(a.len > 0);
        for (names[i + 1 ..]) |b| try std.testing.expect(!std.mem.eql(u8, a, b));
    }
}
