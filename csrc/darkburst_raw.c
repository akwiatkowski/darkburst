/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * darkburst_raw.c — implementation of the LibRaw shim (see darkburst_raw.h).
 *
 * LibRaw reference: https://www.libraw.org/docs/API-C.html
 * Field meanings: https://www.libraw.org/docs/API-datastruct.html
 */
#include "darkburst_raw.h"

#include <libraw/libraw.h>
#include <string.h>

void *db_raw_open(const char *path, int32_t *err)
{
    if (path == NULL || err == NULL) {
        if (err != NULL) *err = DB_ERR_NULL_ARGUMENT;
        return NULL;
    }

    libraw_data_t *lr = libraw_init(0);
    if (lr == NULL) {
        *err = LIBRAW_UNSUFFICIENT_MEMORY;
        return NULL;
    }

    /* open_file parses metadata; unpack decodes the compressed sensor data
     * into lr->rawdata.raw_image. No demosaicing happens here: that is the point. */
    int rc = libraw_open_file(lr, path);
    if (rc == LIBRAW_SUCCESS) rc = libraw_unpack(lr);
    if (rc == LIBRAW_SUCCESS && lr->rawdata.raw_image == NULL) rc = DB_ERR_NOT_BAYER;

    if (rc != LIBRAW_SUCCESS) {
        libraw_close(lr);
        *err = rc;
        return NULL;
    }

    *err = LIBRAW_SUCCESS;
    return lr;
}

/*
 * Effective black level of one 2x2 position.
 *
 * LibRaw stores black as three layers that add up:
 *   color.black          — one global value
 *   color.cblack[0..3]   — per colour channel offset
 *   color.cblack[6..]    — optional per-pixel pattern of size cblack[4] x cblack[5]
 * We support patterns up to 2x2, since we model black per 2x2 position.
 */
static int32_t position_black(libraw_data_t *lr, int row, int col, float *out)
{
    const unsigned *cb = lr->color.cblack;
    const int color = libraw_COLOR(lr, row, col);
    float black = (float)lr->color.black + (float)cb[color];

    const unsigned pat_rows = cb[4], pat_cols = cb[5];
    if (pat_rows > 0 && pat_cols > 0) {
        if (pat_rows > 2 || pat_cols > 2) return DB_ERR_BLACK_PATTERN;
        black += (float)cb[6 + (row % pat_rows) * pat_cols + (col % pat_cols)];
    }
    *out = black;
    return 0;
}

int32_t db_raw_info_get(void *handle, db_raw_info *out)
{
    if (handle == NULL || out == NULL) return DB_ERR_NULL_ARGUMENT;
    libraw_data_t *lr = (libraw_data_t *)handle;

    /* idata.filters == 0 means no colour filter array; a value < 1000 marks
     * non-2x2 layouts such as Fuji X-Trans. Both are outside our Bayer model. */
    if (lr->idata.filters < 1000) return DB_ERR_NOT_BAYER;

    memset(out, 0, sizeof(*out));
    out->width  = lr->sizes.width;
    out->height = lr->sizes.height;

    for (int pos = 0; pos < 4; pos++) {
        const int row = pos / 2, col = pos % 2;
        out->cfa[pos] = libraw_COLOR(lr, row, col);
        int32_t rc = position_black(lr, row, col, &out->black[pos]);
        if (rc != 0) return rc;
    }

    out->white     = (float)lr->color.maximum;
    out->iso       = lr->other.iso_speed;
    out->shutter_s = lr->other.shutter;
    out->aperture  = lr->other.aperture;
    out->focal_mm  = lr->other.focal_len;
    out->timestamp = (int64_t)lr->other.timestamp;

    /* make/model are fixed-size char arrays in LibRaw; copy and force termination. */
    strncpy(out->make, lr->idata.make, sizeof(out->make) - 1);
    strncpy(out->model, lr->idata.model, sizeof(out->model) - 1);
    strncpy(out->lens, lr->lens.Lens, sizeof(out->lens) - 1);

    for (int i = 0; i < 4; i++) out->cam_mul[i] = lr->color.cam_mul[i];
    /* cam_xyz has a 4th row for 4-colour sensors; a Bayer RGB sensor uses the first 3. */
    for (int r = 0; r < 3; r++)
        for (int c = 0; c < 3; c++) out->cam_xyz[r][c] = lr->color.cam_xyz[r][c];
    out->flip = lr->sizes.flip;
    return 0;
}

int32_t db_raw_copy_visible(void *handle, uint16_t *dst)
{
    if (handle == NULL || dst == NULL) return DB_ERR_NULL_ARGUMENT;
    libraw_data_t *lr = (libraw_data_t *)handle;

    const unsigned width = lr->sizes.width, height = lr->sizes.height;
    const unsigned top = lr->sizes.top_margin, left = lr->sizes.left_margin;
    /* raw_pitch is the row stride of the full sensor buffer in BYTES. */
    const size_t pitch_px = lr->rawdata.sizes.raw_pitch / sizeof(uint16_t);
    const uint16_t *src = lr->rawdata.raw_image;

    for (unsigned row = 0; row < height; row++) {
        memcpy(dst + (size_t)row * width,
               src + (size_t)(row + top) * pitch_px + left,
               width * sizeof(uint16_t));
    }
    return 0;
}

void db_raw_close(void *handle)
{
    if (handle != NULL) libraw_close((libraw_data_t *)handle);
}

const char *db_raw_strerror(int32_t err)
{
    switch (err) {
    case DB_ERR_NOT_BAYER:     return "not a 2x2 Bayer sensor (X-Trans, Foveon and monochrome are unsupported)";
    case DB_ERR_BLACK_PATTERN: return "per-pixel black level pattern larger than 2x2 is unsupported";
    case DB_ERR_NULL_ARGUMENT: return "NULL argument passed to darkburst_raw";
    default:                   return libraw_strerror(err);
    }
}
