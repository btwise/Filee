#ifndef UIOHOOK_COMPAT_XKB_H
#define UIOHOOK_COMPAT_XKB_H

#include <stdint.h>
#include <xkbcommon/xkbcommon.h>

xkb_keysym_t uiohook_utf32_to_keysym(uint32_t ucs);

#endif
