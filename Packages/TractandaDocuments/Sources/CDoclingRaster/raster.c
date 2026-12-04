#include "internal.h"
#include <fpdf_edit.h>
#include <fpdf_text.h>
#include <fpdf_transformpage.h>
#include <fpdfview.h>
#include <limits.h>
#include <pthread.h>
static pthread_once_t once = PTHREAD_ONCE_INIT;
/* PDFium initialization is process-lifetime. Do not destroy its global state
 * while another descriptor-backed session may still exist. */
static pthread_mutex_t pdf_lock = PTHREAD_MUTEX_INITIALIZER;
static void initialize(void) {
    FPDF_LIBRARY_CONFIG c = {0};
    c.version = 2;
    FPDF_InitLibraryWithConfig(&c);
}
static int pdf_read(void *p, unsigned long pos, unsigned char *buffer, unsigned long n) {
    return tdr_get((tdr_session *)p, (uint64_t)pos, buffer, (size_t)n);
}
const char *tdr_backend_version(void) { return "tractanda.linux-raster.v1-pdfium-agg-srgb"; }
int tdr_open(void *context, tdr_read read, uint64_t length, int media, tdr_session **result,
             int64_t *count) {
    if (!result || !count || !read || !length || length > ULONG_MAX)
        return TDR_IO;
    *result = NULL;
    *count = 0;
    tdr_session *s = calloc(1, sizeof(*s));
    if (!s)
        return TDR_MEMORY;
    s->context = context;
    s->read = read;
    s->length = length;
    s->media = media;
    int error = TDR_OK;
    if (media == 1) {
        FPDF_FILEACCESS *access = calloc(1, sizeof(*access));
        if (!access) {
            free(s);
            return TDR_MEMORY;
        }
        s->access = access;
        access->m_FileLen = (unsigned long)length;
        access->m_GetBlock = pdf_read;
        access->m_Param = s;
        pthread_mutex_lock(&pdf_lock);
        pthread_once(&once, initialize);
        s->document = FPDF_LoadCustomDocument(access, NULL);
        if (!s->document)
            error = FPDF_GetLastError() == FPDF_ERR_PASSWORD ? TDR_ENCRYPTED : TDR_MALFORMED;
        else if (FPDF_GetSecurityHandlerRevision(s->document) >= 0)
            error = TDR_ENCRYPTED;
        else {
            s->pages = FPDF_GetPageCount(s->document);
            if (s->pages <= 0)
                error = TDR_EMPTY;
        }
        pthread_mutex_unlock(&pdf_lock);
    } else if (media == 2 || media == 3) {
        /* Decode and release one bounded image for admission. No page-array/original
         * buffering; later rendering decodes from the retained descriptor again. */
        unsigned char *rgb = NULL;
        error = media == 2 ? tdr_png(s, &rgb, &s->width, &s->height)
                           : tdr_jpeg(s, &rgb, &s->width, &s->height);
        free(rgb);
        s->pages = 1;
    } else
        error = TDR_MALFORMED;
    if (error) {
        tdr_close(s);
        return error;
    }
    *result = s;
    *count = s->pages;
    return TDR_OK;
}
void tdr_close(tdr_session *s) {
    if (!s)
        return;
    if (s->document) {
        pthread_mutex_lock(&pdf_lock);
        FPDF_CloseDocument(s->document);
        pthread_mutex_unlock(&pdf_lock);
    }
    free(s->access);
    free(s);
}
static int placement(tdr_geometry *g) {
    double w = g->display_width, h = g->display_height;
    if (!isfinite(w) || !isfinite(h) || w <= 0 || h <= 0 || w > 100000 || h > 100000)
        return TDR_GEOMETRY;
    double scale = fmin(TDR_DIM / w, TDR_DIM / h);
    g->width = w * scale;
    g->height = h * scale;
    g->left = (TDR_DIM - g->width) / 2;
    g->top = (TDR_DIM - g->height) / 2;
    return TDR_OK;
}
static int pdf_geometry(FPDF_PAGE page, tdr_geometry *g) {
    int e = TDR_OK;
    float l = 0, b = 0, r = 0, t = 0;
    if (!FPDFPage_GetCropBox(page, &l, &b, &r, &t) && !FPDFPage_GetMediaBox(page, &l, &b, &r, &t))
        e = TDR_GEOMETRY;
    int rotation = FPDFPage_GetRotation(page);
    if (rotation < 0 || rotation > 3)
        e = TDR_GEOMETRY;
    g->source_x = l;
    g->source_y = b;
    g->source_width = (double)r - l;
    g->source_height = (double)t - b;
    g->rotation = rotation * 90;
    g->pdf = 1;
    if (!isfinite(l) || !isfinite(b) || fabs(l) > 100000 || fabs(b) > 100000 ||
        g->source_width <= 0 || g->source_height <= 0 || g->source_width > 100000 ||
        g->source_height > 100000)
        e = TDR_GEOMETRY;
    g->display_width = (rotation & 1) ? g->source_height : g->source_width;
    g->display_height = (rotation & 1) ? g->source_width : g->source_height;
    if (!e)
        e = placement(g);
    return e;
}
/* Separable Catmull-Rom high-quality renderer interpolation. This is raster
 * backend behavior; model-facing Pillow Lanczos/normalization stays unchanged.
 * White outside the declared rectangle, clamp source edge samples inside it. */
