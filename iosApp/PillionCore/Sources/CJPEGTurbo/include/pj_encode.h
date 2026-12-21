#ifndef PJ_ENCODE_H
#define PJ_ENCODE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Encode planar YCbCr 4:2:0 to a Yamaha/Garmin-CCU-compatible baseline SOF0 JFIF-only JPEG.
 *
 * - y must have stride >= ceil16(width) and at least ceil16(height) rows (edge-replicated).
 * - cb and cr must have stride >= ceil16(width)/2 and at least ceil16(height)/2 rows.
 * - When luma_qt != NULL, uses custom natural-order 64-entry tables scaled by luma_scale_pct / chroma_scale_pct
 *   (both forced to 8-bit baseline 1..255).
 * - When luma_qt == NULL, uses standard IJG quantization tables at quality = luma_scale_pct (1..100).
 * - Caller must release *out_buf via pj_free().
 *
 * Returns 0 on success, negative on error.
 */
int pj_encode_yuv420(
    const uint8_t *y,
    int y_stride,
    const uint8_t *cb,
    const uint8_t *cr,
    int c_stride,
    int width,
    int height,
    const unsigned int *luma_qt,
    const unsigned int *chroma_qt,
    int luma_scale_pct,
    int chroma_scale_pct,
    int optimize,
    uint8_t **out_buf,
    size_t *out_size
);

/**
 * Encode packed 32-bit BGRA (B,G,R,A byte order) to a baseline SOF0 4:2:0 JFIF-only JPEG.
 * Used as fallback when ReplayKit delivers BGRA or 10-bit buffers converted via CoreImage.
 */
int pj_encode_bgra(
    const uint8_t *bgra,
    int stride,
    int width,
    int height,
    const unsigned int *luma_qt,
    const unsigned int *chroma_qt,
    int luma_scale_pct,
    int chroma_scale_pct,
    int optimize,
    uint8_t **out_buf,
    size_t *out_size
);

/** Free a buffer allocated by pj_encode_yuv420 or pj_encode_bgra. */
void pj_free(uint8_t *buf);

#ifdef __cplusplus
}
#endif

#endif /* PJ_ENCODE_H */
