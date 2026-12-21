/* Vendored static configuration for Pillion's embedded libjpeg-turbo 2.1.5.1 compressor. */
#define JPEG_LIB_VERSION 62
#define LIBJPEG_TURBO_VERSION 2.1.5.1
#define LIBJPEG_TURBO_VERSION_NUMBER 2001005

/* Baseline Huffman only — arithmetic coding disabled. */
#undef C_ARITH_CODING_SUPPORTED
#undef D_ARITH_CODING_SUPPORTED

/* In-memory destination manager (jpeg_mem_dest). */
#define MEM_SRCDST_SUPPORTED 1

/* Pure portable C (no SIMD assembly required for 480x240 frames). */
#undef WITH_SIMD

/* 8-bit baseline sample precision. */
#define BITS_IN_JSAMPLE 8

#undef RIGHT_SHIFT_IS_UNSIGNED
