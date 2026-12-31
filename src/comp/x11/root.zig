const std = @import("std");
const shared = @import("shared");
const model = @import("model");
const logic = @import("logic");

const c = @cImport({
    @cDefine("_FORTIFY_SOURCE", "0");
    @cInclude("xcb/xcb.h");
    @cInclude("xcb/composite.h");
    @cInclude("xcb/damage.h");
    @cInclude("xcb/xfixes.h");
    @cInclude("xcb/render.h");
    @cInclude("xcb/shape.h");
    @cInclude("xcb/dri3.h");
    @cInclude("xcb/present.h");
    @cInclude("stdlib.h");
    @cInclude("stdio.h");
    @cInclude("string.h");
    @cInclude("unistd.h");
    @cInclude("signal.h");
    @cInclude("sys/signalfd.h");
    @cInclude("sys/epoll.h");
    @cInclude("poll.h");
    @cInclude("fcntl.h");
    @cInclude("EGL/egl.h");
    @cInclude("EGL/eglext.h");
    @cInclude("GLES2/gl2.h");
    @cInclude("GLES2/gl2ext.h");
    @cInclude("drm/drm_fourcc.h");
});

pub const Error = error{
    ConnectFailed,
    NoScreen,
    CompositeMissing,
    DamageMissing,
    FixesMissing,
    RenderMissing,
    Dri3Missing,
    AnotherCompositorRunning,
    SelectionFailed,
    EglInitFailed,
    GlProgramFailed,
    ConnectionLost,
};

const Atoms = struct {
    wm_cm_s: c.xcb_atom_t = 0,
    net_wm_window_opacity: c.xcb_atom_t = 0,
    net_wm_window_type: c.xcb_atom_t = 0,
    net_wm_window_type_dock: c.xcb_atom_t = 0,
    net_wm_window_type_desktop: c.xcb_atom_t = 0,
    net_wm_state: c.xcb_atom_t = 0,
    net_wm_state_fullscreen: c.xcb_atom_t = 0,
    net_active_window: c.xcb_atom_t = 0,
    xrootpmap_id: c.xcb_atom_t = 0,
    allinwm_corner_radius: c.xcb_atom_t = 0,
    allinwm_blur: c.xcb_atom_t = 0,
    allinwm_anim_target: c.xcb_atom_t = 0,
    allinwm_config_status: c.xcb_atom_t = 0,
    allinwm_frame_client: c.xcb_atom_t = 0,
};

const WinAnim = struct {
    alpha: logic.Spring = .{ .value = 0, .target = 1 },
    scale: logic.Spring = .{ .value = 0.92, .target = 1 },
    closing: bool = false,
};

const drm_format_mod_linear: u64 = 0; // DRM_FORMAT_MOD_LINEAR
const drm_format_mod_invalid: u64 = 0x00ffffffffffffff; // DRM_FORMAT_MOD_INVALID

var g_owner_win: c.xcb_window_t = 0;
var g_has_dri3: bool = false;
var g_dri3_has_modifiers: bool = false;
var g_no_blur: bool = false;
var g_no_unredirect: bool = false;
var g_no_shadow: bool = false;
var g_no_animations: bool = false;
var g_no_round_corners: bool = false;
var g_corner_radius: f32 = 8.0;
var g_blur_fallback_logged: bool = false;
var g_blur_init_failed: bool = false;

var g_cli_no_blur: bool = false;
var g_cli_no_unredirect: bool = false;
var g_cli_no_shadow: bool = false;
var g_cli_no_animations: bool = false;
var g_cli_no_round_corners: bool = false;
var g_cli_corner_radius: f32 = 8.0;

fn configStatusText(cfg: logic.CompConfig) [128]u8 {
    var buf = [_]u8{0} ** 128;
    _ = std.fmt.bufPrintZ(&buf, "blur={d} shadow={d} animations={d} round_corners={d} unredirect={d} corner_radius={d:.2}", .{
        @as(u8, if (cfg.blur) 1 else 0),
        @as(u8, if (cfg.shadow) 1 else 0),
        @as(u8, if (cfg.animations) 1 else 0),
        @as(u8, if (cfg.round_corners) 1 else 0),
        @as(u8, if (cfg.unredirect) 1 else 0),
        cfg.corner_radius,
    }) catch {};
    return buf;
}

fn refreshWindowHints(conn: *c.xcb_connection_t, stack: *model.Stack, atoms: Atoms) void {
    for (stack.items[0..stack.len]) |*w| {
        updateWindowHints(conn, w, atoms);
        w.damaged = true;
    }
}

fn applyCompConfig(cfg: logic.CompConfig, conn: ?*c.xcb_connection_t, stack: ?*model.Stack, atoms: ?Atoms) void {
    g_no_blur = !cfg.blur or g_cli_no_blur;
    g_no_shadow = !cfg.shadow or g_cli_no_shadow;
    g_no_animations = !cfg.animations or g_cli_no_animations;
    g_no_round_corners = !cfg.round_corners or g_cli_no_round_corners;
    g_no_unredirect = !cfg.unredirect or g_cli_no_unredirect;
    g_corner_radius = if (g_cli_corner_radius != 8.0) g_cli_corner_radius else cfg.corner_radius;
    if (g_no_round_corners) g_corner_radius = 0.0;

    if (g_no_blur) {
        // allow clean re-init path later if blur is re-enabled
        // (resources are freed on disable/reinit failures; keep fail flag reset on explicit reload)
        g_blur_fallback_logged = false;
        g_blur_init_failed = false;
    } else {
        // explicit reload: allow a retry after prior failure
        g_blur_init_failed = false;
    }

    if (conn) |c_conn| {
        if (stack) |st| {
            if (atoms) |a| refreshWindowHints(c_conn, st, a);
        }
    }
}

fn loadCompConfigFile(path: [*:0]const u8) logic.CompConfig {
    var cfg: logic.CompConfig = .{};
    const file = c.fopen(path, "rb");
    if (file == null) return cfg;
    defer _ = c.fclose(file);

    var line_buf: [512]u8 = undefined;
    var line_len: usize = 0;
    var read_buf: [256]u8 = undefined;

    while (true) {
        const n = c.fread(&read_buf, 1, read_buf.len, file);
        if (n == 0) break;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const ch = read_buf[i];
            if (ch == '\n' or ch == '\r') {
                if (line_len > 0 or ch == '\n') {
                    const result = logic.applyConfigLine(&cfg, line_buf[0..line_len]);
                    switch (result) {
                        .invalid_value => std.log.warn("compositor config: invalid value: {s}", .{line_buf[0..line_len]}),
                        .unknown_key => std.log.warn("compositor config: unknown key: {s}", .{line_buf[0..line_len]}),
                        else => {},
                    }
                    line_len = 0;
                }
            } else if (line_len + 1 < line_buf.len) {
                line_buf[line_len] = ch;
                line_len += 1;
            }
        }
    }
    if (line_len > 0) {
        const result = logic.applyConfigLine(&cfg, line_buf[0..line_len]);
        switch (result) {
            .invalid_value => std.log.warn("compositor config: invalid value: {s}", .{line_buf[0..line_len]}),
            .unknown_key => std.log.warn("compositor config: unknown key: {s}", .{line_buf[0..line_len]}),
            else => {},
        }
    }
    return cfg;
}

fn loadCompConfig() struct { cfg: logic.CompConfig, path: [256]u8, used_default: bool } {
    var path_buf = [_]u8{0} ** 256;
    var used_default = false;

    if (c.getenv("XDG_CONFIG_HOME")) |xdg| {
        const xdg_span = std.mem.span(@as([*:0]const u8, @ptrCast(xdg)));
        _ = std.fmt.bufPrintZ(&path_buf, "{s}/allinwm/compositor.conf", .{xdg_span}) catch {};
    } else if (c.getenv("HOME")) |home| {
        const home_span = std.mem.span(@as([*:0]const u8, @ptrCast(home)));
        _ = std.fmt.bufPrintZ(&path_buf, "{s}/.config/allinwm/compositor.conf", .{home_span}) catch {};
    }

    // Check if chosen path exists; if XDG path was set but file missing, also try ~/.config fallback.
    var file = c.fopen(@ptrCast(&path_buf), "rb");
    if (file == null) {
        if (c.getenv("XDG_CONFIG_HOME") != null) {
            if (c.getenv("HOME")) |home| {
                var fallback = [_]u8{0} ** 256;
                const home_span = std.mem.span(@as([*:0]const u8, @ptrCast(home)));
                _ = std.fmt.bufPrintZ(&fallback, "{s}/.config/allinwm/compositor.conf", .{home_span}) catch {};
                file = c.fopen(@ptrCast(&fallback), "rb");
                if (file != null) {
                    _ = c.fclose(file);
                    path_buf = fallback;
                } else {
                    used_default = true;
                }
            } else {
                used_default = true;
            }
        } else {
            used_default = true;
        }
    } else {
        _ = c.fclose(file);
    }

    const cfg = loadCompConfigFile(@ptrCast(&path_buf));
    return .{ .cfg = cfg, .path = path_buf, .used_default = used_default };
}

fn reloadCompConfig(conn: *c.xcb_connection_t, stack: *model.Stack, atoms: Atoms, reason: []const u8) void {
    const loaded = loadCompConfig();
    applyCompConfig(loaded.cfg, conn, stack, atoms);
    std.log.info("compositor config reloaded ({s}, source={s}{s}): blur={d} shadow={d} animations={d} round_corners={d} unredirect={d} corner_radius={d:.2}", .{
        reason,
        std.mem.sliceTo(&loaded.path, 0),
        if (loaded.used_default) " [default/no-file]" else "",
        @as(u8, if (!g_no_blur) 1 else 0),
        @as(u8, if (!g_no_shadow) 1 else 0),
        @as(u8, if (!g_no_animations) 1 else 0),
        @as(u8, if (!g_no_round_corners) 1 else 0),
        @as(u8, if (!g_no_unredirect) 1 else 0),
        g_corner_radius,
    });
}

fn internAtomAny(conn: *c.xcb_connection_t, name: [:0]const u8) c.xcb_atom_t {
    const cookie = c.xcb_intern_atom(conn, 0, @intCast(name.len), name.ptr);
    const reply = c.xcb_intern_atom_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer c.free(reply);
    return reply.*.atom;
}

fn screenNo(screen: *c.xcb_screen_t, setup: *const c.xcb_setup_t) c_int {
    var it = c.xcb_setup_roots_iterator(@constCast(setup));
    var n: c_int = 0;
    while (it.rem > 0) : (c.xcb_screen_next(&it)) {
        if (it.data == screen) return n;
        n += 1;
    }
    return 0;
}

fn initAtoms(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t) Atoms {
    var atoms: Atoms = .{};
    var buf: [32]u8 = undefined;
    const setup = c.xcb_get_setup(conn);
    const n = screenNo(screen, setup);
    const name = std.fmt.bufPrintZ(&buf, "_NET_WM_CM_S{d}", .{n}) catch "_NET_WM_CM_S0";
    atoms.wm_cm_s = internAtomAny(conn, name);
    atoms.net_wm_window_opacity = internAtomAny(conn, "_NET_WM_WINDOW_OPACITY");
    atoms.net_wm_window_type = internAtomAny(conn, "_NET_WM_WINDOW_TYPE");
    atoms.net_wm_window_type_dock = internAtomAny(conn, "_NET_WM_WINDOW_TYPE_DOCK");
    atoms.net_wm_window_type_desktop = internAtomAny(conn, "_NET_WM_WINDOW_TYPE_DESKTOP");
    atoms.net_wm_state = internAtomAny(conn, "_NET_WM_STATE");
    atoms.net_wm_state_fullscreen = internAtomAny(conn, "_NET_WM_STATE_FULLSCREEN");
    atoms.net_active_window = internAtomAny(conn, "_NET_ACTIVE_WINDOW");
    atoms.xrootpmap_id = internAtomAny(conn, "_XROOTPMAP_ID");
    atoms.allinwm_corner_radius = internAtomAny(conn, "_ALLINWM_CORNER_RADIUS");
    atoms.allinwm_blur = internAtomAny(conn, "_ALLINWM_BLUR");
    atoms.allinwm_anim_target = internAtomAny(conn, "_ALLINWM_ANIM_TARGET");
    atoms.allinwm_config_status = internAtomAny(conn, "_ALLINWM_CONFIG_STATUS");
    atoms.allinwm_frame_client = internAtomAny(conn, "_ALLINWM_FRAME_CLIENT");
    return atoms;
}

