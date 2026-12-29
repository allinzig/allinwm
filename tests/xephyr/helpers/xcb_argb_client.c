#include <xcb/xcb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int check(xcb_connection_t *c, xcb_void_cookie_t cookie, const char *what) {
    xcb_generic_error_t *err = xcb_request_check(c, cookie);
    if (!err) return 0;
    fprintf(stderr, "%s: X error %d\n", what, err->error_code);
    free(err);
    return 1;
}

// Depth-32 ARGB window with an opaque colored background and a 1px white
// vertical stripe. The stripe becomes non-white if the window is blur-skipped
// or composited through the blur path instead of being drawn sharp.
int main(int argc, char **argv) {
    if (argc < 5) return 2;
    const char *title = argv[1];
    const char *logpath = argv[2];
    int px = atoi(argv[3]);
    int py = atoi(argv[4]);
    const int W = 300;
    const int H = 160;

    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) return 3;
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(xcb_get_setup(c));
    xcb_screen_t *screen = it.data;

    xcb_visualtype_t *visual = NULL;
    xcb_depth_iterator_t di = xcb_screen_allowed_depths_iterator(screen);
    for (; di.rem; xcb_depth_next(&di)) {
        if (di.data->depth != 32) continue;
        xcb_visualtype_iterator_t vi = xcb_depth_visuals_iterator(di.data);
        for (; vi.rem; xcb_visualtype_next(&vi)) {
            visual = vi.data;
            break;
        }
        if (visual) break;
    }
    if (!visual) return 5;

    xcb_colormap_t cmap = xcb_generate_id(c);
    if (check(c, xcb_create_colormap_checked(c, XCB_COLORMAP_ALLOC_NONE, cmap, screen->root,
                                           visual->visual_id), "colormap")) return 6;

    xcb_pixmap_t back = xcb_generate_id(c);
    if (check(c, xcb_create_pixmap_checked(c, 32, back, screen->root, W, H), "pixmap")) return 6;
    xcb_gcontext_t gc = xcb_generate_id(c);
    if (check(c, xcb_create_gc_checked(c, gc, back, 0, NULL), "gc")) return 6;
    uint32_t red = 0xffff0000;
    xcb_change_gc(c, gc, XCB_GC_FOREGROUND, &red);
    xcb_rectangle_t full = {0, 0, W, H};
    xcb_poly_fill_rectangle(c, back, gc, 1, &full);
    uint32_t white = 0xffffffff;
    xcb_change_gc(c, gc, XCB_GC_FOREGROUND, &white);
    xcb_rectangle_t stripe = {W / 2, 0, 1, H};
    xcb_poly_fill_rectangle(c, back, gc, 1, &stripe);

    xcb_window_t win = xcb_generate_id(c);
    uint32_t vals[] = { back, 0, cmap };
    if (check(c, xcb_create_window_checked(c, 32, win, screen->root, px, py, W, H, 0,
                                           XCB_WINDOW_CLASS_INPUT_OUTPUT, visual->visual_id,
                                           XCB_CW_BACK_PIXMAP | XCB_CW_BORDER_PIXEL | XCB_CW_COLORMAP,
                                           vals), "window")) return 6;
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, XCB_ATOM_WM_NAME,
                        XCB_ATOM_STRING, 8, (uint32_t)strlen(title), title);
    if (check(c, xcb_map_window_checked(c, win), "map")) return 6;
    xcb_flush(c);

    FILE *f = fopen(logpath, "w");
    if (!f) return 4;
    setvbuf(f, NULL, _IONBF, 0);
    fprintf(f, "window=0x%x\n", win);
    printf("0x%x\n", win);
    fflush(stdout);
    for (;;) pause();
}