static double cubic(double x) {
    x = fabs(x);
    if (x < 1)
        return 1.5 * x * x * x - 2.5 * x * x + 1;
    if (x < 2)
        return -.5 * x * x * x + 2.5 * x * x - 4 * x + 2;
    return 0;
}
static int image_canvas(unsigned char *out, const unsigned char *in, int w, int h,
                        const tdr_geometry *g) {
    size_t row_size = (size_t)TDR_DIM * h * 3;
    float *horizontal = malloc(row_size * sizeof(float));
    if (!horizontal)
        return TDR_MEMORY;
    for (int y = 0; y < h; y++)
        for (int x = 0; x < TDR_DIM; x++) {
            double p = ((x + .5 - g->left) / g->width) * w - .5;
            int first = (int)floor(p) - 1;
            for (int c = 0; c < 3; c++) {
                double v = 0, total = 0;
                for (int k = 0; k < 4; k++) {
                    int ix = first + k;
                    double weight = cubic(p - ix);
                    if (ix < 0)
                        ix = 0;
                    if (ix >= w)
                        ix = w - 1;
                    v += in[((size_t)y * w + ix) * 3 + c] * weight;
                    total += weight;
                }
                horizontal[((size_t)y * TDR_DIM + x) * 3 + c] = (float)(v / total);
            }
        }
    memset(out, 255, (size_t)TDR_DIM * TDR_DIM * 3);
    for (int y = 0; y < TDR_DIM; y++)
        for (int x = 0; x < TDR_DIM; x++) {
            if (x + .5 < g->left || x + .5 >= g->left + g->width || y + .5 < g->top ||
                y + .5 >= g->top + g->height)
                continue;
            double p = ((y + .5 - g->top) / g->height) * h - .5;
            int first = (int)floor(p) - 1;
            for (int c = 0; c < 3; c++) {
                double v = 0, total = 0;
                for (int k = 0; k < 4; k++) {
                    int iy = first + k;
                    double weight = cubic(p - iy);
                    if (iy < 0)
                        iy = 0;
                    if (iy >= h)
                        iy = h - 1;
                    v += horizontal[((size_t)iy * TDR_DIM + x) * 3 + c] * weight;
                    total += weight;
                }
                v = floor(v / total + .5);
                out[((size_t)y * TDR_DIM + x) * 3 + c] = (unsigned char)fmax(0, fmin(255, v));
            }
        }
    free(horizontal);
    return TDR_OK;
}
int tdr_render(tdr_session *s, int64_t number, unsigned char *rgb, size_t bytes, tdr_geometry *g) {
    if (!s || !rgb || !g || bytes != (size_t)TDR_DIM * TDR_DIM * 3)
        return TDR_RENDER;
    if (number < 1 || number > s->pages)
        return TDR_PAGE_RANGE;
    memset(g, 0, sizeof(*g));
    if (s->media != 1) {
        unsigned char *image = NULL;
        int w = 0, h = 0;
        int e = s->media == 2 ? tdr_png(s, &image, &w, &h) : tdr_jpeg(s, &image, &w, &h);
        if (e)
            return e;
        if (w != s->width || h != s->height) {
            free(image);
            return TDR_DECODE;
        }
        g->source_width = g->display_width = w;
        g->source_height = g->display_height = h;
        e = placement(g);
        if (!e)
            e = image_canvas(rgb, image, w, h, g);
        free(image);
        return e;
    }
    pthread_mutex_lock(&pdf_lock);
    FPDF_PAGE page = FPDF_LoadPage(s->document, (int)(number - 1));
    int e = TDR_OK;
    if (!page) {
        pthread_mutex_unlock(&pdf_lock);
        return TDR_MALFORMED;
    }
    e = pdf_geometry(page, g);
    unsigned char *pixels = NULL;
    FPDF_BITMAP bitmap = NULL;
    if (!e) {
        pixels = malloc((size_t)TDR_DIM * TDR_DIM * 4);
        if (!pixels)
            e = TDR_MEMORY;
        else
            memset(pixels, 255, (size_t)TDR_DIM * TDR_DIM * 4);
    }
    if (!e) {
        bitmap = FPDFBitmap_CreateEx(TDR_DIM, TDR_DIM, FPDFBitmap_BGRx, pixels, TDR_DIM * 4);
        if (!bitmap)
            e = TDR_RENDER;
    }
    if (!e) {
        FPDFBitmap_FillRect(bitmap, 0, 0, TDR_DIM, TDR_DIM, 0xffffffff);
        /* WithMatrix composes PDFium's intrinsic crop/rotation/top-down display
         * matrix first. Apply only fit/centering here; repeating user-space rotation
         * would rotate twice. Match CGPDFPageGetDrawingTransform's documented media
         * intersection, natural-size centering and scale-down-only behavior, followed
         * by the converter's existing explicit fit scale for the raw crop rectangle. */
        double effective_width = FPDF_GetPageWidthF(page),
               effective_height = FPDF_GetPageHeightF(page);
        double z = g->width / g->display_width;
        double x = g->left + (g->width - effective_width * z) / 2;
        double y = g->top + (g->height - effective_height * z) / 2;
        FS_MATRIX matrix = {(float)z, 0, 0, (float)z, (float)x, (float)y};
        FS_RECTF clip = {(float)fmax(g->left, x), (float)fmax(g->top, y),
                         (float)fmin(g->left + g->width, x + effective_width * z),
                         (float)fmin(g->top + g->height, y + effective_height * z)};
        if (!isfinite(matrix.a) || !isfinite(matrix.d) || !isfinite(matrix.e) ||
            !isfinite(matrix.f) || !isfinite(effective_width) || !isfinite(effective_height) ||
            effective_width <= 0 || effective_height <= 0)
            e = TDR_GEOMETRY;
        else {
            FPDF_RenderPageBitmapWithMatrix(bitmap, page, &matrix, &clip, 0);
            for (size_t i = 0; i < (size_t)TDR_DIM * TDR_DIM; i++) {
                rgb[3 * i] = pixels[4 * i + 2];
                rgb[3 * i + 1] = pixels[4 * i + 1];
                rgb[3 * i + 2] = pixels[4 * i];
            }
        }
    }
    if (bitmap)
        FPDFBitmap_Destroy(bitmap);
    free(pixels);
    FPDF_ClosePage(page);
    pthread_mutex_unlock(&pdf_lock);
    return e;
}