fn becomeCompositor(conn: *c.xcb_connection_t, root: c.xcb_window_t, wm_cm_s: c.xcb_atom_t, replace: bool) Error!void {
    std.log.info("cm selection atom=0x{x}", .{wm_cm_s});
    const get_cookie = c.xcb_get_selection_owner(conn, wm_cm_s);
    const get_reply = c.xcb_get_selection_owner_reply(conn, get_cookie, null);
    var existing: c.xcb_window_t = 0;
    if (get_reply != null) {
        existing = get_reply.*.owner;
        c.free(get_reply);
    }
    std.log.info("cm existing owner=0x{x}", .{existing});
    if (existing != 0 and !replace) {
        std.log.err("_NET_WM_CM_S already owned by 0x{x}; use --replace", .{existing});
        return error.AnotherCompositorRunning;
    }

    const owner_win = c.xcb_generate_id(conn);
    const mask: u32 = c.XCB_CW_EVENT_MASK;
    const vals = [_]u32{c.XCB_EVENT_MASK_PROPERTY_CHANGE};
    _ = c.xcb_create_window(conn, c.XCB_COPY_FROM_PARENT, owner_win, root, -100, -100, 1, 1, 0, c.XCB_WINDOW_CLASS_INPUT_OUTPUT, c.XCB_COPY_FROM_PARENT, mask, &vals);

    if (existing != 0 and replace) {
        // Ask to be notified when the previous owner window is gone (best-effort).
        const watch_mask = [_]u32{c.XCB_EVENT_MASK_STRUCTURE_NOTIFY};
        _ = c.xcb_change_window_attributes(conn, existing, c.XCB_CW_EVENT_MASK, &watch_mask);
        _ = c.xcb_flush(conn);

        _ = c.xcb_set_selection_owner(conn, owner_win, wm_cm_s, c.XCB_CURRENT_TIME);
        _ = c.xcb_flush(conn);
        var i: usize = 0;
        while (i < 50) : (i += 1) {
            const c2 = c.xcb_get_selection_owner(conn, wm_cm_s);
            const r2 = c.xcb_get_selection_owner_reply(conn, c2, null);
            var owner: c.xcb_window_t = 0;
            if (r2 != null) {
                owner = r2.*.owner;
                c.free(r2);
            }
            if (owner == owner_win) {
                // Old owner may still be exiting; give it a brief chance to release resources.
                const c3 = c.xcb_get_selection_owner(conn, wm_cm_s);
                const r3 = c.xcb_get_selection_owner_reply(conn, c3, null);
                if (r3 != null) c.free(r3);
                break;
            }
            _ = c.usleep(100 * 1000);
            _ = c.xcb_set_selection_owner(conn, owner_win, wm_cm_s, c.XCB_CURRENT_TIME);
            _ = c.xcb_flush(conn);
        }
    } else {
        _ = c.xcb_set_selection_owner(conn, owner_win, wm_cm_s, c.XCB_CURRENT_TIME);
        _ = c.xcb_flush(conn);
    }

    const ver_cookie = c.xcb_get_selection_owner(conn, wm_cm_s);
    const ver_reply = c.xcb_get_selection_owner_reply(conn, ver_cookie, null);
    var owner: c.xcb_window_t = 0;
    if (ver_reply != null) {
        owner = ver_reply.*.owner;
        c.free(ver_reply);
    }
    if (owner != owner_win) {
        _ = c.xcb_destroy_window(conn, owner_win);
        _ = c.xcb_flush(conn);
        return error.SelectionFailed;
    }
    g_owner_win = owner_win;
}

fn extensionFirstEvent(conn: *c.xcb_connection_t, name: [:0]const u8) u8 {
    const cookie = c.xcb_query_extension(conn, @intCast(name.len), name.ptr);
    const reply = c.xcb_query_extension_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer c.free(reply);
    return reply.*.first_event;
}

fn hasExtension(conn: *c.xcb_connection_t, name: [:0]const u8) bool {
    const cookie = c.xcb_query_extension(conn, @intCast(name.len), name.ptr);
    const reply = c.xcb_query_extension_reply(conn, cookie, null);
    if (reply == null) return false;
    defer c.free(reply);
    return reply.*.present != 0;
}

fn ensureExtensions(conn: *c.xcb_connection_t) Error!void {
    const comp_ver = c.xcb_composite_query_version_reply(conn, c.xcb_composite_query_version(conn, 0, 4), null);
    if (comp_ver == null) return error.CompositeMissing;
    c.free(comp_ver);
    const dmg_ver = c.xcb_damage_query_version_reply(conn, c.xcb_damage_query_version(conn, 1, 1), null);
    if (dmg_ver == null) return error.DamageMissing;
    c.free(dmg_ver);
    const fix_ver = c.xcb_xfixes_query_version_reply(conn, c.xcb_xfixes_query_version(conn, 5, 0), null);
    if (fix_ver == null) return error.FixesMissing;
    c.free(fix_ver);
    if (hasExtension(conn, "DRI3")) {
        const dri3_cookie = c.xcb_dri3_query_version(conn, 1, 2);
        const dri3 = c.xcb_dri3_query_version_reply(conn, dri3_cookie, null);
        if (dri3 == null) {
            std.log.warn("DRI3 version query failed; using xcb_get_image texture upload fallback", .{});
            g_has_dri3 = false;
        } else {
            g_has_dri3 = true;
            g_dri3_has_modifiers = dri3.*.major_version > 1 or (dri3.*.major_version == 1 and dri3.*.minor_version >= 2);
            if (!g_dri3_has_modifiers) {
                std.log.warn("DRI3 version {d}.{d} lacks buffer modifiers; using xcb_get_image texture upload fallback", .{
                    dri3.*.major_version,
                    dri3.*.minor_version,
                });
                g_has_dri3 = false;
            }
            c.free(dri3);
        }
    } else {
        std.log.warn("DRI3 missing; using xcb_get_image texture upload fallback", .{});
        g_has_dri3 = false;
    }
    if (hasExtension(conn, "Present")) {
        const pres = c.xcb_present_query_version_reply(conn, c.xcb_present_query_version(conn, 1, 2), null);
        if (pres != null) c.free(pres);
    }
}

fn setupSignals() c_int {
    var mask: c.sigset_t = undefined;
    _ = c.sigemptyset(&mask);
    _ = c.sigaddset(&mask, c.SIGINT);
    _ = c.sigaddset(&mask, c.SIGTERM);
    _ = c.sigaddset(&mask, c.SIGHUP);
    _ = c.sigaddset(&mask, c.SIGUSR1);
    _ = c.sigprocmask(c.SIG_BLOCK, &mask, null);
    const fd = c.signalfd(-1, &mask, c.SFD_NONBLOCK | c.SFD_CLOEXEC);
    return fd;
}

fn addEpoll(efd: c_int, fd: c_int) void {
    var ev: c.struct_epoll_event = std.mem.zeroes(c.struct_epoll_event);
    ev.events = c.EPOLLIN;
    ev.data.fd = fd;
    _ = c.epoll_ctl(efd, c.EPOLL_CTL_ADD, fd, &ev);
}

const SignalAction = struct {
    got: bool = false,
    reload: bool = false,
    terminate: bool = false,
    snapshot: bool = false,
};

fn drainSignalfd(sfd: c_int) SignalAction {
    var action: SignalAction = .{};
    if (sfd < 0) return action;
    var infos: [8]c.struct_signalfd_siginfo = undefined;
    while (true) {
        const n = c.read(sfd, @ptrCast(&infos), @sizeOf(@TypeOf(infos)));
        if (n <= 0) break;
        action.got = true;
        const count = @divTrunc(@as(usize, @intCast(n)), @sizeOf(c.struct_signalfd_siginfo));
        for (infos[0..count]) |info| {
            const signo: c_int = @intCast(info.ssi_signo);
            if (signo == c.SIGHUP) {
                action.reload = true;
            } else if (signo == c.SIGUSR1) {
                action.snapshot = true;
            } else {
                action.terminate = true;
            }
        }
    }
    return action;
}

const GlCtx = struct {
    display: c.EGLDisplay = null,
    context: c.EGLContext = null,
    surface: c.EGLSurface = null,
    prog: c.GLuint = 0,
    a_pos: c.GLint = -1,
    a_uv: c.GLint = -1,
    u_tex: c.GLint = -1,
    u_rect: c.GLint = -1,
    u_size: c.GLint = -1,
    u_radius: c.GLint = -1,
    u_alpha: c.GLint = -1,
    u_shadow: c.GLint = -1,
    u_screen: c.GLint = -1,
    vbo: c.GLuint = 0,
    root_tex: c.GLuint = 0,
    root_pixmap: u32 = 0,
    root_damaged: bool = true,
    // blur (COMP-11 dual kawase)
    blur_prog_down: c.GLuint = 0,
    blur_prog_up: c.GLuint = 0,
    blur_a_pos: c.GLint = -1,
    blur_a_uv: c.GLint = -1,
    blur_u_tex: c.GLint = -1,
    blur_u_halfpixel: c.GLint = -1,
    blur_u_offset: c.GLint = -1,
    blur_u_tex_up: c.GLint = -1,
    blur_u_halfpixel_up: c.GLint = -1,
    blur_u_offset_up: c.GLint = -1,
    fbo_scene: c.GLuint = 0,
    tex_scene: c.GLuint = 0,
    fbo_a: c.GLuint = 0,
    tex_a: c.GLuint = 0,
    fbo_b: c.GLuint = 0,
    tex_b: c.GLuint = 0,
    blur_w: c_int = 0,
    blur_h: c_int = 0,
    dma_buf_modifiers: bool = false,

    eglCreateImageKHR: ?*const fn (c.EGLDisplay, c.EGLContext, c.EGLenum, c.EGLClientBuffer, ?[*]const c.EGLint) callconv(.c) c.EGLImageKHR = null,
    eglDestroyImageKHR: ?*const fn (c.EGLDisplay, c.EGLImageKHR) callconv(.c) c.EGLBoolean = null,
    glEGLImageTargetTexture2DOES: ?*const fn (c.GLenum, c.EGLImageKHR) callconv(.c) void = null,
};

fn eglHasExtension(display: c.EGLDisplay, name: []const u8) bool {
    const ptr = c.eglQueryString(display, c.EGL_EXTENSIONS) orelse return false;
    var it = std.mem.tokenizeScalar(u8, std.mem.span(ptr), ' ');
    while (it.next()) |ext| {
        if (std.mem.eql(u8, ext, name)) return true;
    }
    return false;
}

fn eglGetProc(comptime T: type, name: [*:0]const u8) ?T {
    const p = c.eglGetProcAddress(name);
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn compileShader(kind: c.GLenum, src: [*:0]const u8) ?c.GLuint {
    const s = c.glCreateShader(kind);
    c.glShaderSource(s, 1, &src, null);
    c.glCompileShader(s);
    var ok: c.GLint = 0;
    c.glGetShaderiv(s, c.GL_COMPILE_STATUS, &ok);
    if (ok == 0) {
        var log: [512]u8 = undefined;
        var len: c.GLsizei = 0;
        c.glGetShaderInfoLog(s, log.len, &len, &log);
        const log_len: usize = @intCast(@min(@max(len, 0), @as(c.GLsizei, @intCast(log.len))));
        std.log.err("shader compile failed: {s}", .{log[0..log_len]});
        c.glDeleteShader(s);
        return null;
    }
    return s;
}

fn initGl(window: c.xcb_window_t) Error!GlCtx {
    var ctx: GlCtx = .{};
    ctx.display = c.eglGetDisplay(c.EGL_DEFAULT_DISPLAY);
    if (ctx.display == c.EGL_NO_DISPLAY) return error.EglInitFailed;
    if (c.eglInitialize(ctx.display, null, null) == c.EGL_FALSE) return error.EglInitFailed;

    const cfg_attribs = [_]c.EGLint{
        c.EGL_SURFACE_TYPE,    c.EGL_WINDOW_BIT,
        c.EGL_RENDERABLE_TYPE, c.EGL_OPENGL_ES2_BIT,
        c.EGL_RED_SIZE,        8,
        c.EGL_GREEN_SIZE,      8,
        c.EGL_BLUE_SIZE,       8,
        c.EGL_ALPHA_SIZE,      8,
        c.EGL_NONE,
    };
    var config: c.EGLConfig = null;
    var ncfg: c.EGLint = 0;
    if (c.eglChooseConfig(ctx.display, &cfg_attribs, &config, 1, &ncfg) == c.EGL_FALSE or ncfg < 1) {
        _ = c.eglTerminate(ctx.display);
        return error.EglInitFailed;
    }

    const ctx_attribs = [_]c.EGLint{ c.EGL_CONTEXT_CLIENT_VERSION, 2, c.EGL_NONE };
    ctx.context = c.eglCreateContext(ctx.display, config, c.EGL_NO_CONTEXT, &ctx_attribs);
    if (ctx.context == c.EGL_NO_CONTEXT) {
        _ = c.eglTerminate(ctx.display);
        return error.EglInitFailed;
    }

    ctx.surface = c.eglCreateWindowSurface(ctx.display, config, @intCast(window), null);
    if (ctx.surface == c.EGL_NO_SURFACE) {
        _ = c.eglDestroyContext(ctx.display, ctx.context);
        _ = c.eglTerminate(ctx.display);
        return error.EglInitFailed;
    }
    if (c.eglMakeCurrent(ctx.display, ctx.surface, ctx.surface, ctx.context) == c.EGL_FALSE) {
        _ = c.eglDestroySurface(ctx.display, ctx.surface);
        _ = c.eglDestroyContext(ctx.display, ctx.context);
        _ = c.eglTerminate(ctx.display);
        return error.EglInitFailed;
    }

    // vsync (COMP-08)
    _ = c.eglSwapInterval(ctx.display, 1);

    ctx.eglCreateImageKHR = eglGetProc(@TypeOf(ctx.eglCreateImageKHR.?), "eglCreateImageKHR");
    ctx.eglDestroyImageKHR = eglGetProc(@TypeOf(ctx.eglDestroyImageKHR.?), "eglDestroyImageKHR");
    ctx.glEGLImageTargetTexture2DOES = eglGetProc(@TypeOf(ctx.glEGLImageTargetTexture2DOES.?), "glEGLImageTargetTexture2DOES");
    ctx.dma_buf_modifiers = eglHasExtension(ctx.display, "EGL_EXT_image_dma_buf_import_modifiers");

    const vs =
        \\attribute vec2 a_pos;
        \\attribute vec2 a_uv;
        \\uniform vec2 u_screen;
        \\uniform vec4 u_rect; // x,y,w,h in pixels
        \\varying vec2 v_uv;
        \\varying vec2 v_local;
        \\void main() {
        \\  vec2 px = u_rect.xy + a_pos * u_rect.zw;
        \\  vec2 ndc = vec2((px.x / u_screen.x) * 2.0 - 1.0, 1.0 - (px.y / u_screen.y) * 2.0);
        \\  gl_Position = vec4(ndc, 0.0, 1.0);
        \\  v_uv = a_uv;
        \\  v_local = a_pos * abs(u_rect.zw);
        \\}
    ;
    const fs =
        \\precision mediump float;
        \\varying vec2 v_uv;
        \\varying vec2 v_local;
        \\uniform sampler2D u_tex;
        \\uniform vec2 u_size;
        \\uniform float u_radius;
        \\uniform float u_alpha;
        \\uniform float u_shadow; // 1.0 = shadow pass
        \\float sdRoundRect(vec2 p, vec2 b, float r) {
        \\  vec2 q = abs(p) - b + r;
        \\  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
        \\}
        \\void main() {
        \\  vec2 halfs = u_size * 0.5;
        \\  vec2 p = v_local - halfs;
        \\  float r = min(u_radius, min(halfs.x, halfs.y));
        \\  float d = sdRoundRect(p, halfs, r);
        \\  float aa = 1.0;
        \\  if (u_shadow > 0.5) {
        \\    float edge = 1.0 - smoothstep(-8.0, 8.0, d);
        \\    gl_FragColor = vec4(0.0, 0.0, 0.0, 0.35 * edge * u_alpha);
        \\    return;
        \\  }
        \\  float edge = 1.0 - smoothstep(-aa, aa, d);
        \\  vec4 tex = texture2D(u_tex, v_uv);
        \\  // premultiplied-alpha texture (X11 ARGB / forced-opaque fallback)
        \\  gl_FragColor = tex * (u_alpha * edge);
        \\}
    ;
    const vso = compileShader(c.GL_VERTEX_SHADER, vs) orelse {
        deinitGl(&ctx);
        return error.GlProgramFailed;
    };
    const fso = compileShader(c.GL_FRAGMENT_SHADER, fs) orelse {
        c.glDeleteShader(vso);
        deinitGl(&ctx);
        return error.GlProgramFailed;
    };
    ctx.prog = c.glCreateProgram();
    c.glAttachShader(ctx.prog, vso);
    c.glAttachShader(ctx.prog, fso);
    c.glBindAttribLocation(ctx.prog, 0, "a_pos");
    c.glBindAttribLocation(ctx.prog, 1, "a_uv");
    c.glLinkProgram(ctx.prog);
    var linked: c.GLint = 0;
    c.glGetProgramiv(ctx.prog, c.GL_LINK_STATUS, &linked);
    c.glDeleteShader(vso);
    c.glDeleteShader(fso);
    if (linked == 0) {
        c.glDeleteProgram(ctx.prog);
        ctx.prog = 0;
        deinitGl(&ctx);
        return error.GlProgramFailed;
    }

    ctx.a_pos = c.glGetAttribLocation(ctx.prog, "a_pos");
    ctx.a_uv = c.glGetAttribLocation(ctx.prog, "a_uv");
    ctx.u_tex = c.glGetUniformLocation(ctx.prog, "u_tex");
    ctx.u_rect = c.glGetUniformLocation(ctx.prog, "u_rect");
    ctx.u_size = c.glGetUniformLocation(ctx.prog, "u_size");
    ctx.u_radius = c.glGetUniformLocation(ctx.prog, "u_radius");
    ctx.u_alpha = c.glGetUniformLocation(ctx.prog, "u_alpha");
    ctx.u_shadow = c.glGetUniformLocation(ctx.prog, "u_shadow");
    ctx.u_screen = c.glGetUniformLocation(ctx.prog, "u_screen");

    c.glGenBuffers(1, &ctx.vbo);
    c.glBindBuffer(c.GL_ARRAY_BUFFER, ctx.vbo);
    // two triangles: pos.xy, uv.xy per vertex
    const verts = [_]f32{
        0, 0, 0, 0,
        1, 0, 1, 0,
        0, 1, 0, 1,
        0, 1, 0, 1,
        1, 0, 1, 0,
        1, 1, 1, 1,
    };
    c.glBufferData(c.GL_ARRAY_BUFFER, @sizeOf(@TypeOf(verts)), &verts, c.GL_STATIC_DRAW);

    c.glEnable(c.GL_BLEND);
    c.glBlendFunc(c.GL_ONE, c.GL_ONE_MINUS_SRC_ALPHA);
    return ctx;
}

fn glDestroyTexture(tex: *u32) void {
    if (tex.* != 0) {
        c.glDeleteTextures(1, tex);
        tex.* = 0;
    }
}

fn makeTex(w: c_int, h: c_int) c.GLuint {
    var t: c.GLuint = 0;
    c.glGenTextures(1, &t);
    c.glBindTexture(c.GL_TEXTURE_2D, t);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MAG_FILTER, c.GL_LINEAR);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_S, c.GL_CLAMP_TO_EDGE);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_T, c.GL_CLAMP_TO_EDGE);
    c.glTexImage2D(c.GL_TEXTURE_2D, 0, c.GL_RGBA, w, h, 0, c.GL_RGBA, c.GL_UNSIGNED_BYTE, null);
    return t;
}

