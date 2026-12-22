#include "include/pj_encode.h"

#include <stdlib.h>

void pj_deinterleave_cbcr(
    const uint8_t * restrict src,
    int src_stride,
    uint8_t * restrict cb,
    int cb_stride,
    uint8_t * restrict cr,
    int cr_stride,
    int width,
    int height
) {
    if (!src || !cb || !cr || width <= 0 || height <= 0) {
        return;
    }
    for (int row = 0; row < height; row++) {
        const uint8_t * restrict s = src + (size_t)row * (size_t)src_stride;
        uint8_t * restrict b = cb + (size_t)row * (size_t)cb_stride;
        uint8_t * restrict r = cr + (size_t)row * (size_t)cr_stride;
        for (int col = 0; col < width; col++) {
            b[col] = s[col * 2];
            r[col] = s[col * 2 + 1];
        }
    }
}

void pj_box2x2_planar8(
    const uint8_t * restrict src,
    int src_stride,
    uint8_t * restrict dst,
    int dst_stride,
    int dst_w,
    int dst_h
) {
    if (!src || !dst || dst_w <= 0 || dst_h <= 0) {
        return;
    }
    for (int row = 0; row < dst_h; row++) {
        const uint8_t * restrict s0 = src + (size_t)(row * 2) * (size_t)src_stride;
        const uint8_t * restrict s1 = s0 + src_stride;
        uint8_t * restrict d = dst + (size_t)row * (size_t)dst_stride;
        for (int col = 0; col < dst_w; col++) {
            const int x = col * 2;
            const unsigned int sum = (unsigned int)s0[x] + (unsigned int)s0[x + 1]
                + (unsigned int)s1[x] + (unsigned int)s1[x + 1] + 2U;
            d[col] = (uint8_t)(sum >> 2);
        }
    }
}

void pj_box2x2_cbcr8(
    const uint8_t * restrict src,
    int src_stride,
    uint8_t * restrict dst,
    int dst_stride,
    int dst_w,
    int dst_h
) {
    if (!src || !dst || dst_w <= 0 || dst_h <= 0) {
        return;
    }
    for (int row = 0; row < dst_h; row++) {
        const uint8_t * restrict s0 = src + (size_t)(row * 2) * (size_t)src_stride;
        const uint8_t * restrict s1 = s0 + src_stride;
        uint8_t * restrict d = dst + (size_t)row * (size_t)dst_stride;
        for (int col = 0; col < dst_w; col++) {
            const int x = col * 4;
            const unsigned int cb = (unsigned int)s0[x] + (unsigned int)s0[x + 2]
                + (unsigned int)s1[x] + (unsigned int)s1[x + 2] + 2U;
            const unsigned int cr = (unsigned int)s0[x + 1] + (unsigned int)s0[x + 3]
                + (unsigned int)s1[x + 1] + (unsigned int)s1[x + 3] + 2U;
            d[col * 2]     = (uint8_t)(cb >> 2);
            d[col * 2 + 1] = (uint8_t)(cr >> 2);
        }
    }
}

static inline uint8_t pj_clamp_u8(int v) {
    if (v < 0) return 0;
    if (v > 255) return 255;
    return (uint8_t)v;
}

