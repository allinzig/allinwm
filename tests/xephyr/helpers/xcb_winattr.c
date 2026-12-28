#include <xcb/xcb.h>
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    if (argc < 2) return 2;
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (!c || xcb_connection_has_error(c)) return 1;
    xcb_window_t w = (xcb_window_t)strtoul(argv[1], NULL, 0);
    xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(c, xcb_get_geometry(c, w), NULL);
    xcb_get_window_attributes_reply_t *a = xcb_get_window_attributes_reply(c, xcb_get_window_attributes(c, w), NULL);
    if (g && a) printf("bw=%u map=%u\n", g->border_width, a->map_state);
    free(g); free(a); xcb_disconnect(c);
    return 0;
}