fn makeFbo(tex: c.GLuint) c.GLuint {
    var f: c.GLuint = 0;
    c.glGenFramebuffers(1, &f);
    c.glBindFramebuffer(c.GL_FRAMEBUFFER, f);
    c.glFramebufferTexture2D(c.GL_FRAMEBUFFER, c.GL_COLOR_ATTACHMENT0, c.GL_TEXTURE_2D, tex, 0);
    return f;
}

fn destroyBlur(gl: *GlCtx) void {
    if (gl.tex_scene != 0) { c.glDeleteTextures(1, &gl.tex_scene); gl.tex_scene = 0; }
    if (gl.tex_a != 0) { c.glDeleteTextures(1, &gl.tex_a); gl.tex_a = 0; }
    if (gl.tex_b != 0) { c.glDeleteTextures(1, &gl.tex_b); gl.tex_b = 0; }
    if (gl.fbo_scene != 0) { c.glDeleteFramebuffers(1, &gl.fbo_scene); gl.fbo_scene = 0; }
    if (gl.fbo_a != 0) { c.glDeleteFramebuffers(1, &gl.fbo_a); gl.fbo_a = 0; }
    if (gl.fbo_b != 0) { c.glDeleteFramebuffers(1, &gl.fbo_b); gl.fbo_b = 0; }
    if (gl.blur_prog_down != 0) { c.glDeleteProgram(gl.blur_prog_down); gl.blur_prog_down = 0; }
    if (gl.blur_prog_up != 0) { c.glDeleteProgram(gl.blur_prog_up); gl.blur_prog_up = 0; }
    gl.blur_w = 0;
    gl.blur_h = 0;
}

fn deinitGl(gl: *GlCtx) void {
    destroyBlur(gl);
    if (gl.root_tex != 0) { c.glDeleteTextures(1, &gl.root_tex); gl.root_tex = 0; }
    if (gl.vbo != 0) { c.glDeleteBuffers(1, &gl.vbo); gl.vbo = 0; }
    if (gl.prog != 0) { c.glDeleteProgram(gl.prog); gl.prog = 0; }
    if (gl.display != null) {
        _ = c.eglMakeCurrent(gl.display, c.EGL_NO_SURFACE, c.EGL_NO_SURFACE, c.EGL_NO_CONTEXT);
        if (gl.surface != null) _ = c.eglDestroySurface(gl.display, gl.surface);
        if (gl.context != null) _ = c.eglDestroyContext(gl.display, gl.context);
        _ = c.eglTerminate(gl.display);
    }
    gl.surface = null;
    gl.context = null;
    gl.display = null;
}

fn initBlur(gl: *GlCtx, sw: c_int, sh: c_int) void {
    const w = @max(@divTrunc(sw, 2), 1);
    const h = @max(@divTrunc(sh, 2), 1);
    if (gl.blur_w == w and gl.blur_h == h and gl.fbo_scene != 0 and gl.blur_prog_down != 0) return;
    if (gl.blur_w == w and gl.blur_h == h and g_blur_init_failed) return;
    g_blur_init_failed = false;

    if (gl.tex_scene != 0) { c.glDeleteTextures(1, &gl.tex_scene); gl.tex_scene = 0; }
    if (gl.tex_a != 0) { c.glDeleteTextures(1, &gl.tex_a); gl.tex_a = 0; }
    if (gl.tex_b != 0) { c.glDeleteTextures(1, &gl.tex_b); gl.tex_b = 0; }
    if (gl.fbo_scene != 0) { c.glDeleteFramebuffers(1, &gl.fbo_scene); gl.fbo_scene = 0; }
    if (gl.fbo_a != 0) { c.glDeleteFramebuffers(1, &gl.fbo_a); gl.fbo_a = 0; }
    if (gl.fbo_b != 0) { c.glDeleteFramebuffers(1, &gl.fbo_b); gl.fbo_b = 0; }

    gl.blur_w = w;
    gl.blur_h = h;
    gl.tex_scene = makeTex(sw, sh);
    gl.fbo_scene = makeFbo(gl.tex_scene);
    gl.tex_a = makeTex(w, h);
    gl.fbo_a = makeFbo(gl.tex_a);
    gl.tex_b = makeTex(@max(@divTrunc(w, 2), 1), @max(@divTrunc(h, 2), 1));
    gl.fbo_b = makeFbo(gl.tex_b);
    _ = c.glBindFramebuffer(c.GL_FRAMEBUFFER, 0);

    if (gl.blur_prog_down != 0) return;
    const vs =
        \\attribute vec2 a_pos;
        \\attribute vec2 a_uv;
        \\varying vec2 v_uv;
        \\void main(){ gl_Position = vec4(a_pos * 2.0 - 1.0, 0.0, 1.0); v_uv = a_uv; }
    ;
    const fs_down =
        \\precision mediump float;
        \\varying vec2 v_uv;
        \\uniform sampler2D u_tex;
        \\uniform vec2 u_halfpixel;
        \\uniform float u_offset;
        \\void main(){
        \\  vec2 hp = u_halfpixel * u_offset;
        \\  vec4 sum = texture2D(u_tex, v_uv) * 4.0;
        \\  sum += texture2D(u_tex, v_uv - hp);
        \\  sum += texture2D(u_tex, v_uv + hp);
        \\  sum += texture2D(u_tex, v_uv + vec2(hp.x, -hp.y));
        \\  sum += texture2D(u_tex, v_uv + vec2(-hp.x, hp.y));
        \\  gl_FragColor = sum / 8.0;
        \\}
    ;
    const fs_up =
        \\precision mediump float;
        \\varying vec2 v_uv;
        \\uniform sampler2D u_tex;
        \\uniform vec2 u_halfpixel;
        \\uniform float u_offset;
        \\void main(){
        \\  vec2 hp = u_halfpixel * u_offset;
        \\  vec4 sum = texture2D(u_tex, v_uv + vec2(-hp.x*2.0, 0.0));
        \\  sum += texture2D(u_tex, v_uv + vec2(-hp.x, hp.y)) * 2.0;
        \\  sum += texture2D(u_tex, v_uv + vec2(0.0, hp.y*2.0));
        \\  sum += texture2D(u_tex, v_uv + vec2(hp.x, hp.y)) * 2.0;
        \\  sum += texture2D(u_tex, v_uv + vec2(hp.x*2.0, 0.0));
        \\  sum += texture2D(u_tex, v_uv + vec2(hp.x, -hp.y)) * 2.0;
        \\  sum += texture2D(u_tex, v_uv + vec2(0.0, -hp.y*2.0));
        \\  sum += texture2D(u_tex, v_uv + vec2(-hp.x, -hp.y)) * 2.0;
        \\  gl_FragColor = sum / 12.0;
        \\}
    ;
    const vso = compileShader(c.GL_VERTEX_SHADER, vs) orelse {
        destroyBlur(gl);
        gl.blur_w = w;
        gl.blur_h = h;
        g_blur_init_failed = true;
        return;
    };
    const fso_d = compileShader(c.GL_FRAGMENT_SHADER, fs_down) orelse {
        c.glDeleteShader(vso);
        destroyBlur(gl);
        gl.blur_w = w;
        gl.blur_h = h;
        g_blur_init_failed = true;
        return;
    };
    const fso_u = compileShader(c.GL_FRAGMENT_SHADER, fs_up) orelse {
        c.glDeleteShader(vso);
        c.glDeleteShader(fso_d);
        destroyBlur(gl);
        gl.blur_w = w;
        gl.blur_h = h;
        g_blur_init_failed = true;
        return;
    };

    gl.blur_prog_down = c.glCreateProgram();
    c.glAttachShader(gl.blur_prog_down, vso);
    c.glAttachShader(gl.blur_prog_down, fso_d);
    c.glBindAttribLocation(gl.blur_prog_down, 0, "a_pos");
    c.glBindAttribLocation(gl.blur_prog_down, 1, "a_uv");
    c.glLinkProgram(gl.blur_prog_down);
    var linked_down: c.GLint = 0;
    c.glGetProgramiv(gl.blur_prog_down, c.GL_LINK_STATUS, &linked_down);

    gl.blur_prog_up = c.glCreateProgram();
    c.glAttachShader(gl.blur_prog_up, vso);
    c.glAttachShader(gl.blur_prog_up, fso_u);
    c.glBindAttribLocation(gl.blur_prog_up, 0, "a_pos");
    c.glBindAttribLocation(gl.blur_prog_up, 1, "a_uv");
    c.glLinkProgram(gl.blur_prog_up);
    var linked_up: c.GLint = 0;
    c.glGetProgramiv(gl.blur_prog_up, c.GL_LINK_STATUS, &linked_up);

    c.glDeleteShader(vso);
    c.glDeleteShader(fso_d);
    c.glDeleteShader(fso_u);

    if (linked_down == 0 or linked_up == 0) {
        destroyBlur(gl);
        gl.blur_w = w;
        gl.blur_h = h;
        g_blur_init_failed = true;
        return;
    }

    if (gl.fbo_scene == 0 or gl.tex_scene == 0 or gl.tex_a == 0 or gl.tex_b == 0 or gl.fbo_a == 0 or gl.fbo_b == 0) {
        destroyBlur(gl);
        gl.blur_w = w;
        gl.blur_h = h;
        g_blur_init_failed = true;
        return;
    }

    gl.blur_a_pos = c.glGetAttribLocation(gl.blur_prog_down, "a_pos");
    gl.blur_a_uv = c.glGetAttribLocation(gl.blur_prog_down, "a_uv");
    gl.blur_u_tex = c.glGetUniformLocation(gl.blur_prog_down, "u_tex");
    gl.blur_u_halfpixel = c.glGetUniformLocation(gl.blur_prog_down, "u_halfpixel");
    gl.blur_u_offset = c.glGetUniformLocation(gl.blur_prog_down, "u_offset");
    gl.blur_u_tex_up = c.glGetUniformLocation(gl.blur_prog_up, "u_tex");
    gl.blur_u_halfpixel_up = c.glGetUniformLocation(gl.blur_prog_up, "u_halfpixel");
    gl.blur_u_offset_up = c.glGetUniformLocation(gl.blur_prog_up, "u_offset");
}

