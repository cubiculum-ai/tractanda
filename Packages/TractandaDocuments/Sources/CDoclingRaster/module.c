/* Swift imports this private C ABI. Implementations live in the two
 * source-built, symbol-isolated bundled support DSOs. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "internal.h"
#include <dlfcn.h>

int tdr_read_text_if_available(tdr_session *session, int64_t number,
                               tdr_text_character *buffer, size_t capacity,
                               size_t *count, tdr_geometry *geometry) {
    typedef int (*text_reader)(tdr_session *, int64_t, tdr_text_character *, size_t,
                               size_t *, tdr_geometry *);
    Dl_info raster, reader;
    if (!dladdr((const void *)tdr_open, &raster))
        return TDR_TEXT_UNAVAILABLE;
    void *library = dlopen(raster.dli_fname, RTLD_NOLOAD | RTLD_NOW);
    if (!library)
        return TDR_TEXT_UNAVAILABLE;
    void *entry = dlsym(library, "tdr_read_text");
    int result = TDR_TEXT_UNAVAILABLE;
    if (entry && dladdr(entry, &reader) && reader.dli_fbase == raster.dli_fbase)
        result = ((text_reader)entry)(session, number, buffer, capacity, count, geometry);
    dlclose(library);
    return result;
}

int tdr_render_image_native(void *context, tdr_read read, uint64_t length, int media,
                            unsigned char **rgb, int *width, int *height) {
    if (!read || !length || !rgb || !width || !height || (media != 2 && media != 3))
        return TDR_MALFORMED;
    *rgb = NULL;
    *width = *height = 0;
#if TRACTANDA_DOCLING_V2
    /* The pinned image codec consumes the tdr_session layout shared in
     * internal.h and already exports these entry points. */
    tdr_session source = {.context = context, .read = read, .length = length, .media = media};
    return media == 2 ? tdr_png(&source, rgb, width, height) : tdr_jpeg(&source, rgb, width, height);
#else
    (void)context;
    return TDR_RENDER;
#endif
}
