/*
 * Evergreen (R800) shader programs -> Metal Shading Language, for ati-evergreen-stub's draw executor.
 *
 * Encodings: Mesa src/gallium/drivers/r600/eg_sq.h; opcodes: Mesa r600_isa.c (Evergreen column).  Straight-line
 * control flow only (ALU / TEX / VTX clauses, CALL_FS, EXPORT, RET, END_OF_PROGRAM); anything else is refused with
 * a reason, and the draw is skipped.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef ATI_EVERGREEN_SHADER_H
#define ATI_EVERGREEN_SHADER_H

#include <stdint.h>
#include <stddef.h>

#define EGX_MAX_TEX     8
#define EGX_MAX_KC      8
#define EGX_MAX_VB      8
#define EGX_MAX_PARAM   8

/* what a translated stage needs bound */
typedef struct EgxBind {
    int ntex;
    int tex_res[EGX_MAX_TEX];       /* resource id (stage relative) bound at texture(i) */
    int tex_samp[EGX_MAX_TEX];      /* sampler id bound at sampler(i) */
    int tex_unnorm[EGX_MAX_TEX];    /* the instruction uses unnormalised coordinates */
    int nkc;
    int kc_bank[EGX_MAX_KC];        /* constant-buffer bank gathered at kc[256 * i] */
    int nvb;
    int vb_id[EGX_MAX_VB];          /* fetch-shader buffer ids used (resource 992 + id) */
    int nparam;                     /* VS: parameters exported; PS: parameters read */
    uint32_t used;                  /* bytes of this stage's program the translation read (from byte 0): the
                                     * translation depends on nothing else, so equal bytes give the same MSL */
    uint32_t fs_used;               /* VS only: the same for the fetch shader */
} EgxBind;

/*
 * Translate VS (+ optional fetch shader) and PS into one MSL source with `vertex vmain` and `fragment fmain`.
 * Returns a malloc'd string, or NULL with `why` filled.
 */
char *egx_translate(const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                    const uint8_t *ps, size_t ps_len, EgxBind *vsb, EgxBind *psb, uint32_t rop,
                    char *why, size_t why_len);

/* argument layout shared with the host (constant buffer 3 of vmain) */
typedef struct EgxVArgs {
    float vscale[4];                /* PA_CL_VPORT_{X,Y,Z}SCALE (1 when the VTE bit is off) */
    float voff[4];                  /* PA_CL_VPORT_{X,Y,Z}OFFSET (0 when off) */
    float target[4];                /* render target width, height */
    uint32_t prim[4];               /* [0] guest vertices per primitive (3 rect, 4 quad, 3 list), [1] rect,
                                     * [2] Metal vertices per primitive (6 rect/quad, 3 list),
                                     * [3] 1 fan: triangle t = corners 0, t + 1, t + 2; 2 strip: t, t + 1, t + 2;
                                     * 3 line strip: segment t = t, t + 1 (Metal lines, [2] = 2) */
    uint32_t map[8];                /* Metal vertex -> primitive corner (0,1,2,0,2,3; corner 3 of a rect is made) */
    uint32_t vbo[EGX_MAX_VB];       /* byte offset of fetch buffer i in vb */
    uint32_t vbs[EGX_MAX_VB];       /* its stride */
    uint32_t vbf[EGX_MAX_VB];       /* its format, for a resource-defined VFETCH: see vb_any */
    uint32_t pmap[EGX_MAX_PARAM];   /* PS only: pixel-shader input i <- VS parameter pmap[i] (SPI semantic match);
                                     * 0x100 | DEFAULT_VAL when no VS output carries the semantic */
    uint32_t idx[4];                /* VS only: [0] index buffer 0 none, 1 16-bit, 2 32-bit; [1] VGT_INDX_OFFSET;
                                     * [2] byte offset of the first index in the index buffer */
    uint32_t pos[4];                /* PS only: [0] SPI_PS_IN_CONTROL_0.POSITION_ENA, [1] POSITION_ADDR (the GPR that
                                     * starts with the pixel's window position) */
} EgxVArgs;

#endif
