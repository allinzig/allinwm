#include <xcb/xcb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static xcb_atom_t atom(xcb_connection_t *c, const char *name) {
    xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(
        c, xcb_intern_atom(c, 0, (uint16_t)strlen(name), name), NULL);
    if (!r) return XCB_ATOM_NONE;
    xcb_atom_t a = r->atom;
    free(r);
    return a;
}

static int owner_mode(const char *selection) {
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) return 3;
    xcb_screen_t *screen = xcb_setup_roots_iterator(xcb_get_setup(c)).data;
    xcb_atom_t sel = atom(c, selection);
    if (sel == XCB_ATOM_NONE) {
        xcb_disconnect(c);
        return 4;
    }
    xcb_get_selection_owner_cookie_t cookie = xcb_get_selection_owner(c, sel);
    xcb_get_selection_owner_reply_t *reply = xcb_get_selection_owner_reply(c, cookie, NULL);
    if (!reply) {
        xcb_disconnect(c);
        return 5;
    }
    (void)screen;
    printf("owner=0x%x\n", reply->owner);
    free(reply);
    xcb_disconnect(c);
    return 0;
}

static int dummy_mode(const char *logpath, const char *selection) {
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) return 3;
    xcb_screen_t *screen = xcb_setup_roots_iterator(xcb_get_setup(c)).data;
    xcb_atom_t sel = atom(c, selection);
    if (sel == XCB_ATOM_NONE) {
        xcb_disconnect(c);
        return 4;
    }
    xcb_window_t win = xcb_generate_id(c);
    xcb_create_window(c, XCB_COPY_FROM_PARENT, win, screen->root, 0, 0, 1, 1, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, 0, NULL);

    xcb_void_cookie_t sel_cookie = xcb_set_selection_owner_checked(c, win, sel, XCB_CURRENT_TIME);
    xcb_generic_error_t *err = xcb_request_check(c, sel_cookie);
    if (err) {
        fprintf(stderr, "set_selection_owner failed: %u\n", err->error_code);
        free(err);
        xcb_disconnect(c);
        return 5;
    }

    uint32_t mask = XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT |
                    XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY |
                    XCB_EVENT_MASK_PROPERTY_CHANGE;
    xcb_void_cookie_t sel_root = xcb_change_window_attributes_checked(c, screen->root, XCB_CW_EVENT_MASK, &mask);
    err = xcb_request_check(c, sel_root);
    if (err) {
        fprintf(stderr, "root substructure redirect failed: %u\n", err->error_code);
        free(err);
        xcb_disconnect(c);
        return 6;
    }

    FILE *f = fopen(logpath, "w");
    if (!f) {
        xcb_disconnect(c);
        return 7;
    }
    setvbuf(f, NULL, _IONBF, 0);
    fprintf(f, "ready window=0x%x selection=0x%x\n", win, sel);
    fflush(f);
    xcb_flush(c);

    for (;;) {
        xcb_generic_event_t *ev = xcb_wait_for_event(c);
        if (!ev) break;
        int type = ev->response_type & ~0x80;
        if (type == XCB_SELECTION_CLEAR) {
            xcb_selection_clear_event_t *e = (xcb_selection_clear_event_t *)ev;
            fprintf(f, "selection-clear owner=0x%x time=%u\n", e->owner, e->time);
        }
        free(ev);
    }
    fclose(f);
    xcb_disconnect(c);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    if (strcmp(argv[1], "owner") == 0) {
        if (argc < 3) return 2;
        return owner_mode(argv[2]);
    }
    if (strcmp(argv[1], "dummy") == 0) {
        if (argc < 3) return 2;
        const char *selection = argc > 3 ? argv[3] : "WM_S0";
        return dummy_mode(argv[2], selection);
    }
    return 2;
}