static int text_is_painted(FPDF_PAGEOBJECT object) {
    unsigned int red, green, blue, alpha;
    FPDF_TEXT_RENDERMODE mode = FPDFTextObj_GetTextRenderMode(object);
    int fill = mode == FPDF_TEXTRENDERMODE_FILL || mode == FPDF_TEXTRENDERMODE_FILL_STROKE ||
               mode == FPDF_TEXTRENDERMODE_FILL_CLIP ||
               mode == FPDF_TEXTRENDERMODE_FILL_STROKE_CLIP;
    int stroke = mode == FPDF_TEXTRENDERMODE_STROKE || mode == FPDF_TEXTRENDERMODE_FILL_STROKE ||
                 mode == FPDF_TEXTRENDERMODE_STROKE_CLIP ||
                 mode == FPDF_TEXTRENDERMODE_FILL_STROKE_CLIP;
    return (fill && FPDFPageObj_GetFillColor(object, &red, &green, &blue, &alpha) && alpha > 12) ||
           (stroke && FPDFPageObj_GetStrokeColor(object, &red, &green, &blue, &alpha) && alpha > 12);
}

typedef struct {
    double fixed, lower, upper;
} pdf_rule;
typedef struct {
    pdf_rule horizontal[256], vertical[256];
    int horizontal_count, vertical_count;
} pdf_rules;
typedef struct { double x, y; } pdf_point;

