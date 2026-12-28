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
        fprintf(stderr, "usage: %s title log parent px py w h [typed] [csd]\n", argv[0]);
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
        free(ev);
    }
    return 0;
}