fn pixmapFourcc(depth: u8, bpp: u8) ?u32 {
    if (depth == 32 and bpp == 32) return 0x34325241; // ARGB8888 'AR24'
    if (depth == 24 and bpp == 32) return 0x34325258; // XRGB8888 'XR24'
    if (depth == 16 and bpp == 16) return 0x36314752; // RGB565 'RG16'
    return null;
}

fn importPixmapTextureDri3(conn: *c.xcb_connection_t, gl: *GlCtx, pm: c.xcb_pixmap_t) ?c.GLuint {
    if (!g_has_dri3 or !g_dri3_has_modifiers) return null;
    const create_image = gl.eglCreateImageKHR orelse return null;
    const destroy_image = gl.eglDestroyImageKHR orelse return null;
    const target_texture = gl.glEGLImageTargetTexture2DOES orelse return null;

    const cookie = c.xcb_dri3_buffers_from_pixmap(conn, pm);
    const reply = c.xcb_dri3_buffers_from_pixmap_reply(conn, cookie, null);
    if (reply == null) return null;
    defer c.free(reply);
    const n: usize = @as(usize, reply.*.nfd);
    if (n < 1) return null;
    const fds: [*]c_int = c.xcb_dri3_buffers_from_pixmap_reply_fds(conn, reply);
    const strides: [*]u32 = c.xcb_dri3_buffers_from_pixmap_strides(reply);
    const offsets: [*]u32 = c.xcb_dri3_buffers_from_pixmap_offsets(reply);
    const fd0 = fds[0];
    var fi: usize = 1;
    while (fi < n) : (fi += 1) _ = c.close(fds[fi]);

    const width = reply.*.width;
    const height = reply.*.height;
    const depth = reply.*.depth;
    const bpp = reply.*.bpp;
    const modifier = reply.*.modifier;
    const fourcc = pixmapFourcc(depth, bpp) orelse {
        _ = c.close(fd0);
        return null;
    };
    if (width == 0 or height == 0) {
        _ = c.close(fd0);
        return null;
    }
    const min_stride: usize = @as(usize, width) * @as(usize, bpp) / 8;
    const stride = strides[0];
    const offset = offsets[0];
    if (stride == 0 or @as(usize, stride) < min_stride or stride > 0x7fffffff or offset > 0x7fffffff) {
        _ = c.close(fd0);
        return null;
    }

    if (modifier == drm_format_mod_invalid) {
        _ = c.close(fd0);
        return null;
    }
    if (!gl.dma_buf_modifiers and modifier != drm_format_mod_linear) {
        _ = c.close(fd0);
        return null;
    }
    var attribs: [17]c.EGLint = undefined;
    var ai: usize = 0;
    attribs[ai] = c.EGL_WIDTH;
    attribs[ai + 1] = @intCast(width);
    ai += 2;
    attribs[ai] = c.EGL_HEIGHT;
    attribs[ai + 1] = @intCast(height);
    ai += 2;
    attribs[ai] = c.EGL_LINUX_DRM_FOURCC_EXT;
    attribs[ai + 1] = @intCast(fourcc);
    ai += 2;
    attribs[ai] = c.EGL_DMA_BUF_PLANE0_FD_EXT;
    attribs[ai + 1] = @intCast(fd0);
    ai += 2;
    attribs[ai] = c.EGL_DMA_BUF_PLANE0_OFFSET_EXT;
    attribs[ai + 1] = @intCast(offset);
    ai += 2;
    attribs[ai] = c.EGL_DMA_BUF_PLANE0_PITCH_EXT;
    attribs[ai + 1] = @intCast(stride);
    ai += 2;
    if (gl.dma_buf_modifiers) {
        attribs[ai] = c.EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT;
        attribs[ai + 1] = @bitCast(@as(u32, @truncate(modifier)));
        ai += 2;
        attribs[ai] = c.EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT;
        attribs[ai + 1] = @bitCast(@as(u32, @truncate(modifier >> 32)));
        ai += 2;
    }
    attribs[ai] = c.EGL_NONE;
    ai += 1;
    const image = create_image(gl.display, c.EGL_NO_CONTEXT, c.EGL_LINUX_DMA_BUF_EXT, null, attribs[0..ai].ptr);
    _ = c.close(fd0);
    if (image == c.EGL_NO_IMAGE_KHR) return null;

    while (c.glGetError() != c.GL_NO_ERROR) {}
    var tex: c.GLuint = 0;
    c.glGenTextures(1, &tex);
    if (tex == 0) {
        _ = destroy_image(gl.display, image);
        return null;
    }
    c.glBindTexture(c.GL_TEXTURE_2D, tex);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MAG_FILTER, c.GL_LINEAR);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_S, c.GL_CLAMP_TO_EDGE);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_T, c.GL_CLAMP_TO_EDGE);
    target_texture(c.GL_TEXTURE_2D, image);
    const gl_err = c.glGetError();
    _ = destroy_image(gl.display, image);
    if (gl_err != c.GL_NO_ERROR) {
        c.glDeleteTextures(1, &tex);
        return null;
    }
    return tex;
}

fn updateRootPixmap(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, gl: *GlCtx, atoms: Atoms) void {
    if (atoms.xrootpmap_id == 0) return;
    const cookie = c.xcb_get_property(conn, 0, screen.root, atoms.xrootpmap_id, c.XCB_ATOM_PIXMAP, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return;
    defer c.free(reply);
    if (c.xcb_get_property_value_length(reply) < @as(c_int, @sizeOf(u32))) return;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    const pm = p[0];
    if (pm == 0 or (pm == gl.root_pixmap and gl.root_tex != 0)) return;
    const tex = importPixmapTextureNew(conn, gl, pm) orelse return;
    glDestroyTexture(&gl.root_tex);
    gl.root_tex = tex;
    gl.root_pixmap = pm;
    gl.root_damaged = false;
}

fn importPixmapTextureFallback(conn: *c.xcb_connection_t, pm: c.xcb_pixmap_t) ?c.GLuint {
    if (pm == 0) return null;
    const geo_cookie = c.xcb_get_geometry(conn, pm);
    const geo = c.xcb_get_geometry_reply(conn, geo_cookie, null);
    if (geo == null) return null;
    defer c.free(geo);
    const width = geo.*.width;
    const height = geo.*.height;
    if (width == 0 or height == 0) return null;
    const depth = geo.*.depth;

    const setup = c.xcb_get_setup(conn);
    const formats = c.xcb_setup_pixmap_formats(setup);
    const nformats = c.xcb_setup_pixmap_formats_length(setup);
    var bpp: u8 = 0;
    var scanline_pad: u8 = 0;
    var fi: usize = 0;
    while (fi < @as(usize, @intCast(@max(nformats, 0)))) : (fi += 1) {
        if (formats[fi].depth == depth) {
            bpp = formats[fi].bits_per_pixel;
            scanline_pad = formats[fi].scanline_pad;
            break;
        }
    }
    if (bpp == 0 or scanline_pad == 0 or scanline_pad % 8 != 0) return null;
    const format_ok = switch (bpp) {
        16 => depth == 16 or depth == 15,
        24 => depth == 24,
        32 => depth == 24 or depth == 32,
        else => false,
    };
    if (!format_ok) return null;
    const bytes_pp: usize = switch (bpp) {
        16 => 2,
        24 => 3,
        32 => 4,
        else => unreachable,
    };
    const row_bits: usize = @as(usize, width) * @as(usize, bpp);
    const pad_bits: usize = @as(usize, scanline_pad);
    const stride: usize = @divTrunc(row_bits + pad_bits - 1, pad_bits) * @divTrunc(pad_bits, 8);
    if (stride < @as(usize, width) * bytes_pp) return null;
    const expected: usize = stride * @as(usize, height);

    const img_cookie = c.xcb_get_image(conn, c.XCB_IMAGE_FORMAT_Z_PIXMAP, pm, 0, 0, width, height, 0xFFFFFFFF);
    const reply = c.xcb_get_image_reply(conn, img_cookie, null);
    if (reply == null) return null;
    defer c.free(reply);
    const raw_len = c.xcb_get_image_data_length(reply);
    if (raw_len < 0) return null;
    const len: usize = @intCast(raw_len);
    if (len < expected) return null;
    const data: [*]const u8 = @ptrCast(c.xcb_get_image_data(reply));

    const out_len: usize = @as(usize, width) * @as(usize, height) * 4;
    const buf = c.malloc(out_len) orelse return null;
    defer c.free(buf);
    const dst: [*]u8 = @ptrCast(buf);
    const has_alpha = depth == 32;
    var y: usize = 0;
    while (y < @as(usize, height)) : (y += 1) {
        var x: usize = 0;
        while (x < @as(usize, width)) : (x += 1) {
            const si = y * stride + x * bytes_pp;
            const di = (y * @as(usize, width) + x) * 4;
            switch (bytes_pp) {
                4 => {
                    dst[di] = data[si + 2];
                    dst[di + 1] = data[si + 1];
                    dst[di + 2] = data[si];
                    dst[di + 3] = if (has_alpha) data[si + 3] else 255;
                },
                3 => {
                    dst[di] = data[si + 2];
                    dst[di + 1] = data[si + 1];
                    dst[di + 2] = data[si];
                    dst[di + 3] = 255;
                },
                2 => {
                    const v: u16 = @as(u16, data[si]) | (@as(u16, data[si + 1]) << 8);
                    if (depth == 16) {
                        const r5: u16 = (v >> 11) & 0x1f;
                        const g6: u16 = (v >> 5) & 0x3f;
                        const b5: u16 = v & 0x1f;
                        dst[di] = @intCast((@as(u32, r5) * 255) / 31);
                        dst[di + 1] = @intCast((@as(u32, g6) * 255) / 63);
                        dst[di + 2] = @intCast((@as(u32, b5) * 255) / 31);
                    } else {
                        const r5: u16 = (v >> 10) & 0x1f;
                        const g5: u16 = (v >> 5) & 0x1f;
                        const b5: u16 = v & 0x1f;
                        dst[di] = @intCast((@as(u32, r5) * 255) / 31);
                        dst[di + 1] = @intCast((@as(u32, g5) * 255) / 31);
                        dst[di + 2] = @intCast((@as(u32, b5) * 255) / 31);
                    }
                    dst[di + 3] = 255;
                },
                else => unreachable,
            }
        }
    }

    while (c.glGetError() != c.GL_NO_ERROR) {}
    var tex: c.GLuint = 0;
    c.glGenTextures(1, &tex);
    if (tex == 0) return null;
    c.glBindTexture(c.GL_TEXTURE_2D, tex);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MAG_FILTER, c.GL_LINEAR);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_S, c.GL_CLAMP_TO_EDGE);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_T, c.GL_CLAMP_TO_EDGE);
    c.glTexImage2D(c.GL_TEXTURE_2D, 0, c.GL_RGBA, @as(c.GLsizei, @intCast(width)), @as(c.GLsizei, @intCast(height)), 0, c.GL_RGBA, c.GL_UNSIGNED_BYTE, dst);
    if (c.glGetError() != c.GL_NO_ERROR) {
        c.glDeleteTextures(1, &tex);
        return null;
    }
    return tex;
}

fn importPixmapTextureNew(conn: *c.xcb_connection_t, gl: *GlCtx, pm: c.xcb_pixmap_t) ?c.GLuint {
    if (pm == 0) return null;
    if (importPixmapTextureDri3(conn, gl, pm)) |tex| return tex;
    return importPixmapTextureFallback(conn, pm);
}

fn importPixmapTexture(conn: *c.xcb_connection_t, gl: *GlCtx, win: *model.Win) bool {
    if (win.pixmap == 0) return false;
    const new_tex = importPixmapTextureNew(conn, gl, win.pixmap) orelse return false;
    glDestroyTexture(&win.tex);
    win.tex = new_tex;
    return true;
}

fn prepareWindowTexture(conn: *c.xcb_connection_t, gl: *GlCtx, w: *model.Win) bool {
    if (w.anim_closing and w.tex != 0) return true;
    if (!ensurePixmap(conn, w)) return false;
    if (w.damaged or w.tex == 0) {
        if (!importPixmapTexture(conn, gl, w)) return false;
        w.damaged = false;
    }
    return true;
}

fn ensurePixmap(conn: *c.xcb_connection_t, w: *model.Win) bool {
    if (w.pixmap != 0) return true;
    const pm = c.xcb_generate_id(conn);
    const ck = c.xcb_composite_name_window_pixmap_checked(conn, w.id, pm);
    const err = c.xcb_request_check(conn, ck);
    if (err != null) {
        c.free(err);
        return false;
    }
    w.pixmap = pm;
    return true;
}

fn freePixmap(conn: *c.xcb_connection_t, w: *model.Win) void {
    if (w.pixmap != 0) {
        _ = c.xcb_free_pixmap(conn, w.pixmap);
        w.pixmap = 0;
    }
}