static int rule_junction(pdf_rule horizontal, pdf_rule vertical) {
    const double t = .5;
    const double x = vertical.fixed, y = horizontal.fixed;
    return x >= horizontal.lower - t && x <= horizontal.upper + t &&
           y >= vertical.lower - t && y <= vertical.upper + t &&
           ((x > horizontal.lower + t && x < horizontal.upper - t) ||
            (y > vertical.lower + t && y < vertical.upper - t));
}

static int append_rule(pdf_rules *rules, const tdr_geometry *geometry, pdf_point a, pdf_point b) {
    if (fabs(a.y - b.y) <= .5 && a.y >= geometry->source_y &&
        a.y <= geometry->source_y + geometry->source_height) {
        pdf_rule horizontal = {a.y, fmax(geometry->source_x, fmin(a.x, b.x)),
                               fmin(geometry->source_x + geometry->source_width, fmax(a.x, b.x))};
        if (horizontal.upper - horizontal.lower >= fmax(10, geometry->source_width * .03)) {
            if (rules->horizontal_count + rules->vertical_count >= 256)
                return 1;
            for (int i = 0; i < rules->vertical_count; ++i)
                if (rule_junction(horizontal, rules->vertical[i]))
                    return 1;
            rules->horizontal[rules->horizontal_count++] = horizontal;
        }
    }
    if (fabs(a.x - b.x) <= .5 && a.x >= geometry->source_x &&
        a.x <= geometry->source_x + geometry->source_width) {
        pdf_rule vertical = {a.x, fmax(geometry->source_y, fmin(a.y, b.y)),
                             fmin(geometry->source_y + geometry->source_height, fmax(a.y, b.y))};
        if (vertical.upper - vertical.lower >= fmax(10, geometry->source_height * .03)) {
            if (rules->horizontal_count + rules->vertical_count >= 256)
                return 1;
            for (int i = 0; i < rules->horizontal_count; ++i)
                if (rule_junction(rules->horizontal[i], vertical))
                    return 1;
            rules->vertical[rules->vertical_count++] = vertical;
        }
    }
    return 0;
}

/* Painted T junctions and grid crossings make a column-major text guess unsafe:
 * the paths may divide table cells. Plain rectangular corners are insufficient. */
static int has_rule_junction(FPDF_PAGEOBJECT object, const tdr_geometry *geometry, pdf_rules *rules) {
    const int count = FPDFPath_CountSegments(object);
    FS_MATRIX transform;
    if (count < 0 || count > 4096 || !FPDFPageObj_GetMatrix(object, &transform))
        return 1;
    pdf_point start = {0, 0}, previous = {0, 0};
    int has_point = 0;
    for (int i = 0; i < count; ++i) {
        FPDF_PATHSEGMENT segment = FPDFPath_GetPathSegment(object, i);
        float x, y;
        if (!FPDFPathSegment_GetPoint(segment, &x, &y))
            return 1;
        pdf_point point = {
            (double)transform.a * x + (double)transform.c * y + transform.e,
            (double)transform.b * x + (double)transform.d * y + transform.f
        };
        if (!isfinite(point.x) || !isfinite(point.y))
            return 1;
        const int type = FPDFPathSegment_GetType(segment);
        if (type == FPDF_SEGMENT_MOVETO) {
            start = point;
            has_point = 1;
        } else if (has_point && type == FPDF_SEGMENT_LINETO &&
                   append_rule(rules, geometry, previous, point)) {
            return 1;
        }
        if (has_point && FPDFPathSegment_GetClose(segment)) {
            if (append_rule(rules, geometry, point, start))
                return 1;
            point = start;
        }
        previous = point;
    }
    return 0;
}

