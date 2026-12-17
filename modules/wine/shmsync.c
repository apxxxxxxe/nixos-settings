/*
 * LD_PRELOAD shim for Wine's X11 driver (winex11).
 *
 * winex11 uses the MIT-SHM image memory directly as the window surface DIB and
 * sends XShmPutImage without waiting for the X server to read it. An app that
 * redraws every frame (UpdateLayeredWindow: clear to black, then alpha-blend
 * the new frame) then overwrites the shared memory while the server is still
 * copying the previous frame, so half-drawn frames reach the screen (SSP's
 * animated ghosts flicker). Waiting with XSync after each XShmPutImage makes
 * the server finish reading before the surface is touched again.
 *
 * Symbols are looked up at call time: this library is preloaded into every
 * Wine process, most of which never load libX11/libXext.
 */
#define _GNU_SOURCE
#include <dlfcn.h>

typedef int (*xshm_put_image_t)(void *display, unsigned long drawable, void *gc, void *image,
                                int src_x, int src_y, int dst_x, int dst_y,
                                unsigned int width, unsigned int height, int send_event);
typedef int (*xsync_t)(void *display, int discard);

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
