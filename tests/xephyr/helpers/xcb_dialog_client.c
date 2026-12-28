#include <xcb/xcb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static xcb_atom_t atom(xcb_connection_t *c, const char *name) {
    xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, (uint16_t)strlen(name), name), NULL);
    if (!r) return XCB_ATOM_NONE;
    xcb_atom_t a = r->atom;
    free(r);
    return a;
}

int main(int argc, char **argv) {
    if (argc < 8) {
        fprintf(stderr, "usage: %s title log parent px py w h [mode-combination]\n", argv[0]);
        return 2;
    }
    const char *title = argv[1];
    const char *logpath = argv[2];
    xcb_window_t parent = (xcb_window_t)strtoul(argv[3], NULL, 0);
    int px = atoi(argv[4]);
    int py = atoi(argv[5]);
    int w = atoi(argv[6]);
    int h = atoi(argv[7]);
    const char *mode = argc > 8 ? argv[8] : "";
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) return 3;
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(xcb_get_setup(c));
    xcb_screen_t *screen = it.data;
    xcb_window_t win = xcb_generate_id(c);
    uint32_t vals[] = { screen->white_pixel };
    xcb_create_window(c, XCB_COPY_FROM_PARENT, win, screen->root, px, py, (uint16_t)w, (uint16_t)h, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual,
                      XCB_CW_BACK_PIXEL, vals);
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, XCB_ATOM_WM_NAME,
                        XCB_ATOM_STRING, 8, (uint32_t)strlen(title), title);
    if (parent != 0) {
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, XCB_ATOM_WM_TRANSIENT_FOR,
                            XCB_ATOM_WINDOW, 32, 1, &parent);
    }
    if (strstr(mode, "typed")) {
        xcb_atom_t type_prop = atom(c, "_NET_WM_WINDOW_TYPE");
        xcb_atom_t dialog = atom(c, "_NET_WM_WINDOW_TYPE_DIALOG");
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, type_prop, XCB_ATOM_ATOM, 32, 1, &dialog);
    }
    if (strstr(mode, "csd")) {
        xcb_atom_t ext = atom(c, "_GTK_FRAME_EXTENTS");
        uint32_t e[4] = {0, 0, 0, 0};
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, ext, XCB_ATOM_CARDINAL, 32, 4, e);
    }
    {
        xcb_atom_t states[6];
        uint32_t nstates = 0;
        if (strstr(mode, "modal")) states[nstates++] = atom(c, "_NET_WM_STATE_MODAL");
        if (strstr(mode, "fullscreen")) states[nstates++] = atom(c, "_NET_WM_STATE_FULLSCREEN");
        if (strstr(mode, "hidden")) states[nstates++] = atom(c, "_NET_WM_STATE_HIDDEN");
        if (strstr(mode, "sticky")) states[nstates++] = atom(c, "_NET_WM_STATE_STICKY");
        if (nstates > 0) {
            xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, atom(c, "_NET_WM_STATE"),
                                XCB_ATOM_ATOM, 32, nstates, states);
        }
    }
    if (strstr(mode, "nofocus") || strstr(mode, "urgent")) {
        uint32_t hints[9] = {0};
        uint32_t flags = 0;
        if (strstr(mode, "nofocus")) {
            flags |= 0x1; /* InputHint */
            hints[1] = 0;
        } else {
            flags |= 0x1; /* InputHint */
            hints[1] = 1;
        }
        if (strstr(mode, "urgent")) flags |= 0x100; /* UrgencyHint */
        hints[0] = flags;
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, XCB_ATOM_WM_HINTS,
                            XCB_ATOM_WM_HINTS, 32, 9, hints);
    }
    if (strstr(mode, "min") || strstr(mode, "max") || strstr(mode, "inc") || strstr(mode, "aspect") || strstr(mode, "grav")) {
        uint32_t nh[18] = {0};
        uint32_t flags = 0;
        if (strstr(mode, "min")) {
            flags |= 0x10; /* PMinSize */
            nh[5] = 250; nh[6] = 180;
        }
        if (strstr(mode, "max")) {
            flags |= 0x20; /* PMaxSize */
            nh[7] = 400; nh[8] = 300;
        }
        if (strstr(mode, "inc")) {
            flags |= 0x40 | 0x100; /* PResizeInc | PBaseSize */
            nh[9] = 50; nh[10] = 40;
            nh[15] = 10; nh[16] = 20;
        }
        if (strstr(mode, "aspect")) {
            flags |= 0x80; /* PAspect */
            nh[11] = 4; nh[12] = 3; nh[13] = 4; nh[14] = 3;
        }
        const char *gp = strstr(mode, "grav");
        if (gp && gp[4] >= '0' && gp[4] <= '9') {
            flags |= 0x200; /* PWinGravity */
            nh[17] = (uint32_t)(gp[4] - '0');
        }
        nh[0] = flags;
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, XCB_ATOM_WM_NORMAL_HINTS,
                            XCB_ATOM_WM_SIZE_HINTS, 32, 18, nh);
    }
    xcb_atom_t wm_protocols = atom(c, "WM_PROTOCOLS");
    xcb_atom_t wm_take_focus = atom(c, "WM_TAKE_FOCUS");
    if (strstr(mode, "takefocus")) {
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, wm_protocols,
                            XCB_ATOM_ATOM, 32, 1, &wm_take_focus);
    }
    xcb_map_window(c, win);
    xcb_flush(c);
    FILE *f = fopen(logpath, "w");
    if (!f) return 4;
    setvbuf(f, NULL, _IONBF, 0);
    fprintf(f, "window=0x%x\n", win);
    printf("0x%x\n", win);
    fflush(stdout);
    for (;;) {
        xcb_generic_event_t *ev = xcb_wait_for_event(c);
        if (!ev) break;
        if ((ev->response_type & ~0x80) == XCB_CLIENT_MESSAGE) {
            xcb_client_message_event_t *cm = (xcb_client_message_event_t *)ev;
            if (cm->type == wm_protocols && cm->format == 32 &&
                cm->data.data32[0] == wm_take_focus) {
                fprintf(f, "take-focus timestamp=%u\n", cm->data.data32[1]);
                fflush(f);
            }
        }
        free(ev);
    }
    return 0;
}
