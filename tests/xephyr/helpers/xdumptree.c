#include <xcb/xcb.h>
#include <xcb/xproto.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static xcb_connection_t *c;
static xcb_atom_t A_WM_NAME, A_NET_WM_NAME, A_UTF8_STRING, A_NET_WM_DESKTOP, A_NET_CLIENT_LIST;
static void prop(xcb_window_t w, xcb_atom_t a, const char *label) {
    xcb_get_property_cookie_t ck = xcb_get_property(c, 0, w, a, XCB_ATOM_ANY, 0, 64);
    xcb_get_property_reply_t *r = xcb_get_property_reply(c, ck, NULL);
    if (!r) return;
    int len = xcb_get_property_value_length(r);
    if (len > 0) {
        printf(" %s=", label);
        if (r->type == XCB_ATOM_STRING || r->type == A_UTF8_STRING) {
            fwrite(xcb_get_property_value(r), 1, len, stdout);
        } else if (r->type == XCB_ATOM_CARDINAL && len >= 4) {
            uint32_t v; memcpy(&v, xcb_get_property_value(r), 4); printf("%u", v);
        } else {
            uint32_t *v = (uint32_t*)xcb_get_property_value(r);
            for (int i=0; i<len/4; i++) printf("0x%x ", v[i]);
        }
    }
    free(r);
}
static void walk(xcb_window_t w, int depth) {
    xcb_query_tree_cookie_t ck = xcb_query_tree(c, w);
    xcb_query_tree_reply_t *r = xcb_query_tree_reply(c, ck, NULL);
    if (!r) return;
    xcb_window_t *kids = xcb_query_tree_children(r);
    int n = xcb_query_tree_children_length(r);
    for (int i=0; i<n; i++) {
        xcb_window_t k = kids[i];
        xcb_get_window_attributes_cookie_t ac = xcb_get_window_attributes(c, k);
        xcb_get_window_attributes_reply_t *ar = xcb_get_window_attributes_reply(c, ac, NULL);
        xcb_get_geometry_cookie_t gc = xcb_get_geometry(c, k);
        xcb_get_geometry_reply_t *gr = xcb_get_geometry_reply(c, gc, NULL);
        for (int j=0; j<depth; j++) printf("  ");
        printf("0x%x %dx%d+%d+%d map=%d or=%d", k, gr?gr->width:0, gr?gr->height:0, gr?gr->x:0, gr?gr->y:0, ar?ar->map_state:-1, ar?ar->override_redirect:-1);
        prop(k, A_WM_NAME, "WM_NAME");
        prop(k, A_NET_WM_NAME, "NET_WM_NAME");
        prop(k, A_NET_WM_DESKTOP, "DESK");
        printf("\n");
        free(ar); free(gr);
        if (depth < 4) walk(k, depth+1);
    }
    free(r);
}
int main(void) {
    int scr;
    c = xcb_connect(NULL, &scr);
    if (!c || xcb_connection_has_error(c)) return 1;
    const xcb_setup_t *s = xcb_get_setup(c);
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(s);
    xcb_window_t root = it.data->root;
    xcb_intern_atom_reply_t *r;
    r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, 7, "WM_NAME"), NULL); A_WM_NAME = r?r->atom:0; free(r);
    r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, 12, "_NET_WM_NAME"), NULL); A_NET_WM_NAME = r?r->atom:0; free(r);
    r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, 11, "UTF8_STRING"), NULL); A_UTF8_STRING = r?r->atom:0; free(r);
    r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, 15, "_NET_WM_DESKTOP"), NULL); A_NET_WM_DESKTOP = r?r->atom:0; free(r);
    r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, 16, "_NET_CLIENT_LIST"), NULL); A_NET_CLIENT_LIST = r?r->atom:0; free(r);
    printf("root 0x%x\n", root);
    prop(root, A_NET_CLIENT_LIST, "_NET_CLIENT_LIST");
    printf("\n");
    walk(root, 1);
    xcb_disconnect(c);
    return 0;
}