fn drawQuad(gl: *GlCtx, tex: u32, x: f32, y: f32, w: f32, h: f32, screen_w: f32, screen_h: f32, radius: f32, alpha: f32, shadow: bool) void {
    c.glUseProgram(gl.prog);
    c.glBindBuffer(c.GL_ARRAY_BUFFER, gl.vbo);
    c.glEnableVertexAttribArray(@intCast(gl.a_pos));
    c.glEnableVertexAttribArray(@intCast(gl.a_uv));
    c.glVertexAttribPointer(@intCast(gl.a_pos), 2, c.GL_FLOAT, c.GL_FALSE, 4 * @sizeOf(f32), @ptrFromInt(0));
    c.glVertexAttribPointer(@intCast(gl.a_uv), 2, c.GL_FLOAT, c.GL_FALSE, 4 * @sizeOf(f32), @ptrFromInt(2 * @sizeOf(f32)));

    c.glActiveTexture(c.GL_TEXTURE0);
    c.glBindTexture(c.GL_TEXTURE_2D, tex);
    c.glUniform1i(gl.u_tex, 0);
    c.glUniform4f(gl.u_rect, x, y, w, h);
    c.glUniform2f(gl.u_size, w, h);
    c.glUniform1f(gl.u_radius, radius);
    c.glUniform1f(gl.u_alpha, alpha);
    c.glUniform1f(gl.u_shadow, if (shadow) 1.0 else 0.0);
    c.glUniform2f(gl.u_screen, screen_w, screen_h);
    c.glDrawArrays(c.GL_TRIANGLES, 0, 6);
}