static int classify_page_objects(FPDF_PAGE page, const tdr_geometry *g) {
    double image_area = 0;
    int paths = 0, text = 0, uncertain = 0;
    pdf_rules rules = {0};
    const int count = FPDFPage_CountObjects(page);
    if (count < 0 || count > 150000)
        return TDR_TEXT_UNAVAILABLE;
    for (int i = 0; i < count; ++i) {
        FPDF_PAGEOBJECT object = FPDFPage_GetObject(page, i);
        const int type = FPDFPageObj_GetType(object);
        if (type == FPDF_PAGEOBJ_TEXT) {
            ++text;
            if (!text_is_painted(object))
                return TDR_TEXT_INVISIBLE;
        } else if (type == FPDF_PAGEOBJ_PATH) {
            ++paths;
            if (!uncertain && (paths > 64 || has_rule_junction(object, g, &rules)))
                uncertain = 1;
        } else if (type == FPDF_PAGEOBJ_IMAGE) {
            float l, b, r, t;
            if (!FPDFPageObj_GetBounds(object, &l, &b, &r, &t)) {
                uncertain = 1;
                continue;
            }
            double w = fmin(r, g->source_x + g->source_width) - fmax(l, g->source_x);
            double h = fmin(t, g->source_y + g->source_height) - fmax(b, g->source_y);
            if (w > 0 && h > 0)
                image_area += w * h / (g->source_width * g->source_height);
        } else {
            // Forms and shadings can carry visible content absent from the
            // page's text stream, including nested image or transparency groups.
            uncertain = 1;
        }
    }
    if (uncertain)
        return TDR_TEXT_MIXED;
    if (!text)
        return image_area > 0 ? TDR_TEXT_IMAGE_ONLY : TDR_TEXT_EMPTY;
    return image_area >= .12 ? TDR_TEXT_MIXED : TDR_TEXT_CANDIDATE;
}

static int read_text_characters(FPDF_PAGE page, tdr_text_character *buffer, size_t capacity,
                                size_t *characters) {
    FPDF_TEXTPAGE text = FPDFText_LoadPage(page);
    if (!text)
        return TDR_TEXT_UNMAPPABLE;
    const int count = FPDFText_CountChars(text);
    int result = TDR_TEXT_UNMAPPABLE;
    if (count > 0 && (size_t)count <= capacity) {
        result = TDR_TEXT_CANDIDATE;
        for (int i = 0; i < count; ++i) {
            uint32_t scalar = FPDFText_GetUnicode(text, i);
            int generated = FPDFText_IsGenerated(text, i);
            double l = 0, b = 0, r = 0, t = 0;
            if (scalar == 0 || generated < 0 ||
                (!generated && (FPDFText_HasUnicodeMapError(text, i) != 0 ||
                                !FPDFText_GetCharBox(text, i, &l, &r, &b, &t)))) {
                result = TDR_TEXT_UNMAPPABLE;
                break;
            }
            buffer[i] = (tdr_text_character){scalar, (float)l, (float)b, (float)r, (float)t};
        }
        if (result == TDR_TEXT_CANDIDATE)
            *characters = (size_t)count;
    }
    FPDFText_ClosePage(text);
    return result;
}

int tdr_read_text(tdr_session *session, int64_t number, tdr_text_character *buffer,
                  size_t capacity, size_t *characters, tdr_geometry *geometry) {
    if (!session || session->media != 1 || !buffer || !capacity || !characters || !geometry ||
        number < 1 || number > session->pages)
        return TDR_TEXT_UNAVAILABLE;
    *characters = 0;
    memset(geometry, 0, sizeof(*geometry));
    pthread_mutex_lock(&pdf_lock);
    FPDF_PAGE page = FPDF_LoadPage(session->document, (int)(number - 1));
    int result = TDR_TEXT_UNAVAILABLE;
    if (page) {
        if (!pdf_geometry(page, geometry) &&
            fabs(FPDF_GetPageWidthF(page) - geometry->display_width) < .001 &&
            fabs(FPDF_GetPageHeightF(page) - geometry->display_height) < .001) {
            result = classify_page_objects(page, geometry);
            if (result == TDR_TEXT_CANDIDATE)
                result = read_text_characters(page, buffer, capacity, characters);
        }
        FPDF_ClosePage(page);
    }
    pthread_mutex_unlock(&pdf_lock);
    return result;
}