void pj_bt709_to_bt601_yuv420(
    uint8_t * restrict y,
    int y_stride,
    uint8_t * restrict cb,
    uint8_t * restrict cr,
    int c_stride,
    int x0,
    int y0,
    int w,
    int h
) {
    if (!y || !cb || !cr || w < 2 || h < 2) {
        return;
    }
    const int cx0 = x0 >> 1;
    const int cy0 = y0 >> 1;
    const int cw = w >> 1;
    const int ch = h >> 1;

    for (int cy = 0; cy < ch; cy++) {
        uint8_t * restrict bp = cb + (size_t)(cy0 + cy) * (size_t)c_stride + cx0;
        uint8_t * restrict rp = cr + (size_t)(cy0 + cy) * (size_t)c_stride + cx0;
        uint8_t * restrict yp0 = y + (size_t)(y0 + cy * 2) * (size_t)y_stride + x0;
        uint8_t * restrict yp1 = yp0 + y_stride;

        for (int cx = 0; cx < cw; cx++) {
            const int cbv = (int)bp[cx] - 128;
            const int crv = (int)rp[cx] - 128;
            const int dy  = (104 * cbv + 201 * crv + 512) >> 10;
            const int ncb = 128 + ((1014 * cbv - 113 * crv + 512) >> 10);
            const int ncr = 128 + ((-74 * cbv + 1007 * crv + 512) >> 10);

            bp[cx] = pj_clamp_u8(ncb);
            rp[cx] = pj_clamp_u8(ncr);

            const int xoff = cx * 2;
            yp0[xoff]     = pj_clamp_u8((int)yp0[xoff] + dy);
            yp0[xoff + 1] = pj_clamp_u8((int)yp0[xoff + 1] + dy);
            yp1[xoff]     = pj_clamp_u8((int)yp1[xoff] + dy);
            yp1[xoff + 1] = pj_clamp_u8((int)yp1[xoff + 1] + dy);
        }
    }
}

int pj_frame420_differs(
    const uint8_t * restrict y1,
    const uint8_t * restrict y2,
    int y_stride,
    const uint8_t * restrict cb1,
    const uint8_t * restrict cb2,
    const uint8_t * restrict cr1,
    const uint8_t * restrict cr2,
    int c_stride,
    int width,
    int height,
    int y_block_sad_thresh,
    int c_block_sad_thresh
) {
    if (!y1 || !y2 || width <= 0 || height <= 0) {
        return 1;
    }

    const int blocks_y = (height + 15) / 16;
    const int blocks_x = (width + 15) / 16;

    for (int by = 0; by < blocks_y; by++) {
        const int r0 = by * 16;
        const int r1 = (r0 + 16 < height) ? (r0 + 16) : height;
        for (int bx = 0; bx < blocks_x; bx++) {
            const int c0 = bx * 16;
            const int c1 = (c0 + 16 < width) ? (c0 + 16) : width;
            int sad = 0;
            for (int r = r0; r < r1; r++) {
                const uint8_t * restrict a = y1 + (size_t)r * (size_t)y_stride + c0;
                const uint8_t * restrict b = y2 + (size_t)r * (size_t)y_stride + c0;
                const int len = c1 - c0;
                for (int k = 0; k < len; k++) {
                    int d = (int)a[k] - (int)b[k];
                    sad += d < 0 ? -d : d;
                }
            }
            if (sad >= y_block_sad_thresh) {
                return 1;
            }
        }
    }

    if (c_block_sad_thresh > 0 && cb1 && cb2 && cr1 && cr2) {
        const int cw = (width + 1) / 2;
        const int ch = (height + 1) / 2;
        const int cblocks_y = (ch + 7) / 8;
        const int cblocks_x = (cw + 7) / 8;

        for (int by = 0; by < cblocks_y; by++) {
            const int r0 = by * 8;
            const int r1 = (r0 + 8 < ch) ? (r0 + 8) : ch;
            for (int bx = 0; bx < cblocks_x; bx++) {
                const int c0 = bx * 8;
                const int c1 = (c0 + 8 < cw) ? (c0 + 8) : cw;
                int sad_cb = 0;
                int sad_cr = 0;
                for (int r = r0; r < r1; r++) {
                    const uint8_t * restrict ab = cb1 + (size_t)r * (size_t)c_stride + c0;
                    const uint8_t * restrict bb = cb2 + (size_t)r * (size_t)c_stride + c0;
                    const uint8_t * restrict ar = cr1 + (size_t)r * (size_t)c_stride + c0;
                    const uint8_t * restrict br = cr2 + (size_t)r * (size_t)c_stride + c0;
                    const int len = c1 - c0;
                    for (int k = 0; k < len; k++) {
                        int db = (int)ab[k] - (int)bb[k];
                        int dr = (int)ar[k] - (int)br[k];
                        sad_cb += db < 0 ? -db : db;
                        sad_cr += dr < 0 ? -dr : dr;
                    }
                }
                if (sad_cb >= c_block_sad_thresh || sad_cr >= c_block_sad_thresh) {
                    return 1;
                }
            }
        }
    }

    return 0;
}
