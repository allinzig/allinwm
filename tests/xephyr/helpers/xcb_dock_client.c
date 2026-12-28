#include <xcb/xcb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
    if (argc < 8) return 2;
    const char *logpath = argv[2];
    int px = atoi(argv[3]), py = atoi(argv[4]), w = atoi(argv[5]), h = atoi(argv[6]);
    int sb = atoi(argv[7]);
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) return 3;
    xcb_screen_t *screen = xcb_setup_roots_iterator(xcb_get_setup(c)).data;
    xcb_window_t win = xcb_generate_id(c);
    uint32_t vals[] = { screen->white_pixel };
    xcb_create_window(c, XCB_COPY_FROM_PARENT, win, screen->root, px, py, (uint16_t)w, (uint16_t)h, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, XCB_CW_BACK_PIXEL, vals);
    const char *title = argv[1];
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, XCB_ATOM_WM_NAME, XCB_ATOM_STRING, 8, (uint32_t)strlen(title), title);
    xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, strlen("_NET_WM_WINDOW_TYPE"), "_NET_WM_WINDOW_TYPE"), NULL);
    xcb_atom_t tp = r ? r->atom : XCB_ATOM_NONE; free(r);
    r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, strlen("_NET_WM_WINDOW_TYPE_DOCK"), "_NET_WM_WINDOW_TYPE_DOCK"), NULL);
    xcb_atom_t dock = r ? r->atom : XCB_ATOM_NONE; free(r);
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, tp, XCB_ATOM_ATOM, 32, 1, &dock);
    r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, strlen("_NET_WM_STRUT_PARTIAL"), "_NET_WM_STRUT_PARTIAL"), NULL);
    xcb_atom_t sp = r ? r->atom : XCB_ATOM_NONE; free(r);
    const char *spec = argc > 8 ? argv[8] : "";
    char edge[16] = "bottom";
    int start = 0, end = 1024, plain = 0;
    if (spec[0]) {
        char buf[64];
        snprintf(buf, sizeof(buf), "%s", spec);
        char *tok = strtok(buf, ",");
        if (tok) snprintf(edge, sizeof(edge), "%s", tok);
        tok = strtok(NULL, ",");
        if (tok) start = atoi(tok);
        tok = strtok(NULL, ",");
        if (tok) end = atoi(tok);
        tok = strtok(NULL, ",");
        if (tok && strstr(tok, "plain")) plain = 1;
    }
    uint32_t partial[12] = {0};
    uint32_t strut[4] = {0};
    int edge_idx = 3;
    if (strcmp(edge, "left") == 0) edge_idx = 0;
    else if (strcmp(edge, "right") == 0) edge_idx = 1;
    else if (strcmp(edge, "top") == 0) edge_idx = 2;
    strut[edge_idx] = (uint32_t)sb;
    partial[edge_idx] = (uint32_t)sb;
    partial[4 + edge_idx * 2] = (uint32_t)start;
    partial[5 + edge_idx * 2] = (uint32_t)end;
    if (!plain) {
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, sp, XCB_ATOM_CARDINAL, 32, 12, partial);
    }
    r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, strlen("_NET_WM_STRUT"), "_NET_WM_STRUT"), NULL);
    xcb_atom_t s = r ? r->atom : XCB_ATOM_NONE; free(r);
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, s, XCB_ATOM_CARDINAL, 32, 4, strut);
    xcb_map_window(c, win);
    xcb_flush(c);
    FILE *f = fopen(logpath, "w"); if (!f) return 4;
    setvbuf(f, NULL, _IONBF, 0);
    fprintf(f, "window=0x%x\n", win);
    fflush(stdout);
    for (;;) { xcb_generic_event_t *ev = xcb_wait_for_event(c); if (!ev) break; free(ev); }
    return 0;
}
