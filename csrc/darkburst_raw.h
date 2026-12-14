/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * darkburst_raw — a thin, stable C layer over LibRaw.
 *
 * Why a shim instead of calling LibRaw directly from Julia?
 *   LibRaw's C API hands out a pointer to `libraw_data_t`, a huge struct whose
 *   layout changes between LibRaw versions, and it has no getter for the raw
 *   Bayer buffer. Mirroring that struct in Julia would break silently on the
 *   next `brew upgrade`. This shim exposes only the handful of fields darkburst
 *   needs, in a small struct we own. The same file will be reused when the
 *   algorithm is ported to C/OpenCL or Rust.
 *
 * Coordinates: everything is relative to the *visible* sensor area (LibRaw's
 * `sizes.width x sizes.height`), i.e. the masked optical-black border is cut off.
 * The 2x2 CFA "positions" are indexed 0..3 as (row 0,col 0), (0,1), (1,0), (1,1).
 */
#ifndef DARKBURST_RAW_H
#define DARKBURST_RAW_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Error codes of our own; LibRaw's codes are negative, ours start below them. */
#define DB_ERR_NOT_BAYER      (-1000) /* sensor is not a 2x2 Bayer mosaic (e.g. X-Trans, Foveon) */
#define DB_ERR_BLACK_PATTERN  (-1001) /* per-pixel black pattern larger than 2x2 is not supported */
#define DB_ERR_NULL_ARGUMENT  (-1002) /* a NULL handle or output pointer was passed */

typedef struct {
    int32_t width;            /* visible width in pixels  */
    int32_t height;           /* visible height in pixels */
    int32_t cfa[4];           /* LibRaw colour index per 2x2 position: 0=R 1=G 2=B 3=G2 */
    float   black[4];         /* black level per 2x2 position, in raw DN */
    float   white;            /* saturation level in raw DN (LibRaw `color.maximum`) */
    float   iso;              /* ISO speed as recorded by the camera */
    float   shutter_s;        /* exposure time in seconds */
    float   aperture;         /* f-number */
    float   focal_mm;         /* focal length in mm (real, not 35 mm equivalent) */
    int64_t timestamp;        /* capture time, Unix seconds (camera clock, no time zone) */
    char    make[64];         /* camera maker, NUL-terminated */
    char    model[64];        /* camera model, NUL-terminated */
    float   cam_mul[4];       /* as-shot white balance multipliers (R, G, B, G2) */
    float   cam_xyz[3][3];    /* XYZ (D65) -> camera RGB matrix, the DNG ColorMatrix (Adobe coefficients) */
    int32_t flip;             /* LibRaw orientation: 0 none, 3 180°, 5 90° CCW, 6 90° CW */
    char    lens[128];        /* lens name, NUL-terminated (may be empty) */
} db_raw_info;

/* Open and decode a raw file. Returns an opaque handle, or NULL with *err set. */
void *db_raw_open(const char *path, int32_t *err);

/* Fill *out with metadata of an opened file. Returns 0 or an error code. */
int32_t db_raw_info_get(void *handle, db_raw_info *out);

/* Copy the visible Bayer area into dst (width*height uint16, row-major).
 * Values are raw DN, black level NOT subtracted. Returns 0 or an error code. */
int32_t db_raw_copy_visible(void *handle, uint16_t *dst);

/* Release a handle (NULL is accepted and ignored). */
void db_raw_close(void *handle);

/* Human-readable message for any error code returned above. */
const char *db_raw_strerror(int32_t err);

#ifdef __cplusplus
}
#endif

#endif /* DARKBURST_RAW_H */
