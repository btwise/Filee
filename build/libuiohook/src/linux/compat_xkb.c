#include "compat_xkb.h"

/*
 * Compatibility implementation for libxkbcommon < 1.0, which lacks
 * xkb_utf32_to_keysym().  The mapping follows libxkbcommon's implementation.
 */
xkb_keysym_t uiohook_utf32_to_keysym(uint32_t ucs) {
    /* Latin-1 characters map 1:1 to keysyms. */
    if ((ucs >= 0x0020 && ucs <= 0x007e) ||
        (ucs >= 0x00a0 && ucs <= 0x00ff)) {
        return (xkb_keysym_t) ucs;
    }

    /* Special keysyms. */
    if ((ucs >= (XKB_KEY_BackSpace & 0x7f) && ucs <= (XKB_KEY_Clear & 0x7f)) ||
        ucs == (XKB_KEY_Return & 0x7f) || ucs == (XKB_KEY_Escape & 0x7f)) {
        return (xkb_keysym_t) (ucs | 0xff00);
    }
    if (ucs == (XKB_KEY_Delete & 0x7f)) {
        return XKB_KEY_Delete;
    }

    /* U+0000 and invalid Unicode scalar values have no keysym. */
    if (ucs == 0 || ucs > 0x10ffff || (ucs >= 0xd800 && ucs <= 0xdfff)) {
        return XKB_KEY_NoSymbol;
    }

    return (xkb_keysym_t) (ucs | 0x01000000);
}
