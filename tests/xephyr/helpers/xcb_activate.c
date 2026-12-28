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
    if (argc < 4) {
        fprintf(stderr, "usage: %s window source timestamp\n", argv[0]);
        return 2;
    }
    xcb_window_t target = (xcb_window_t)strtoul(argv[1], NULL, 0);
    uint32_t source = (uint32_t)strtoul(argv[2], NULL, 0);
    uint32_t timestamp = (uint32_t)strtoul(argv[3], NULL, 0);
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) return 3;
    xcb_screen_t *screen = xcb_setup_roots_iterator(xcb_get_setup(c)).data;
    xcb_client_message_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.response_type = XCB_CLIENT_MESSAGE;
    ev.format = 32;
    ev.window = target;
    ev.type = atom(c, "_NET_ACTIVE_WINDOW");
    ev.data.data32[0] = source;
    ev.data.data32[1] = timestamp;
    ev.data.data32[2] = 0;
    xcb_void_cookie_t cookie = xcb_send_event_checked(c, 0, screen->root,
                   XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY,
                   (const char *)&ev);
    xcb_generic_error_t *err = xcb_request_check(c, cookie);
    if (err) {
        fprintf(stderr, "xcb_send_event failed: %u\n", err->error_code);
        free(err);
        xcb_disconnect(c);
        return 4;
    }
    xcb_flush(c);
    xcb_disconnect(c);
    return 0;
}
