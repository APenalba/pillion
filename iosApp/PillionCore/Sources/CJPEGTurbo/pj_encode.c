#include "include/pj_encode.h"

#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include "jpeglib.h"

struct pj_error_mgr {
    struct jpeg_error_mgr pub;
    jmp_buf setjmp_buffer;
};

static void pj_error_exit(j_common_ptr cinfo) {
    struct pj_error_mgr *myerr = (struct pj_error_mgr *)cinfo->err;
    longjmp(myerr->setjmp_buffer, 1);
}

static void pj_output_message(j_common_ptr cinfo) {
    /* Silence stderr output inside iOS broadcast extension. */
    (void)cinfo;
}

static void pj_apply_tables_and_flags(
    struct jpeg_compress_struct *cinfo,
    const unsigned int *luma_qt,
    const unsigned int *chroma_qt,
    int luma_scale_pct,
    int chroma_scale_pct,
    int optimize
) {
    cinfo->write_JFIF_header = TRUE;
    cinfo->JFIF_major_version = 1;
    cinfo->JFIF_minor_version = 1;
    cinfo->density_unit = 0;
    cinfo->X_density = 1;
    cinfo->Y_density = 1;
    cinfo->write_Adobe_marker = FALSE;
    cinfo->dct_method = JDCT_ISLOW;
    cinfo->optimize_coding = optimize ? TRUE : FALSE;

    /* Explicit 4:2:0 sampling and table assignment (Y=0, Cb/Cr=1). */
    cinfo->comp_info[0].component_id = 1;
    cinfo->comp_info[0].h_samp_factor = 2;
    cinfo->comp_info[0].v_samp_factor = 2;
    cinfo->comp_info[0].quant_tbl_no = 0;

    cinfo->comp_info[1].component_id = 2;
    cinfo->comp_info[1].h_samp_factor = 1;
    cinfo->comp_info[1].v_samp_factor = 1;
    cinfo->comp_info[1].quant_tbl_no = 1;

    cinfo->comp_info[2].component_id = 3;
    cinfo->comp_info[2].h_samp_factor = 1;
    cinfo->comp_info[2].v_samp_factor = 1;
    cinfo->comp_info[2].quant_tbl_no = 1;

    if (luma_qt != NULL) {
        int lscale = luma_scale_pct < 1 ? 1 : (luma_scale_pct > 5000 ? 5000 : luma_scale_pct);
        int cscale = chroma_scale_pct < 1 ? 1 : (chroma_scale_pct > 5000 ? 5000 : chroma_scale_pct);
        jpeg_add_quant_table(cinfo, 0, luma_qt, lscale, TRUE);
        if (chroma_qt != NULL) {
            jpeg_add_quant_table(cinfo, 1, chroma_qt, cscale, TRUE);
        } else {
            jpeg_set_quality(cinfo, 40, TRUE);
            jpeg_add_quant_table(cinfo, 0, luma_qt, lscale, TRUE);
        }
    } else {
        int q = luma_scale_pct < 1 ? 1 : (luma_scale_pct > 100 ? 100 : luma_scale_pct);
        jpeg_set_quality(cinfo, q, TRUE);
    }
}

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
) {
    if (!y || !cb || !cr || !out_buf || !out_size || width <= 0 || height <= 0) {
        return -1;
    }
    if (y_stride < width || c_stride < (width + 1) / 2) {
        return -2;
    }

    *out_buf = NULL;
    *out_size = 0;

    struct jpeg_compress_struct cinfo;
    struct pj_error_mgr jerr;
    unsigned char *volatile mem_buf = NULL;
    unsigned long mem_size = 0;

    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = pj_error_exit;
    jerr.pub.output_message = pj_output_message;

    if (setjmp(jerr.setjmp_buffer)) {
        jpeg_destroy_compress(&cinfo);
        if (mem_buf != NULL) {
            free(mem_buf);
        }
        return -3;
    }

    jpeg_create_compress(&cinfo);
    jpeg_mem_dest(&cinfo, (unsigned char **)&mem_buf, &mem_size);

    cinfo.image_width = (JDIMENSION)width;
    cinfo.image_height = (JDIMENSION)height;
    cinfo.input_components = 3;
    cinfo.in_color_space = JCS_YCbCr;

    jpeg_set_defaults(&cinfo);
    jpeg_set_colorspace(&cinfo, JCS_YCbCr);
    cinfo.raw_data_in = TRUE;
    pj_apply_tables_and_flags(&cinfo, luma_qt, chroma_qt, luma_scale_pct, chroma_scale_pct, optimize);

    jpeg_start_compress(&cinfo, TRUE);

    JSAMPROW y_rows[16];
    JSAMPROW cb_rows[8];
    JSAMPROW cr_rows[8];
    JSAMPARRAY planes[3] = { y_rows, cb_rows, cr_rows };

    for (int row = 0; row < height; row += 16) {
        for (int k = 0; k < 16; k++) {
            y_rows[k] = (JSAMPROW)(y + (size_t)(row + k) * (size_t)y_stride);
        }
        int crow = row >> 1;
        for (int k = 0; k < 8; k++) {
            cb_rows[k] = (JSAMPROW)(cb + (size_t)(crow + k) * (size_t)c_stride);
            cr_rows[k] = (JSAMPROW)(cr + (size_t)(crow + k) * (size_t)c_stride);
        }
        jpeg_write_raw_data(&cinfo, planes, 16);
    }

    jpeg_finish_compress(&cinfo);
    jpeg_destroy_compress(&cinfo);

    *out_buf = (uint8_t *)mem_buf;
    *out_size = (size_t)mem_size;
    return 0;
}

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
) {
    if (!bgra || !out_buf || !out_size || width <= 0 || height <= 0 || stride < width * 4) {
        return -1;
    }

    *out_buf = NULL;
    *out_size = 0;

    struct jpeg_compress_struct cinfo;
    struct pj_error_mgr jerr;
    unsigned char *volatile mem_buf = NULL;
    unsigned long mem_size = 0;

    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = pj_error_exit;
    jerr.pub.output_message = pj_output_message;

    if (setjmp(jerr.setjmp_buffer)) {
        jpeg_destroy_compress(&cinfo);
        if (mem_buf != NULL) {
            free(mem_buf);
        }
        return -3;
    }

    jpeg_create_compress(&cinfo);
    jpeg_mem_dest(&cinfo, (unsigned char **)&mem_buf, &mem_size);

    cinfo.image_width = (JDIMENSION)width;
    cinfo.image_height = (JDIMENSION)height;
    cinfo.input_components = 4;
    cinfo.in_color_space = JCS_EXT_BGRA;

    jpeg_set_defaults(&cinfo);
    jpeg_set_colorspace(&cinfo, JCS_YCbCr);
    pj_apply_tables_and_flags(&cinfo, luma_qt, chroma_qt, luma_scale_pct, chroma_scale_pct, optimize);

    jpeg_start_compress(&cinfo, TRUE);

    while (cinfo.next_scanline < cinfo.image_height) {
        JSAMPROW row_ptr = (JSAMPROW)(bgra + (size_t)cinfo.next_scanline * (size_t)stride);
        jpeg_write_scanlines(&cinfo, &row_ptr, 1);
    }

    jpeg_finish_compress(&cinfo);
    jpeg_destroy_compress(&cinfo);

    *out_buf = (uint8_t *)mem_buf;
    *out_size = (size_t)mem_size;
    return 0;
}

void pj_free(uint8_t *buf) {
    if (buf != NULL) {
        free(buf);
    }
}
