#include <xcb/xcb.h>
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) return 3;
    xcb_get_input_focus_cookie_t ck = xcb_get_input_focus(c);
    xcb_get_input_focus_reply_t *r = xcb_get_input_focus_reply(c, ck, NULL);
    if (!r) return 4;
    printf("0x%x\n", r->focus);
    free(r);
    xcb_disconnect(c);
    return 0;
}