fn getWindowOpacity(conn: *c.xcb_connection_t, win: c.xcb_window_t, atom: c.xcb_atom_t) u32 {
    if (atom == 0) return 0xFFFFFFFF;
    const cookie = c.xcb_get_property(conn, 0, win, atom, c.XCB_ATOM_CARDINAL, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return 0xFFFFFFFF;
    defer c.free(reply);
    if (c.xcb_get_property_value_length(reply) < @as(c_int, @sizeOf(u32))) return 0xFFFFFFFF;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    return p[0];
}

fn getAtomProp(conn: *c.xcb_connection_t, win: c.xcb_window_t, prop: c.xcb_atom_t) u32 {
    if (prop == 0) return 0;
    const cookie = c.xcb_get_property(conn, 0, win, prop, c.XCB_ATOM_ATOM, 0, 16);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer c.free(reply);
    const len = @divTrunc(@as(usize, @intCast(c.xcb_get_property_value_length(reply))), @sizeOf(u32));
    if (len == 0) return 0;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    return p[0];
}

fn hasAtom(conn: *c.xcb_connection_t, win: c.xcb_window_t, prop: c.xcb_atom_t, needle: c.xcb_atom_t) bool {
    if (prop == 0 or needle == 0) return false;
    const cookie = c.xcb_get_property(conn, 0, win, prop, c.XCB_ATOM_ATOM, 0, 64);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return false;
    defer c.free(reply);
    const len = @divTrunc(@as(usize, @intCast(c.xcb_get_property_value_length(reply))), @sizeOf(u32));
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    for (p[0..len]) |v| if (v == needle) return true;
    return false;
}

fn readCornerRadius(conn: *c.xcb_connection_t, win: c.xcb_window_t, atom: c.xcb_atom_t, def: f32) f32 {
    if (atom == 0) return def;
    const cookie = c.xcb_get_property(conn, 0, win, atom, c.XCB_ATOM_CARDINAL, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return def;
    defer c.free(reply);
    if (c.xcb_get_property_value_length(reply) < @as(c_int, @sizeOf(u32))) return def;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    return @floatFromInt(p[0]);
}

fn hasWindowProperty(conn: *c.xcb_connection_t, win: c.xcb_window_t, prop: c.xcb_atom_t) bool {
    if (prop == 0) return false;
    const cookie = c.xcb_get_property(conn, 0, win, prop, 0, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return false;
    defer c.free(reply);
    return reply.*.type != c.XCB_ATOM_NONE;
}

fn getWindowProp(conn: *c.xcb_connection_t, win: c.xcb_window_t, prop: c.xcb_atom_t) c.xcb_window_t {
    if (prop == 0) return 0;
    const cookie = c.xcb_get_property(conn, 0, win, prop, c.XCB_ATOM_WINDOW, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer c.free(reply);
    if (c.xcb_get_property_value_length(reply) < @as(c_int, @sizeOf(u32))) return 0;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    return p[0];
}

fn readBoolHint(conn: *c.xcb_connection_t, win: c.xcb_window_t, atom: c.xcb_atom_t, def: bool) bool {
    if (atom == 0) return def;
    const cookie = c.xcb_get_property(conn, 0, win, atom, c.XCB_ATOM_CARDINAL, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return def;
    defer c.free(reply);
    if (c.xcb_get_property_value_length(reply) < @as(c_int, @sizeOf(u32))) return def;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    return p[0] != 0;
}

fn hintSourceWindow(conn: *c.xcb_connection_t, win: c.xcb_window_t, atoms: Atoms) c.xcb_window_t {
    const framed_client = getWindowProp(conn, win, atoms.allinwm_frame_client);
    if (framed_client != 0) return framed_client;
    const cookie = c.xcb_query_tree(conn, win);
    const tree = c.xcb_query_tree_reply(conn, cookie, null) orelse return win;
    defer c.free(tree);
    const children = c.xcb_query_tree_children(tree);
    const raw_len = c.xcb_query_tree_children_length(tree);
    const n: usize = if (raw_len > 0) @intCast(raw_len) else 0;
    for (0..n) |j| {
        const child = children[j];
        if (getAtomProp(conn, child, atoms.net_wm_window_type) != 0) return child;
        if (getWindowOpacity(conn, child, atoms.net_wm_window_opacity) != 0xFFFFFFFF) return child;
        if (hasWindowProperty(conn, child, atoms.allinwm_blur)) return child;
        if (hasWindowProperty(conn, child, atoms.allinwm_corner_radius)) return child;
        // Frame buttons created by AllinWM have no EWMH type; skip them.
        // A managed client child usually has _NET_WM_STATE or _NET_WM_WINDOW_TYPE.
        if (hasAtom(conn, child, atoms.net_wm_state, atoms.net_wm_state_fullscreen)) return child;
    }
    return win;
}

fn updateWindowHints(conn: *c.xcb_connection_t, w: *model.Win, atoms: Atoms) void {
    const hint_win = hintSourceWindow(conn, w.id, atoms);
    const wtype = getAtomProp(conn, hint_win, atoms.net_wm_window_type);
    w.is_dock = (wtype != 0 and wtype == atoms.net_wm_window_type_dock);
    w.is_desktop = (wtype != 0 and wtype == atoms.net_wm_window_type_desktop);
    w.is_fullscreen = hasAtom(conn, hint_win, atoms.net_wm_state, atoms.net_wm_state_fullscreen);
    w.opacity = getWindowOpacity(conn, hint_win, atoms.net_wm_window_opacity);

    // COMP-14: optional _ALLINWM_* hints with sensible defaults
    const corners_enabled = !g_no_round_corners and !(g_corner_radius <= 0.0);
    const def_radius: f32 = if (w.is_dock or w.is_desktop or w.is_fullscreen or !corners_enabled) 0 else g_corner_radius;
    w.corner_radius = if (corners_enabled) readCornerRadius(conn, hint_win, atoms.allinwm_corner_radius, def_radius) else 0;
    // auto-skip corners for fullscreen/maximized/dock/desktop (COMP-09)
    if (w.is_dock or w.is_desktop or w.is_fullscreen) w.corner_radius = 0;
    w.blur = readBoolHint(conn, hint_win, atoms.allinwm_blur, w.argb and !w.is_dock);
}

fn attachDamage(conn: *c.xcb_connection_t, w: *model.Win) void {
    if (w.damage != 0) return;
    const dmg = c.xcb_generate_id(conn);
    const ck = c.xcb_damage_create_checked(conn, dmg, w.id, c.XCB_DAMAGE_REPORT_LEVEL_NON_EMPTY);
    const err = c.xcb_request_check(conn, ck);
    if (err != null) {
        c.free(err);
        return;
    }
    w.damage = dmg;
}

fn detachDamage(conn: *c.xcb_connection_t, w: *model.Win) void {
    if (w.damage != 0) {
        _ = c.xcb_damage_destroy(conn, w.damage);
        w.damage = 0;
    }
}

fn detachChildDamages(conn: *c.xcb_connection_t, w: *model.Win) void {
    for (w.child_dmg[0..@as(usize, w.child_dmg_len)]) |d| {
        if (d != 0) _ = c.xcb_damage_destroy(conn, d);
    }
    w.child_dmg = [_]u32{0} ** w.child_dmg.len;
    w.child_dmg_len = 0;
}

fn attachChildDamages(conn: *c.xcb_connection_t, w: *model.Win) void {
    detachChildDamages(conn, w);
    const child_cookie = c.xcb_query_tree(conn, w.id);
    const tr2 = c.xcb_query_tree_reply(conn, child_cookie, null) orelse return;
    defer c.free(tr2);
    const ch = c.xcb_query_tree_children(tr2);
    const raw_n = c.xcb_query_tree_children_length(tr2);
    const nn: usize = if (raw_n > 0) @intCast(raw_n) else 0;
    for (0..nn) |j| {
        const child = ch[j];
        const mask2: u32 = c.XCB_EVENT_MASK_PROPERTY_CHANGE | c.XCB_EVENT_MASK_STRUCTURE_NOTIFY;
        _ = c.xcb_change_window_attributes(conn, child, c.XCB_CW_EVENT_MASK, &mask2);
        const child_dmg = c.xcb_generate_id(conn);
        const ck = c.xcb_damage_create_checked(conn, child_dmg, child, c.XCB_DAMAGE_REPORT_LEVEL_NON_EMPTY);
        const err = c.xcb_request_check(conn, ck);
        if (err != null) {
            c.free(err);
            continue;
        }
        if (w.child_dmg_len < w.child_dmg.len) {
            w.child_dmg[w.child_dmg_len] = child_dmg;
            w.child_dmg_len += 1;
        } else {
            _ = c.xcb_damage_destroy(conn, child_dmg);
        }
    }
}

fn addWindow(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, stack: *model.Stack, win: c.xcb_window_t, atoms: Atoms) void {
    if (stack.indexOf(win) != null) return;
    if (win == g_owner_win) return;
    const tree_cookie = c.xcb_query_tree(conn, win);
    const tree = c.xcb_query_tree_reply(conn, tree_cookie, null);
    if (tree == null) return;
    defer c.free(tree);
    if (tree.*.parent != screen.root) return;

    const geo_cookie = c.xcb_get_geometry(conn, win);
    const attr_cookie = c.xcb_get_window_attributes(conn, win);
    const geo = c.xcb_get_geometry_reply(conn, geo_cookie, null);
    const attr = c.xcb_get_window_attributes_reply(conn, attr_cookie, null);
    if (geo == null or attr == null) {
        if (geo != null) c.free(geo);
        if (attr != null) c.free(attr);
        return;
    }
    defer c.free(geo);
    defer c.free(attr);

    var w: model.Win = .{
        .id = win,
        .x = geo.*.x,
        .y = geo.*.y,
        .w = geo.*.width,
        .h = geo.*.height,
        .border_w = geo.*.border_width,
        .mapped = attr.*.map_state != c.XCB_MAP_STATE_UNMAPPED,
        .override_redirect = attr.*.override_redirect != 0,
        .argb = (geo.*.depth == 32),
        .damaged = true,
        .anim_alpha = 0.0,
        .anim_scale = 0.92,
    };

    const mask: u32 = c.XCB_EVENT_MASK_PROPERTY_CHANGE | c.XCB_EVENT_MASK_STRUCTURE_NOTIFY;
    _ = c.xcb_change_window_attributes(conn, win, c.XCB_CW_EVENT_MASK, &mask);
    updateWindowHints(conn, &w, atoms);
    if (w.mapped) {
        attachDamage(conn, &w);
        w.anim_alpha = 1.0;
        w.anim_scale = 1.0;
    }
    if (!stack.add(w)) {
        detachDamage(conn, &w);
        freePixmap(conn, &w);
        return;
    }
    // For reparented WM frames, subscribe to client child property changes so
    // opacity/type/fullscreen hints on the client trigger updates.
    if (stack.getMut(win)) |sw| attachChildDamages(conn, sw);
}

fn queryTree(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, stack: *model.Stack, atoms: Atoms) void {
    const cookie = c.xcb_query_tree(conn, screen.root);
    const reply = c.xcb_query_tree_reply(conn, cookie, null);
    if (reply == null) return;
    defer c.free(reply);
    const len = c.xcb_query_tree_children_length(reply);
    const children: [*]c.xcb_window_t = c.xcb_query_tree_children(reply);
    var i: usize = 0;
    while (i < @as(usize, @intCast(len))) : (i += 1) {
        addWindow(conn, screen, stack, children[i], atoms);
    }
}

fn getActiveWindow(conn: *c.xcb_connection_t, root: c.xcb_window_t, atom: c.xcb_atom_t) c.xcb_window_t {
    if (atom == 0) return 0;
    const cookie = c.xcb_get_property(conn, 0, root, atom, c.XCB_ATOM_WINDOW, 0, 1);
    const reply = c.xcb_get_property_reply(conn, cookie, null);
    if (reply == null) return 0;
    defer c.free(reply);
    if (c.xcb_get_property_value_length(reply) < @as(c_int, @sizeOf(u32))) return 0;
    const p: [*]align(1) const u32 = @ptrCast(c.xcb_get_property_value(reply));
    return p[0];
}

fn resolveActiveFrame(conn: *c.xcb_connection_t, stack: *const model.Stack, atoms: Atoms, active: c.xcb_window_t) c.xcb_window_t {
    if (active == 0) return 0;
    if (stack.indexOf(active) != null) return active;
    for (stack.items[0..stack.len]) |w| {
        if (getWindowProp(conn, w.id, atoms.allinwm_frame_client) == active) return w.id;
    }
    return active;
}

fn stepAnims(conn: *c.xcb_connection_t, stack: *model.Stack, dt: f32) bool {
    var any = false;
    var i: usize = 0;
    while (i < stack.len) {
        var w = &stack.items[i];
        var a: logic.Spring = .{ .value = w.anim_alpha, .velocity = w.anim_alpha_vel, .target = if (w.anim_closing) 0 else 1 };
        var s: logic.Spring = .{ .value = w.anim_scale, .velocity = w.anim_scale_vel, .target = if (w.anim_closing) 0.92 else 1 };
        if (g_no_animations) {
            a.value = a.target;
            a.velocity = 0;
            s.value = s.target;
            s.velocity = 0;
        } else {
            a.step(dt);
            s.step(dt);
        }
        w.anim_alpha = a.value;
        w.anim_alpha_vel = a.velocity;
        w.anim_scale = s.value;
        w.anim_scale_vel = s.velocity;
        if (w.anim_closing and a.done()) {
            detachDamage(conn, w);
            detachChildDamages(conn, w);
            freePixmap(conn, w);
            glDestroyTexture(&w.tex);
            _ = stack.remove(w.id);
            any = true;
            continue;
        }
        if (!a.done() or !s.done()) any = true;
        i += 1;
    }
    return any;
}

fn drawFullscreenTex(gl: *GlCtx, tex: c.GLuint, sw: f32, sh: f32) void {
    c.glUseProgram(gl.prog);
    c.glBindBuffer(c.GL_ARRAY_BUFFER, gl.vbo);
    c.glEnableVertexAttribArray(@intCast(gl.a_pos));
    c.glEnableVertexAttribArray(@intCast(gl.a_uv));
    c.glVertexAttribPointer(@intCast(gl.a_pos), 2, c.GL_FLOAT, c.GL_FALSE, 4 * @sizeOf(f32), @ptrFromInt(0));
    c.glVertexAttribPointer(@intCast(gl.a_uv), 2, c.GL_FLOAT, c.GL_FALSE, 4 * @sizeOf(f32), @ptrFromInt(2 * @sizeOf(f32)));
    c.glActiveTexture(c.GL_TEXTURE0);
    c.glBindTexture(c.GL_TEXTURE_2D, tex);
    c.glUniform1i(gl.u_tex, 0);
    c.glUniform4f(gl.u_rect, 0, 0, sw, sh);
    c.glUniform2f(gl.u_size, sw, sh);
    c.glUniform1f(gl.u_radius, 0);
    c.glUniform1f(gl.u_alpha, 1.0);
    c.glUniform1f(gl.u_shadow, 0);
    c.glUniform2f(gl.u_screen, sw, sh);
    c.glDrawArrays(c.GL_TRIANGLES, 0, 6);
}

fn runKawaseBlur(gl: *GlCtx, sw: c_int, sh: c_int) void {
    initBlur(gl, sw, sh);
    if (gl.blur_prog_down == 0 or gl.blur_prog_up == 0 or gl.fbo_scene == 0) return;
    const w = gl.blur_w;
    const h = gl.blur_h;
    const w2 = @max(@divTrunc(w, 2), 1);
    const h2 = @max(@divTrunc(h, 2), 1);

    c.glBindBuffer(c.GL_ARRAY_BUFFER, gl.vbo);
    c.glEnableVertexAttribArray(@intCast(gl.blur_a_pos));
    c.glEnableVertexAttribArray(@intCast(gl.blur_a_uv));
    c.glVertexAttribPointer(@intCast(gl.blur_a_pos), 2, c.GL_FLOAT, c.GL_FALSE, 4 * @sizeOf(f32), @ptrFromInt(0));
    c.glVertexAttribPointer(@intCast(gl.blur_a_uv), 2, c.GL_FLOAT, c.GL_FALSE, 4 * @sizeOf(f32), @ptrFromInt(2 * @sizeOf(f32)));

    // downsample scene -> A
    c.glBindFramebuffer(c.GL_FRAMEBUFFER, gl.fbo_a);
    c.glViewport(0, 0, w, h);
    c.glUseProgram(gl.blur_prog_down);
    c.glActiveTexture(c.GL_TEXTURE0);
    c.glBindTexture(c.GL_TEXTURE_2D, gl.tex_scene);
    c.glUniform1i(gl.blur_u_tex, 0);
    c.glUniform2f(gl.blur_u_halfpixel, 0.5 / @as(f32, @floatFromInt(sw)), 0.5 / @as(f32, @floatFromInt(sh)));
    c.glUniform1f(gl.blur_u_offset, 1.0);
    c.glDrawArrays(c.GL_TRIANGLES, 0, 6);

    // downsample A -> B
    c.glBindFramebuffer(c.GL_FRAMEBUFFER, gl.fbo_b);
    c.glViewport(0, 0, w2, h2);
    c.glBindTexture(c.GL_TEXTURE_2D, gl.tex_a);
    c.glUniform2f(gl.blur_u_halfpixel, 0.5 / @as(f32, @floatFromInt(w)), 0.5 / @as(f32, @floatFromInt(h)));
    c.glUniform1f(gl.blur_u_offset, 1.0);
    c.glDrawArrays(c.GL_TRIANGLES, 0, 6);

    // upsample B -> A
    c.glBindFramebuffer(c.GL_FRAMEBUFFER, gl.fbo_a);
    c.glViewport(0, 0, w, h);
    c.glUseProgram(gl.blur_prog_up);
    c.glActiveTexture(c.GL_TEXTURE0);
    c.glBindTexture(c.GL_TEXTURE_2D, gl.tex_b);
    c.glUniform1i(gl.blur_u_tex_up, 0);
    c.glUniform2f(gl.blur_u_halfpixel_up, 0.5 / @as(f32, @floatFromInt(w2)), 0.5 / @as(f32, @floatFromInt(h2)));
    c.glUniform1f(gl.blur_u_offset_up, 2.0);
    c.glDrawArrays(c.GL_TRIANGLES, 0, 6);

    c.glBindFramebuffer(c.GL_FRAMEBUFFER, 0);
}

fn paintScene(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, stack: *model.Stack, gl: *GlCtx, root: c.xcb_window_t, atoms: Atoms, draw_shadows: bool, skip_blur_windows: bool) void {
    const draw_shadows_effective = draw_shadows and !g_no_shadow;
    const sw: f32 = @floatFromInt(screen.width_in_pixels);
    const sh: f32 = @floatFromInt(screen.height_in_pixels);
    c.glViewport(0, 0, screen.width_in_pixels, screen.height_in_pixels);
    c.glClearColor(0.16, 0.16, 0.18, 1.0);
    c.glClear(c.GL_COLOR_BUFFER_BIT);

    // root wallpaper if available
    if (gl.root_tex != 0) {
        drawFullscreenTex(gl, gl.root_tex, sw, sh);
    }

    const active = resolveActiveFrame(conn, stack, atoms, getActiveWindow(conn, root, atoms.net_active_window));

    if (draw_shadows_effective) {
        for (stack.items[0..stack.len]) |*w| {
            if (!w.mapped and !w.anim_closing) continue;
            if (skip_blur_windows and w.blur) continue;
            if (w.is_desktop or w.is_dock) continue;
            if (w.unredirected) continue;
            if (w.w == 0 or w.h == 0) continue;
            const alpha = logic.clamp01(w.anim_alpha) * (@as(f32, @floatFromInt(w.opacity >> 16)) / 65535.0);
            if (alpha <= 0.01) continue;
            const ww: f32 = @floatFromInt(@as(u32, w.w) + @as(u32, w.border_w) * 2);
            const wh: f32 = @floatFromInt(@as(u32, w.h) + @as(u32, w.border_w) * 2);
            const sc = w.anim_scale;
            const cx = @as(f32, @floatFromInt(w.x)) + ww / 2.0;
            const cy = @as(f32, @floatFromInt(w.y)) + wh / 2.0;
            const dw = ww * sc;
            const dh = wh * sc;
            const dx = cx - dw / 2.0;
            const dy = cy - dh / 2.0;
            const lift: f32 = if (active == w.id) 14.0 else 8.0;
            drawQuad(gl, 0, dx - lift, dy - lift + 4.0, dw + lift * 2.0, dh + lift * 2.0, sw, sh, w.corner_radius + lift, alpha, true);
        }
    }

    for (stack.items[0..stack.len]) |*w| {
        if (!w.mapped and !w.anim_closing) continue;
        if (skip_blur_windows and w.blur) continue;
        if (w.unredirected) continue;
        if (w.w == 0 or w.h == 0) continue;
        if (!prepareWindowTexture(conn, gl, w)) continue;
        const alpha = logic.clamp01(w.anim_alpha) * (@as(f32, @floatFromInt(w.opacity >> 16)) / 65535.0);
        if (alpha <= 0.01) continue;
        const ww: f32 = @floatFromInt(@as(u32, w.w) + @as(u32, w.border_w) * 2);
        const wh: f32 = @floatFromInt(@as(u32, w.h) + @as(u32, w.border_w) * 2);
        const sc = w.anim_scale;
        const cx = @as(f32, @floatFromInt(w.x)) + ww / 2.0;
        const cy = @as(f32, @floatFromInt(w.y)) + wh / 2.0;
        const dw = ww * sc;
        const dh = wh * sc;
        const dx = cx - dw / 2.0;
        const dy = cy - dh / 2.0;
        drawQuad(gl, w.tex, dx, dy, dw, dh, sw, sh, w.corner_radius, alpha, false);
    }
}

fn paintAll(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, stack: *model.Stack, gl: *GlCtx, root: c.xcb_window_t, atoms: Atoms) void {
    const sw: f32 = @floatFromInt(screen.width_in_pixels);
    const sh: f32 = @floatFromInt(screen.height_in_pixels);
    const sw_i: c_int = @intCast(screen.width_in_pixels);
    const sh_i: c_int = @intCast(screen.height_in_pixels);

    // detect if any blur window is visible (COMP-11)
    var need_blur = false;
    if (g_no_blur) {
        if (gl.fbo_scene != 0 or gl.tex_a != 0 or gl.tex_b != 0) destroyBlur(gl);
    } else {
        for (stack.items[0..stack.len]) |w| {
            if ((w.mapped or w.anim_closing) and w.blur and !w.unredirected) { need_blur = true; break; }
        }
        if (!need_blur and (gl.fbo_scene != 0 or gl.tex_a != 0 or gl.tex_b != 0)) destroyBlur(gl);
    }

    if (need_blur) {
        // Render non-blur windows to offscreen, blur the background, then present it with sharp windows on top.
        initBlur(gl, sw_i, sh_i);
        const blur_ready = gl.fbo_scene != 0 and gl.tex_scene != 0 and gl.tex_a != 0 and gl.tex_b != 0 and gl.fbo_a != 0 and gl.fbo_b != 0 and gl.blur_prog_down != 0 and gl.blur_prog_up != 0;
        if (!blur_ready) {
            if (!g_blur_fallback_logged) {
                std.log.warn("blur resources unavailable; falling back to non-blur compositing", .{});
                g_blur_fallback_logged = true;
            }
            paintScene(conn, screen, stack, gl, root, atoms, true, false);
        } else {
            c.glBindFramebuffer(c.GL_FRAMEBUFFER, gl.fbo_scene);
            // blur windows stay out of the blurred base and are drawn sharp over it below.
            paintScene(conn, screen, stack, gl, root, atoms, true, true);
            runKawaseBlur(gl, sw_i, sh_i);

            // draw blurred background to screen
            c.glBindFramebuffer(c.GL_FRAMEBUFFER, 0);
            c.glViewport(0, 0, sw_i, sh_i);
            c.glClearColor(0.16, 0.16, 0.18, 1.0);
            c.glClear(c.GL_COLOR_BUFFER_BIT);
            // draw blurred tex (tex_a) as fullscreen
            // use blur program to sample tex_a fullscreen via a simple draw
            c.glUseProgram(gl.prog);
            c.glBindBuffer(c.GL_ARRAY_BUFFER, gl.vbo);
            c.glEnableVertexAttribArray(@intCast(gl.a_pos));
            c.glEnableVertexAttribArray(@intCast(gl.a_uv));
            c.glVertexAttribPointer(@intCast(gl.a_pos), 2, c.GL_FLOAT, c.GL_FALSE, 4 * @sizeOf(f32), @ptrFromInt(0));
            c.glVertexAttribPointer(@intCast(gl.a_uv), 2, c.GL_FLOAT, c.GL_FALSE, 4 * @sizeOf(f32), @ptrFromInt(2 * @sizeOf(f32)));
            c.glActiveTexture(c.GL_TEXTURE0);
            c.glBindTexture(c.GL_TEXTURE_2D, gl.tex_a);
            c.glUniform1i(gl.u_tex, 0);
            // flip Y for FBO texture
            c.glUniform4f(gl.u_rect, 0, sh, sw, -sh);
            c.glUniform2f(gl.u_size, sw, sh);
            c.glUniform1f(gl.u_radius, 0);
            c.glUniform1f(gl.u_alpha, 1.0);
            c.glUniform1f(gl.u_shadow, 0);
            c.glUniform2f(gl.u_screen, sw, sh);
            c.glDrawArrays(c.GL_TRIANGLES, 0, 6);

            // draw windows on top (translucent/blur windows blend over blurred bg)
            // redraw scene windows (no clear) so windows appear sharp on top
            // shadows
            const active = resolveActiveFrame(conn, stack, atoms, getActiveWindow(conn, root, atoms.net_active_window));
            if (!g_no_shadow) {
                for (stack.items[0..stack.len]) |*w| {
                    if (!w.mapped and !w.anim_closing) continue;
                    if (w.is_desktop or w.is_dock) continue;
                    if (w.unredirected) continue;
                    if (w.w == 0 or w.h == 0) continue;
                    const alpha = logic.clamp01(w.anim_alpha) * (@as(f32, @floatFromInt(w.opacity >> 16)) / 65535.0);
                    if (alpha <= 0.01) continue;
                    const ww: f32 = @floatFromInt(@as(u32, w.w) + @as(u32, w.border_w) * 2);
                    const wh: f32 = @floatFromInt(@as(u32, w.h) + @as(u32, w.border_w) * 2);
                    const sc = w.anim_scale;
                    const cx2 = @as(f32, @floatFromInt(w.x)) + ww / 2.0;
                    const cy2 = @as(f32, @floatFromInt(w.y)) + wh / 2.0;
                    const dw = ww * sc;
                    const dh = wh * sc;
                    const dx = cx2 - dw / 2.0;
                    const dy = cy2 - dh / 2.0;
                    const lift: f32 = if (active == w.id) 14.0 else 8.0;
                    drawQuad(gl, 0, dx - lift, dy - lift + 4.0, dw + lift * 2.0, dh + lift * 2.0, sw, sh, w.corner_radius + lift, alpha, true);
                }
            }
            for (stack.items[0..stack.len]) |*w| {
                if (!w.mapped and !w.anim_closing) continue;
                if (w.unredirected) continue;
                if (w.w == 0 or w.h == 0) continue;
                if (!prepareWindowTexture(conn, gl, w)) continue;
                const alpha = logic.clamp01(w.anim_alpha) * (@as(f32, @floatFromInt(w.opacity >> 16)) / 65535.0);
                if (alpha <= 0.01) continue;
                const ww: f32 = @floatFromInt(@as(u32, w.w) + @as(u32, w.border_w) * 2);
                const wh: f32 = @floatFromInt(@as(u32, w.h) + @as(u32, w.border_w) * 2);
                const sc = w.anim_scale;
                const cx2 = @as(f32, @floatFromInt(w.x)) + ww / 2.0;
                const cy2 = @as(f32, @floatFromInt(w.y)) + wh / 2.0;
                const dw = ww * sc;
                const dh = wh * sc;
                const dx = cx2 - dw / 2.0;
                const dy = cy2 - dh / 2.0;
                drawQuad(gl, w.tex, dx, dy, dw, dh, sw, sh, w.corner_radius, alpha, false);
            }
        }
    } else {
        paintScene(conn, screen, stack, gl, root, atoms, true, false);
    }

    _ = c.eglSwapBuffers(gl.display, gl.surface);
}

fn unredirectEligible(w: *const model.Win, screen: *const c.xcb_screen_t) bool {
    if (!w.mapped or !w.is_fullscreen or w.is_dock or w.is_desktop) return false;
    if (w.argb or w.opacity != 0xFFFFFFFF or !(w.corner_radius <= 0.0) or (w.blur and !g_no_blur) or w.anim_closing) return false;
    if (w.x > 0 or w.y > 0) return false;
    if (@as(i32, w.x) + @as(i32, w.w) < @as(i32, screen.width_in_pixels)) return false;
    if (@as(i32, w.y) + @as(i32, w.h) < @as(i32, screen.height_in_pixels)) return false;
    if (@abs(w.anim_alpha - 1.0) >= 0.001 or @abs(w.anim_scale - 1.0) >= 0.001) return false;
    if (@abs(w.anim_alpha_vel) >= 0.01 or @abs(w.anim_scale_vel) >= 0.01) return false;
    return true;
}

fn updateFullscreenUnredirect(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, stack: *model.Stack) bool {
    // COMP-12: unredirect one fullscreen opaque window covering screen, if any.
    var found: ?*model.Win = null;
    if (!g_no_unredirect) {
        var i: usize = stack.len;
        while (i > 0) {
            i -= 1;
            const w = &stack.items[i];
            if (!w.mapped) continue;
            // Topmost mapped window decides: only unredirect if it is eligible.
            if (unredirectEligible(w, screen)) found = w;
            break;
        }
    }
    var changed = false;
    for (stack.items[0..stack.len]) |*w| {
        const should = (found != null and found.?.id == w.id);
        if (should and !w.unredirected) {
            _ = c.xcb_composite_unredirect_window(conn, w.id, c.XCB_COMPOSITE_REDIRECT_MANUAL);
            w.unredirected = true;
            detachDamage(conn, w);
            detachChildDamages(conn, w);
            changed = true;
        } else if (!should and w.unredirected) {
            _ = c.xcb_composite_redirect_window(conn, w.id, c.XCB_COMPOSITE_REDIRECT_MANUAL);
            w.unredirected = false;
            w.damaged = true;
            freePixmap(conn, w);
            glDestroyTexture(&w.tex);
            if (w.mapped) {
                attachDamage(conn, w);
                attachChildDamages(conn, w);
            }
            changed = true;
        }
    }
    return changed;
}

fn nowNs() i128 {
    var ts: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &ts);
    return @as(i128, ts.tv_sec) * 1_000_000_000 + ts.tv_nsec;
}

fn cpuNs() i128 {
    var ts: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_PROCESS_CPUTIME_ID, &ts);
    return @as(i128, ts.tv_sec) * 1_000_000_000 + ts.tv_nsec;
}

fn nsToMs(ns: i128) f64 {
    return @as(f64, @floatFromInt(ns)) / 1_000_000.0;
}

fn glHasExtension(name: []const u8) bool {
    const ptr = c.glGetString(c.GL_EXTENSIONS) orelse return false;
    const hay = std.mem.span(@as([*:0]const u8, @ptrCast(ptr)));
    var it = std.mem.tokenizeScalar(u8, hay, ' ');
    while (it.next()) |ext| {
        if (std.mem.eql(u8, ext, name)) return true;
    }
    return false;
}

const GpuTimer = struct {
    supported: bool = false,
    unavailable_logged: bool = false,
    pending: bool = false,
    query_id: c.GLuint = 0,
    frames: u64 = 0,
    total_ms: f64 = 0,
    min_ms: f64 = 0,
    max_ms: f64 = 0,

    fn init() GpuTimer {
        var gt: GpuTimer = .{};
        if (!glHasExtension("GL_EXT_disjoint_timer_query")) {
            std.log.info("comp metrics: GPU busy-time unavailable (no GL_EXT_disjoint_timer_query)", .{});
            gt.unavailable_logged = true;
            return gt;
        }
        // Extension present, but runtime function pointers/types for timer queries are not wired in this GLES2 build.
        // Keep reporting honest/capability-gated rather than faking measurements.
        std.log.info("comp metrics: GPU busy-time unavailable (GL_EXT_disjoint_timer_query present but timer-query collection not enabled in this build)", .{});
        gt.unavailable_logged = true;
        return gt;
    }

    fn reset(self: *GpuTimer) void {
        self.frames = 0;
        self.total_ms = 0;
        self.min_ms = 0;
        self.max_ms = 0;
        self.pending = false;
    }
};

fn logCompMetrics(prefix: []const u8, stats: *const model.FrameStats, wall_ns: i128, cpu_delta_ns: i128, gpu: *const GpuTimer) void {
    const wall_ms = nsToMs(wall_ns);
    const cpu_pct = if (wall_ns > 0) (@as(f64, @floatFromInt(cpu_delta_ns)) * 100.0 / @as(f64, @floatFromInt(wall_ns))) else 0.0;
    const frame_avg = model.FrameStats.avg(stats.frame_ms_total, stats.frames_painted);
    const paint_avg = model.FrameStats.avg(stats.paint_ms_total, stats.frames_painted);
    const latency_avg = model.FrameStats.avg(stats.latency_ms_total, stats.latency_samples);
    const gpu_avg = model.FrameStats.avg(gpu.total_ms, gpu.frames);
    std.log.info(
        "comp metrics ({s}): frames={d} frame_ms min={d:.3} avg={d:.3} max={d:.3} paint_ms min={d:.3} avg={d:.3} max={d:.3} latency_ms min={d:.3} avg={d:.3} max={d:.3} samples={d} anim_frames={d} idle_no_paint_wakes={d} cpu_pct={d:.2} (process CPU-time delta / wall-time delta, one-core basis) gpu_ms min={d:.3} avg={d:.3} max={d:.3} gpu_frames={d} gpu_supported={d} interval_ms={d:.1}",
        .{
            prefix,
            stats.frames_painted,
            stats.frame_ms_min,
            frame_avg,
            stats.frame_ms_max,
            stats.paint_ms_min,
            paint_avg,
            stats.paint_ms_max,
            stats.latency_ms_min,
            latency_avg,
            stats.latency_ms_max,
            stats.latency_samples,
            stats.anim_frames,
            stats.idle_no_paint_wakes,
            cpu_pct,
            gpu.min_ms,
            gpu_avg,
            gpu.max_ms,
            gpu.frames,
            @as(u8, if (gpu.supported) 1 else 0),
            wall_ms,
        },
    );
}

fn eventLoop(conn: *c.xcb_connection_t, screen: *c.xcb_screen_t, stack: *model.Stack, gl: *GlCtx, atoms: Atoms, sfd: c_int, efd: c_int) bool {
    const root = screen.root;
    const damage_base = extensionFirstEvent(conn, "DAMAGE");
    const damage_notify = damage_base + @as(u8, @intCast(c.XCB_DAMAGE_NOTIFY));

    var need_paint = true;
    var last_ts: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &last_ts);
    var last_ns: i128 = @as(i128, last_ts.tv_sec) * 1_000_000_000 + last_ts.tv_nsec;
    var last_paint_ns: i128 = last_ns;

    var stats: model.FrameStats = .{};
    var gpu_timer = GpuTimer.init();
    var metrics_wall_start_ns: i128 = last_ns;
    var metrics_cpu_start_ns: i128 = cpuNs();
    var damage_pending_ns: ?i128 = null;
    var metrics_snapshot_requested = false;
    const metrics_interval_ns: i128 = 5 * std.time.ns_per_s;
    const metrics_interval_frames: u64 = 300;

    var pending_ev: ?*c.xcb_generic_event_t = null;
    while (true) {
        // drain all pending events (COMP-08 coalesce)
        while (true) {
            const ev = pending_ev orelse c.xcb_poll_for_event(conn);
            pending_ev = null;
            if (ev == null) break;
            defer c.free(ev);
            const etype = ev.*.response_type & 0x7f;
            switch (etype) {
                c.XCB_CREATE_NOTIFY => {
                    const e: *c.xcb_create_notify_event_t = @ptrCast(@alignCast(ev));
                    addWindow(conn, screen, stack, e.window, atoms);
                },
                c.XCB_DESTROY_NOTIFY => {
                    const e: *c.xcb_destroy_notify_event_t = @ptrCast(@alignCast(ev));
                    if (stack.getMut(e.window)) |w| {
                        detachDamage(conn, w);
                        detachChildDamages(conn, w);
                        freePixmap(conn, w);
                        glDestroyTexture(&w.tex);
                        _ = stack.remove(e.window);
                        need_paint = true;
                    } else {
                        // Child window of tracked frame: mark parent damaged.
                        // The destroyed window cannot be queried; use event parent when available.
                        var damaged_parent = false;
                        if (e.event != e.window and e.event != root) {
                            if (stack.getMut(e.event)) |pw| {
                                pw.damaged = true;
                                need_paint = true;
                                damaged_parent = true;
                            }
                        }
                        if (!damaged_parent) {
                            const tree_cookie = c.xcb_query_tree(conn, e.window);
                            if (c.xcb_query_tree_reply(conn, tree_cookie, null)) |tr| {
                                defer c.free(tr);
                                if (stack.getMut(tr.*.parent)) |pw| {
                                    pw.damaged = true;
                                    need_paint = true;
                                }
                            }
                        }
                    }
                },
                c.XCB_MAP_NOTIFY => {
                    const e: *c.xcb_map_notify_event_t = @ptrCast(@alignCast(ev));
                    if (stack.indexOf(e.window) == null) addWindow(conn, screen, stack, e.window, atoms);
                    if (stack.getMut(e.window)) |w| {
                        const was_mapped = w.mapped and !w.anim_closing;
                        w.mapped = true;
                        w.damaged = true;
                        if (!was_mapped) {
                            w.anim_closing = false;
                            w.anim_alpha = 0.0;
                            w.anim_alpha_vel = 0.0;
                            w.anim_scale = 0.92;
                            w.anim_scale_vel = 0.0;
                            freePixmap(conn, w);
                            glDestroyTexture(&w.tex);
                            attachChildDamages(conn, w);
                        }
                        attachDamage(conn, w);
                        updateWindowHints(conn, w, atoms);
                    }
                    need_paint = true;
                },
                c.XCB_UNMAP_NOTIFY => {
                    const e: *c.xcb_unmap_notify_event_t = @ptrCast(@alignCast(ev));
                    if (stack.getMut(e.window)) |w| {
                        const attr_cookie = c.xcb_get_window_attributes(conn, e.window);
                        const attr = c.xcb_get_window_attributes_reply(conn, attr_cookie, null);
                        var still_viewable = false;
                        if (attr != null) {
                            still_viewable = attr.*.map_state == c.XCB_MAP_STATE_VIEWABLE;
                            c.free(attr);
                        }
                        if (still_viewable) {
                            w.damaged = true;
                            need_paint = true;
                        } else if (w.unredirected) {
                            // Unredirected window has no managed backing store; remove immediately.
                            _ = c.xcb_composite_redirect_window(conn, w.id, c.XCB_COMPOSITE_REDIRECT_MANUAL);
                            w.unredirected = false;
                            detachDamage(conn, w);
                            detachChildDamages(conn, w);
                            freePixmap(conn, w);
                            glDestroyTexture(&w.tex);
                            _ = stack.remove(e.window);
                            need_paint = true;
                        } else {
                            // COMP-13: animate out then remove; keep pixmap/texture for fade-out.
                            w.anim_closing = true;
                            w.mapped = false;
                            detachDamage(conn, w);
                            detachChildDamages(conn, w);
                            need_paint = true;
                        }
                    } else {
                        var damaged_parent = false;
                        if (e.event != e.window and e.event != root) {
                            if (stack.getMut(e.event)) |pw| {
                                pw.damaged = true;
                                need_paint = true;
                                damaged_parent = true;
                            }
                        }
                        if (!damaged_parent) {
                            const tree_cookie = c.xcb_query_tree(conn, e.window);
                            if (c.xcb_query_tree_reply(conn, tree_cookie, null)) |tr| {
                                defer c.free(tr);
                                if (stack.getMut(tr.*.parent)) |pw| {
                                    pw.damaged = true;
                                    need_paint = true;
                                }
                            }
                        }
                    }
                },
                c.XCB_CONFIGURE_NOTIFY => {
                    const e: *c.xcb_configure_notify_event_t = @ptrCast(@alignCast(ev));
                    if (e.window == root) {
                        const size_changed = (screen.width_in_pixels != e.width or screen.height_in_pixels != e.height);
                        if (e.width == 0 or e.height == 0) {
                            screen.width_in_pixels = e.width;
                            screen.height_in_pixels = e.height;
                            continue;
                        }
                        screen.width_in_pixels = e.width;
                        screen.height_in_pixels = e.height;
                        if (size_changed) {
                            destroyBlur(gl);
                            initBlur(gl, @intCast(e.width), @intCast(e.height));
                            c.glViewport(0, 0, @intCast(e.width), @intCast(e.height));
                        }
                        need_paint = true;
                        continue;
                    }
                    if (stack.getMut(e.window)) |w| {
                        const size_changed = (w.w != e.width or w.h != e.height or w.border_w != e.border_width);
                        w.x = e.x;
                        w.y = e.y;
                        w.w = e.width;
                        w.h = e.height;
                        w.border_w = e.border_width;
                        w.override_redirect = (e.override_redirect != 0);
                        if (size_changed and !w.anim_closing) {
                            freePixmap(conn, w);
                            glDestroyTexture(&w.tex);
                            w.damaged = true;
                        }
                        if (e.above_sibling == 0) stack.moveToBottom(e.window) else stack.moveAbove(e.window, e.above_sibling);
                        need_paint = true;
                    }
                },
                c.XCB_REPARENT_NOTIFY => {
                    const e: *c.xcb_reparent_notify_event_t = @ptrCast(@alignCast(ev));
                    if (e.parent == screen.root) {
                        if (stack.indexOf(e.window) == null) {
                            addWindow(conn, screen, stack, e.window, atoms);
                        } else if (stack.getMut(e.window)) |w| {
                            const geo_cookie = c.xcb_get_geometry(conn, e.window);
                            const geo = c.xcb_get_geometry_reply(conn, geo_cookie, null);
                            if (geo != null) {
                                defer c.free(geo);
                                const size_changed = (w.w != geo.*.width or w.h != geo.*.height or w.border_w != geo.*.border_width);
                                w.x = geo.*.x;
                                w.y = geo.*.y;
                                w.w = geo.*.width;
                                w.h = geo.*.height;
                                w.border_w = geo.*.border_width;
                                if (size_changed and !w.anim_closing) {
                                    freePixmap(conn, w);
                                    glDestroyTexture(&w.tex);
                                }
                                w.damaged = true;
                            }
                        }
                        need_paint = true;
                    } else if (stack.getMut(e.window)) |w| {
                        detachDamage(conn, w);
                        detachChildDamages(conn, w);
                        freePixmap(conn, w);
                        glDestroyTexture(&w.tex);
                        _ = stack.remove(e.window);
                        if (stack.getMut(e.parent)) |pw| {
                            pw.damaged = true;
                        }
                        need_paint = true;
                    } else {
                        if (stack.getMut(e.parent)) |pw| {
                            pw.damaged = true;
                            need_paint = true;
                        }
                    }
                },
                c.XCB_CIRCULATE_NOTIFY => {
                    const e: *c.xcb_circulate_notify_event_t = @ptrCast(@alignCast(ev));
                    if (e.place == c.XCB_PLACE_ON_TOP) {
                        stack.moveToTop(e.window);
                    } else if (e.place == c.XCB_PLACE_ON_BOTTOM) {
                        stack.moveToBottom(e.window);
                    }
                    need_paint = true;
                },
                c.XCB_PROPERTY_NOTIFY => {
                    const e: *c.xcb_property_notify_event_t = @ptrCast(@alignCast(ev));
                    if (e.window == root) {
                        const root_pix = (e.atom == atoms.xrootpmap_id);
                        const config_status = (e.atom == atoms.allinwm_config_status and e.state == c.XCB_PROPERTY_NEW_VALUE);
                        const active_changed = (e.atom == atoms.net_active_window);
                        if (!root_pix and !config_status and !active_changed) continue;
                        if (root_pix) updateRootPixmap(conn, screen, gl, atoms);
                        if (config_status) reloadCompConfig(conn, stack, atoms, "root _ALLINWM_CONFIG_STATUS");
                        need_paint = true;
                    } else {
                        const relevant = (e.atom == atoms.net_wm_window_opacity or
                            e.atom == atoms.net_wm_window_type or
                            e.atom == atoms.net_wm_state or
                            e.atom == atoms.allinwm_corner_radius or
                            e.atom == atoms.allinwm_blur);
                        if (!relevant) continue;
                        if (stack.getMut(e.window)) |w| {
                            updateWindowHints(conn, w, atoms);
                            if (e.atom == atoms.net_wm_window_opacity) w.damaged = true;
                            need_paint = true;
                        } else {
                            // Reparented client child: apply hint updates to tracked parent frame.
                            const tree_cookie = c.xcb_query_tree(conn, e.window);
                            if (c.xcb_query_tree_reply(conn, tree_cookie, null)) |tr| {
                                defer c.free(tr);
                                if (stack.getMut(tr.*.parent)) |w| {
                                    updateWindowHints(conn, w, atoms);
                                    if (e.atom == atoms.net_wm_window_opacity) w.damaged = true;
                                    need_paint = true;
                                }
                            }
                        }
                    }
                },
                c.XCB_SELECTION_CLEAR => {
                    const e: *c.xcb_selection_clear_event_t = @ptrCast(@alignCast(ev));
                    if (e.selection == atoms.wm_cm_s) {
                        std.log.info("_NET_WM_CM_S selection lost, exiting", .{});
                        return false;
                    }
                },
                else => {
                    if (etype == damage_notify) {
                        const e: *c.xcb_damage_notify_event_t = @ptrCast(@alignCast(ev));
                        _ = c.xcb_damage_subtract(conn, e.damage, c.XCB_NONE, c.XCB_NONE);
                        var target: c.xcb_drawable_t = e.drawable;
                        if (stack.getMut(target) == null) {
                            // Damage may come from a reparented client child.
                            const tree_cookie = c.xcb_query_tree(conn, @intCast(target));
                            if (c.xcb_query_tree_reply(conn, tree_cookie, null)) |tr| {
                                defer c.free(tr);
                                if (stack.getMut(tr.*.parent)) |_| target = tr.*.parent;
                            }
                        }
                        if (stack.getMut(target)) |w| {
                            if (w.unredirected) continue;
                            w.damaged = true;
                            need_paint = true;
                            if (damage_pending_ns == null) damage_pending_ns = nowNs();
                        }
                    }
                },
            }
        }

        if (updateFullscreenUnredirect(conn, screen, stack)) need_paint = true;

        var now_ts: c.struct_timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now_ts);
        const now: i128 = @as(i128, now_ts.tv_sec) * 1_000_000_000 + now_ts.tv_nsec;
        const dt_ns = now - last_ns;
        last_ns = now;
        const dt: f32 = @floatCast(@min(@as(f64, @floatFromInt(dt_ns)) / 1_000_000_000.0, 0.05));

        const animating = stepAnims(conn, stack, dt);
        const will_paint = need_paint or animating;
        if (!will_paint) {
            // Idle wake with no damage/animation work to paint (exclude explicit metrics snapshot wake).
            if (!metrics_snapshot_requested) stats.recordIdleNoPaintWake();
        } else {
            const paint_start_ns = nowNs();
            if (damage_pending_ns) |damage_ns| {
                stats.recordLatency(nsToMs(paint_start_ns - damage_ns));
                damage_pending_ns = null;
            }
            paintAll(conn, screen, stack, gl, root, atoms);
            const paint_end_ns = nowNs();
            stats.recordPaint(nsToMs(paint_start_ns - last_paint_ns), nsToMs(paint_end_ns - paint_start_ns), animating);
            last_paint_ns = paint_start_ns;
            need_paint = false;
        }

        const metrics_now_ns = nowNs();
        const metrics_wall_ns = metrics_now_ns - metrics_wall_start_ns;
        const metrics_due = stats.frames_painted > 0 and (stats.frames_painted % metrics_interval_frames == 0 or metrics_wall_ns >= metrics_interval_ns);
        if (metrics_snapshot_requested or metrics_due) {
            const reason: []const u8 = if (metrics_snapshot_requested) "SIGUSR1 snapshot" else "periodic";
            const cpu_delta_ns = cpuNs() - metrics_cpu_start_ns;
            logCompMetrics(reason, &stats, metrics_wall_ns, cpu_delta_ns, &gpu_timer);
            stats.reset();
            gpu_timer.reset();
            metrics_wall_start_ns = metrics_now_ns;
            metrics_cpu_start_ns = cpuNs();
            metrics_snapshot_requested = false;
        }

        _ = c.xcb_flush(conn);
        // Don't block when XCB already queued an event read during reply processing.
        pending_ev = c.xcb_poll_for_queued_event(conn);
        if (pending_ev != null) continue;

        // wait: if animating, poll with small timeout for ~60fps; else block
        if (animating) {
            // drain quickly; don't block forever
            var fds = [_]c.struct_pollfd{ .{ .fd = c.xcb_get_file_descriptor(conn), .events = c.POLLIN, .revents = 0 }, .{ .fd = sfd, .events = c.POLLIN, .revents = 0 } };
            const nfds: c.nfds_t = if (sfd >= 0) 2 else 1;
            _ = c.poll(&fds, nfds, 16);
            if (sfd >= 0 and (fds[1].revents & c.POLLIN) != 0) {
                const sa = drainSignalfd(sfd);
                if (sa.terminate) {
                    std.log.info("signal received, exiting compositor", .{});
                    return false;
                }
                if (sa.reload) {
                    reloadCompConfig(conn, stack, atoms, "SIGHUP");
                    need_paint = true;
                }
                if (sa.snapshot) metrics_snapshot_requested = true;
            }
        } else {
            // block until xcb event or signal
            if (efd >= 0) {
                var events: [4]c.struct_epoll_event = undefined;
                const n = c.epoll_wait(efd, &events, 4, -1);
                if (n > 0) {
                    var j: usize = 0;
                    while (j < @as(usize, @intCast(n))) : (j += 1) {
                        if (sfd >= 0 and events[j].data.fd == sfd) {
                            const sa = drainSignalfd(sfd);
                            if (sa.terminate) {
                                std.log.info("signal received, exiting compositor", .{});
                                return false;
                            }
                            if (sa.reload) {
                                reloadCompConfig(conn, stack, atoms, "SIGHUP");
                                need_paint = true;
                            }
                            if (sa.snapshot) metrics_snapshot_requested = true;
                        }
                    }
                }
            } else {
                var fds = [_]c.struct_pollfd{.{ .fd = c.xcb_get_file_descriptor(conn), .events = c.POLLIN, .revents = 0 }};
                _ = c.poll(&fds, 1, -1);
            }
        }

        if (c.xcb_connection_has_error(conn) != 0) {
            std.log.err("x11 connection closed", .{});
            return true;
        }
    }
    return false;
}

pub fn run(replace: bool, no_blur: bool, no_unredirect: bool, no_shadow: bool, no_animations: bool, no_round_corners: bool) Error!void {
    g_cli_no_blur = no_blur;
    g_cli_no_unredirect = no_unredirect;
    g_cli_no_shadow = no_shadow;
    g_cli_no_animations = no_animations;
    g_cli_no_round_corners = no_round_corners;
    g_cli_corner_radius = 8.0;

    const loaded = loadCompConfig();
    applyCompConfig(loaded.cfg, null, null, null);
    std.log.info("compositor config loaded (source={s}{s}): blur={d} shadow={d} animations={d} round_corners={d} unredirect={d} corner_radius={d:.2}", .{
        std.mem.sliceTo(&loaded.path, 0),
        if (loaded.used_default) " [default/no-file]" else "",
        @as(u8, if (!g_no_blur) 1 else 0),
        @as(u8, if (!g_no_shadow) 1 else 0),
        @as(u8, if (!g_no_animations) 1 else 0),
        @as(u8, if (!g_no_round_corners) 1 else 0),
        @as(u8, if (!g_no_unredirect) 1 else 0),
        g_corner_radius,
    });
    const conn = c.xcb_connect(null, null) orelse return error.ConnectFailed;
    defer c.xcb_disconnect(conn);
    if (c.xcb_connection_has_error(conn) != 0) return error.ConnectFailed;

    const setup = c.xcb_get_setup(conn);
    const iter = c.xcb_setup_roots_iterator(setup);
    if (iter.rem < 1) return error.NoScreen;
    const screen: *c.xcb_screen_t = @ptrCast(iter.data);
    const root = screen.root;

    const atoms = initAtoms(conn, screen);
    try becomeCompositor(conn, root, atoms.wm_cm_s, replace);
    try ensureExtensions(conn);

    _ = c.xcb_composite_redirect_subwindows(conn, root, c.XCB_COMPOSITE_REDIRECT_MANUAL);

    const root_mask: u32 = c.XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY | c.XCB_EVENT_MASK_STRUCTURE_NOTIFY | c.XCB_EVENT_MASK_PROPERTY_CHANGE;
    _ = c.xcb_change_window_attributes(conn, root, c.XCB_CW_EVENT_MASK, &root_mask);

    // Render to the root window (not the Composite overlay) so root-capture
    // screenshot tools (flameshot/xwd/XGetImage) see the composited frame.
    var gl = initGl(root) catch return error.EglInitFailed;
    defer deinitGl(&gl);
    updateRootPixmap(conn, screen, &gl, atoms);

    var stack: model.Stack = .{};
    defer stack.deinit();
    queryTree(conn, screen, &stack, atoms);
    stack.markAllDamaged();

    const sfd = setupSignals();
    defer { if (sfd >= 0) _ = c.close(sfd); }
    const efd = c.epoll_create1(0);
    defer { if (efd >= 0) _ = c.close(efd); }
    if (efd >= 0) {
        addEpoll(efd, c.xcb_get_file_descriptor(conn));
        if (sfd >= 0) addEpoll(efd, sfd);
    }

    std.log.info("comp: claimed _NET_WM_CM_S, rendering to root 0x{x}, entering GL loop", .{root});
    if (eventLoop(conn, screen, &stack, &gl, atoms, sfd, efd)) return error.ConnectionLost;
    for (stack.items[0..stack.len]) |*w| glDestroyTexture(&w.tex);
}
