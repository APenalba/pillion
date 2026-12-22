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

/** Fast C/NEON deinterleave of interleaved CbCr8 (NV12 chroma plane) into planar Cb and Cr. */
void pj_deinterleave_cbcr(
    const uint8_t *src,
    int src_stride,
    uint8_t *cb,
    int cb_stride,
    uint8_t *cr,
    int cr_stride,
    int width,
    int height
);

/**
 * Fast C/NEON 2x2 box pre-decimation for planar 8-bit luma when downscaling >= 2x
 * (e.g. landscape iPhone 884x1768 -> 442x884 before Lanczos3 -> 240x480).
 * Reads 2*dst_w x 2*dst_h pixels from src and writes dst_w x dst_h averaged pixels to dst.
 */
void pj_box2x2_planar8(
    const uint8_t *src,
    int src_stride,
    uint8_t *dst,
    int dst_stride,
    int dst_w,
    int dst_h
);

/**
 * Fast C/NEON 2x2 box pre-decimation for interleaved CbCr8 (NV12 chroma plane).
 * Reads 2*dst_w x 2*dst_h CbCr pixel pairs (4*dst_w bytes/row) and writes dst_w x dst_h pairs.
 */
void pj_box2x2_cbcr8(
    const uint8_t *src,
    int src_stride,
    uint8_t *dst,
    int dst_stride,
    int dst_w,
    int dst_h
);

/** Fast Q10 fixed-point BT.709 -> BT.601 full-range YCbCr 4:2:0 color matrix conversion on ROI. */
void pj_bt709_to_bt601_yuv420(
    uint8_t *y,
    int y_stride,
    uint8_t *cb,
    uint8_t *cr,
    int c_stride,
    int x0,
    int y0,
    int w,
    int h
);

/**
 * Fast 16x16 luma + 8x8 chroma block SAD dirty-frame detector with early exit.
 * Returns 1 if any block exceeds its threshold, 0 if frames match.
 */
int pj_frame420_differs(
    const uint8_t *y1,
    const uint8_t *y2,
    int y_stride,
    const uint8_t *cb1,
    const uint8_t *cb2,
    const uint8_t *cr1,
    const uint8_t *cr2,
    int c_stride,
    int width,
    int height,
    int y_block_sad_thresh,
    int c_block_sad_thresh
);

#ifdef __cplusplus
}
#endif

#endif /* PJ_ENCODE_H */
