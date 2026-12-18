/*
 * LD_PRELOAD shim for Wine's X11 driver (winex11). Two fixes, both visible as
 * flicker or leftovers in SSP's animated ghosts:
 *
 * 1. XShmPutImage: winex11 uses the MIT-SHM image memory directly as the window
 *    surface DIB and does not wait for the X server to read it. An app that
 *    redraws every frame (UpdateLayeredWindow: clear to black, then alpha-blend
 *    the new frame) then overwrites the shared memory while the server is still
 *    copying the previous frame, so half-drawn frames reach the screen. Waiting
 *    with XSync makes the server finish reading before the surface is touched.
 *
 * 2. XCreateWindow: the virtual desktop window is created without a background,
 *    so when a window above it shrinks (a ghost changes pose and its XShape
 *    mask gets smaller) the server leaves the old pixels there until
 *    explorer.exe handles the Expose events and repaints (up to ~160 ms). With
 *    a background colour the server fills the area itself, at once. The colour
 *    comes from WINE_DESKTOP_BACKGROUND ("R G B"); unset = leave as is.
 *
 * Symbols are looked up at call time: this library is preloaded into every
 * Wine process, most of which never load libX11/libXext.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

/* from X11/X.h */
#define InputOutput 1
#define CWBackPixmap (1UL << 0)
#define CWBackPixel (1UL << 1)
#define CWCursor (1UL << 14)

typedef int (*xshm_put_image_t)(void *display, unsigned long drawable, void *gc, void *image,
                                int src_x, int src_y, int dst_x, int dst_y,
                                unsigned int width, unsigned int height, int send_event);
typedef int (*xsync_t)(void *display, int discard);
typedef unsigned long (*xcreate_window_t)(void *display, unsigned long parent, int x, int y,
                                          unsigned int width, unsigned int height,
                                          unsigned int border_width, int depth, unsigned int class,
                                          void *visual, unsigned long valuemask, void *attributes);
typedef unsigned long (*xdefault_root_window_t)(void *display);
typedef int (*xset_window_background_t)(void *display, unsigned long window, unsigned long pixel);

int XShmPutImage(void *display, unsigned long drawable, void *gc, void *image,
                 int src_x, int src_y, int dst_x, int dst_y,
                 unsigned int width, unsigned int height, int send_event)
{
    static xshm_put_image_t real_put;
    static xsync_t real_sync;
    int ret;

    if (!real_put) real_put = (xshm_put_image_t)dlsym(RTLD_NEXT, "XShmPutImage");
    if (!real_sync) real_sync = (xsync_t)dlsym(RTLD_DEFAULT, "XSync");
    if (!real_put) return 0;

    ret = real_put(display, drawable, gc, image, src_x, src_y, dst_x, dst_y, width, height, send_event);
    if (ret && real_sync) real_sync(display, 0);
    return ret;
}

unsigned long XCreateWindow(void *display, unsigned long parent, int x, int y,
                            unsigned int width, unsigned int height,
                            unsigned int border_width, int depth, unsigned int class,
                            void *visual, unsigned long valuemask, void *attributes)
{
    static xcreate_window_t real_create;
    const char *color = getenv("WINE_DESKTOP_BACKGROUND");
    unsigned int r, g, b;
    unsigned long win;

    if (!real_create) real_create = (xcreate_window_t)dlsym(RTLD_NEXT, "XCreateWindow");
    if (!real_create) return 0;

    win = real_create(display, parent, x, y, width, height, border_width, depth, class,
                      visual, valuemask, attributes);

    /* Only X11DRV_CreateDesktop creates a visible window with a cursor and no background */
    if (win && color && class == InputOutput && depth >= 24 && (valuemask & CWCursor) &&
        !(valuemask & (CWBackPixmap | CWBackPixel)) && sscanf(color, "%u %u %u", &r, &g, &b) == 3)
    {
        xdefault_root_window_t root = (xdefault_root_window_t)dlsym(RTLD_DEFAULT, "XDefaultRootWindow");
        xset_window_background_t set = (xset_window_background_t)dlsym(RTLD_DEFAULT, "XSetWindowBackground");
        if (root && set && parent == root(display))
            set(display, win, (r & 0xff) << 16 | (g & 0xff) << 8 | (b & 0xff));
    }
    return win;
}
