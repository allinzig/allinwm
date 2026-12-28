#include <xcb/xcb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc < 5) return 2;
    const char *title = argv[1];
    const char *logpath = argv[2];
    int px = atoi(argv[3]);
    int py = atoi(argv[4]);
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) return 3;
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(xcb_get_setup(c));
    xcb_screen_t *screen = it.data;
    xcb_window_t win = xcb_generate_id(c);
    uint32_t vals[] = { screen->white_pixel };
    xcb_create_window(c, XCB_COPY_FROM_PARENT, win, screen->root, px, py, 300, 160, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual,
                      XCB_CW_BACK_PIXEL, vals);
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, XCB_ATOM_WM_NAME,
                        XCB_ATOM_STRING, 8, (uint32_t)strlen(title), title);
    const char *mode = argc > 5 ? argv[5] : "";
    xcb_atom_t mode_atom = XCB_ATOM_NONE;
    if (strcmp(mode, "csd") == 0) {
        xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, (uint16_t)strlen("_GTK_FRAME_EXTENTS"), "_GTK_FRAME_EXTENTS"), NULL);
        if (r) { mode_atom = r->atom; free(r); }
        uint32_t ext[4] = {0, 0, 0, 0};
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, mode_atom, XCB_ATOM_CARDINAL, 32, 4, ext);
    } else if (strcmp(mode, "motif") == 0) {
        xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, 15, "_MOTIF_WM_HINTS"), NULL);
        if (r) { mode_atom = r->atom; free(r); }
        uint32_t hints[5] = {2, 0, 0, 0, 0};
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, mode_atom, mode_atom, 32, 5, hints);
    } else if (strcmp(mode, "dock") == 0 || strcmp(mode, "desktop") == 0) {
        const char *type_name = strcmp(mode, "dock") == 0 ? "_NET_WM_WINDOW_TYPE_DOCK" : "_NET_WM_WINDOW_TYPE_DESKTOP";
        xcb_intern_atom_reply_t *prop_r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, (uint16_t)strlen("_NET_WM_WINDOW_TYPE"), "_NET_WM_WINDOW_TYPE"), NULL);
        xcb_intern_atom_reply_t *val_r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, (uint16_t)strlen(type_name), type_name), NULL);
        if (prop_r && val_r) {
            xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, prop_r->atom, XCB_ATOM_ATOM, 32, 1, &val_r->atom);
        }
        free(prop_r); free(val_r);
    }
    if (strstr(mode, "min") || strstr(mode, "max") || strstr(mode, "inc") || strstr(mode, "aspect")) {
        uint32_t nh[18] = {0};
        uint32_t flags = 0;
        if (strstr(mode, "min")) { flags |= 0x10; nh[5] = 250; nh[6] = 180; }
        if (strstr(mode, "max")) { flags |= 0x20; nh[7] = 400; nh[8] = 300; }
        if (strstr(mode, "inc")) { flags |= 0x40 | 0x100; nh[9] = 50; nh[10] = 40; nh[15] = 10; nh[16] = 20; }
        if (strstr(mode, "aspect")) { flags |= 0x80; nh[11] = 4; nh[12] = 3; nh[13] = 4; nh[14] = 3; }
        nh[0] = flags;
        xcb_intern_atom_reply_t *nr = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, 17, "WM_NORMAL_HINTS"), NULL);
        if (nr) {
            xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, nr->atom, XCB_ATOM_WM_SIZE_HINTS, 32, 18, nh);
            free(nr);
        }
    }
    xcb_window_t child = xcb_generate_id(c);
    uint32_t child_vals[] = { screen->white_pixel,
                              XCB_EVENT_MASK_BUTTON_PRESS | XCB_EVENT_MASK_BUTTON_RELEASE | XCB_EVENT_MASK_EXPOSURE };
    xcb_create_window(c, XCB_COPY_FROM_PARENT, child, win, 0, 0, 300, 160, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual,
                      XCB_CW_BACK_PIXEL | XCB_CW_EVENT_MASK, child_vals);
    xcb_map_window(c, child);
    xcb_map_window(c, win);
    xcb_flush(c);
    FILE *f = fopen(logpath, "w");
    if (!f) return 4;
    setvbuf(f, NULL, _IONBF, 0);
    fprintf(f, "window=0x%x child=0x%x\n", win, child);
    printf("0x%x\n", win);
    fflush(stdout);
    for (;;) {
        xcb_generic_event_t *ev = xcb_wait_for_event(c);
        if (!ev) break;
        int type = ev->response_type & ~0x80;
        if (type == XCB_BUTTON_PRESS) {
            xcb_button_press_event_t *e = (xcb_button_press_event_t *)ev;
            fprintf(f, "press event=0x%x child=0x%x root=%d,%d detail=%u time=%u\n",
                    e->event, e->child, e->root_x, e->root_y, e->detail, e->time);
        } else if (type == XCB_BUTTON_RELEASE) {
            xcb_button_release_event_t *e = (xcb_button_release_event_t *)ev;
            fprintf(f, "release event=0x%x child=0x%x root=%d,%d detail=%u time=%u\n",
                    e->event, e->child, e->root_x, e->root_y, e->detail, e->time);
        }
        free(ev);
    }
    return 0;
}
